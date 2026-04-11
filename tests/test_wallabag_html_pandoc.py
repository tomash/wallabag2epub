"""Tests for Wallabag2HtmlPandocEpub (Wallabag XML export → HTML → pandoc EPUB)."""

import subprocess
import tempfile
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest
import requests

from wallabag2epub import Wallabag2HtmlPandocEpub, WallabagApiError


@pytest.fixture
def html_client():
    c = Wallabag2HtmlPandocEpub(
        url="https://wallabag.example.com",
        user="testuser",
        password="testpass",
        client_id="client_id",
        client_secret="client_secret",
        starred=True,
        nb_articles=5,
        epub_output="test_merged.epub",
        book_title="Test Book",
        debug=False,
    )
    assert c.extension == "xml"
    return c


SAMPLE_WALLABAG_XML = b"""<?xml version="1.0" encoding="UTF-8"?>
<result><entry>
<title><![CDATA[XML & Title]]></title>
<content><![CDATA[<p>Para <em>one</em></p>]]></content>
</entry></result>"""


class TestWallabagXmlToHtml:
    """Parse Wallabag export.xml into HTML for pandoc."""

    def test_wraps_content_and_escapes_title(self):
        out = Wallabag2HtmlPandocEpub.wallabag_xml_export_to_html(
            SAMPLE_WALLABAG_XML, chapter_title="API Title"
        )
        s = out.decode("utf-8")
        assert "<p>Para" in s
        assert "<em>one</em>" in s
        assert "API Title" in s

    def test_raises_on_malformed_xml(self):
        with pytest.raises(WallabagApiError, match="could not be parsed"):
            Wallabag2HtmlPandocEpub.wallabag_xml_export_to_html(b"not xml", "t")


class TestStripHtml:
    """BeautifulSoup cleanup."""

    def test_removes_script_nav_and_navigation_role(self):
        raw = b"""<!DOCTYPE html><html><head><script>x</script></head>
        <body><nav>menu</nav><div role="navigation">skip</div>
        <p>Hello</p></body></html>"""
        out = Wallabag2HtmlPandocEpub.strip_html_navigation_and_scripts(
            raw, chapter_title="T"
        )
        s = out.decode("utf-8")
        assert "<script>" not in s
        assert "<nav>" not in s
        assert "navigation" not in s.lower() or "role=" not in s
        assert "Hello" in s

    def test_inserts_h1_when_missing(self):
        raw = b"<html><body><p>Only para</p></body></html>"
        out = Wallabag2HtmlPandocEpub.strip_html_navigation_and_scripts(
            raw, chapter_title="My Title"
        )
        assert b"<h1>My Title</h1>" in out

    def test_removes_iframes(self):
        raw = b"<html><body><iframe src=x></iframe><p>ok</p></body></html>"
        out = Wallabag2HtmlPandocEpub.strip_html_navigation_and_scripts(raw)
        assert b"iframe" not in out.lower()
        assert b"ok" in out.lower()

    def test_article_id_prefixes_ids_and_href_fragments(self):
        raw = b'<html><body><h1 id="x">T</h1><a href="#x">go</a></body></html>'
        out = Wallabag2HtmlPandocEpub.strip_html_navigation_and_scripts(
            raw, chapter_title="T", article_id=99
        )
        s = out.decode("utf-8")
        assert 'id="w99_x"' in s
        assert 'href="#w99_x"' in s


class TestHtmlPandocApiUrls:
    """Subclass uses JSON for list and PATCH."""

    @patch.object(requests.Session, "get")
    def test_get_articles_uses_json_format(self, mock_get, html_client):
        mock_get.return_value = MagicMock()
        mock_get.return_value.raise_for_status = MagicMock()
        mock_get.return_value.json.return_value = {"_embedded": {"items": []}}

        html_client.get_articles("tok")

        url = mock_get.call_args[0][0]
        assert url.endswith("/api/entries.json")

    @patch.object(requests.Session, "patch")
    def test_set_article_as_read_uses_json_format(self, mock_patch, html_client):
        mock_patch.return_value = MagicMock()
        mock_patch.return_value.raise_for_status = MagicMock()

        html_client.set_article_as_read("tok", 7)

        url = mock_patch.call_args[0][0]
        assert url.endswith("/api/entries/7.json")


