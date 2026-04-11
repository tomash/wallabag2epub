"""Unit tests for Wallabag2Epub class."""

import tempfile
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest
import requests

from wallabag2epub import Wallabag2Epub, WallabagApiError


def _mock_http_response(*, json_data=None, content=b"", status_code=200):
    """Mock requests.Response with working raise_for_status for success paths."""
    r = MagicMock()
    r.status_code = status_code
    r.raise_for_status = MagicMock()
    r.json.return_value = {} if json_data is None else json_data
    r.content = content
    return r


@pytest.fixture
def client():
    """Create a Wallabag2Epub instance for testing (debug off; avoids noisy stdout)."""
    return Wallabag2Epub(
        url="https://wallabag.example.com",
        user="testuser",
        password="testpass",
        client_id="client_id",
        client_secret="client_secret",
        extension="epub",
        starred=True,
        merge=False,
        nb_articles=5,
        debug=False,
    )


@pytest.fixture
def sample_config():
    """Sample config dict for from_config_file tests."""
    return {
        "url": "https://mywallabag.example/",
        "user": "jane",
        "password": "secret",
        "client_id": "abc123",
        "client_secret": "xyz789",
        "extension": "pdf",
        "starred": False,
        "merge": True,
        "mark_as_read": False,
    }


class TestWallabag2EpubInit:
    """Tests for Wallabag2Epub initialization."""

    def test_init_stores_all_params(self, client):
        assert client.url == "https://wallabag.example.com"
        assert client.user == "testuser"
        assert client.password == "testpass"
        assert client.client_id == "client_id"
        assert client.client_secret == "client_secret"
        assert client.extension == "epub"
        assert client.starred is True
        assert client.merge is False
        assert client.nb_articles == 5
        assert client.mark_as_read is True
        assert client.debug is False
        assert isinstance(client._session, requests.Session)

    def test_init_strips_trailing_slash_from_url(self):
        c = Wallabag2Epub(
            url="https://example.com/",
            user="u",
            password="p",
            client_id="c",
            client_secret="s",
        )
        assert c.url == "https://example.com"

    def test_init_defaults(self):
        c = Wallabag2Epub(
            url="https://x.com",
            user="u",
            password="p",
            client_id="c",
            client_secret="s",
        )
        assert c.extension == "epub"
        assert c.starred is True
        assert c.merge is False
        assert c.nb_articles == 20
        assert c.mark_as_read is True

    def test_init_debug_false_when_env_unset(self, monkeypatch):
        monkeypatch.delenv("WALLABAG2EPUB_DEBUG", raising=False)
        c = Wallabag2Epub(
            url="https://x.com",
            user="u",
            password="p",
            client_id="c",
            client_secret="s",
            debug=None,
        )
        assert c.debug is False

    def test_init_debug_from_env_when_debug_none(self, monkeypatch):
        monkeypatch.setenv("WALLABAG2EPUB_DEBUG", "1")
        c = Wallabag2Epub(
            url="https://x.com",
            user="u",
            password="p",
            client_id="c",
            client_secret="s",
            debug=None,
        )
        assert c.debug is True

    def test_init_explicit_debug_overrides_env(self, monkeypatch):
        monkeypatch.setenv("WALLABAG2EPUB_DEBUG", "1")
        c = Wallabag2Epub(
            url="https://x.com",
            user="u",
            password="p",
            client_id="c",
            client_secret="s",
            debug=False,
        )
        assert c.debug is False


class TestFromConfigFile:
    """Tests for from_config_file class method."""

    def test_from_config_file_loads_all_fields(self, sample_config):
        with tempfile.NamedTemporaryFile(
            mode="w", suffix=".yaml", delete=False
        ) as f:
            import yaml

            yaml.dump(sample_config, f)
            path = f.name

        try:
            client = Wallabag2Epub.from_config_file(path)
            # URL is normalized (trailing slash stripped)
            assert client.url == sample_config["url"].rstrip("/")
            assert client.user == sample_config["user"]
            assert client.password == sample_config["password"]
            assert client.client_id == sample_config["client_id"]
            assert client.client_secret == sample_config["client_secret"]
            assert client.extension == sample_config["extension"]
            assert client.starred == sample_config["starred"]
            assert client.merge == sample_config["merge"]
            assert client.mark_as_read is False
        finally:
            Path(path).unlink()

    def test_from_config_file_uses_defaults_for_missing_keys(self):
        minimal = {
            "url": "https://x.com",
            "user": "u",
            "password": "p",
            "client_id": "c",
            "client_secret": "s",
        }
        with tempfile.NamedTemporaryFile(
            mode="w", suffix=".yaml", delete=False
        ) as f:
            import yaml

            yaml.dump(minimal, f)
            path = f.name

        try:
            client = Wallabag2Epub.from_config_file(path)
            assert client.extension == "epub"
            assert client.starred is True
            assert client.merge is False
            assert client.mark_as_read is True
        finally:
            Path(path).unlink()


