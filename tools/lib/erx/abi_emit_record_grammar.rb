# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'abi_model'
require_relative 'abi_protocol'
require_relative 'abi_emit_erlang'

module Erx
  module ABI
    # Emits the Erlang grammar of a record protocol (abi/protocols/file.txt):
    # decode/2 of a record of a form, decode_reply/3 of its reply, changes/1 and
    # writes/1 from its marks, pool/1 from its waits, is_name/1 and
    # operations/0. Every check is a total boolean function over any term:
    # no atom is made, no list is walked past its maximum, and only BIFs are
    # called, so a preloaded module may use it. The model is closed (abi_records.rb), so this file
    # only renders.
    class RecordGrammarEmitter
      # Each refusal of Protocols::REFUSALS: a test of the whole text, or a byte
      # pattern binary:match/2 searches for. fetch raises on a refusal added
      # there and not here, so none is dropped silently.
      REFUSALS = { 'empty' => [:test, 'Value =/= <<>>'], 'dot' => [:test, 'Value =/= <<".">>'],
                   'dotdot' => [:test, 'Value =/= <<"..">>'], 'nul' => [:search, '<<0>>'],
                   'slash' => [:search, '<<"/">>'] }.freeze

      def initialize(protocol)
        @protocol = protocol
        @kinds = protocol.fetch(:kinds)
        @records = protocol.fetch(:records)
        @records.each { |record| distinct_variables!(record) }
        @dependent = dependent_kinds
      end

      def emit
        [ErlangEmitter::NOTICE.chomp, header, exports, macros, decoding, requests, tags, replies,
         marks, pools, catalog, flag_conversions, kind_checks, helpers].join("\n\n") + "\n"
      end

      private

      def header
        <<~ERLANG.chomp
          %% The #{@protocol.fetch(:name)} records' term grammar (docs/design-file-requests.md#the-file-record),
          %% from "protocol #{@protocol.fetch(:name)}" in #{@protocol.fetch(:source)}, which documents a record's
          %% and a reply's shape, in each of its two forms: decode/2 checks a record of the form its
          %% caller names, the owner's form an owner takes or the caller's form a core takes, and
          %% decode_reply/3 the reply to it. Every check is total: a term of any other shape is refused,
          %% never raised on, no atom is made and no list is walked past its declared maximum.

          -module(#{@protocol.fetch(:module)}).
        ERLANG
      end

      def exports
        "-export([decode/2, decode_reply/3, changes/1, writes/1, pool/1, is_name/1, operations/0,
          flag_names/2, flag_mask/2])."
      end

      # Every limit the table names becomes a macro of the same name.
      def macros
        numbers = @kinds.values.flat_map { |kind| [kind[:max], kind[:min], kind[:packed], *kind.fetch(:values, []),
                                                       *kind.fetch(:named, []).map { |item| item.fetch(:value) }] } +
                  [@protocol.fetch(:records_limit)]
        defines = numbers.compact.select { |number| number.fetch(:constant) }.uniq
                         .sort_by { |number| number.fetch(:constant) }
                         .map { |number| "-define(#{macro(number)}, #{number.fetch(:value)})." }
        (defines + ["-define(ERRNOS, [#{wrap(@protocol.fetch(:errors), 16)}])."]).join("\n")
      end

      def decoding
        <<~ERLANG.chomp
          %% {ok, Record} for a record of the table in Form, caller or owner, {error, einval}
          %% for any other term: a record of the other form, or holding an operation, a case,
          %% a named value or a member Form lacks, is refused.
          -spec decode(caller | owner, term()) -> {ok, tuple()} | {error, einval}.
          decode(Form, Record) ->
              case valid(Form, Record) of
                  true -> {ok, Record};
                  false -> {error, einval}
              end.

          %% {ok, Reply} for an error reply whatever Record is, since it states only the
          %% refusal, and for a reply of Record's operation in Form, held to Record by its
          %% checks, when Record is valid in Form; {error, eio} for every other pair. It never
          %% raises.
          -spec decode_reply(caller | owner, term(), term()) -> {ok, term()} | {error, eio}.
          decode_reply(Form, Record, Reply) ->
              case is_error(Reply) orelse (valid(Form, Record) andalso reply_shape(Form, Record, Reply)) of
                  true -> {ok, Reply};
                  false -> {error, eio}
              end.

          %% Whether a read-only grant refuses Record, of the owner's form, before it runs: a
          %% record that changes anything, or any term that is no owner's record, which
          %% decode(owner, Record) refuses anyway. It never raises.
          -spec writes(term()) -> boolean().
          writes(Record) ->
              not valid(owner, Record) orelse changes(Record) =/= [].
        ERLANG
      end

      # Each record's fields in the table's order, after its tag: on the work
      # pool, or on the wait pool where the record may wait and its flag asks.
      def requests
        clauses = Records::FORMS.flat_map do |form|
          records(form).map do |record|
            fields = fields(record, form)
            tests = [tag_test(record, form)] + fields.map { |field, kind| "#{check(kind, form)}(#{variable(field)})" }
            "valid(#{form}, #{pattern(record.fetch(:name), ['Tag'] + fields.map { |field, _| variable(field) })}) ->\n    " +
              conjunction(tests)
          end
        end
        "%% Each record of each form, field by field in the table's order, with the members of\n" \
          "%% that form alone.\n" + (clauses + ["valid(_, _) ->\n    false."]).join(";\n")
      end

      # The records, fields and reply fields of form: those unmarked and those
      # marked with it (docs/design-file-requests.md#the-records-binary-form).
      def records(form) = @records.select { |record| in_form?(record[:mark], form) }
      def fields(record, form) = record.fetch(:fields).select { |field, _| in_form?(record.fetch(:field_marks)[field], form) }
      def reply_fields(record, form) = record.fetch(:reply).select { |field, _| in_form?(record.fetch(:reply_marks)[field], form) }
      def in_form?(mark, form) = mark.nil? || mark == form

      # A caller's record carries the reference its Erlang caller made for it,
      # or the core's tag of the record a file gate carried; an owner's, the tag
      # of the route it came by.
      def tag_test(record, form)
        return 'is_caller_tag(Tag)' if form == 'caller'

        owner_tag_test(record)
      end

      def owner_tag_test(record)
        return 'is_tag(wait, Tag)' if record.fetch(:cancels)
        return '(is_tag(work, Tag) orelse is_tag(wait, Tag))' if record.fetch(:holds)
        return 'is_tag(work, Tag)' unless record.fetch(:waits)

        "(is_tag(work, Tag) orelse (#{variable(record.fetch(:waits))} =:= true andalso is_tag(wait, Tag)))"
      end

      def tags
        <<~ERLANG.chomp
          %% A tag {Pool, Entry, Generation} on Pool: an entry below file_records and a u32
          %% generation (docs/design-file-requests.md#waiting); or a reference, the tag a
          %% caller of the owner's own domain makes, which takes no entry. Only an owner
          %% knows which route a record came by, so it refuses the tag of the other route.
          is_tag(Pool, {Pool, Entry, Generation}) ->
              is_integer(Entry) andalso Entry >= 0 andalso Entry < #{literal(@protocol.fetch(:records_limit))}
                  andalso is_u32(Generation);
          is_tag(_, Tag) when is_reference(Tag) ->
              true;
          is_tag(_, _) ->
              false.

          %% A caller's tag: a reference its Erlang caller made, or {Entry, Generation}, the
          %% core's tag of a record a program's file gate carried, its entry among the
          %% records in flight and the generation the entry had when the record took it
          %% (docs/design-file-requests.md#waiting).
          is_caller_tag({Entry, Generation}) ->
              is_u32(Entry) andalso is_u64(Generation);
          is_caller_tag(Tag) ->
              is_reference(Tag).
        ERLANG
      end

      # A reply clause for each record's own reply, held to the record by its
      # checks, and one for each place field's stopped walk.
      def replies
        clauses = Records::FORMS.flat_map do |form|
          records(form).reject { |record| record.fetch(:cancels) }.flat_map do |record|
            next own_replies(record, form) if form == 'caller'

            [*own_replies(record, form), *held_reply(record), *walked_replies(record)]
          end
        end
        "%% A record's own reply in its form, or, from an owner, for a field that holds a place,\n" \
          "%% a walk that stopped at the name at index WalkedCount of the place's names: at a\n" \
          "%% link, or at an errno past its first name, with the qids of the names walked and the\n" \
          "%% link's; or held, for a record that holds, on a work entry. Record is valid in its\n" \
          "%% form; a cancel has no reply of its own.\n" +
          (clauses + ["reply_shape(_, _, _) ->\n    false."]).join(";\n") +
          "\n\n%% An error reply carries an errno of abi/errno.txt.\n" \
          "is_error({error, Errno}) ->\n    lists:member(Errno, ?ERRNOS);\nis_error(_) ->\n    false."
      end

      # One clause for each value of the boolean fields a reply field is
      # answered "when": the clause binds each to its atom and holds the reply
      # fields its values answer, and the checks on those fields alone.
      def own_replies(record, form)
        conditions = record.fetch(:reply_when).values.uniq
        [true, false].repeated_permutation(conditions.size).map do |values|
          bound = conditions.zip(values).to_h
          fields = reply_fields(record, form).select do |field, _|
            condition = record.fetch(:reply_when)[field]
            condition.nil? || bound.fetch(condition)
          end
          own_reply(record, form, fields, bound)
        end
      end

      def own_reply(record, form, fields, bound)
        answered = fields.map(&:first)
        checks = record.fetch(:checks).select { |item| answered.include?(item.dig(:reply, :field)) }
        counted = record.fetch(:places).first if form == 'owner' && fields.any? { |_, kind| kind == Records::QIDS_KIND }
        read_request = checks.map { |item| item.dig(:request, :field) } + [counted].compact
        request_names = fields(record, form).map do |field, _|
          next bound.fetch(field).to_s if bound.key?(field)

          read_request.include?(field) ? variable(field) : '_'
        end
        reply_variable = lambda do |field|
          base = variable(field)
          record.fetch(:fields).any? { |name, _| variable(name) == base } ? "Reply#{base}" : base
        end
        shape = fields.empty? ? 'ok' : "{#{(['ok'] + fields.map { |field, _| reply_variable.call(field) }).join(', ')}}"
        tests = fields.map { |field, kind| "#{check(kind, form)}(#{reply_variable.call(field)})" } +
                qids_counts(fields, form, counted, reply_variable) +
                checks.map do |item|
                  "#{measure(item.fetch(:reply), reply_variable.call(item.dig(:reply, :field)))} =< " \
                    "#{measure(item.fetch(:request), variable(item.dig(:request, :field)))}"
                end
        "reply_shape(#{form}, #{pattern(record.fetch(:name), ['_'] + request_names)}, #{shape}) ->\n    #{conjunction(tests)}"
      end

      # A reply's qids to a record with a place, Place: one for each of its
      # names, or the start's alone when it names none; in the caller's form, the opened node's alone, since a path may cross links
      # and owners (docs/design-file-requests.md#the-file-record).
      def qids_counts(fields, form, place, reply_variable)
        return [] unless place || form == 'caller'

        fields.select { |_, kind| kind == Records::QIDS_KIND }.map do |field, _|
          next "length(#{reply_variable.call(field)}) =:= 1" if form == 'caller'

          "length(#{reply_variable.call(field)}) =:= max(1, length(element(3, #{variable(place)})))"
        end
      end

      # A walk stops where one of Records::WALKED_STOPS allows, short of the
      # place's names (docs/design-file-requests.md#the-records-binary-form).
      def walked_replies(record)
        stops = Records::WALKED_STOPS.map { |stop| walked_stop(stop) }.join("\n                 orelse ")
        record.fetch(:places).map do |place|
          names = fields(record, 'owner').map { |field, _| field == place ? '{_, _, Names, Link}' : '_' }
          "reply_shape(owner, #{pattern(record.fetch(:name), ['_'] + names)}, {walked, #{place}, WalkedCount, Met, Qids}) ->\n" \
            "    is_integer(WalkedCount) andalso WalkedCount < length(Names)\n" \
            "        andalso #{check(Records::QIDS_KIND)}(Qids)\n" \
            "        andalso (#{stops})"
        end
      end

      def walked_stop(stop)
        met = stop.met == :link ? 'Met =:= link' : 'is_error({error, Met})'
        follows = "(Link =:= #{Records::LINK_CASES.first} orelse WalkedCount + 1 < length(Names))" if stop.last_follows
        "(#{[met, "WalkedCount >= #{stop.min_count}", "length(Qids) =:= WalkedCount + #{stop.qids_extra}", follows]
              .compact.join(' andalso ')})"
      end

      # held, for a record that holds: only on a work entry, since one on a
      # wait entry is handed to its keeper (docs/design-file-requests.md#admission).
      def held_reply(record)
        return [] unless record.fetch(:holds)

        names = fields(record, 'owner').map { '_' }
        ["reply_shape(owner, #{pattern(record.fetch(:name), ['{work, _, _}'] + names)}, held) ->\n    true"]
      end

      # What each record changes, as the table marks it; writes/1 refuses a
      # record that changes anything on a read-only grant.
      def marks
        clauses = records('owner').map do |record|
          changes = record.fetch(:changes)
          read = changes.filter_map { |item| item[:when]&.fetch(:field) }
          names = fields(record, 'owner').map { |field, _| read.include?(field) ? variable(field) : '_' }
          body = changes.map { |item| item[:when] ? "[#{item.fetch(:what)} || #{condition(item[:when])}]" : "[#{item.fetch(:what)}]" }
          "changes(#{pattern(record.fetch(:name), ['_'] + names)}) ->\n    " +
            (body.empty? ? '[]' : body.join("\n        ++ "))
        end
        "%% What Record changes: bytes, size, names or attrs (docs/design-file-requests.md#the-file-record).\n" \
          "%% Record must have passed decode(owner, Record).\n" \
          "-spec changes(tuple()) -> [bytes | size | names | attrs].\n" + clauses.join(";\n") + '.'
      end

      # The pool each record takes its entry from, as its "waits" line says;
      # the sender reads it before the record has a tag.
      def pools
        clauses = records('owner').select { |record| record.fetch(:waits) }.map do |record|
          names = fields(record, 'owner').map { |field, _| field == record.fetch(:waits) ? 'true' : '_' }
          "pool(#{pattern(record.fetch(:name), ['_'] + names)}) ->\n    wait"
        end
        "%% The pool Record takes its entry from (docs/design-file-requests.md#admission): wait\n" \
          "%% for a record that may wait and whose flag asks, work for every other. Record has a\n" \
          "%% record's shape; its tag is not read.\n" \
          "-spec pool(tuple()) -> work | wait.\n" + (clauses + ["pool(_) ->\n    work."]).join(";\n")
      end

      def condition(rule)
        case rule
        in { test: 'true', field: } then "#{variable(field)} =:= true"
        in { test: 'is', field:, atoms: } then atoms.map { |atom| "#{variable(field)} =:= #{atom}" }.join(' orelse ')
        in { test: 'key', field:, atoms: [atom] } then "is_map_key(#{atom}, #{variable(field)})"
        in { test: 'member', field:, atoms: [atom] } then "lists:member(#{atom}, #{variable(field)})"
        end
      end

      def catalog
        "%% The records of the table.\n-spec operations() -> [atom()].\noperations() ->\n    " \
          "[#{wrap(@records.map { |record| record.fetch(:name) }, 5)}]."
      end

      # Each top-level flags type a record names, between the mask a tree or a
      # 9P2000.L peer gives and the list of names the term holds, in the order of
      # their bits.
      def flag_conversions
        types = @kinds.values.select { |kind| kind.fetch(:form) == 'flags' }
        names = types.map do |kind|
          "flag_names(#{kind.fetch(:type)}, Mask) ->\n    [Flag || {Flag, Bit} <- [#{wrap(pairs(kind), 30)}],\n" \
            "            Mask band Bit =/= 0]"
        end
        masks = types.map do |kind|
          "flag_mask(#{kind.fetch(:type)}, Flags) ->\n    mask(Flags, [#{wrap(pairs(kind), 17)}])"
        end
        "%% A mask of a top-level flags type as the list of its flags' names, in the order of their\n" \
          "%% bits; a bit the type does not have is not in the list.\n" \
          "-spec flag_names(atom(), non_neg_integer()) -> [atom()].\n#{names.join(";\n")}.\n\n" \
          "%% The mask of a list of a top-level flags type's names; the list has passed its check.\n" \
          "-spec flag_mask(atom(), [atom()]) -> non_neg_integer().\n#{masks.join(";\n")}.\n\n" \
          "mask([Flag | Flags], Bits) ->\n    flag(Flag, Bits) bor mask(Flags, Bits);\nmask([], _) ->\n    0.\n\n" \
          "flag(Flag, [{Flag, Bit} | _]) ->\n    Bit;\nflag(Flag, [_ | Rest]) ->\n    flag(Flag, Rest)."
      end

      def pairs(kind) = kind.fetch(:masks).map { |flag, mask| "{#{flag}, 16##{mask.to_s(16)}}" }

      def kind_checks
        # A check by shift keeps a small integer's check inline in the JIT, where a
        # comparison with u64's maximum, a bignum, calls the emulator's general compare.
        bases = Protocols::INTEGER_BITS.select { |base, _| uses_base?(base) }
                                       .map { |base, bits| "is_#{base}(Value) ->\n    is_integer(Value) andalso Value bsr #{bits} =:= 0." }
        bodies = @kinds.flat_map do |name, kind|
          @dependent.include?(name) ? Records::FORMS.map { |form| kind_body(name, kind, form) } : [kind_body(name, kind, nil)]
        end
        "%% The field kinds of the table. A uN is an integer with no bit set at or above bit N,\n" \
          "%% so shifting it right by N leaves 0; a negative one leaves -1. A kind with a case\n" \
          "%% or a named value of one form, or holding such a kind, has a check for each form.\n" +
          (bases + bodies).join("\n\n")
      end

      # is_u32 checks every tag's generation; the others where a kind names them.
      def uses_base?(base)
        return true if base == 'u32'

        @kinds.values.any? do |kind|
          kind[:base] == base || kind[:element] == base || kind.fetch(:elements, []).include?(base) ||
            kind.fetch(:fields, []).any? { |_, item| item == base } ||
            kind.fetch(:cases, []).any? { |item| item.fetch(:fields).include?(base) }
        end || @records.any? { |record| (record.fetch(:fields) + record.fetch(:reply)).any? { |_, item| item == base } }
      end

      # form: caller or owner for a kind that has a check for each, else nil.
      def kind_body(name, kind, form)
        head = check(name, form)
        case kind.fetch(:form)
        when 'integer' then "#{head}(Value) ->\n    #{integer_test(kind, form)}."
        when 'text' then "#{head}(Value) ->\n    #{conjunction(text_tests(kind))}."
        when 'flags' then flags_check(head, kind)
        when 'tuple' then tuple_check(head, kind, form)
        when 'list' then list_check(name, head, kind, form)
        when 'map' then map_check(head, kind, form)
        when 'union' then union_check(head, kind, form)
        end
      end

      # A set of flags of a top-level flags type: a list of its flag names, each at most once.
      def flags_check(head, kind)
        "#{head}(Value) ->\n    is_flag_set(Value, [#{wrap(kind.fetch(:flags), 20)}])."
      end

      # The kinds with a case or a named value of one form, and those that hold one.
      def dependent_kinds
        marked = @kinds.select do |_, kind|
          kind.fetch(:cases, []).any? { |item| item[:mark] } || kind.fetch(:named, []).any? { |item| item[:mark] }
        end.keys
        loop do
          more = @kinds.select { |name, kind| !marked.include?(name) && (children(kind) & marked).any? }.keys
          return marked.freeze if more.empty?

          marked += more
        end
      end

      def children(kind)
        [*kind.fetch(:elements, []), kind[:element], *kind.fetch(:fields, []).map(&:last),
         *kind.fetch(:cases, []).flat_map { |item| item.fetch(:fields) }].compact
      end

      # A packed list also gets packed_NAME/1, the bytes its entries take as
      # 9P2000.L packs them: the fixed bytes of each and its closing text's.
      def list_check(name, head, kind, form)
        text = "#{head}(Value) ->\n    is_list_of(fun #{check(kind.fetch(:element), form)}/1, Value, #{literal(kind.fetch(:max))})."
        return text unless kind[:packed]

        arity = @kinds.fetch(kind.fetch(:element)).fetch(:elements).size
        elements = (['_'] * (arity - 1) + ['Name']).join(', ')
        text + "\n\n%% #{name} as 9P2000.L packs them: #{literal(kind[:packed])} bytes for each, and its text's.\n" \
               "packed_#{name}(Entries) ->\n    packed_#{name}(Entries, 0).\n\n" \
               "packed_#{name}([{#{elements}} | Entries], Sum) ->\n" \
               "    packed_#{name}(Entries, Sum + #{literal(kind[:packed])} + byte_size(Name));\n" \
               "packed_#{name}([], Sum) ->\n    Sum."
      end

      def integer_test(kind, form)
        named = kind.fetch(:named, []).select { |item| in_form?(item.fetch(:mark), form) }
        test = range_test(kind)
        return test if named.empty?

        "(#{test}) orelse " + named.map { |item| "Value =:= #{item.fetch(:name)}" }.join(' orelse ')
      end

      def range_test(kind)
        return "is_integer(Value) andalso Value >= -16#8000000000000000 andalso Value =< 16#7fffffffffffffff" if kind.fetch(:base) == Records::SIGNED

        base = "is_#{kind.fetch(:base)}(Value)"
        if kind[:values] then kind[:values].map { |value| "Value =:= #{literal(value)}" }.join(' orelse ')
        elsif kind[:min] then "#{base} andalso Value >= #{literal(kind[:min])} andalso Value =< #{literal(kind[:max])}"
        elsif kind[:max] then "#{base} andalso Value =< #{literal(kind[:max])}"
        else base
        end
      end

      def text_tests(kind)
        refusals = kind.fetch(:refuse).map { |item| REFUSALS.fetch(item) }
        searched = refusals.filter_map { |form, text| text if form == :search }
        tests = ['is_binary(Value)', "byte_size(Value) =< #{literal(kind.fetch(:max))}"] +
                refusals.filter_map { |form, text| text if form == :test }
        tests << "binary:match(Value, [#{searched.join(', ')}]) =:= nomatch" unless searched.empty?
        tests << 'is_utf8(Value)' if kind.fetch(:utf8)
        tests
      end

      # A named value stands for the whole tuple that holds it, so the tuple's
      # other members are 0: {0, now} is a time set to the clock, and {5, now} is
      # refused as its bytes are (docs/design-file-requests.md#the-records-binary-form).
      def tuple_check(head, kind, form)
        members = kind.fetch(:elements).each_with_index.map { |element, index| [element, "E#{index + 1}"] }
        tests = members.map { |element, item| "#{check(element, form)}(#{item})" } +
                members.filter_map { |element, item| named_test(element, item, members, form) }
        "#{head}({#{members.map(&:last).join(', ')}}) ->\n    #{conjunction(tests)};\n#{head}(_) ->\n    false."
      end

      def named_test(element, item, members, form)
        named = @kinds.fetch(element, {}).fetch(:named, []).select { |value| in_form?(value.fetch(:mark), form) }
        return if named.empty?

        others = members.reject { |_, other| other == item }.map { |_, other| "#{other} =:= 0" }
        "(#{named.map { |value| "#{item} =/= #{value.fetch(:name)}" }.join(' andalso ')} orelse #{others.join(' andalso ')})"
      end

      # Every required key matched, each optional key checked where present,
      # and no other key: the map's size is the keys it holds of the table's.
      def map_check(head, kind, form)
        optional = kind.fetch(:optional)
        required = kind.fetch(:fields).reject { |field, _| optional.include?(field) }
        keys = required.map { |field, _| "#{field} := #{variable(field)}" }
                       .each_slice(4).map { |line| line.join(', ') }.join(",\n#{' ' * (head.size + 3)}")
        size = if optional.empty?
                 "map_size(Value) =:= #{required.size}"
               else
                 "map_size(Value) =:= #{required.empty? ? '' : "#{required.size} + "}length([Key || Key <- [#{optional.join(', ')}], is_map_key(Key, Value)])"
               end
        tests = [size] + required.map { |field, item| "#{check(item, form)}(#{variable(field)})" } +
                kind.fetch(:fields).select { |field, _| optional.include?(field) }
                    .map { |field, item| "optional(#{field}, fun #{check(item, form)}/1, Value)" }
        "#{head}(\#{#{keys}} = Value) ->\n    #{conjunction(tests)};\n#{head}(_) ->\n    false."
      end

      def union_check(head, kind, form)
        clauses = kind.fetch(:cases).select { |item| in_form?(item[:mark], form) }.map do |item|
          atom = item.fetch(:atoms).first
          fields = item.fetch(:fields)
          next "#{head}(#{atom}) ->\n    true" if fields.empty?

          elements = fields.each_index.map { |index| "E#{index + 1}" }
          "#{head}({#{([atom] + elements).join(', ')}}) ->\n    " +
            conjunction(fields.zip(elements).map { |field, item_name| "#{check(field, form)}(#{item_name})" })
        end
        (clauses + ["#{head}(_) ->\n    false."]).join(";\n")
      end

      def helpers
        lists = @kinds.values.any? { |kind| kind.fetch(:form) == 'list' }
        maps = @kinds.values.any? { |kind| kind.fetch(:form) == 'map' && !kind.fetch(:optional).empty? }
        utf8 = @kinds.values.any? { |kind| kind[:utf8] }
        flags = @kinds.values.any? { |kind| kind.fetch(:form) == 'flags' }
        [lists ? "%% Walks at most Left elements of a proper list, and refuses any other term.\n" \
                 "is_list_of(_, [], _) ->\n    true;\n" \
                 "is_list_of(Check, [Head | Tail], Left) when Left > 0 ->\n" \
                 "    Check(Head) andalso is_list_of(Check, Tail, Left - 1);\n" \
                 "is_list_of(_, _, _) ->\n    false." : nil,
         maps ? "%% An optional key holds a value of its kind where Map has it.\n" \
                "optional(Key, Check, Map) ->\n    case Map of\n        \#{Key := Value} -> Check(Value);\n" \
                "        \#{} -> true\n    end." : nil,
         utf8 ? "%% UTF-8 as the binary syntax matches it: no overlong form, surrogate or code point\n" \
                "%% past 16#10ffff.\nis_utf8(<<_/utf8, Rest/binary>>) ->\n    is_utf8(Rest);\n" \
                "is_utf8(<<>>) ->\n    true;\nis_utf8(_) ->\n    false." : nil,
         flags ? "%% A proper list of distinct flags of Left, each taken out of Left as it is met.\n" \
                 "is_flag_set([], _) ->\n    true;\n" \
                 "is_flag_set([Flag | Flags], Left) when is_atom(Flag) ->\n" \
                 "    lists:member(Flag, Left) andalso is_flag_set(Flags, without(Flag, Left));\n" \
                 "is_flag_set(_, _) ->\n    false.\n\n" \
                 "without(Flag, [Flag | Rest]) ->\n    Rest;\nwithout(Flag, [Other | Rest]) ->\n    [Other | without(Flag, Rest)]." : nil].compact.join("\n\n")
      end

      # The check of kind: a top-level flags type @NAME's is is_NAME, and a kind with
      # a check for each form has is_KIND_FORM.
      def check(kind, form = nil)
        name = kind.delete_prefix('@')
        return "is_#{name}" unless @dependent.include?(kind)
        raise ArgumentError, "kind #{kind} needs a form" unless form

        "is_#{name}_#{form}"
      end

      def measure(item, variable)
        case item.fetch(:measure)
        when 'value' then variable
        when 'bytes' then "byte_size(#{variable})"
        when 'length' then "length(#{variable})"
        when 'packed' then "packed_#{item.fetch(:kind)}(#{variable})"
        end
      end

      def pattern(name, variables) = "{#{([name] + variables).join(', ')}}"

      def conjunction(tests) = tests.empty? ? 'true' : tests.join("\n        andalso ")

      def variable(field) = field.split('_').map(&:capitalize).join

      # Two fields that would share a variable would make a pattern require
      # them equal, and Tag is the record's own.
      def distinct_variables!(record)
        names = ['Tag'] + record.fetch(:fields).map { |field, _| variable(field) }
        replies = record.fetch(:reply).map { |field, _| variable(field) }
        return if names.uniq.size == names.size && replies.uniq.size == replies.size

        raise SchemaError, "record #{record.fetch(:name)} has fields that share an Erlang variable"
      end

      def macro(number) = number.fetch(:constant).upcase

      def literal(number)
        number.fetch(:constant) ? "?#{macro(number)}" : number.fetch(:value).to_s
      end

      # Joins items with ", " into lines of at most 92 columns after indent.
      def wrap(items, indent)
        lines = items.each_with_object([]) do |item, result|
          if result.empty? || result.last.size + item.size + 2 > 92 - indent
            result << item.dup
          else
            result.last << ', ' << item
          end
        end
        lines.join(",\n" + ' ' * indent)
      end
    end
  end
end
