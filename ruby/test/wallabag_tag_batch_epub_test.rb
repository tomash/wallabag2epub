# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"

$LOAD_PATH.unshift(File.expand_path("..", __dir__))
require "wallabag_tag_batch_epub"

module Wallabag2epub
  class WallabagTagBatchEpubTest < Minitest::Test
    EPUB_DUMMY = +"PK\x03\x04EPUB".b.freeze

    class FakeApi
      def initialize(items, tags_api, export_body: EPUB_DUMMY, epub_via_api: EPUB_DUMMY)
        @items = items
        @tags_api = tags_api
        @export_body = export_body
        @epub_via_api = epub_via_api
        @posted = []
        @patches = []
        @last_entries_kwargs = nil
      end

      attr_reader :posted, :patches, :last_entries_kwargs

      def access_token!
        "tok"
      end

      def entries(_token, format: "json", **kwargs)
        if format.to_s == "json"
          @last_entries_kwargs = kwargs
          { "_embedded" => { "items" => @items } }
        else
          @epub_via_api
        end
      end

      def add_entry_tags(_token, eid, csv)
        @posted << [eid, csv]
      end

      def tags_list(_token)
        @tags_api
      end

      def export_tag_entries_epub(_token, _slug)
        @export_body
      end

      def patch_entry(token, id, fields, format:)
        @patches << [token, id, fields, format]
      end
    end

    def client_kwargs(api:, tag_epub_output:, **extra)
      {
        url: "https://wallabag.example.com",
        user: "u",
        password: "p",
        client_id: "cid",
        client_secret: "sec",
        nb_articles: 2,
        tag_epub_output: tag_epub_output,
        debug: false,
        api: api
      }.merge(extra)
    end

    def test_timestamp_tag_label_format
      t = Time.new(2026, 4, 18, 17, 18, 0, "+02:00")
      assert_equal "export-20260418_1718", WallabagTagBatchEpub.timestamp_tag_label(t)
    end

    def test_debug_from_env_truthy
      old = ENV["WALLABAG2EPUB_DEBUG"]
      ENV["WALLABAG2EPUB_DEBUG"] = "1"
      assert WallabagTagBatchEpub.debug_from_env
    ensure
      ENV["WALLABAG2EPUB_DEBUG"] = old
    end

    def test_from_config_hash_starred_unset_vs_explicit
      base = {
        "url" => "https://ex.test",
        "user" => "u",
        "password" => "p",
        "client_id" => "c",
        "client_secret" => "s"
      }
      unset = WallabagTagBatchEpub.from_config_hash(base.merge("nb_articles" => 5))
      assert_equal :unset, unset.instance_variable_get(:@recent_starred)

      starred = WallabagTagBatchEpub.from_config_hash(base.merge("tag_batch_starred" => true))
      assert_equal true, starred.instance_variable_get(:@recent_starred)
    end

    def test_from_config_file_reads_yaml
      Dir.mktmpdir do |tmp|
        path = File.join(tmp, "login.yml")
        File.write(
          path,
          <<~YAML
            url: https://cfg.test/
            user: u1
            password: p1
            client_id: id1
            client_secret: sec1
            nb_articles: 3
            tag_epub_output: out.epub
            tag_batch_starred: false
            mark_as_read: true
          YAML
        )
        c = WallabagTagBatchEpub.from_config_file(path)
        assert_equal "https://cfg.test", c.instance_variable_get(:@url)
        assert_equal 3, c.instance_variable_get(:@nb_articles)
        assert_equal "out.epub", c.tag_epub_output
        assert_equal false, c.instance_variable_get(:@recent_starred)
        assert_equal true, c.instance_variable_get(:@mark_as_read)
      end
    end

    def test_run_tags_and_writes_epub
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "batch.epub")
        items = [
          { "id" => 10, "title" => "A" },
          { "id" => 11, "title" => "B" }
        ]
        label = "export-20990101_0000"
        tags_api = [
          { "label" => label, "slug" => "t:export-20990101-0000" }
        ]
        fake = FakeApi.new(items, tags_api)
        client = WallabagTagBatchEpub.new(**client_kwargs(api: fake, tag_epub_output: out))

        paths = client.run(label)
        assert_equal [File.expand_path(out)], paths
        assert_equal [[10, label], [11, label]], fake.posted
        assert_equal EPUB_DUMMY.b, File.binread(out)
        assert_nil fake.last_entries_kwargs[:starred]
        assert fake.patches.empty?
      end
    end

    def test_run_nil_or_blank_label_uses_timestamp_tag_label
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "x.epub")
        label = "export-stubbed"
        items = [{ "id" => 1, "title" => "One" }]
        tags_api = [{ "label" => label, "slug" => "t:stub" }]
        fake = FakeApi.new(items, tags_api)
        client = WallabagTagBatchEpub.new(**client_kwargs(api: fake, tag_epub_output: out, nb_articles: 1))

        meta = WallabagTagBatchEpub.singleton_class
        orig = meta.instance_method(:timestamp_tag_label)
        meta.define_method(:timestamp_tag_label) { |_t = nil| label }
        begin
          client.run(nil)
          assert_equal [[1, label]], fake.posted, "run(nil) should use timestamp_tag_label"
          fake.posted.clear
          client.run("   ")
          assert_equal [[1, label]], fake.posted, "run(blank) should use timestamp_tag_label"
        ensure
          meta.define_method(:timestamp_tag_label, orig)
        end
      end
    end

    def test_run_empty_items_returns_empty_no_file
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "missing.epub")
        fake = FakeApi.new([], [])
        client = WallabagTagBatchEpub.new(**client_kwargs(api: fake, tag_epub_output: out))

        assert_equal [], client.run("any-tag")
        refute File.file?(out)
        assert fake.posted.empty?
      end
    end

    def test_run_mark_as_read_patches_entries
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "batch.epub")
        items = [{ "id" => 7, "title" => "Z" }]
        label = "export-x"
        tags_api = [{ "label" => label, "slug" => "t:x" }]
        fake = FakeApi.new(items, tags_api)
        client = WallabagTagBatchEpub.new(**client_kwargs(api: fake, tag_epub_output: out, nb_articles: 1, mark_as_read: true))

        client.run(label)
        assert_equal(
          [["tok", 7, { "archive" => "1", "starred" => "0" }, "epub"]],
          fake.patches
        )
      end
    end

    def test_run_export_json_fallback_uses_entries_epub
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "fb.epub")
        items = [{ "id" => 3, "title" => "T" }]
        label = "export-fb"
        tags_api = [{ "label" => label, "slug" => "t:fb" }]
        fallback = +"PK\x03\x04fallback".b
        fake = FakeApi.new(items, tags_api, export_body: '{"error":"use_api"}', epub_via_api: fallback)
        client = WallabagTagBatchEpub.new(**client_kwargs(api: fake, tag_epub_output: out, nb_articles: 1))

        client.run(label)
        assert_equal fallback.b, File.binread(out)
      end
    end

    def test_run_raises_when_article_has_no_id
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "e.epub")
        fake = FakeApi.new([{ "title" => "no id" }], [])
        client = WallabagTagBatchEpub.new(**client_kwargs(api: fake, tag_epub_output: out))

        err = assert_raises(WallabagApiError) { client.run("t") }
        assert_match(/missing required 'id'/, err.message)
      end
    end

    def test_run_raises_when_tag_slug_missing_from_api
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "e.epub")
        fake = FakeApi.new([{ "id" => 1 }], [])
        client = WallabagTagBatchEpub.new(**client_kwargs(api: fake, tag_epub_output: out, nb_articles: 1))

        err = assert_raises(WallabagApiError) { client.run("unknown-tag") }
        assert_match(/not found after assignment/, err.message)
      end
    end

    def test_run_raises_on_garbage_export_body
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "e.epub")
        fake = FakeApi.new([{ "id" => 1 }], [{ "label" => "x", "slug" => "t:x" }], export_body: "not-zip-not-json")
        client = WallabagTagBatchEpub.new(**client_kwargs(api: fake, tag_epub_output: out, nb_articles: 1))

        err = assert_raises(WallabagApiError) { client.run("x") }
        assert_match(/did not return a ZIP\/EPUB/, err.message)
      end
    end

    def test_starred_filter_passed_when_configured
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "e.epub")
        fake = FakeApi.new([{ "id" => 1 }], [{ "label" => "s", "slug" => "t:s" }])
        client = WallabagTagBatchEpub.new(**client_kwargs(api: fake, tag_epub_output: out, nb_articles: 1, recent_starred: true))

        client.run("s")
        assert_equal true, fake.last_entries_kwargs[:starred]
      end
    end
  end
end