class TestAuthParams:
    """Tests for _auth_params."""

    def test_auth_params_contains_required_fields(self, client):
        params = client._auth_params()
        assert params["username"] == "testuser"
        assert params["password"] == "testpass"
        assert params["client_id"] == "client_id"
        assert params["client_secret"] == "client_secret"
        assert params["grant_type"] == "password"


class TestGetToken:
    """Tests for get_token."""

    @patch.object(requests.Session, "get")
    def test_get_token_returns_access_token(self, mock_get, client):
        mock_get.return_value = _mock_http_response(
            json_data={"access_token": "abc123"}
        )

        token = client.get_token()

        assert token == "abc123"
        mock_get.assert_called_once()
        call_args = mock_get.call_args
        assert "oauth/v2/token" in call_args[0][0]
        assert call_args[1]["params"]["username"] == "testuser"
        assert call_args[1]["timeout"] == client.REQUEST_TIMEOUT_S

    @patch.object(requests.Session, "get")
    def test_get_token_uses_correct_url(self, mock_get, client):
        mock_get.return_value = _mock_http_response(json_data={"access_token": "x"})

        client.get_token()

        assert mock_get.call_args[0][0] == (
            "https://wallabag.example.com/oauth/v2/token"
        )

    @patch.object(requests.Session, "get")
    def test_get_token_raises_on_http_error(self, mock_get, client):
        mock_get.return_value = _mock_http_response(json_data={"access_token": "x"})
        mock_get.return_value.raise_for_status.side_effect = requests.HTTPError()

        with pytest.raises(requests.HTTPError):
            client.get_token()

    @patch.object(requests.Session, "get")
    def test_get_token_raises_when_no_access_token(self, mock_get, client):
        mock_get.return_value = _mock_http_response(
            json_data={"error": "invalid_grant", "error_description": "oops"}
        )

        with pytest.raises(WallabagApiError, match="no access_token"):
            client.get_token()

    @patch.object(requests.Session, "get")
    def test_get_token_raises_on_invalid_json(self, mock_get, client):
        mock_get.return_value = _mock_http_response()
        mock_get.return_value.json.side_effect = ValueError("not json")

        with pytest.raises(WallabagApiError, match="not valid JSON"):
            client.get_token()


class TestDebugPrinting:
    """Progress and URL logging is gated by debug."""

    @patch.object(requests.Session, "get")
    def test_get_articles_prints_nothing_when_debug_off(self, mock_get, capsys, client):
        mock_get.return_value = _mock_http_response(
            json_data={"_embedded": {"items": []}}
        )
        client.get_articles("token123")
        assert capsys.readouterr().out == ""

    @patch.object(requests.Session, "get")
    def test_get_articles_prints_when_debug_on(self, mock_get, capsys):
        c = Wallabag2Epub(
            url="https://wallabag.example.com",
            user="u",
            password="p",
            client_id="c",
            client_secret="s",
            debug=True,
        )
        mock_get.return_value = _mock_http_response(
            json_data={"_embedded": {"items": []}}
        )
        c.get_articles("tok")
        out = capsys.readouterr().out
        assert "api/entries" in out
        assert "wallabag.example.com" in out


class TestGetArticles:
    """Tests for get_articles."""

    @patch.object(requests.Session, "get")
    def test_get_articles_returns_json(self, mock_get, client):
        mock_get.return_value = _mock_http_response(
            json_data={"_embedded": {"items": [{"id": 1, "title": "Article 1"}]}}
        )

        result = client.get_articles("token123")

        assert result["_embedded"]["items"][0]["id"] == 1
        mock_get.assert_called_once()
        call_args = mock_get.call_args
        assert "api/entries" in call_args[0][0]
        assert call_args[0][0].endswith(".epub")
        # params passed as second positional arg
        params = call_args[0][1] if len(call_args[0]) > 1 else call_args[1].get("params", {})
        assert params["access_token"] == "token123"
        assert params["starred"] == 1
        assert params["perPage"] == 5
        assert call_args[1]["timeout"] == client.REQUEST_TIMEOUT_S

    @patch.object(requests.Session, "get")
    def test_get_articles_raises_on_missing_embedded(self, mock_get, client):
        mock_get.return_value = _mock_http_response(json_data={})

        with pytest.raises(WallabagApiError, match="_embedded"):
            client.get_articles("token123")

    @patch.object(requests.Session, "get")
    def test_get_articles_raises_on_invalid_items(self, mock_get, client):
        mock_get.return_value = _mock_http_response(
            json_data={"_embedded": {"items": "not-a-list"}}
        )

        with pytest.raises(WallabagApiError, match="_embedded.items"):
            client.get_articles("token123")


