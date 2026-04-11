# frozen_string_literal: true

require "minitest/autorun"
require "minitest/mock"
require "tmpdir"

$LOAD_PATH.unshift(File.expand_path("..", __dir__))
require "wallabag2epub"

SAMPLE_WALLABAG_XML = <<~XML.b
  <?xml version="1.0" encoding="UTF-8"?>
  <result><entry>
  <title><![CDATA[XML & Title]]></title>
  <content><![CDATA[<p>Para <em>one</em></p>]]></content>
  </entry></result>
XML

module Wallabag2epub
  class WallabagHtmlPandocTest < Minitest::Test
    def setup
      @client = Wallabag2HtmlPandocEpub.new(
        url: "https://wallabag.example.com",
        user: "testuser",
        password: "testpass",
        client_id: "client_id",
        client_secret: "client_secret",
        starred: true,
        nb_articles: 5,
        epub_output: "test_merged.epub",
        book_title: "Test Book",
        debug: false
      )
    end

    def test_extension_is_xml
      assert_equal "xml", @client.extension
    end

    def test_wraps_content_and_escapes_title
      out = Wallabag2HtmlPandocEpub.wallabag_xml_export_to_html(SAMPLE_WALLABAG_XML, "API Title")
      s = out.dup.force_encoding("UTF-8")
      assert_includes s, "<p>Para"
      assert_includes s, "<em>one</em>"
      assert_includes s, "API Title"
    end

    def test_raises_on_malformed_xml
      err = assert_raises(WallabagApiError) do
        Wallabag2HtmlPandocEpub.wallabag_xml_export_to_html("not xml", "t")
      end
      assert_match(/could not be parsed/i, err.message)
    end

    def test_strip_removes_script_nav_and_navigation_role
      raw = <<~HTML.b
        <!DOCTYPE html><html><head><script>x</script></head>
        <body><nav>menu</nav><div role="navigation">skip</div>
        <p>Hello</p></body></html>
      HTML
      out = Wallabag2HtmlPandocEpub.strip_html_navigation_and_scripts(raw, chapter_title: "T")
      s = out.dup.force_encoding("UTF-8")
      refute_includes s, "<script>"
      refute_includes s, "<nav>"
      refute_includes s, "skip"
      assert_includes s, "Hello"
    end

    def test_strip_inserts_h1_when_missing
      raw = "<html><body><p>Only para</p></body></html>".b
      out = Wallabag2HtmlPandocEpub.strip_html_navigation_and_scripts(raw, chapter_title: "My Title")
      assert_includes out, "<h1>My Title</h1>"
    end

    def test_strip_removes_iframes
      raw = "<html><body><iframe src=x></iframe><p>ok</p></body></html>".b
      out = Wallabag2HtmlPandocEpub.strip_html_navigation_and_scripts(raw)
      refute_match(/iframe/i, out)
      assert_match(/ok/i, out)
    end

    def test_article_id_prefixes_ids_and_href_fragments
      raw = '<html><body><h1 id="x">T</h1><a href="#x">go</a></body></html>'.b
      out = Wallabag2HtmlPandocEpub.strip_html_navigation_and_scripts(
        raw,
        chapter_title: "T",
        article_id: 99
      )
      s = out.dup.force_encoding("UTF-8")
      assert_includes s, 'id="w99_x"'
      assert_includes s, 'href="#w99_x"'
    end

    def test_run_raises_when_pandoc_missing
      Wallabag2HtmlPandocEpub.stub(:pandoc_available?, false) do
        err = assert_raises(RuntimeError) { @client.run }
        assert_match(/pandoc/i, err.message)
      end
    end

    def test_run_empty_articles_skips_pandoc
      called = false
      @client.define_singleton_method(:export_article) { |*, _| called = true; SAMPLE_WALLABAG_XML }

      @client.define_singleton_method(:get_token) { "token" }
      @client.define_singleton_method(:get_articles) do |_|
        { "_embedded" => { "items" => [] } }
      end

      Wallabag2HtmlPandocEpub.stub(:pandoc_available?, true) do
        assert_equal [], @client.run
      end
      refute called, "export_article should not run when there are no articles"
    end

    def test_run_calls_pandoc_and_marks_read
      marked = []
      out_epub = nil

      Dir.mktmpdir do |tmp|
        out_epub = File.join(tmp, "out.epub")
        c = Wallabag2HtmlPandocEpub.new(
          url: "https://wallabag.example.com",
          user: "u",
          password: "p",
          client_id: "i",
          client_secret: "s",
          epub_output: out_epub,
          book_title: "T",
          debug: false
        )
        c.define_singleton_method(:get_token) { "token" }
        c.define_singleton_method(:get_articles) do |_|
          {
            "_embedded" => {
              "items" => [
                { "id" => 10, "title" => "One" },
                { "id" => 20, "title" => "Two" }
              ]
            }
          }
        end
        c.define_singleton_method(:export_article) { |*, _| SAMPLE_WALLABAG_XML }
        c.define_singleton_method(:set_article_as_read) { |_, id| marked << id }

        pandoc_cmd = nil
        c.define_singleton_method(:_run_pandoc) do |cmd, _timeout|
          pandoc_cmd = cmd
        end

        Wallabag2HtmlPandocEpub.stub(:pandoc_available?, true) do
          paths = c.run
          assert_equal [File.expand_path(out_epub)], paths
        end

        refute_nil pandoc_cmd
        assert_equal "pandoc", pandoc_cmd[0]
        assert_includes pandoc_cmd, "--file-scope"
        assert_includes pandoc_cmd, "--embed-resources"
        assert_includes pandoc_cmd, "--toc"
        assert_includes pandoc_cmd, "--toc-depth=1"
        assert_includes pandoc_cmd, "--split-level=1"
        meta = pandoc_cmd.each_cons(2).find { |a, _| a == "--metadata" }
        refute_nil meta
        assert_match(/\Atitle=T from /, meta[1])
        assert(pandoc_cmd.any? { |a| a.to_s.end_with?("0000_10.html") })
        assert(pandoc_cmd.any? { |a| a.to_s.end_with?("0001_20.html") })
        assert_equal [10, 20], marked
      end
    end

    def test_run_skips_mark_read_when_disabled
      marked = []
      Dir.mktmpdir do |tmp|
        out_epub = File.join(tmp, "out.epub")
        c = Wallabag2HtmlPandocEpub.new(
          url: "https://wallabag.example.com",
          user: "u",
          password: "p",
          client_id: "i",
          client_secret: "s",
          epub_output: out_epub,
          mark_as_read: false,
          debug: false
        )
        c.define_singleton_method(:get_token) { "token" }
        c.define_singleton_method(:get_articles) do |_|
          { "_embedded" => { "items" => [{ "id" => 1, "title" => "Solo" }] } }
        end
        c.define_singleton_method(:export_article) { |*, _| SAMPLE_WALLABAG_XML }
        c.define_singleton_method(:set_article_as_read) { |_, id| marked << id }
        c.define_singleton_method(:_run_pandoc) { |_, _| }

        Wallabag2HtmlPandocEpub.stub(:pandoc_available?, true) do
          c.run
        end
        assert_empty marked
      end
    end
  end
