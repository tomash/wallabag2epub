# Wallabag To Epub

Simple script to export many articles from wallabag as epub (or pdf).

Few features and almost no error handling, written as an exercice to use wallabag from python.

Forked from [Krysztophe/wallabag2epub](https://gitlab.com/Krysztophe/wallabag2epub).

## Features

* Export every article to separate file
* Format can be EPUB or PDF
* If format is EPUB and config option is `merge: true`, a download batch will end in creating additional merged_articles.epub file


## Running

1. Copy `wallabag2epub.login.example` into `wallabag2epub.login` and fill with your Wallabag API credentials.
2. Install dependencies (`pip install -r requirements.txt`).

The script implements two export styles; see **Default flow** below and **HTML → pandoc** for the alternative.

## Default flow: per-article export and optional merge (`Wallabag2Epub`)

`main()` loads **`Wallabag2Epub`** from `wallabag2epub.login`. For each selected entry (up to **`nb_articles`**, newest first), it calls the Wallabag API to download that entry in the configured format (**`extension`**, usually **`epub`**) and saves **one file per article** in the **current working directory**, using a sanitized form of the article title as the filename.

**Merge into a single EPUB**

If **`extension`** is **`epub`**, **`merge`** is **`true`**, and **ebooklib** is available (it is listed in `requirements.txt`), the run finishes by building **`merged_articles.epub`**: all per-article EPUBs from that batch are combined into one book with a table of contents (title **Wallabag Export** in the merger). If **`merge`** is false or the format is not EPUB, you only get the separate files.

Other useful YAML keys: **`starred`** (when **true**, only starred entries; when **false**, the list is not limited to starred), **`mark_as_read`** (archive each entry after a successful export; default **true**).

**From the command line**

From the directory where you want the `.epub` files written (usually the project root):

```bash
python3 wallabag2epub.py
```

Or invoke the class explicitly (same behavior, same config path resolution relative to the process):

```bash
python3 -c "from wallabag2epub import Wallabag2Epub; Wallabag2Epub.from_config_file('wallabag2epub.login').run()"
```

Use an absolute path to `wallabag2epub.login` if your shell’s current directory is not the folder that contains it.

Example snippet for “download each article as EPUB, then merge”:

```yaml
extension: epub
merge: true
# nb_articles: 20
# starred: true
# mark_as_read: true
```

## HTML → pandoc merged EPUB (`Wallabag2HtmlPandocEpub`)

For a **single merged EPUB** built from Wallabag’s **`export.xml`** per entry, use **`Wallabag2HtmlPandocEpub`** instead of the default script. The flow is: list unread (or starred) entries via the JSON API → download each article as XML → turn the `<content>` HTML into a small HTML document → sanitize with BeautifulSoup → run **one** **pandoc** invocation over all chapter files (`epub3`, **`--toc`** with **`--toc-depth=1`**, **`--split-level=1`**, **`--metadata title="{book_title} from {ISO-8601 UTC timestamp}"`**, embedded resources, **`--file-scope`** so each file stays its own chapter).

**Why use it**

- **Fewer moving parts than “many EPUBs + merge”:** one pandoc run produces the book; you avoid shipping separate server-generated EPUBs and stitching them unless you need that path.
- **More control over structure:** pandoc generates a consistent EPUB3 spine and TOC; HTML is cleaned (scripts, navigation, `iframe` / `object` / `embed` removed) and fragment IDs are prefixed per article so duplicate anchors across articles do not break chapters.
- **Same credentials file:** reuse `wallabag2epub.login`; add optional keys **`epub_output`** (or **`epub_filename`**) and **`book_title`** (first part of the EPUB title; the full title is **`{book_title} from {timestamp}`** at export time). **`nb_articles`**, **`starred`**, and **`mark_as_read`** behave like the classic exporter.

**Requirements**

- **`pandoc`** available on your `PATH` (the class checks this before running).
- Python packages from **`requirements.txt`** (includes **beautifulsoup4**).

**Run from the project directory**

```bash
python3 wallabag2epub.py --pandoc
```

Same as **`python3 wallabag2epub --pandoc`** if you use the extension-less launcher **`wallabag2epub`** next to **`wallabag2epub.py`**, or:

```bash
python3 wallabag2epubpandoc.py
```

Forwards extra arguments to the same parser (for example **`--help`**).

Equivalent one-liner without the CLI:

```bash
python3 -c "from wallabag2epub import Wallabag2HtmlPandocEpub; Wallabag2HtmlPandocEpub.from_config_file('wallabag2epub.login').run()"
```

Default output file is **`wallabag_html_export.epub`** in the current working directory unless you set **`epub_output`** in the YAML.

