#!/usr/bin/env ruby
# frozen_string_literal: true

# Tag a batch of recent articles, then download one combined EPUB for that tag.
#
# Uses the same ``wallabag2epub.login`` YAML as ``wallabag2epub.rb`` (url, user,
# password, client_id, client_secret). Optional keys:
#
#   nb_articles: 20
#   tag_epub_output: wallabag_tag_export.epub
#   tag_batch_starred: true|false   # if omitted, recent list is not filtered by starred
#   mark_as_read: false              # default false for this flow (no archive after export)
#
# Run from the ``ruby/`` directory:
#
#   ruby wallabag_tag_batch_epub.rb
#   ruby wallabag_tag_batch_epub.rb /path/to/wallabag2epub.login
#
# The combined EPUB is produced by Wallabag's export endpoint for tag views
# (``/export/tag_entries.epub``), authenticated like other API calls.

require_relative "wallabag2epub"

module Wallabag2epub
  #1) Build tag name ``export-YYYYMMDD_HHMM`` (local time).
  # 2) Apply it to the N most recent entries (unread, ``archive=0``).
  # 3) Download a single EPUB containing all entries with that tag.
  class WallabagTagBatchEpub < Wallabag2Epub
    EPUB_MAGIC = "PK\x03\x04".b.freeze

    def initialize(
      url:,
      user:,
      password:,
      client_id:,
      client_secret:,
      nb_articles: DEFAULT_NB_ARTICLES,
      tag_epub_output: "wallabag_tag_export.epub",
      recent_starred: :unset,
      mark_as_read: false,
      debug: nil
    )
      super(
        url: url,
        user: user,
        password: password,
        client_id: client_id,
        client_secret: client_secret,
        extension: "epub",
        starred: false,
        merge: false,
        nb_articles: nb_articles,
        mark_as_read: mark_as_read,
        debug: debug
      )
      @tag_epub_output = tag_epub_output.to_s
      @recent_starred = recent_starred
    end

    attr_reader :tag_epub_output

    def self.timestamp_tag_label(time = Time.now)
      time.strftime("export-%Y%m%d_%H%M")
    end

    def self.from_config_file(path = "wallabag2epub.login", debug: nil)
      from_config_hash(Wallabag2epub.parse_login_file(path), debug: debug)
    end

    def self.from_config_hash(infocon, debug: nil)
      starred_opt =
        if infocon.key?("tag_batch_starred")
          infocon["tag_batch_starred"]
        else
          :unset
        end
      new(
        url: infocon.fetch("url"),
        user: infocon.fetch("user"),
        password: infocon.fetch("password"),
        client_id: infocon.fetch("client_id"),
        client_secret: infocon.fetch("client_secret"),
        nb_articles: Integer(infocon.fetch("nb_articles", DEFAULT_NB_ARTICLES)),
        tag_epub_output: infocon.fetch("tag_epub_output", "wallabag_tag_export.epub").to_s,
        recent_starred: starred_opt,
        mark_as_read: infocon.fetch("mark_as_read", false),
        debug: debug
      )
    end

    def run(tag_label = nil)
      label = tag_label&.strip&.empty? ? nil : tag_label
      label ||= self.class.timestamp_tag_label

      _dprint("Tag label: #{label}")

      token = get_token
      payload = fetch_recent_entries_json(token)
      items = payload["_embedded"]["items"]
      if items.empty?
        _dprint("No articles to tag.")
        return []
      end

      items.each do |article|
        raise WallabagApiError, "Article entry missing required 'id' field: #{article.inspect}" unless article.is_a?(Hash) && article.key?("id")

        aid = article["id"]
        _dprint("Tagging entry #{aid} …")
        post_entry_tags(token, aid, label)
      end

      slug = resolve_tag_slug(token, label)
      _dprint("Resolved tag slug: #{slug}")

      epub_bytes = download_tag_entries_epub(token, slug, label)
      out_path = File.expand_path(@tag_epub_output)
      File.binwrite(out_path, epub_bytes)
      _dprint("Wrote #{out_path} (#{epub_bytes.bytesize} bytes)")

      if @mark_as_read
        items.each do |article|
          set_article_as_read(token, article["id"])
        end
      end

      [out_path]
    end

    private

    def fetch_recent_entries_json(token)
      params = {
        "access_token" => token,
        "archive" => 0,
        "sort" => "created",
        "order" => "desc",
        "page" => 1,
        "perPage" => @nb_articles,
        "tags" => "",
        "since" => 0
      }
      params["Authorization"] = "Bearer #{token}"
      unless @recent_starred == :unset
        params["starred"] = @recent_starred ? 1 : 0
      end

      _dprint(params.inspect)
      query = "#{@url}/api/entries.json"
      _dprint(query)
      r = _http_request(:GET, URI(query), params: params)
      _raise_unless_success(r, "Articles list (JSON)")
      payload = _response_json_object(r, "Articles list (JSON)")
      embedded = payload["_embedded"]
      raise WallabagApiError, "Articles response missing or invalid '_embedded'" unless embedded.is_a?(Hash)

      items = embedded["items"]
      raise WallabagApiError, "Articles response missing or invalid '_embedded.items'" unless items.is_a?(Array)

      payload
    end

    def post_entry_tags(token, entry_id, tags_csv)
      query = "#{@url}/api/entries/#{entry_id}/tags.json"
      _dprint("#{query} tags=#{tags_csv.inspect}")
      r = _http_request(
        :POST,
        URI(query),
        params: { "access_token" => token },
        form: { "tags" => tags_csv },
        headers: { "Authorization" => "Bearer #{token}" }
      )
      _raise_unless_success(r, "POST tags for entry #{entry_id}")
    end

    def list_tags_json(token)
      query = "#{@url}/api/tags.json"
      r = _http_request(
        :GET,
        URI(query),
        params: { "access_token" => token },
        headers: { "Authorization" => "Bearer #{token}" }
      )
      _raise_unless_success(r, "List tags")
      body = r.body.to_s
      data = JSON.parse(body)
      raise WallabagApiError, "Tags list was not a JSON array" unless data.is_a?(Array)

      data
    rescue JSON::ParserError => e
      raise WallabagApiError, "Tags list response was not valid JSON", cause: e
    end

    def resolve_tag_slug(token, label)
      want = label.to_s.downcase
      list_tags_json(token).each do |row|
        next unless row.is_a?(Hash)

        next unless row["label"].to_s.downcase == want

        slug = row["slug"]
        raise WallabagApiError, "Tag #{label.inspect} has no slug in API response" if slug.nil? || slug.to_s.empty?

        return slug.to_s
      end
      raise WallabagApiError, "Tag #{label.inspect} not found after assignment; check /api/tags.json"
    end

    def download_tag_entries_epub(token, slug, label)
      export_uri = URI("#{@url}/export/tag_entries.epub")
      _dprint("GET #{export_uri} tag=#{slug}")
      r = _http_request(
        :GET,
        export_uri,
        params: {
          "access_token" => token,
          "tag" => slug
        },
        headers: { "Authorization" => "Bearer #{token}" }
      )
      _raise_unless_success(r, "Export tag_entries EPUB")
      body = r.body.b
      return body if body.start_with?(EPUB_MAGIC)

      if body.lstrip.start_with?("{")
        _dprint("Export returned JSON; trying /api/entries.epub …")
        return download_entries_epub_via_api(token, label)
      end

      raise WallabagApiError, "EPUB export did not return a ZIP/EPUB payload (first bytes: #{body.byteslice(0, 16).inspect})"
    end

    def download_entries_epub_via_api(token, label)
      params = {
        "access_token" => token,
        "archive" => 0,
        "sort" => "created",
        "order" => "desc",
        "page" => 1,
        "perPage" => [@nb_articles, 100].max,
        "tags" => label.to_s,
        "since" => 0,
        "Authorization" => "Bearer #{token}"
      }
      query = "#{@url}/api/entries.epub"
      _dprint(query)
      r = _http_request(:GET, URI(query), params: params)
      _raise_unless_success(r, "GET /api/entries.epub")
      body = r.body.b
      return body if body.start_with?(EPUB_MAGIC)

      raise WallabagApiError, "/api/entries.epub did not return EPUB data"
    end
  end
end

def main_tag_batch(argv = ARGV)
  path = argv[0] || "wallabag2epub.login"
  Wallabag2epub::WallabagTagBatchEpub.from_config_file(path).run
end

if $PROGRAM_NAME == __FILE__
  main_tag_batch(ARGV)
end
