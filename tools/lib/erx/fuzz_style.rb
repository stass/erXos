# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'error'
require_relative 'fuzz_drivers'

module Erx
  # The style every Erlang fuzz driver follows: it compiles through
  # Erx::FuzzWarm.closure and plants its seeded faults at erx-seed markers
  # (Erx::FuzzSeed). A driver that compiles Erlang any other way, with ERX_ERLC or
  # FuzzWarm.compile, copies guard text as anchors or lists its modules by hand, so it
  # is refused unless tools/fuzz/unconverted.txt lists it with a reason. A listed
  # driver must exist and must not use closure, so the list holds only what is left to
  # convert or cannot be.
  module FuzzStyle
    LIST = 'tools/fuzz/unconverted.txt'
    CONVERTED = 'FuzzWarm.closure'
    COMPILES = /ERX_ERLC|FuzzWarm\.compile/
    ENTRY = /\A(?<name>[a-z0-9_]+\.rb): (?<reason>\S.*)\z/
    private_constant :ENTRY

    module_function

    # { file name => reason } of the list under root; a line that is not
    # "FILE: reason", or a driver listed twice, raises Erx::Error.
    def unconverted(root:)
      File.readlines(File.join(root, LIST), chomp: true).reject { |line| line.empty? || line.start_with?('#') }
          .each_with_object({}) do |line, listed|
        entry = ENTRY.match(line) or raise Error, "#{LIST}: not 'FILE: reason': #{line}"
        raise Error, "#{LIST}: #{entry[:name]} is listed twice" if listed.key?(entry[:name])

        listed[entry[:name]] = entry[:reason]
      end
    end

    # What is wrong with the drivers under root, one sentence each: an Erlang-compiling
    # driver that does not use closure and is not listed, and a listed driver that is
    # gone or uses closure.
    def violations(root:)
      listed = unconverted(root: root)
      drivers = FuzzDrivers::DIRECTORIES.flat_map { |directory| Dir.glob(File.join(root, directory, '*.rb')) }
                                        .to_h { |path| [File.basename(path), File.read(path)] }
      unlisted = drivers.select { |name, text| text.match?(COMPILES) && !text.include?(CONVERTED) && !listed.key?(name) }
      stale = listed.keys.select { |name| !drivers.key?(name) || drivers.fetch(name).include?(CONVERTED) }
      unlisted.keys.map { |name| "#{name} compiles Erlang without #{CONVERTED}: convert it, or list it in #{LIST} with a reason" } +
        stale.map { |name| "#{LIST} lists #{name}, which is gone or already uses #{CONVERTED}" }
    end
  end
end
