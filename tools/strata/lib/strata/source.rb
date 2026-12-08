# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require_relative "errors"

module Strata
  # A source text that passed R1: valid UTF-8, no NUL, at most MAX_BYTES
  # long. name is its file path, or the name given with a source text,
  # "(text)" if none; it is a frozen String of its own, so changing the
  # String the caller gave changes nothing here. order is its position
  # among the sources of a database (R22).
  Source = Data.define(:name, :text, :order)

  class Source
    MAX_BYTES = 16_777_216
    TEXT_NAME = "(text)"

    def initialize(name:, text:, order: 0) = super

    def self.from_text(text, name: TEXT_NAME)
      raise ValueError.new("a name is a String, not #{name.inspect}", value: name) unless name.is_a?(String)

      name = -name
      new(name:, text: checked(text.b, name))
    end

    # The Sources of the texts given as one String or a list of them. A
    # String name names every one of them; a list of Strings names them in
    # order and must be as long as the list of texts. Anything else
    # raises ValueError.
    def self.from_texts(texts, name: TEXT_NAME)
      texts = Array(texts)
      names = names_for(texts.size, name)
      texts.zip(names).map { |text, text_name| from_text(text, name: text_name) }
    end

    # The sources with their order, counted from first.
    def self.numbered(sources, first: 0) = sources.each_with_index.map { |source, index| source.with(order: first + index) }

    # Reads at most one byte past the limit, so a huge file costs no more
    # than a source just over it.
    def self.from_file(path)
      bytes = File.open(path, "rb") { _1.read(MAX_BYTES + 1) } || "".b
      new(name: -path.to_s, text: checked(bytes, -path.to_s))
    rescue SystemCallError, IOError => e
      raise SourceError.new("cannot be read (#{e.class.name.split('::').last})", file: path)
    end

    def self.checked(bytes, name)
      raise SourceError.new("is longer than #{MAX_BYTES} bytes", file: name) if bytes.bytesize > MAX_BYTES

      text = bytes.dup.force_encoding(Encoding::UTF_8)
      raise SourceError.new("is not valid UTF-8", at: locate(text, first_invalid_byte(text), name)) unless text.valid_encoding?

      nul = text.index("\0")
      raise SourceError.new("holds a NUL character", at: locate(text, text[0, nul].bytesize, name)) if nul

      text.freeze
    end

    def self.names_for(count, name)
      return Array.new(count, name) if name.is_a?(String)
      unless name.is_a?(Array) && name.all?(String)
        raise ValueError.new("name: is a String or a list of Strings, not #{name.inspect}", value: name)
      end
      return name if name.size == count

      raise ValueError.new("#{plural(name.size, 'name')} for #{plural(count, 'text')}", value: name)
    end

    def self.plural(count, noun) = "#{count} #{noun}#{'s' unless count == 1}"

    def self.first_invalid_byte(text) = text.each_char.lazy.take_while(&:valid_encoding?).sum(&:bytesize)

    # The location of the byte at offset; the bytes before it are valid UTF-8.
    def self.locate(text, offset, name)
      before = text.byteslice(0, offset)
      line_start = before.rindex("\n")&.+(1) || 0
      Location.new(file: name, line: before.count("\n") + 1, column: before.length - line_start + 1)
    end

    private_class_method :names_for, :plural, :checked, :first_invalid_byte, :locate
  end
end
