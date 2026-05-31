# wallabag2epub

See the workspace overview in `/agent/AGENTS.md` when working in the multi-repo cloud workspace.

## Cursor Cloud specific instructions

### Python

Use a venv at the repo root (not committed):

```bash
python3 -m venv .venv
.venv/bin/pip install -r requirements.txt
.venv/bin/pytest
```

### Ruby subproject

From `ruby/`:

```bash
bundle install
bundle exec ruby -I. test/wallabag_html_pandoc_test.rb
```

Use Ruby **3.4.9** from mise (`repos/epubrenamer/.tool-versions`); ensure `~/.local/share/mise/installs/ruby/3.4.9/bin` is on `PATH` if `bundle` is not found.

### pandoc

Required for `--pandoc` / `wallabag2epubpandoc.py` and for `tests/test_wallabag_html_pandoc.py::test_pandoc_merges_two_cleaned_html_files`. Optional for mocked unit tests and default per-article API export.

### Wallabag

`pytest` mocks HTTP. Live runs need `wallabag2epub.login` (from `wallabag2epub.login.example`) and network access to your instance.

### CLI utilities (no Wallabag)

- `epub_merger.py` — merge local EPUBs (`-o` output path).
- `epub_optimizer.py` — shrink images (Pillow).
