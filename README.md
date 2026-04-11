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
3. From the project directory, run the default exporter:

   ```bash
   python3 wallabag2epub.py
   ```

   This uses `Wallabag2Epub` (per-article API export in your chosen format, optionally merged when `merge: true` and format is EPUB).

## HTML → pandoc merged EPUB (`Wallabag2HtmlPandocEpub`)

For a **single merged EPUB** built from Wallabag’s **`export.xml`** per entry, use **`Wallabag2HtmlPandocEpub`** instead of the default script. The flow is: list unread (or starred) entries via the JSON API → download each article as XML → turn the `<content>` HTML into a small HTML document → sanitize with BeautifulSoup → run **one** **pandoc** invocation over all chapter files (`epub3`, TOC, embedded resources, **`--file-scope`** so each file stays its own chapter).

**Why use it**

- **Fewer moving parts than “many EPUBs + merge”:** one pandoc run produces the book; you avoid shipping separate server-generated EPUBs and stitching them unless you need that path.
- **More control over structure:** pandoc generates a consistent EPUB3 spine and TOC; HTML is cleaned (scripts, navigation, `iframe` / `object` / `embed` removed) and fragment IDs are prefixed per article so duplicate anchors across articles do not break chapters.
- **Same credentials file:** reuse `wallabag2epub.login`; add optional keys **`epub_output`** (or **`epub_filename`**) and **`book_title`** for the output path and publication title. **`nb_articles`**, **`starred`**, and **`mark_as_read`** behave like the classic exporter.

**Requirements**

- **`pandoc`** available on your `PATH` (the class checks this before running).
- Python packages from **`requirements.txt`** (includes **beautifulsoup4**).

**Run from the project directory**

```bash
python3 -c "from wallabag2epub import Wallabag2HtmlPandocEpub; Wallabag2HtmlPandocEpub.from_config_file('wallabag2epub.login').run()"
```

Default output file is **`wallabag_html_export.epub`** in the current working directory unless you set **`epub_output`** in the YAML.
