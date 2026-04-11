#!/usr/bin/env python3

"""
Script to mass download EPUB or PDF (or mobi, etc.) from your wallabag server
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
extension: epub   # default; API export formats: xml, json, txt, csv, pdf, epub, mobi
starred: true     # default, or false
nb_articles: 20   # optional: how many newest articles to export
mark_as_read: true   # optional (default true): archive entries after export / pandoc

Set environment variable ``WALLABAG2EPUB_DEBUG`` to ``1``, ``true``, ``yes``, or ``on`` for verbose URL/parameter logging (off by default).
"""

import argparse
import html
import os
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from datetime import datetime, timezone
from pathlib import Path

import requests
import yaml
from bs4 import BeautifulSoup

from epub_merger import EpubMerger


def _debug_from_env() -> bool:
    """True when ``WALLABAG2EPUB_DEBUG`` is a truthy string (1, on, true, yes)."""
    v = os.environ.get("WALLABAG2EPUB_DEBUG", "").strip().lower()
    return v in ("1", "true", "yes", "on")


def _utc_timestamp_iso_z() -> str:
    """UTC instant as ``YYYY-MM-DDTHH:MM:SSZ`` for pandoc ``--metadata title=…``."""
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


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
        mark_as_read: bool = True,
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
        self.mark_as_read = mark_as_read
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
            mark_as_read=bool(infocon.get("mark_as_read", True)),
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
            params=params,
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
            params={"access_token": token},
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
        # Wallabag reads archive/starred from the request body (see
        # EntryRestController::retrieveValueFromRequest — Symfony $request->request),
        # not from the query string.
        query = "{}/api/entries/{entry}.{ext}".format(
            self.url, entry=article_id, ext=self.extension
        )
        self._dprint(query)
        r = self._session.patch(
            query,
            params={"access_token": token},
            headers={"Authorization": "Bearer {}".format(token)},
            data={
                "archive": 1,
                "starred": int(self.starred),
            },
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
        Execute full export: get token, fetch articles, export each, optionally archive.

        When ``mark_as_read`` is true (default), each article is archived after export.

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
            if self.mark_as_read:
                self._dprint("Exported ", filename, ", now set article as read")
                self.set_article_as_read(token, article["id"])
            else:
                self._dprint("Exported ", filename, " (mark_as_read is false)")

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


class Wallabag2HtmlPandocEpub(Wallabag2Epub):
    """Build one multi-chapter EPUB from Wallabag's per-entry **XML export** via **pandoc**.

    The Wallabag API exposes export formats ``xml``, ``json``, ``txt``, ``csv``, ``pdf``,
    ``epub``, and ``mobi`` (there is no ``html`` export). This class uses ``export.xml``,
    parses the entry, wraps the ``<content>`` HTML CDATA in a minimal HTML5 document,
    sanitizes with BeautifulSoup, then runs **one** pandoc invocation over **all** chapter
    HTML files.

    Pandoc is called with ``--file-scope`` so each input file stays a separate document in
    the AST (otherwise multiple HTML inputs are concatenated in ways that can collapse the
    EPUB or drop content). Fragment ``id`` / ``name`` / ``href=\"#…\"`` values are prefixed
    per article so chapters do not share duplicate identifiers (which also breaks splitting).

    Pandoc also uses ``--toc``, ``--toc-depth=1``, ``--split-level=1``, ``--embed-resources``,
    and ``--metadata title=\"{book_title} from {ISO-8601 UTC}\"``.

    Article listing and PATCH use the JSON API (``entries.json``). Requires ``pandoc`` on
    ``PATH`` and ``beautifulsoup4``.
    """

    API_FORMAT = "json"

    def __init__(
        self,
        url: str,
        user: str,
        password: str,
        client_id: str,
        client_secret: str,
        starred: bool = True,
        nb_articles: int = Wallabag2Epub.DEFAULT_NB_ARTICLES,
        epub_output: str = "wallabag_html_export.epub",
        book_title: str = "Wallabag Export",
        mark_as_read: bool = True,
        debug: bool | None = None,
    ):
        super().__init__(
            url=url,
            user=user,
            password=password,
            client_id=client_id,
            client_secret=client_secret,
            extension="xml",
            starred=starred,
            merge=False,
            nb_articles=nb_articles,
            mark_as_read=mark_as_read,
            debug=debug,
        )
        self.epub_output = epub_output
        self.book_title = book_title

    @classmethod
    def from_config_file(
        cls,
        path: str = "wallabag2epub.login",
        debug: bool | None = None,
    ) -> "Wallabag2HtmlPandocEpub":
        """Load YAML config; optional keys ``epub_output``, ``book_title``."""
        with open(path, "r") as f:
            infocon = yaml.safe_load(f)
        epub_out = infocon.get("epub_output")
        if epub_out is None:
            epub_out = infocon.get("epub_filename", "wallabag_html_export.epub")
        return cls(
            url=infocon["url"],
            user=infocon["user"],
            password=infocon["password"],
            client_id=infocon["client_id"],
            client_secret=infocon["client_secret"],
            starred=infocon.get("starred", True),
            nb_articles=int(infocon.get("nb_articles", cls.DEFAULT_NB_ARTICLES)),
            epub_output=str(epub_out),
            book_title=str(infocon.get("book_title", "Wallabag Export")),
            mark_as_read=bool(infocon.get("mark_as_read", True)),
            debug=debug,
        )

    @classmethod
    def is_pandoc_available(cls) -> bool:
        """Return True if a ``pandoc`` executable is on ``PATH``."""
        return shutil.which("pandoc") is not None

    def get_articles(self, token: str) -> dict:
        """Retrieve articles list (JSON API)."""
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
        query = "{}/api/entries.{}".format(self.url, self.API_FORMAT)
        self._dprint(query)
        r = self._session.get(
            query,
            params=params,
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

    def set_article_as_read(self, token: str, article_id: int) -> None:
        """Set the article as archived (read) via JSON API."""
        query = "{}/api/entries/{entry}.{fmt}".format(
            self.url, entry=article_id, fmt=self.API_FORMAT
        )
        self._dprint(query)
        r = self._session.patch(
            query,
            params={"access_token": token},
            headers={"Authorization": "Bearer {}".format(token)},
            data={
                "archive": 1,
                "starred": int(self.starred),
            },
            timeout=self.REQUEST_TIMEOUT_S,
        )
        r.raise_for_status()
        return None

    @staticmethod
    def strip_html_navigation_and_scripts(
        html: bytes,
        chapter_title: str | None = None,
        article_id: int | None = None,
    ) -> bytes:
        """Parse HTML, strip chrome and risky embeds; optional per-article ``id`` prefix.

        When ``article_id`` is set, every ``id`` and legacy ``name`` attribute, same-page
        ``href=\"#fragment\"``, and ``label[for]`` are prefixed (``w{article_id}_``) so
        pandoc does not merge distinct chapters that reuse the same fragment names (e.g.
        ``#conclusion``, footnote ids).
        """
        soup = BeautifulSoup(html, "html.parser")
        for tag in soup.find_all(["script", "noscript"]):
            tag.decompose()
        for tag in soup.find_all(["iframe", "object", "embed"]):
            tag.decompose()
        for tag in soup.find_all("nav"):
            tag.decompose()
        for tag in soup.find_all(attrs={"role": "navigation"}):
            tag.decompose()
        prefix = None
        if article_id is not None:
            prefix = "w{}_".format(int(article_id))

        def _pfx(s: str) -> str:
            return "{}{}".format(prefix, s) if prefix else s

        if prefix:
            for tag in soup.find_all(True):
                oid = tag.get("id")
                if oid:
                    tag["id"] = _pfx(oid)
                oname = tag.get("name")
                if oname:
                    tag["name"] = _pfx(oname)
                href = tag.get("href")
                if (
                    isinstance(href, str)
                    and href.startswith("#")
                    and len(href) > 1
                ):
                    frag = href[1:]
                    tag["href"] = "#{}".format(_pfx(frag))
                if tag.name == "label":
                    fattr = tag.get("for")
                    if isinstance(fattr, str) and fattr:
                        tag["for"] = _pfx(fattr)

        title_txt = (chapter_title or "").strip() or "Untitled"
        body = soup.body
        if body is not None:
            first_h1 = body.find("h1")
            if first_h1 is None or not first_h1.get_text(strip=True):
                h1 = soup.new_tag("h1")
                h1.string = title_txt
                body.insert(0, h1)
        out = str(soup)
        return out.encode("utf-8")

    @staticmethod
    def wallabag_xml_export_to_html(xml_bytes: bytes, chapter_title: str) -> bytes:
        """Turn Wallabag ``export.xml`` (``<result><entry>`` …) into a minimal HTML document.

        The API wraps article HTML inside ``<content>`` CDATA; pandoc cannot read the raw
        Wallabag XML schema as ``-f xml``.
        """
        try:
            root = ET.fromstring(xml_bytes)
        except ET.ParseError as e:
            raise WallabagApiError(
                "Wallabag XML export could not be parsed: {}".format(e)
            ) from e
        entry = root.find("entry")
        if entry is None:
            raise WallabagApiError("Wallabag XML export has no <entry>")
        title_el = entry.find("title")
        xml_title = (title_el.text or "").strip() if title_el is not None else ""
        title_use = (chapter_title or "").strip() or xml_title or "Untitled"
        content_el = entry.find("content")
        inner_html = (content_el.text or "") if content_el is not None else ""
        safe_title = html.escape(title_use, quote=True)
        doc = (
            "<!DOCTYPE html>\n"
            '<html xmlns="http://www.w3.org/1999/xhtml" lang="en">\n'
            "<head><meta charset=\"utf-8\"/><title>{}</title></head>\n"
            "<body>\n<h1>{}</h1>\n{}\n</body>\n</html>\n"
        ).format(safe_title, safe_title, inner_html)
        return doc.encode("utf-8")

    def run(self) -> list[str]:
        """Export each article to HTML, then run pandoc once on all chapter files."""
        if not self.is_pandoc_available():
            raise RuntimeError(
                "pandoc is not on PATH; install pandoc to build the merged EPUB."
            )

        self._dprint("Getting a token…")
        token = self.get_token()

        articles_json = self.get_articles(token)
        all_articles = articles_json["_embedded"]["items"]

        if not all_articles:
            self._dprint("No articles to export.")
            return []

        out_path = Path(self.epub_output).resolve()

        with tempfile.TemporaryDirectory(prefix="wallabag_pandoc_") as tmp:
            tmpdir = Path(tmp)
            html_paths: list[Path] = []
            for idx, article in enumerate(all_articles):
                if not isinstance(article, dict) or "id" not in article:
                    raise WallabagApiError(
                        "Article entry missing required 'id' field: {!r}".format(article)
                    )
                title = article.get("title") or "untitled"
                aid = article["id"]
                self._dprint("\n Exporting … ", aid, title)
                raw_xml = self.export_article(token, aid)
                raw_html = self.wallabag_xml_export_to_html(raw_xml, title)
                cleaned = self.strip_html_navigation_and_scripts(
                    raw_html, chapter_title=title, article_id=int(aid)
                )
                stem = "{:04d}_{}".format(idx, aid)
                html_path = tmpdir / (stem + ".html")
                html_path.write_bytes(cleaned)
                html_paths.append(html_path)

            epub_title = "{} from {}".format(
                self.book_title,
                _utc_timestamp_iso_z(),
            )
            cmd = [
                "pandoc",
                *[str(p) for p in html_paths],
                "-o",
                str(out_path),
                "--from",
                "html",
                "--to",
                "epub3",
                "--standalone",
                "--file-scope",
                "--toc",
                "--toc-depth=1",
                "--metadata",
                "title={}".format(epub_title),
                "--split-level=1",
                "--embed-resources",
            ]
            self._dprint("Running:", " ".join(cmd))
            subprocess.run(
                cmd,
                check=True,
                timeout=max(
                    self.REQUEST_TIMEOUT_S * max(len(html_paths), 1),
                    120.0,
                ),
            )

        if self.mark_as_read:
            for article in all_articles:
                aid = article["id"]
                self._dprint("Set article as read:", aid)
                self.set_article_as_read(token, aid)
        else:
            self._dprint("mark_as_read is false; leaving articles unread")

        self._dprint(str(len(all_articles)), " articles merged into", out_path)
        return [str(out_path)]


def main(argv: list[str] | None = None) -> None:
    """Entry point: load config and run classic export or ``--pandoc`` merged EPUB."""
    parser = argparse.ArgumentParser(
        prog="wallabag2epub",
        description=(
            "Export articles from Wallabag: per-file API export, or one pandoc EPUB (--pandoc)."
        ),
    )
    parser.add_argument(
        "--pandoc",
        action="store_true",
        help=(
            "Build one EPUB from Wallabag XML → HTML → pandoc (Wallabag2HtmlPandocEpub). "
            "Requires pandoc on PATH."
        ),
    )
    args = parser.parse_args(argv)
    if args.pandoc:
        Wallabag2HtmlPandocEpub.from_config_file("wallabag2epub.login").run()
    else:
        Wallabag2Epub.from_config_file("wallabag2epub.login").run()


if __name__ == "__main__":
    main()
