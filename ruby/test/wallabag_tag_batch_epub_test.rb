# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"

$LOAD_PATH.unshift(File.expand_path("..", __dir__))
require "wallabag_tag_batch_epub"

module Wallabag2epub
  class WallabagTagBatchEpubTest < Minitest::Test
    def test_timestamp_tag_label_format
      t = Time.new(2026, 4, 18, 17, 18, 0, "+02:00")
      assert_equal "export-20260418_1718", WallabagTagBatchEpub.timestamp_tag_label(t)
    end

    def test_run_tags_and_writes_epub
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "batch.epub")
        epub_dummy = +"PK\x03\x04EPUB"
        client = WallabagTagBatchEpub.new(
          url: "https://wallabag.example.com",
          user: "u",
          password: "p",
          client_id: "cid",
          client_secret: "sec",
          nb_articles: 2,
          tag_epub_output: out,
          debug: false
        )
        fixed_label = "export-20990101_0000"
        items = [
          { "id" => 10, "title" => "A" },
          { "id" => 11, "title" => "B" }
        ]
        tags_api = [
          { "label" => fixed_label, "slug" => "t:export-20990101-0000" }
        ]
        client.define_singleton_method(:get_token) { "tok" }
        client.define_singleton_method(:fetch_recent_entries_json) do |_token|
          { "_embedded" => { "items" => items } }
        end
        posted = []
        client.define_singleton_method(:post_entry_tags) do |_token, eid, csv|
          posted << [eid, csv]
        end
        client.define_singleton_method(:list_tags_json) { |_token| tags_api }
        client.define_singleton_method(:download_tag_entries_epub) do |_token, _slug, _label|
          epub_dummy
        end

        paths = client.run(fixed_label)
        assert_equal [File.expand_path(out)], paths
        assert_equal [[10, fixed_label], [11, fixed_label]], posted
        assert_equal epub_dummy.b, File.binread(out)
      end
    end
  end
end