class TestHtmlPandocRun:
    """run() orchestration."""

    def test_run_raises_when_pandoc_missing(self, html_client):
        with patch.object(Wallabag2HtmlPandocEpub, "is_pandoc_available", return_value=False):
            with pytest.raises(RuntimeError, match="pandoc"):
                html_client.run()

    @patch.object(Wallabag2HtmlPandocEpub, "set_article_as_read")
    @patch("wallabag2epub.subprocess.run")
    @patch.object(Wallabag2HtmlPandocEpub, "export_article", return_value=SAMPLE_WALLABAG_XML)
    @patch.object(Wallabag2HtmlPandocEpub, "get_articles")
    @patch.object(Wallabag2HtmlPandocEpub, "get_token", return_value="token")
    @patch.object(Wallabag2HtmlPandocEpub, "is_pandoc_available", return_value=True)
    def test_run_calls_pandoc_and_marks_read(
        self,
        _avail,
        mock_token,
        mock_articles,
        mock_export,
        mock_subprocess,
        mock_set_read,
        html_client,
    ):
        mock_articles.return_value = {
            "_embedded": {
                "items": [
                    {"id": 10, "title": "One"},
                    {"id": 20, "title": "Two"},
                ]
            }
        }

        with patch(
            "wallabag2epub._utc_timestamp_iso_z",
            return_value="2026-06-15T10:30:00Z",
        ):
            with tempfile.TemporaryDirectory() as tmp:
                out = Path(tmp) / "out.epub"
                html_client.epub_output = str(out)
                result = html_client.run()

        assert result == [str(out.resolve())]
        mock_subprocess.assert_called_once()
        cmd = mock_subprocess.call_args[0][0]
        assert cmd[0] == "pandoc"
        assert any(str(a).endswith("0000_10.html") for a in cmd[1:])
        assert any(str(a).endswith("0001_20.html") for a in cmd[1:])
        assert "--file-scope" in cmd
        assert "--embed-resources" in cmd
        assert "--toc" in cmd
        assert "--toc-depth=1" in cmd
        assert "--split-level=1" in cmd
        meta_i = cmd.index("--metadata")
        assert cmd[meta_i + 1] == (
            "title=Test Book from 2026-06-15T10:30:00Z"
        )
        assert mock_export.call_count == 2
        assert mock_set_read.call_count == 2

    @patch.object(Wallabag2HtmlPandocEpub, "set_article_as_read")
    @patch("wallabag2epub.subprocess.run")
    @patch.object(Wallabag2HtmlPandocEpub, "export_article", return_value=SAMPLE_WALLABAG_XML)
    @patch.object(Wallabag2HtmlPandocEpub, "get_articles")
    @patch.object(Wallabag2HtmlPandocEpub, "get_token", return_value="token")
    @patch.object(Wallabag2HtmlPandocEpub, "is_pandoc_available", return_value=True)
    def test_run_skips_mark_read_when_disabled(
        self,
        _avail,
        mock_token,
        mock_articles,
        mock_export,
        mock_subprocess,
        mock_set_read,
        html_client,
    ):
        html_client.mark_as_read = False
        mock_articles.return_value = {
            "_embedded": {"items": [{"id": 1, "title": "Solo"}]},
        }
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "out.epub"
            html_client.epub_output = str(out)
            html_client.run()
        mock_set_read.assert_not_called()

    @patch.object(Wallabag2HtmlPandocEpub, "set_article_as_read")
    @patch("wallabag2epub.subprocess.run")
    @patch.object(Wallabag2HtmlPandocEpub, "export_article", return_value=SAMPLE_WALLABAG_XML)
    @patch.object(Wallabag2HtmlPandocEpub, "get_articles")
    @patch.object(Wallabag2HtmlPandocEpub, "get_token", return_value="token")
    @patch.object(Wallabag2HtmlPandocEpub, "is_pandoc_available", return_value=True)
    def test_run_wallabag_xml_converted_before_pandoc(
        self,
        _avail,
        mock_token,
        mock_articles,
        mock_export,
        mock_subprocess,
        mock_set_read,
        html_client,
    ):
        mock_articles.return_value = {
            "_embedded": {"items": [{"id": 1, "title": "Chapter"}]},
        }
        with tempfile.TemporaryDirectory() as tmp:
            html_client.epub_output = str(Path(tmp) / "out.epub")
            html_client.run()
        mock_subprocess.assert_called_once()
        cmd = mock_subprocess.call_args[0][0]
        assert cmd[0] == "pandoc"
        assert "--to" in cmd and "epub3" in cmd
        assert "--file-scope" in cmd
        assert mock_export.call_count == 1

    @patch.object(Wallabag2HtmlPandocEpub, "get_articles")
    @patch.object(Wallabag2HtmlPandocEpub, "get_token", return_value="token")
    @patch.object(Wallabag2HtmlPandocEpub, "is_pandoc_available", return_value=True)
    def test_run_empty_articles_skips_pandoc(
        self, _avail, mock_token, mock_articles, html_client
    ):
        mock_articles.return_value = {"_embedded": {"items": []}}
        with patch("wallabag2epub.subprocess.run") as mock_subprocess:
            assert html_client.run() == []
        mock_subprocess.assert_not_called()


def test_pandoc_merges_two_cleaned_html_files(tmp_path):
    """Smoke: two HTML inputs + --file-scope → EPUB with two chapter files."""
    h1 = Wallabag2HtmlPandocEpub.strip_html_navigation_and_scripts(
        b"<html><body><p>A</p></body></html>", chapter_title="Chapter A", article_id=1
    )
    h2 = Wallabag2HtmlPandocEpub.strip_html_navigation_and_scripts(
        b"<html><body><p>B</p></body></html>", chapter_title="Chapter B", article_id=2
    )
    p1 = tmp_path / "01.html"
    p2 = tmp_path / "02.html"
    p1.write_bytes(h1)
    p2.write_bytes(h2)
    out = tmp_path / "book.epub"
    subprocess.run(
        [
            "pandoc",
            str(p1),
            str(p2),
            "-o",
            str(out),
            "--from",
            "html",
            "--to",
            "epub3",
            "--standalone",
            "--file-scope",
            "--toc",
            "--toc-depth=1",
            "--metadata",
            "title=Smoke from 2000-01-01T00:00:00Z",
            "--split-level=1",
            "--embed-resources",
        ],
        check=True,
        timeout=60,
    )
    assert out.is_file()
    assert out.stat().st_size > 100
