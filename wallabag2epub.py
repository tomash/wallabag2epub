#!/usr/bin/env python3

"""
Script to mass download EPUB or PDF (or mobi, html) from your wallabag server
Starred articles are exported as epub (may be changed in config)
beginning from the newest, as far 20 at once
and are set as read after that.

No other filtering is done.

This was made as an example on how to export from Wallabag.
Inspired from code from https://pypi.org/project/wallabagapi/ (does not seem to work anymore, and upstream has disappeared)
https://doc.wallabag.org/en/developer/api/methods.html
https://gist.github.com/petermolnar/988ba2fa2770b71a443e437cd4052aeb

File ``wallabag2epub.login`` must contain (see example file):

url: https://mywallabagserver/
user: username
password: yourtotallysecretpassword
client_id: idcreatedforthisappontheserver
client_secret: secretcreatedforthisappontheserver
extension: epub   # default, or 'xml', 'json', 'txt', 'csv', 'pdf', 'epub', 'mobi', 'html'...
starred: true     # default, or false
nb_articles: 20   # optional: how many newest articles to export

Set environment variable ``WALLABAG2EPUB_DEBUG`` to ``1``, ``true``, ``yes``, or ``on`` for verbose URL/parameter logging (off by default).
"""

import os

import yaml
import requests

from epub_merger import EpubMerger


def _debug_from_env() -> bool:
    """True when ``WALLABAG2EPUB_DEBUG`` is a truthy string (1, on, true, yes)."""
    v = os.environ.get("WALLABAG2EPUB_DEBUG", "").strip().lower()
    return v in ("1", "true", "yes", "on")


class WallabagApiError(RuntimeError):
    """Raised when the Wallabag API returns an error or an unexpected payload."""


