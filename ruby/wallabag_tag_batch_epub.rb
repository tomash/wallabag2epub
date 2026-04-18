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

require "yaml"

require_relative "wallabag_api"

module Wallabag2epub
  # 1) Build tag name ``export-YYYYMMDD_HHMM`` (local time).
  # 2) Apply it to the N most recent entries (unread, ``archive=0``).
  # 3) Download a single EPUB containing all entries with that tag.
  class WallabagTagBatchEpub
    EPUB_MAGIC = "PK\x03\x04".b.freeze
    DEFAULT_NB_ARTICLES = 20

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
      debug: nil,
      api: nil,
      timeout: WallabagApi::DEFAULT_TIMEOUT
    )
      @url = url.to_s.chomp("/")
      @nb_articles = nb_articles
      @tag_epub_output = tag_epub_output.to_s
      @recent_starred = recent_starred
      @mark_as_read = mark_as_read
      @debug = debug.nil? ? self.class.debug_from_env : debug
      @api = api || WallabagApi.new(
        base_url: @url,
        client_id: client_id,
        client_secret: client_secret,
        username: user,
        password: password,
        timeout: timeout
      )
    end

    attr_reader :tag_epub_output, :api

    def self.debug_from_env
      v = ENV.fetch("WALLABAG2EPUB_DEBUG", "").strip.downcase
      %w[1 true yes on].include?(v)
    end

    def self.timestamp_tag_label(time = Time.now)
      time.strftime("export-%Y%m%d_%H%M")
    end

    def self.from_config_file(path = "wallabag2epub.login", debug: nil)
      from_config_hash(YAML.safe_load(File.read(path), permitted_classes: [Date, Time], aliases: true), debug: debug)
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

      token = @api.access_token!
      payload = fetch_recent_entries(token)
      items = payload["_embedded"]["items"]
      if items.empty?
        _dprint("No articles to tag.")
        return []
      end

      items.each do |article|
        raise WallabagApiError, "Article entry missing required 'id' field: #{article.inspect}" unless article.is_a?(Hash) && article.key?("id")

        aid = article["id"]
        _dprint("Tagging entry #{aid} …")
        @api.add_entry_tags(token, aid, label)
      end

      slug = resolve_tag_slug(token, label)
      _dprint("Resolved tag slug: #{slug}")

      epub_bytes = download_combined_epub(token, slug, label)
      out_path = File.expand_path(@tag_epub_output)
      File.binwrite(out_path, epub_bytes)
      _dprint("Wrote #{out_path} (#{epub_bytes.bytesize} bytes)")

      if @mark_as_read
        items.each do |article|
          @api.patch_entry(
            token,
            article["id"],
            { "archive" => "1", "starred" => "0" },
            format: "epub"
          )
        end
      end

      [out_path]
    end

    private

    def _dprint(*args)
      puts(*args) if @debug
    end

    def starred_filter_for_entries
      return nil if @recent_starred == :unset

      !!@recent_starred
    end

    def fetch_recent_entries(token)
      starred = starred_filter_for_entries
      params = {
        archive: 0,
        sort: "created",
        order: "desc",
        page: 1,
        per_page: @nb_articles,
        tags: "",
        since: 0,
        starred: starred
      }
      _dprint(params.inspect)
      _dprint("#{@url}/api/entries.json")
      payload = @api.entries(token, format: "json", **params)
      embedded = payload["_embedded"]
      raise WallabagApiError, "Articles response missing or invalid '_embedded'" unless embedded.is_a?(Hash)

      items = embedded["items"]
      raise WallabagApiError, "Articles response missing or invalid '_embedded.items'" unless items.is_a?(Array)

      payload
    end

    def resolve_tag_slug(token, label)
      want = label.to_s.downcase
      @api.tags_list(token).each do |row|
        next unless row.is_a?(Hash)

        next unless row["label"].to_s.downcase == want

        slug = row["slug"]
        raise WallabagApiError, "Tag #{label.inspect} has no slug in API response" if slug.nil? || slug.to_s.empty?

        return slug.to_s
      end
      raise WallabagApiError, "Tag #{label.inspect} not found after assignment; check /api/tags.json"
    end

    def download_combined_epub(token, slug, label)
      _dprint("GET #{@url}/export/tag_entries.epub tag=#{slug}")
      body = @api.export_tag_entries_epub(token, slug)
      return body if body.start_with?(EPUB_MAGIC)

      if body.lstrip.start_with?("{")
        _dprint("Export returned JSON; trying /api/entries.epub …")
        return download_entries_epub_via_api(token, label)
      end

      raise WallabagApiError, "EPUB export did not return a ZIP/EPUB payload (first bytes: #{body.byteslice(0, 16).inspect})"
    end

    def download_entries_epub_via_api(token, label)
      _dprint("#{@url}/api/entries.epub")
      body = @api.entries(
        token,
        format: "epub",
        archive: 0,
        sort: "created",
        order: "desc",
        page: 1,
        per_page: [@nb_articles, 100].max,
        tags: label.to_s,
        since: 0
      )
      return body if body.is_a?(String) && body.start_with?(EPUB_MAGIC)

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