end

# Optional smoke test with real pandoc (same idea as Python test_pandoc_merges_two_cleaned_html_files)
if ENV["WALLABAG2EPUB_RUBY_PANDOC_SMOKE"] == "1"
  module Wallabag2epub
    class PandocSmokeTest < Minitest::Test
      def test_pandoc_merges_two_cleaned_html_files
        skip "pandoc not on PATH" unless Wallabag2HtmlPandocEpub.pandoc_available?

        Dir.mktmpdir do |tmp|
          h1 = Wallabag2HtmlPandocEpub.strip_html_navigation_and_scripts(
            "<html><body><p>A</p></body></html>".b,
            chapter_title: "Chapter A",
            article_id: 1
          )
          h2 = Wallabag2HtmlPandocEpub.strip_html_navigation_and_scripts(
            "<html><body><p>B</p></body></html>".b,
            chapter_title: "Chapter B",
            article_id: 2
          )
          p1 = File.join(tmp, "01.html")
          p2 = File.join(tmp, "02.html")
          File.binwrite(p1, h1)
          File.binwrite(p2, h2)
          out = File.join(tmp, "book.epub")
          cmd = [
            "pandoc", p1, p2, "-o", out,
            "--from", "html", "--to", "epub3", "--standalone", "--file-scope",
            "--toc", "--toc-depth=1",
            "--metadata", "title=Smoke",
            "--split-level=1",
            "--embed-resources"
          ]
          system({ "LC_ALL" => "C.UTF-8" }, *cmd, exception: true)
          assert File.file?(out)
          assert_operator File.size(out), :>, 100
        end
      end
    end
  end
end
