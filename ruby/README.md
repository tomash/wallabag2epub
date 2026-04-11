# Wallabag2epub (Ruby)

Ruby port of the project’s Wallabag export scripts: **`Wallabag2Epub`** (one file per article from the API) and **`Wallabag2HtmlPandocEpub`** (XML → HTML → a single merged EPUB via **pandoc**), aligned with the Python implementation in the repository root.

## Requirements

- **Ruby** 3.x with **Bundler**
- Gems: **`nokogiri`** (declared in this directory’s `Gemfile`)
- For the pandoc pipeline only: **`pandoc`** on your `PATH`

## Setup

From this directory:

```bash
bundle install
```

Copy the repo’s `wallabag2epub.login.example` to **`wallabag2epub.login`** (usually in the **project root**, next to the Python files) and fill in your Wallabag API credentials. The programs resolve **`wallabag2epub.login`** relative to the **current working directory**, same as the Python CLI—run from the project root if that is where the file lives.

## Usage

Run with the working directory set to wherever **`wallabag2epub.login`** lives (often the repository root). Examples below use that layout; if you `cd` into **`ruby/`** instead, drop the `ruby/` prefix on the script paths (e.g. `bundle exec ruby wallabag2epub.rb`).

**Default export** (one file per article, format from `extension` in the YAML, e.g. `epub`):

```bash
cd /path/to/wallabag2epub   # directory that contains wallabag2epub.login
bundle exec ruby ruby/wallabag2epub.rb
```

**Merged EPUB via pandoc** (`Wallabag2HtmlPandocEpub`):

```bash
bundle exec ruby ruby/wallabag2epub.rb --pandoc
```

Equivalent shortcut:

```bash
bundle exec ruby ruby/wallabag2epub_pandoc.rb
```

Optional YAML keys for the pandoc flow match the main README: **`epub_output`** or **`epub_filename`**, **`book_title`** (used as the first part of the EPUB `dc:title`, which is set to **`{book_title} from {ISO-8601 UTC timestamp}`**), plus **`nb_articles`**, **`starred`**, **`mark_as_read`**.

Pandoc is run with **`--toc`**, **`--toc-depth=1`**, **`--split-level=1`**, and **`--metadata title=…`** as above, plus **`--file-scope`** and **`--embed-resources`**.

## Environment

- **`WALLABAG2EPUB_DEBUG`**: set to `1`, `true`, `yes`, or `on` for extra logging (URLs and parameters).

## Tests

```bash
cd ruby
bundle exec ruby -I. test/wallabag_html_pandoc_test.rb
```

Optional integration check that runs **pandoc** on two small HTML files:

```bash
WALLABAG2EPUB_RUBY_PANDOC_SMOKE=1 bundle exec ruby -I. test/wallabag_html_pandoc_test.rb
```

## Notes

- The Python tree can **merge** multiple server-generated EPUBs when `merge: true` and **ebooklib** are used. That merge step is **not** implemented in the Ruby port; use **`--pandoc`** here if you want one combined EPUB from Ruby.