class TestExportArticle:
    """Tests for export_article."""

    @patch.object(requests.Session, "get")
    def test_export_article_returns_binary_content(self, mock_get, client):
        mock_get.return_value = _mock_http_response(content=b"epub binary content")

        result = client.export_article("token123", 42)

        assert result == b"epub binary content"
        call_args = mock_get.call_args
        assert "42" in call_args[0][0]
        assert "export.epub" in call_args[0][0]
        # params passed as second positional arg
        params = call_args[0][1] if len(call_args[0]) > 1 else call_args[1]
        assert params == {"access_token": "token123"}
        assert call_args[1]["timeout"] == client.REQUEST_TIMEOUT_S

    @patch.object(requests.Session, "get")
    def test_export_article_raises_on_http_error(self, mock_get, client):
        mock_get.return_value = _mock_http_response(content=b"")
        mock_get.return_value.raise_for_status.side_effect = requests.HTTPError()

        with pytest.raises(requests.HTTPError):
            client.export_article("token123", 42)


class TestSetArticleAsRead:
    """Tests for set_article_as_read."""

    @patch.object(requests.Session, "patch")
    def test_set_article_as_read_calls_patch(self, mock_patch, client):
        mock_patch.return_value = _mock_http_response()

        client.set_article_as_read("token123", 99)

        mock_patch.assert_called_once()
        call_args = mock_patch.call_args
        assert "99" in call_args[0][0]
        # params passed as second positional arg (data=)
        params = call_args[0][1] if len(call_args[0]) > 1 else call_args[1]
        assert params["archive"] == 1
        assert params["starred"] == 1
        assert call_args[1]["timeout"] == client.REQUEST_TIMEOUT_S


class TestSanitizeFilename:
    """Tests for _sanitize_filename."""

    def test_sanitize_keeps_alphanumeric_and_special_chars(self, client):
        assert client._sanitize_filename("Hello World 123") == "Hello World 123"
        assert client._sanitize_filename("a.b_c") == "a.b_c"

    def test_sanitize_removes_invalid_chars(self, client):
        assert client._sanitize_filename("Test/Article:Title?") == "TestArticleTitle"

    def test_sanitize_strips_trailing_whitespace(self, client):
        # rstrip() only removes trailing whitespace, not leading
        assert client._sanitize_filename("Title  ") == "Title"


class TestRun:
    """Tests for run method."""

    @patch.object(Wallabag2Epub, "set_article_as_read")
    @patch.object(Wallabag2Epub, "export_article")
    @patch.object(Wallabag2Epub, "get_articles")
    @patch.object(Wallabag2Epub, "get_token")
    def test_run_exports_articles_and_marks_read(
        self, mock_token, mock_articles, mock_export, mock_set_read, client
    ):
        mock_token.return_value = "token"
        mock_articles.return_value = {
            "_embedded": {
                "items": [
                    {"id": 1, "title": "First Article"},
                    {"id": 2, "title": "Second Article"},
                ]
            }
        }
        mock_export.return_value = b"content"

        with tempfile.TemporaryDirectory() as tmpdir:
            with patch("builtins.open", create=True) as mock_open:
                mock_open.return_value.__enter__ = lambda s: s
                mock_open.return_value.__exit__ = lambda s, *a: None
                mock_open.return_value.write = MagicMock()

                with patch("os.getcwd", return_value=tmpdir):
                    result = client.run()

        assert len(result) == 2
        assert "FirstArticle.epub" in result[0] or "First Article.epub" in result[0]
        mock_token.assert_called_once()
        mock_articles.assert_called_once_with("token")
        assert mock_export.call_count == 2
        assert mock_set_read.call_count == 2

    @patch.object(Wallabag2Epub, "get_token", return_value="token")
    @patch.object(Wallabag2Epub, "get_articles")
    def test_run_raises_when_article_missing_id(self, mock_articles, mock_token, client):
        mock_articles.return_value = {
            "_embedded": {"items": [{"title": "No id field"}]},
        }

        with pytest.raises(WallabagApiError, match="'id'"):
            client.run()

    @patch.object(Wallabag2Epub, "set_article_as_read")
    @patch.object(Wallabag2Epub, "export_article")
    @patch.object(Wallabag2Epub, "get_articles")
    @patch.object(Wallabag2Epub, "get_token")
    def test_run_skips_mark_read_when_disabled(
        self, mock_token, mock_articles, mock_export, mock_set_read
    ):
        client = Wallabag2Epub(
            url="https://wallabag.example.com",
            user="u",
            password="p",
            client_id="c",
            client_secret="s",
            extension="epub",
            nb_articles=5,
            mark_as_read=False,
            debug=False,
        )
        mock_token.return_value = "token"
        mock_articles.return_value = {
            "_embedded": {
                "items": [
                    {"id": 1, "title": "Only"},
                ]
            }
        }
        mock_export.return_value = b"x"

        with tempfile.TemporaryDirectory() as tmpdir:
            with patch("builtins.open", create=True) as mock_open:
                mock_open.return_value.__enter__ = lambda s: s
                mock_open.return_value.__exit__ = lambda s, *a: None
                mock_open.return_value.write = MagicMock()

                with patch("os.getcwd", return_value=tmpdir):
                    client.run()

        mock_set_read.assert_not_called()
