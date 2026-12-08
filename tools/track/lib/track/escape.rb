# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

module Track
  # The line escaper: the one way text reaches the terminal. It escapes C0
  # and C1 controls (tab and newline included), DEL, bidirectional
  # overrides and marks, every other format character (Unicode Cf), line
  # and paragraph separators, fillers, variation selectors and invalid
  # UTF-8,
  # so a title or an evidence string cannot drive the terminal or hide
  # what it says.
  module Escape
    UNSAFE = /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\u034F\u115F\u1160\u3164\uFFA0\uFE00-\uFE0F\u{E0100}-\u{E01EF}]/

    module_function

    def line(text)
      String.new(text, encoding: Encoding::UTF_8)
            .scrub { |bytes| bytes.unpack("C*").map { format("\\x%02X", _1) }.join }
            .gsub(UNSAFE) { |char| char.ord < 0x100 ? format("\\x%02X", char.ord) : format("\\u{%04X}", char.ord) }
    end
  end
end