class Wallabag2Epub:
    """Client for exporting articles from Wallabag to EPUB/PDF and other formats.

    HTTP calls use a :class:`requests.Session` (connection reuse, single timeout policy).
    """

    KEEP_CHARACTERS = (" ", ".", "_")
    DEFAULT_NB_ARTICLES = 20
    REQUEST_TIMEOUT_S = 60.0

    def __init__(
        self,
        url: str,
        user: str,
        password: str,
        client_id: str,
        client_secret: str,
        extension: str = "epub",
        starred: bool = True,
        merge: bool = False,
        nb_articles: int = DEFAULT_NB_ARTICLES,
        debug: bool | None = None,
    ):
        self.url = url.rstrip("/")
        self.user = user
        self.password = password
        self.client_id = client_id
        self.client_secret = client_secret
        self.extension = extension
        self.starred = starred
        self.merge = merge
        self.nb_articles = nb_articles
        self.debug = _debug_from_env() if debug is None else debug
        self._session = requests.Session()

    def _dprint(self, *args, **kwargs) -> None:
        """Print only when debug is enabled (see ``WALLABAG2EPUB_DEBUG`` or ``debug=``)."""
        if self.debug:
            print(*args, **kwargs)

    @classmethod
    def from_config_file(
        cls, path: str = "wallabag2epub.login", debug: bool | None = None
    ) -> "Wallabag2Epub":
        """Create instance from YAML config file."""
        with open(path, "r") as f:
            infocon = yaml.safe_load(f)
        return cls(
            url=infocon["url"],
            user=infocon["user"],
            password=infocon["password"],
            client_id=infocon["client_id"],
            client_secret=infocon["client_secret"],
            extension=infocon.get("extension", "epub"),
            starred=infocon.get("starred", True),
            merge=infocon.get("merge", False),
            nb_articles=int(infocon.get("nb_articles", cls.DEFAULT_NB_ARTICLES)),
            debug=debug,
        )

    def _auth_params(self) -> dict:
        """OAuth token request parameters."""
        return {
            "username": self.user,
            "password": self.password,
            "client_id": self.client_id,
            "client_secret": self.client_secret,
            "grant_type": "password",
        }

    @staticmethod
    def _response_json_dict(r: requests.Response, what: str) -> dict:
        """Parse ``r.json()`` as a JSON object or raise ``WallabagApiError``."""
        try:
            data = r.json()
        except ValueError as e:
            raise WallabagApiError(
                "{} response was not valid JSON".format(what)
            ) from e
        if not isinstance(data, dict):
            raise WallabagApiError("{} response was not a JSON object".format(what))
        return data

    def get_token(self) -> str:
        """
        Gets a new OAuth token.

        Returns:
            access token
        """
        r = self._session.get(
            "{}/oauth/v2/token".format(self.url),
            params=self._auth_params(),
            timeout=self.REQUEST_TIMEOUT_S,
        )
        r.raise_for_status()
        data = self._response_json_dict(r, "OAuth token")
        access = data.get("access_token")
        if not access:
            err = data.get("error") or data.get("message") or "no access_token"
            raise WallabagApiError(
                "OAuth token response contained no access_token: {}".format(err)
            )
        return access

    def get_articles(self, token: str) -> dict:
        """
        Retrieve articles list.

        Args:
            token: OAuth access token

        Returns:
            JSON with all articles
        """
        params = {
            "Authorization": "Bearer {}".format(token),
            "access_token": token,
            "archive": 0,
            "starred": int(self.starred),
            "sort": "created",
            "order": "desc",
            "page": 1,
            "perPage": self.nb_articles,
            "tags": "",
            "since": 0,
        }
        self._dprint(params)
        query = "{}/api/entries.{ext}".format(self.url, ext=self.extension)
        self._dprint(query)
        r = self._session.get(
            query,
            params,
            timeout=self.REQUEST_TIMEOUT_S,
        )
        r.raise_for_status()
        payload = self._response_json_dict(r, "Articles list")
        embedded = payload.get("_embedded")
        if not isinstance(embedded, dict):
            raise WallabagApiError("Articles response missing or invalid '_embedded'")
        items = embedded.get("items")
        if not isinstance(items, list):
            raise WallabagApiError("Articles response missing or invalid '_embedded.items'")
        return payload

    def export_article(self, token: str, article_id: int) -> bytes:
        """
        Export the given article.

        Args:
            token: OAuth access token
            article_id: Article ID

        Returns:
            Binary content (EPUB, PDF, etc.)
        """
        query = "{}/api/entries/{entry}/export.{ext}".format(
            self.url, entry=article_id, ext=self.extension
        )
        self._dprint(query)
        r = self._session.get(
            query,
            {"access_token": token},
            timeout=self.REQUEST_TIMEOUT_S,
        )
        r.raise_for_status()
        return r.content

    def set_article_as_read(self, token: str, article_id: int) -> None:
        """
        Set the article as archived (read).

        Args:
            token: OAuth access token
            article_id: Article ID
        """
        params = {
            "Authorization": "Bearer {}".format(token),
            "access_token": token,
            "archive": 1,
            "starred": int(self.starred),
        }
        query = "{}/api/entries/{entry}.{ext}".format(
            self.url, entry=article_id, ext=self.extension
        )
        self._dprint(query)
        r = self._session.patch(
            query,
            params,
            timeout=self.REQUEST_TIMEOUT_S,
        )
        r.raise_for_status()
        return None

    def _sanitize_filename(self, title: str) -> str:
        """Sanitize article title for use as filename."""
        return "".join(
            c for c in title if c.isalnum() or c in self.KEEP_CHARACTERS
        ).rstrip()

    def run(self) -> list[str]:
        """
        Execute full export: get token, fetch articles, export each, mark as read.

        Returns:
            List of exported file paths.
        """
        self._dprint("Getting a token…")
        token = self.get_token()

        articles_json = self.get_articles(token)
        all_articles = articles_json["_embedded"]["items"]

        exported_files = []
        for article in all_articles:
            if not isinstance(article, dict) or "id" not in article:
                raise WallabagApiError(
                    "Article entry missing required 'id' field: {!r}".format(article)
                )
            title = article.get("title") or "untitled"
            self._dprint("\n Exporting … ", article["id"], title)
            content = self.export_article(token, article["id"])
            filename = self._sanitize_filename(title) + "." + self.extension
            with open(filename, "wb") as f:
                f.write(content)
            exported_files.append(filename)
            self._dprint("Exported ", filename, ", now set article as read")
            self.set_article_as_read(token, article["id"])

        self._dprint(str(self.nb_articles), " articles exported")

        if (
            self.extension == "epub"
            and self.merge
            and EpubMerger.is_available()
            and exported_files
        ):
            merged_path = EpubMerger().merge(
                exported_files, "merged_articles.epub", title="Wallabag Export"
            )
            self._dprint("Merged all articles into", merged_path)

        return exported_files


def main() -> None:
    """Entry point: load config and run export."""
    client = Wallabag2Epub.from_config_file("wallabag2epub.login")
    client.run()


if __name__ == "__main__":
    main()
