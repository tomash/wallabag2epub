#!/usr/bin/env python3
"""CLI entry for the HTML → pandoc merged EPUB export (same as ``wallabag2epub.py --pandoc``)."""

import sys

from wallabag2epub import main

if __name__ == "__main__":
    main(["--pandoc"] + sys.argv[1:])
