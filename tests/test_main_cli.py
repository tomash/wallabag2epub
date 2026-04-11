"""Tests for ``wallabag2epub.main`` CLI dispatch."""

from unittest.mock import MagicMock, patch

import wallabag2epub


def test_main_default_uses_wallabag2epub():
    with patch.object(wallabag2epub.Wallabag2Epub, "from_config_file") as m_class:
        mock_client = MagicMock()
        m_class.return_value = mock_client
        wallabag2epub.main([])
        m_class.assert_called_once_with("wallabag2epub.login")
        mock_client.run.assert_called_once()


def test_main_pandoc_uses_wallabag2_html_pandoc_epub():
    with patch.object(
        wallabag2epub.Wallabag2HtmlPandocEpub, "from_config_file"
    ) as m_class:
        mock_client = MagicMock()
        m_class.return_value = mock_client
        wallabag2epub.main(["--pandoc"])
        m_class.assert_called_once_with("wallabag2epub.login")
        mock_client.run.assert_called_once()
