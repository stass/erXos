# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

module Erx
  module ABI
    # The record protocol's shape (abi/protocols/file.txt documents the
    # members): "record NAME" declarations over the kinds Protocols parses.
    # This pass closes every reference, so the emitter
    # (abi_emit_record_grammar.rb) only renders.
    module Records
      # What a record may change (docs/design-file-requests.md#the-file-record).
      CHANGES = %w[bytes size names attrs].freeze
      # The kinds a record's first field names its file by: an open the
      # owner gave the sender, or a place a walk starts from.
      FILE_KINDS = %w[open place].freeze
      # The limit that sizes each pool, so a tag's entry is below it.
      RECORDS_LIMIT = 'file_records'
      # The first atoms of a reply term (abi/protocols/file.txt), which no
      # record may take as its name, so a reply never reads as a record.
      REPLY_ATOMS = %w[ok error walked held].freeze
      # The kind of the qids a stopped walk answers, beside its count.
      QIDS_KIND = 'qids'
      # What a place's names refuse, so a walk only descends (design-files.md, F2).
      BASE_INTEGERS = %w[u8 u16 u32 u64].freeze
      NAME_REFUSALS = %w[nul slash empty dot dotdot].freeze

      module_function

      # named: the named numbers' rows (Protocols.named_rows); a reply's error is an errno.
      def protocol(declaration, name, records, kinds, constants, named, message_lines)
        kinds.each { |kind_name, kind| closed_kind!(declaration, kind_name, kind) }
        (FILE_KINDS + [QIDS_KIND]).each do |kind_name|
          declaration.fail!("a record protocol declares the kind #{kind_name}") unless kinds.key?(kind_name)
        end
        place!(declaration, kinds)
        parsed = records.map { |line, words, children| record(line, words, children, kinds) }
        declaration.fail!('duplicate record') unless parsed.map { |item| item.fetch(:name) }.uniq.size == parsed.size
        declaration.fail!('a record protocol has one cancels record') unless parsed.count { |item| item.fetch(:cancels) } == 1
        roots = parsed.flat_map { |item| (item.fetch(:fields) + item.fetch(:reply)).map(&:last) }
        unused = kinds.keys - Protocols.used_kinds(kinds, roots)
        declaration.fail!("unused kinds #{unused.join(' ')}") unless unused.empty?
        { name: name, module: "#{name}_grammar", source: declaration.line.path,
          errors: named.fetch('errno').map(&:first).freeze,
          records_limit: Protocols.number("@#{RECORDS_LIMIT}", (1 << 32) - 1, declaration.line, constants),
          kinds: kinds.freeze, records: parsed.freeze, messages: messages(declaration, message_lines) }.freeze
      end

      # Each "message NAME ATOM FIELD...": the tuple {ATOM, FIELD...} that
      # carries records or replies, which erx_abi.hrl defines as one macro
      # whose arguments are the fields as variables. Two messages of one
      # atom and size would match each other's patterns, so none do.
      def messages(declaration, lines)
        parsed = lines.map do |line, words|
          line.fail!('expected message NAME ATOM FIELD...') if words.size < 3
          name, atom, *fields = words.map { |word| Protocols.atom_name(word, line: line) }
          line.fail!("#{atom} is the runtime's envelope") if atom == 'erx_origin'
          variables = fields.map { |field| Protocols.variable(field) }
          line.fail!('duplicate message field') unless variables.uniq.size == variables.size
          { name: name, atom: atom, variables: variables.freeze }.freeze
        end
        declaration.fail!('duplicate message') unless parsed.map { |item| item.fetch(:name) }.uniq.size == parsed.size
        shapes = parsed.map { |item| [item.fetch(:atom), item.fetch(:variables).size] }
        declaration.fail!('two messages of one atom and size') unless shapes.uniq.size == shapes.size
        parsed.freeze
      end

      # Every case of place is {Start, Number, Names}: an integer naming where
      # the walk starts and a list of plain names, so the generated walked
      # check reads the names at element 3 and a walk only descends.
      def place!(declaration, kinds)
        cases = kinds.dig('place', :cases)
        fits = cases&.all? do |item|
          number, names = item.fetch(:fields)
          list = kinds[names]
          text = list && list[:form] == 'list' && kinds[list.fetch(:element)]
          item.fetch(:fields).size == 2 && (kinds.dig(number, :form) == 'integer' || BASE_INTEGERS.include?(number)) &&
            text && text[:form] == 'text' && text[:utf8] && (NAME_REFUSALS - text.fetch(:refuse)).empty?
        end
        return if fits

        declaration.fail!('place is a union of cases ATOM INTEGER NAMES, NAMES a list of utf8 text ' \
                          "refusing #{NAME_REFUSALS.join(' ')}")
      end

      # A union of a record protocol is atoms, each with its tuple's fields:
      # no literal atoms after the first and no reply lines, which are the
      # frame profile's.
      def closed_kind!(declaration, kind_name, kind)
        case kind
        in { form: 'list', ascending: true }
          declaration.fail!("kind #{kind_name}: a record protocol's list is ELEMENT max N [packed N]")
        in { form: 'union', cases: }
          if cases.any? { |item| item.fetch(:atoms).size > 1 || item.fetch(:reply) }
            declaration.fail!("kind #{kind_name}: a record protocol's union case is ATOM [KIND...]")
          end
        in { form: 'text', assign: true } | { form: 'text', path: true } | { form: 'text', sum: _ }
          declaration.fail!("kind #{kind_name}: a record protocol's text takes max, utf8, refuse and length")
        in { form: 'integer' } if %i[atom except unique refers capability identity signed].any? { |key| kind[key] }
          declaration.fail!("kind #{kind_name}: a record protocol's integer takes max, in or values")
        else nil
        end
      end

      def record(line, words, children, kinds)
        line.fail!('expected record NAME') unless words.size == 1
        name = Protocols.atom_name(words.first, line: line)
        line.fail!("a record cannot be named #{name}") if REPLY_ATOMS.include?(name)
        fields = []
        reply = []
        reply_when = {}
        checks = []
        changes = []
        waits = nil
        cancels = false
        holds = false
        nothing = false
        children.each do |child|
          keyword, *rest = child.words
          case [keyword, rest.size]
          in ['field', 2] then fields << field(rest, child, kinds)
          in ['reply', 2] then reply << field(rest, child, kinds)
          in ['reply', 4] if rest[2] == 'when'
            reply << field(rest.first(2), child, kinds)
            reply_when[rest.first] = boolean_field(child, rest.last, fields)
          in ['check', 3] if rest[1] == 'le' then checks << [child, rest]
          in ['changes', 1] if rest == ['nothing']
            child.fail!('duplicate changes') if nothing
            nothing = true
          in ['changes', 1 | 3..]
            changes << change(child, rest, fields, kinds)
          in ['waits', 2] if rest.first == 'when'
            child.fail!('duplicate waits') if waits
            waits = boolean_field(child, rest.last, fields)
          in ['cancels', 0] then cancels = true
          in ['holds', 0] then holds = true
          else child.fail!('unknown record member')
          end
        end
        [fields, reply].each do |items|
          line.fail!('duplicate field') unless items.map(&:first).uniq.size == items.size
          line.fail!('too many fields') if items.size > Protocols::MAX_FIELDS
        end
        file_field!(line, fields, cancels)
        line.fail!('a record that holds may not wait or cancel') if holds && (waits || cancels)
        marks!(line, cancels: cancels, nothing: nothing, changes: changes, reply: reply, checks: checks)
        line.fail!('duplicate changes') unless changes.map { |item| item.fetch(:what) }.uniq.size == changes.size
        { name: name, fields: fields.freeze, reply: reply.freeze, reply_when: reply_when.freeze, cancels: cancels, waits: waits, holds: holds,
          places: fields.select { |_, kind| kind == 'place' }.map(&:first).freeze,
          checks: checks.map { |child, rest| Protocols.check(rest, child, fields, reply, kinds) }.freeze,
          changes: changes.freeze }.freeze
      end

      # A record names its file first, by an open or a place; a cancel names
      # none, so it has no field, no reply but ok and no mark.
      def file_field!(line, fields, cancels)
        if cancels
          line.fail!('a cancels record has no fields') unless fields.empty?
        elsif !FILE_KINDS.include?(fields.first&.last)
          line.fail!("a record's first field is of kind #{FILE_KINDS.join(' or ')}")
        end
      end

      # Every record but the cancel states what it changes, "changes nothing"
      # included, so a record the table adds is never read-only by omission;
      # the cancel has no reply but ok and changes nothing.
      def marks!(line, cancels:, nothing:, changes:, reply:, checks:)
        if cancels
          line.fail!('a cancels record has no reply, check or changes') unless reply.empty? && checks.empty? && changes.empty? && !nothing
        elsif nothing == !changes.empty?
          line.fail!('a record states changes WHAT... or changes nothing, not both')
        end
      end

      # "changes WHAT", or with "when FIELD", "when FIELD is ATOM..." or
      # "when FIELD has ATOM" over a field declared above it.
      def change(line, words, fields, kinds)
        what, *rule = words
        line.fail!("a record changes one of #{CHANGES.join(', ')}") unless CHANGES.include?(what)
        condition = case rule
                    in [] then nil
                    in ['when', field] then { test: 'true', field: boolean_field(line, field, fields) }
                    in ['when', field, 'is', *atoms] unless atoms.empty?
                      { test: 'is', field: field, atoms: atoms_of(line, field, atoms, fields, kinds, :bare) }
                    in ['when', field, 'has', atom]
                      { test: kinds.dig(fields.to_h[field], :form) == 'map' ? 'key' : 'member', field: field,
                        atoms: atoms_of(line, field, [atom], fields, kinds, :has) }
                    else line.fail!('expected changes WHAT [when FIELD [is ATOM... | has ATOM]]')
                    end
        { what: what, when: condition }.freeze
      end

      # A field of a declared kind, a base integer or boolean; the other named
      # numbers are the frame profile's.
      def field(words, line, kinds)
        pair = Protocols.field(words, line, kinds)
        line.fail!('a record field cannot be named tag') if pair.first == 'tag'
        line.fail!("a record field cannot be of kind #{pair.last}") if Protocols::NAMED_NUMBERS.key?(pair.last) || pair.last == 'alias'
        pair
      end

      def boolean_field(line, field, fields)
        line.fail!("#{field} is no boolean field above") unless fields.to_h[field] == 'boolean'
        field
      end

      # The atoms a condition names, each one the field can hold: a bare atom
      # of the field's union, or for "has" an element of its list or a key of
      # its map.
      def atoms_of(line, field, atoms, fields, kinds, test)
        kind = kinds[fields.to_h.fetch(field) { line.fail!("changes names no field #{field} above") }]
        allowed = case [test, kind&.fetch(:form)]
                  in [:bare, 'union'] then bare_atoms(kind)
                  in [:has, 'list'] then bare_atoms(kinds.fetch(kind.fetch(:element), {}))
                  in [:has, 'map'] then kind.fetch(:optional)
                  else line.fail!("changes cannot test #{field} that way")
                  end
        atoms.each { |atom| line.fail!("#{field} cannot hold #{atom}") unless allowed.include?(atom) }
        line.fail!('duplicate atom') unless atoms.uniq.size == atoms.size
        atoms.freeze
      end

      def bare_atoms(kind)
        kind.fetch(:cases, []).select { |item| item.fetch(:fields).empty? }.map { |item| item.fetch(:atoms).first }
      end
    end
  end
end
