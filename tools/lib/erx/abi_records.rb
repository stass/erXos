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
      # The two forms of a record (docs/design-file-requests.md#the-records-binary-form):
      # a member marked caller is in the caller's form alone, one marked owner in
      # the owner's alone, and an unmarked one in both.
      FORMS = %w[caller owner].freeze
      # The kind of the field that ends every case of place: whether its last
      # link is followed.
      LINK_KIND = 'link'
      LINK_CASES = %w[follow nofollow].freeze
      # Where an owner's walk of a place may stop and answer walked
      # (docs/design-file-requests.md#the-records-binary-form): at a link, or at
      # an errno. Count names were walked, at least min_count and fewer than
      # the place's names; the qids are Count's and, at a link, the link's
      # (qids_extra); and where last_follows, a stop at the place's last name
      # needs the place to follow its link, since a nofollow place hands the
      # operation the link itself. The grammar (abi_emit_record_grammar.rb)
      # and the C reply decoder's table (abi_emit_record_c.rb) both render
      # these facts, so neither restates the rule.
      WalkedStop = Data.define(:met, :min_count, :qids_extra, :last_follows)
      WALKED_STOPS = [WalkedStop.new(met: :link, min_count: 0, qids_extra: 1, last_follows: true),
                      WalkedStop.new(met: :errno, min_count: 1, qids_extra: 0, last_follows: false)].freeze
      # The signed integer a record protocol's field may take beside the bases.
      SIGNED = 'i64'
      # The numbers file.txt writes literally (docs/design-file-requests.md#the-records-binary-form):
      # an operation is a u16 from 1, a union's case a u8 from 1, an optional
      # field a bit of a u32 mask from 0, so a head of zeros is no record.
      OPERATION_MAX = 0xffff
      CASE_MAX = 0xff
      OPTIONAL_BITS = 32
      # The statuses of a reply that are no errno, each below 0 so no errno
      # takes one; ok is 0.
      STATUSES = %w[wait held walked elsewhere resend].freeze
      STATUS_MIN = -(1 << 31)

      module_function

      # A number written in decimal, min to max.
      def literal(word, max, line, min: 0)
        value = word&.match?(/\A(0|[1-9][0-9]*)\z/) ? Integer(word, 10) : nil
        line.fail!("expected a number #{min} to #{max}, not #{word.inspect}") unless value&.between?(min, max)
        value
      end

      # The kinds a record protocol has before it declares any: i64, and each
      # top-level flags type as @NAME, a list of distinct flag names. Those it
      # does not use are dropped once its records are read.
      def seeded_kinds(flags)
        seeded = flags.to_h do |name, type|
          bits = type.fetch(:bits)
          ["@#{name}", { form: 'flags', type: name, base: type.fetch(:base), flags: bits.map(&:first).freeze,
                          masks: bits.to_h.freeze }.freeze]
        end
        seeded.merge(SIGNED => { form: 'integer', base: SIGNED, local: false }.freeze)
      end

      def seeded?(kind_name) = kind_name == SIGNED || kind_name.start_with?('@')

      # An integer's "value NAME NUMBER [MARK]" lines: a number past its range
      # that the term holds as the atom NAME, in the forms its mark allows.
      def named_values(kind, children, constants)
        return kind if children.empty?

        named = children.map do |child|
          words = child.words
          mark = words.size == 4 && FORMS.include?(words.last) ? words.last : nil
          child.fail!('expected value NAME NUMBER [caller|owner]') unless words.first == 'value' && words.size == (mark ? 4 : 3)
          bits = Protocols::INTEGER_BITS.fetch(kind.fetch(:base)) { child.fail!('a named value needs an unsigned base') }
          { name: Protocols.atom_name(words[1], line: child),
            value: Protocols.number(words[2], (1 << bits) - 1, child, constants), mark: mark }.freeze
        end
        names = named.map { |item| item.fetch(:name) }
        children.first.fail!('duplicate named value') unless names.uniq.size == names.size
        kind.merge(named: named.freeze).freeze
      end

      # named: the named numbers' rows (Protocols.named_rows); a reply's error is an errno.
      def protocol(declaration, name, records, kinds, constants, named, message_lines, status_lines)
        kinds.each { |kind_name, kind| closed_kind!(declaration, kind_name, kind) }
        (FORMS & kinds.keys).each { |kind_name| declaration.fail!("a kind cannot be named #{kind_name}, a form's mark") }
        kinds.each_key do |kind_name|
          declaration.fail!("kind #{kind_name} shares its name with the flags type @#{kind_name}") if kinds.key?("@#{kind_name}")
        end
        (FILE_KINDS + [QIDS_KIND]).each do |kind_name|
          declaration.fail!("a record protocol declares the kind #{kind_name}") unless kinds.key?(kind_name)
        end
        place!(declaration, kinds)
        parsed = records.map { |line, words, children| record(line, words, children, kinds) }
        declaration.fail!('duplicate record') unless parsed.map { |item| item.fetch(:name) }.uniq.size == parsed.size
        declaration.fail!('duplicate record number') unless parsed.map { |item| item.fetch(:number) }.uniq.size == parsed.size
        declaration.fail!('a record protocol has one cancels record') unless parsed.count { |item| item.fetch(:cancels) } == 1
        roots = parsed.flat_map { |item| (item.fetch(:fields) + item.fetch(:reply)).map(&:last) }
        used = Protocols.used_kinds(kinds, roots)
        kinds = kinds.reject { |kind_name, _| seeded?(kind_name) && !used.include?(kind_name) }
        unused = kinds.keys - used
        declaration.fail!("unused kinds #{unused.join(' ')}") unless unused.empty?
        { name: name, module: "#{name}_grammar", source: declaration.line.path,
          errors: named.fetch('errno').map(&:first).freeze,
          records_limit: Protocols.number("@#{RECORDS_LIMIT}", (1 << 32) - 1, declaration.line, constants),
          errnos: named.fetch('errno').to_h.freeze, statuses: statuses(declaration, status_lines),
          kinds: kinds.freeze, records: parsed.freeze, messages: messages(declaration, message_lines) }.freeze
      end

      # "status NAME NUMBER" for each status of STATUSES, a distinct number below 0.
      def statuses(declaration, lines)
        parsed = lines.to_h do |line, words|
          line.fail!("expected status NAME NUMBER, NAME one of #{STATUSES.join(' ')}") unless words.size == 2 && STATUSES.include?(words.first)
          value = words.last.match?(/\A-[1-9][0-9]*\z/) ? Integer(words.last, 10) : nil
          line.fail!('a status is a number below 0') unless value && value >= STATUS_MIN
          [words.first, value]
        end
        declaration.fail!("a record protocol declares the statuses #{STATUSES.join(' ')} once each") unless
          parsed.keys.sort == STATUSES.sort && lines.size == STATUSES.size && parsed.values.uniq.size == STATUSES.size
        parsed.freeze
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

      # Every case of place ends with its link, a union of follow and nofollow.
      # A case of the owner's form is {Start, Number, Names, Link}: an integer
      # naming where the walk starts and a list of plain names, so the generated
      # walked check reads the names at element 3 and a walk only descends; a
      # case marked caller names a path, which the core resolves.
      def place!(declaration, kinds)
        links = kinds.dig(LINK_KIND, :cases)&.map { |item| [item.fetch(:atoms), item.fetch(:fields), item[:mark]] }
        unless links == LINK_CASES.map { |atom| [[atom], [], nil] }
          declaration.fail!("#{LINK_KIND} is a union of the bare cases #{LINK_CASES.join(' and ')}, in both forms")
        end
        cases = kinds.dig('place', :cases)
        fits = cases&.all? do |item|
          *fields, last = item.fetch(:fields)
          last == LINK_KIND && (item[:mark] == 'caller' || owner_case?(kinds, fields))
        end
        return if fits

        declaration.fail!("place is a union of cases ATOM INTEGER NAMES #{LINK_KIND}, NAMES a list of utf8 text " \
                          "refusing #{NAME_REFUSALS.join(' ')}, or of cases marked caller ending in #{LINK_KIND}")
      end

      def owner_case?(kinds, fields)
        number, names = fields
        list = kinds[names]
        text = list && list[:form] == 'list' && kinds[list.fetch(:element)]
        fields.size == 2 && (kinds.dig(number, :form) == 'integer' || BASE_INTEGERS.include?(number)) &&
          text && text[:form] == 'text' && text[:utf8] && (NAME_REFUSALS - text.fetch(:refuse)).empty?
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
        mark = words.size == 3 && FORMS.include?(words.last) ? words.last : nil
        line.fail!('expected record NAME NUMBER [caller|owner]') unless words.size == (mark ? 3 : 2)
        name = Protocols.atom_name(words.first, line: line)
        number = literal(words[1], OPERATION_MAX, line, min: 1)
        field_marks = {}
        reply_marks = {}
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
          member_mark = %w[field reply].include?(keyword) && rest.size == 3 && FORMS.include?(rest.last) ? rest.pop : nil
          case [keyword, rest.size]
          in ['field', 2]
            fields << field(rest, child, kinds)
            field_marks[rest.first] = member_mark if member_mark
          in ['reply', 2]
            reply << field(rest, child, kinds)
            reply_marks[rest.first] = member_mark if member_mark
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
        line.fail!('a record of one form marks none of its members') if mark && !(field_marks.empty? && reply_marks.empty?)
        { name: name, number: number, mark: mark, field_marks: field_marks.freeze, reply_marks: reply_marks.freeze,
          fields: fields.freeze, reply: reply.freeze, reply_when: reply_when.freeze, cancels: cancels, waits: waits, holds: holds,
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
                  in [:has, 'flags'] then kind.fetch(:flags)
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
