#!/usr/bin/env ruby
# frozen_string_literal: true

# Same as: ``ruby wallabag2epub.rb --pandoc`` (merged EPUB via pandoc).

require_relative "wallabag2epub"

Wallabag2epub::Wallabag2HtmlPandocEpub.from_config_file("wallabag2epub.login").run
