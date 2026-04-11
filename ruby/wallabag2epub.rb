#!/usr/bin/env ruby
# frozen_string_literal: true

# Script to mass download EPUB or PDF (or mobi, etc.) from your wallabag server
# Starred articles are exported as epub (may be changed in config)
# beginning from the newest, as far 20 at once
# and are set as read after that.
#
# File ``wallabag2epub.login`` must contain (see example file in repo root):
#
# url: https://mywallabagserver/
# user: username
# password: yourtotallysecretpassword
# client_id: idcreatedforthisappontheserver
# client_secret: secretcreatedforthisappontheserver
# extension: epub   # default; API export formats: xml, json, txt, csv, pdf, epub, mobi
# starred: true     # default, or false
# nb_articles: 20   # optional: how many newest articles to export
# mark_as_read: true   # optional (default true): archive entries after export / pandoc
#
# Set environment variable ``WALLABAG2EPUB_DEBUG`` to ``1``, ``true``, ``yes``, or ``on`` for verbose logging.

require "cgi"
require "json"
require "net/http"
require "nokogiri"
require "open3"
require "optparse"
require "shellwords"
require "tempfile"
require "timeout"
require "uri"
require "yaml"

module Wallabag2epub
  class WallabagApiError < RuntimeError; end

  class Wallabag2Epub
    KEEP_CHARACTERS = [" ", ".", "_"].freeze
    DEFAULT_NB_ARTICLES = 20
    REQUEST_TIMEOUT_S = 60.0

    def self.debug_from_env
      v = ENV.fetch("WALLABAG2EPUB_DEBUG", "").strip.downcase
      %w[1 true yes on].include?(v)
    end

    def initialize(
      url:,
      user:,
      password:,
      client_id:,
      client_secret:,
      extension: "epub",
      starred: true,
      merge: false,
      nb_articles: DEFAULT_NB_ARTICLES,
      mark_as_read: true,
      debug: nil
    )
      @url = url.to_s.chomp("/")
      @user = user
      @password = password
      @client_id = client_id
      @client_secret = client_secret
      @extension = extension
      @starred = starred
      @merge = merge
      @nb_articles = nb_articles
      @mark_as_read = mark_as_read
      @debug = debug.nil? ? self.class.debug_from_env : debug
    end

    attr_reader :url, :extension, :starred, :merge, :nb_articles, :mark_as_read

    def self.from_config_file(path = "wallabag2epub.login", debug: nil)
      infocon = YAML.safe_load(File.read(path), permitted_classes: [Date, Time], aliases: true)
      new(
        url: infocon.fetch("url"),
        user: infocon.fetch("user"),
        password: infocon.fetch("password"),
        client_id: infocon.fetch("client_id"),
        client_secret: infocon.fetch("client_secret"),
        extension: infocon.fetch("extension", "epub"),
        starred: infocon.fetch("starred", true),
        merge: infocon.fetch("merge", false),
        nb_articles: Integer(infocon.fetch("nb_articles", DEFAULT_NB_ARTICLES)),
        mark_as_read: infocon.fetch("mark_as_read", true),
        debug: debug
      )
    end

    def _dprint(*args)
      puts(*args) if @debug
    end

    def _auth_params
      {
        "username" => @user,
        "password" => @password,
        "client_id" => @client_id,
        "client_secret" => @client_secret,
        "grant_type" => "password"
      }
    end

    def _response_json_object(response, what)
      body = response.body.to_s
      data = JSON.parse(body)
      raise WallabagApiError, "#{what} response was not a JSON object" unless data.is_a?(Hash)

      data
    rescue JSON::ParserError => e
      raise WallabagApiError, "#{what} response was not valid JSON", cause: e
    end

    def _http_request(method, uri, params: nil, form: nil, headers: {})
      u = uri.is_a?(URI::Generic) ? uri : URI(uri)
      u = u.dup
      if params
        q = URI.encode_www_form(params)
        u.query = u.query ? "#{u.query}&#{q}" : q
      end

      klass = case method.to_s.upcase
              when "GET" then Net::HTTP::Get
              when "PATCH" then Net::HTTP::Patch
              else
                raise ArgumentError, "unsupported method #{method}"
              end

      req = klass.new(u.request_uri)
      headers.each { |k, v| req[k] = v }
      if form
        req.set_form_data(form)
      end

      Net::HTTP.start(u.host, u.port,
                      use_ssl: u.scheme == "https",
                      read_timeout: REQUEST_TIMEOUT_S,
                      open_timeout: REQUEST_TIMEOUT_S) do |http|
        http.request(req)
      end
    end

    def _raise_unless_success(response, what)
      code = response.code.to_i
      return if code >= 200 && code < 300

      raise WallabagApiError, "#{what} failed: HTTP #{response.code} #{response.message}"
    end

    def get_token
      uri = URI("#{@url}/oauth/v2/token")
      r = _http_request(:GET, uri, params: _auth_params)
      _raise_unless_success(r, "OAuth token")
      data = _response_json_object(r, "OAuth token")
      access = data["access_token"]
      unless access
        err = data["error"] || data["message"] || "no access_token"
        raise WallabagApiError, "OAuth token response contained no access_token: #{err}"
      end
      access
    end

    def get_articles(token)
      params = {
        "Authorization" => "Bearer #{token}",
        "access_token" => token,
        "archive" => 0,
        "starred" => starred ? 1 : 0,
        "sort" => "created",
        "order" => "desc",
        "page" => 1,
        "perPage" => @nb_articles,
        "tags" => "",
        "since" => 0
      }
      _dprint(params.inspect)
      query = "#{@url}/api/entries.#{@extension}"
      _dprint(query)
      r = _http_request(:GET, URI(query), params: params)
      _raise_unless_success(r, "Articles list")
      payload = _response_json_object(r, "Articles list")
      embedded = payload["_embedded"]
      raise WallabagApiError, "Articles response missing or invalid '_embedded'" unless embedded.is_a?(Hash)

      items = embedded["items"]
      raise WallabagApiError, "Articles response missing or invalid '_embedded.items'" unless items.is_a?(Array)

      payload
    end

    def export_article(token, article_id)
      query = "#{@url}/api/entries/#{article_id}/export.#{@extension}"
      _dprint(query)
      r = _http_request(:GET, URI(query), params: { "access_token" => token })
      _raise_unless_success(r, "Export article #{article_id}")
      r.body.b
    end

    def set_article_as_read(token, article_id)
      query = "#{@url}/api/entries/#{article_id}.#{@extension}"
      _dprint(query)
      r = _http_request(
        :PATCH,
        URI(query),
        params: { "access_token" => token },
        form: {
          "archive" => "1",
          "starred" => (starred ? "1" : "0")
        },
        headers: { "Authorization" => "Bearer #{token}" }
      )
      _raise_unless_success(r, "PATCH entry #{article_id}")
      nil
    end

    def _sanitize_filename(title)
      title.to_s.chars.select { |c| c.match?(/[[:alnum:]]/) || KEEP_CHARACTERS.include?(c) }.join.rstrip
    end

    def run
      _dprint("Getting a token…")
      token = get_token

      articles_json = get_articles(token)
      all_articles = articles_json["_embedded"]["items"]

      exported_files = []
      all_articles.each do |article|
        raise WallabagApiError, "Article entry missing required 'id' field: #{article.inspect}" unless article.is_a?(Hash) && article.key?("id")

        title = article["title"] || "untitled"
        _dprint("\n Exporting … ", article["id"], title)
        content = export_article(token, article["id"])
        filename = "#{_sanitize_filename(title)}.#{@extension}"
        File.binwrite(filename, content)
        exported_files << filename
        if @mark_as_read
          _dprint("Exported ", filename, ", now set article as read")
          set_article_as_read(token, article["id"])
        else
          _dprint("Exported ", filename, " (mark_as_read is false)")
        end
      end

      _dprint("#{@nb_articles} articles exported")
      exported_files
    end
  end

  # Build one multi-chapter EPUB from Wallabag's per-entry **XML export** via **pandoc**.
  class Wallabag2HtmlPandocEpub < Wallabag2Epub
    API_FORMAT = "json"

    def initialize(
      url:,
      user:,
      password:,
      client_id:,
      client_secret:,
      starred: true,
      nb_articles: Wallabag2Epub::DEFAULT_NB_ARTICLES,
      epub_output: "wallabag_html_export.epub",
      book_title: "Wallabag Export",
      mark_as_read: true,
      debug: nil
    )
      super(
        url: url,
        user: user,
        password: password,
        client_id: client_id,
        client_secret: client_secret,
        extension: "xml",
        starred: starred,
        merge: false,
        nb_articles: nb_articles,
        mark_as_read: mark_as_read,
        debug: debug
      )
      @epub_output = epub_output
      @book_title = book_title
    end

    attr_accessor :epub_output, :book_title

    def self.from_config_file(path = "wallabag2epub.login", debug: nil)
      infocon = YAML.safe_load(File.read(path), permitted_classes: [Date, Time], aliases: true)
      epub_out = infocon["epub_output"] || infocon["epub_filename"] || "wallabag_html_export.epub"
      new(
        url: infocon.fetch("url"),
        user: infocon.fetch("user"),
        password: infocon.fetch("password"),
        client_id: infocon.fetch("client_id"),
        client_secret: infocon.fetch("client_secret"),
        starred: infocon.fetch("starred", true),
        nb_articles: Integer(infocon.fetch("nb_articles", DEFAULT_NB_ARTICLES)),
        epub_output: epub_out.to_s,
        book_title: infocon.fetch("book_title", "Wallabag Export").to_s,
        mark_as_read: infocon.fetch("mark_as_read", true),
        debug: debug
      )
    end

    def self.pandoc_available?
      exts = ENV.fetch("PATHEXT", "").split(File::PATH_SEPARATOR)
      ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).any? do |dir|
        path = File.join(dir, "pandoc")
        next true if File.executable?(path) && !File.directory?(path)

        exts.any? { |ext| File.executable?("#{path}#{ext}") && !File.directory?("#{path}#{ext}") }
      end
    end

    def self.strip_html_navigation_and_scripts(html, chapter_title: nil, article_id: nil)
      doc = Nokogiri::HTML.parse(html, nil, "UTF-8")
      doc.css("script, noscript").remove
      doc.css("iframe, object, embed").remove
      doc.css("nav").remove
      doc.css('[role="navigation"]').remove

      prefix = article_id.nil? ? nil : "w#{Integer(article_id)}_"

      pfx = lambda { |s|
        prefix ? "#{prefix}#{s}" : s
      }

      if prefix
        doc.xpath("//*").each do |node|
          next unless node.element?

          if node["id"]
            node["id"] = pfx.call(node["id"])
          end
          if node["name"]
            node["name"] = pfx.call(node["name"])
          end
          href = node["href"]
          if href.is_a?(String) && href.start_with?("#") && href.length > 1
            frag = href[1..]
            node["href"] = "##{pfx.call(frag)}"
          end
          if node.name == "label" && node["for"] && !node["for"].to_s.empty?
            node["for"] = pfx.call(node["for"])
          end
        end
      end

      title_txt = chapter_title.to_s.strip.empty? ? "Untitled" : chapter_title.to_s.strip
      body = doc.at_css("body")
      if body
        first_h1 = body.at_css("h1")
        need_h1 = first_h1.nil? || first_h1.text.strip.empty?
        if need_h1
          h1 = Nokogiri::XML::Node.new("h1", doc)
          h1.content = title_txt
          body.children.first&.add_previous_sibling(h1) || body.add_child(h1)
        end
      end

      doc.to_html(encoding: "UTF-8").encode("UTF-8")
    end

    def self.wallabag_xml_export_to_html(xml_bytes, chapter_title)
      strict = Nokogiri::XML::ParseOptions::STRICT
      root = Nokogiri::XML(xml_bytes.to_s, nil, nil, strict)
      entry = root.at_xpath("//entry")
      raise WallabagApiError, "Wallabag XML export has no <entry>" unless entry

      title_el = entry.at_xpath("./title")
      xml_title = title_el ? title_el.text.to_s.strip : ""
      chapter = chapter_title.to_s.strip
      title_use = if !chapter.empty?
                    chapter
                  elsif !xml_title.empty?
                    xml_title
                  else
                    "Untitled"
                  end

      content_el = entry.at_xpath("./content")
      inner_html = content_el ? content_el.inner_html : ""

      safe_title = CGI.escapeHTML(title_use)
      <<~HTML
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" lang="en">
        <head><meta charset="utf-8"/><title>#{safe_title}</title></head>
        <body>
        <h1>#{safe_title}</h1>
        #{inner_html}
        </body>
        </html>
      HTML
        .encode("UTF-8")
    rescue Nokogiri::XML::SyntaxError => e
      raise WallabagApiError, "Wallabag XML export could not be parsed: #{e.message}", cause: e
    end

    def get_articles(token)
      params = {
        "Authorization" => "Bearer #{token}",
        "access_token" => token,
        "archive" => 0,
        "starred" => starred ? 1 : 0,
        "sort" => "created",
        "order" => "desc",
        "page" => 1,
        "perPage" => @nb_articles,
        "tags" => "",
        "since" => 0
      }
      _dprint(params.inspect)
      query = "#{@url}/api/entries.#{API_FORMAT}"
      _dprint(query)
      r = _http_request(:GET, URI(query), params: params)
      _raise_unless_success(r, "Articles list")
      payload = _response_json_object(r, "Articles list")
      embedded = payload["_embedded"]
      raise WallabagApiError, "Articles response missing or invalid '_embedded'" unless embedded.is_a?(Hash)

      items = embedded["items"]
      raise WallabagApiError, "Articles response missing or invalid '_embedded.items'" unless items.is_a?(Array)

      payload
    end

    def set_article_as_read(token, article_id)
      query = "#{@url}/api/entries/#{article_id}.#{API_FORMAT}"
      _dprint(query)
      r = _http_request(
        :PATCH,
        URI(query),
        params: { "access_token" => token },
        form: {
          "archive" => "1",
          "starred" => (starred ? "1" : "0")
        },
        headers: { "Authorization" => "Bearer #{token}" }
      )
      _raise_unless_success(r, "PATCH entry #{article_id}")
      nil
    end

    def run
      raise "pandoc is not on PATH; install pandoc to build the merged EPUB." unless self.class.pandoc_available?

      _dprint("Getting a token…")
      token = get_token

      articles_json = get_articles(token)
      all_articles = articles_json["_embedded"]["items"]

      if all_articles.empty?
        _dprint("No articles to export.")
        return []
      end

      out_path = File.expand_path(@epub_output)

      Dir.mktmpdir("wallabag_pandoc_") do |tmp|
        html_paths = []
        all_articles.each_with_index do |article, idx|
          raise WallabagApiError, "Article entry missing required 'id' field: #{article.inspect}" unless article.is_a?(Hash) && article.key?("id")

          title = article["title"] || "untitled"
          aid = article["id"]
          _dprint("\n Exporting … ", aid, title)
          raw_xml = export_article(token, aid)
          raw_html = self.class.wallabag_xml_export_to_html(raw_xml, title)
          cleaned = self.class.strip_html_navigation_and_scripts(
            raw_html,
            chapter_title: title,
            article_id: Integer(aid)
          )
          stem = format("%04d_%s", idx, aid)
          html_path = File.join(tmp, "#{stem}.html")
          File.binwrite(html_path, cleaned)
          html_paths << html_path
        end

        timeout_s = [REQUEST_TIMEOUT_S * [html_paths.length, 1].max, 120.0].max
        epub_title = "#{@book_title} from #{Time.now.utc.iso8601}"
        cmd = [
          "pandoc",
          *html_paths,
          "-o",
          out_path,
          "--from",
          "html",
          "--to",
          "epub3",
          "--standalone",
          "--file-scope",
          "--toc",
          "--toc-depth=1",
          "--metadata",
          "title=#{epub_title}",
          "--split-level=1",
          "--embed-resources"
        ]
        _dprint("Running: #{cmd.shelljoin}")
        _run_pandoc(cmd, timeout_s)
      end

      if @mark_as_read
        all_articles.each do |article|
          aid = article["id"]
          _dprint("Set article as read:", aid)
          set_article_as_read(token, aid)
        end
      else
        _dprint("mark_as_read is false; leaving articles unread")
      end

      _dprint("#{all_articles.length} articles merged into #{out_path}")
      [out_path]
    end

    def _run_pandoc(cmd, timeout_s)
      stdout_and_err = +""
      status = nil
      Timeout.timeout(timeout_s) do
        stdout_and_err, status = Open3.capture2e(
          { "LC_ALL" => "C.UTF-8" },
          *cmd
        )
      end
      return if status.success?

      raise "pandoc failed (#{status.exitstatus}): #{stdout_and_err}"
    end
  end
end

def main(argv = ARGV)
  pandoc = false
  OptionParser.new do |opts|
    opts.banner = "Usage: wallabag2epub [--pandoc]"
    opts.on("--pandoc", "Build one EPUB from Wallabag XML → HTML → pandoc") { pandoc = true }
  end.parse!(argv)

  if pandoc
    Wallabag2epub::Wallabag2HtmlPandocEpub.from_config_file("wallabag2epub.login").run
  else
    Wallabag2epub::Wallabag2Epub.from_config_file("wallabag2epub.login").run
  end
end

if $PROGRAM_NAME == __FILE__
  main(ARGV)
end
