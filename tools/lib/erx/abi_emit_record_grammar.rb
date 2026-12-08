# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'abi_model'
require_relative 'abi_protocol'
require_relative 'abi_emit_erlang'

module Erx
  module ABI
    # Emits the Erlang grammar of a record protocol (abi/protocols/file.txt):
    # decode/1 of a record, decode_reply/2 of its reply, changes/1 and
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
      end

      def emit
        [ErlangEmitter::NOTICE.chomp, header, exports, macros, decoding, requests, tags, replies,
         marks, pools, catalog, kind_checks, helpers].join("\n\n") + "\n"
      end

      private

      def header
        <<~ERLANG.chomp
          %% The #{@protocol.fetch(:name)} records' term grammar (docs/design-file-requests.md#the-file-record),
          %% from "protocol #{@protocol.fetch(:name)}" in #{@protocol.fetch(:source)}, which documents a record's
          %% and a reply's shape. decode/1 checks a record an owner takes and decode_reply/2 the
          %% reply its sender takes. Every check is total: a term of any other shape is refused,
          %% never raised on, no atom is made and no list is walked past its declared maximum.

          -module(#{@protocol.fetch(:module)}).
        ERLANG
      end

      def exports
        "-export([decode/1, decode_reply/2, changes/1, writes/1, pool/1, is_name/1, operations/0])."
      end

      # Every limit the table names becomes a macro of the same name.
      def macros
        numbers = @kinds.values.flat_map { |kind| [kind[:max], kind[:min], kind[:packed], *kind.fetch(:values, [])] } +
                  [@protocol.fetch(:records_limit)]
        defines = numbers.compact.select { |number| number.fetch(:constant) }.uniq
                         .sort_by { |number| number.fetch(:constant) }
                         .map { |number| "-define(#{macro(number)}, #{number.fetch(:value)})." }
        (defines + ["-define(ERRNOS, [#{wrap(@protocol.fetch(:errors), 16)}])."]).join("\n")
      end

      def decoding
        <<~ERLANG.chomp
          %% {ok, Record} for a record of the table, {error, einval} for any other term.
          -spec decode(term()) -> {ok, tuple()} | {error, einval}.
          decode(Record) ->
              case valid(Record) of
                  true -> {ok, Record};
                  false -> {error, einval}
              end.

          %% {ok, Reply} for an error reply whatever Record is, since it states only the owner's
          %% refusal, and for a reply of Record's operation, held to Record by its checks, when
          %% Record is valid; {error, eio} for every other pair. It never raises.
          -spec decode_reply(term(), term()) -> {ok, term()} | {error, eio}.
          decode_reply(Record, Reply) ->
              case is_error(Reply) orelse (valid(Record) andalso reply_shape(Record, Reply)) of
                  true -> {ok, Reply};
                  false -> {error, eio}
              end.

          %% Whether a read-only grant refuses Record before it runs: a record that changes
          %% anything, or any term that is no record, which decode/1 refuses anyway. It never
          %% raises.
          -spec writes(term()) -> boolean().
          writes(Record) ->
              not valid(Record) orelse changes(Record) =/= [].
        ERLANG
      end

      # Each record's fields in the table's order, after its tag: on the work
      # pool, or on the wait pool where the record may wait and its flag asks.
      def requests
        clauses = @records.map do |record|
          fields = record.fetch(:fields)
          tests = [tag_test(record)] + fields.map { |field, kind| "#{check(kind)}(#{variable(field)})" }
          "valid(#{pattern(record.fetch(:name), ['Tag'] + fields.map { |field, _| variable(field) })}) ->\n    " +
            conjunction(tests)
        end
        "%% Each record, field by field in the table's order.\n" + (clauses + ["valid(_) ->\n    false."]).join(";\n")
      end

      def tag_test(record)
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
        ERLANG
      end

      # A reply clause for each record's own reply, held to the record by its
      # checks, and one for each place field's stopped walk.
      def replies
        clauses = @records.reject { |record| record.fetch(:cancels) }
                          .flat_map { |record| [*own_replies(record), *held_reply(record), *walked_replies(record)] }
        "%% A record's own reply, or for a field that holds a place, a walk that stopped at the\n" \
          "%% name at index WalkedCount of the place's names: at a link, or at an errno past its\n" \
          "%% first name, with the qids of the names walked and the link's; or held, for a\n" \
          "%% record that holds, on a work entry. Record is valid; a cancel has no reply of its own.\n" +
          (clauses + ["reply_shape(_, _) ->\n    false."]).join(";\n") +
          "\n\n%% An error reply carries an errno of abi/errno.txt.\n" \
          "is_error({error, Errno}) ->\n    lists:member(Errno, ?ERRNOS);\nis_error(_) ->\n    false."
      end

      # One clause for each value of the boolean fields a reply field is
      # answered "when": the clause binds each to its atom and holds the reply
      # fields its values answer, and the checks on those fields alone.
      def own_replies(record)
        conditions = record.fetch(:reply_when).values.uniq
        [true, false].repeated_permutation(conditions.size).map do |values|
          bound = conditions.zip(values).to_h
          fields = record.fetch(:reply).select do |field, _|
            condition = record.fetch(:reply_when)[field]
            condition.nil? || bound.fetch(condition)
          end
          own_reply(record, fields, bound)
        end
      end

      def own_reply(record, fields, bound)
        answered = fields.map(&:first)
        checks = record.fetch(:checks).select { |item| answered.include?(item.dig(:reply, :field)) }
        counted = record.fetch(:places).first if fields.any? { |_, kind| kind == Records::QIDS_KIND }
        read_request = checks.map { |item| item.dig(:request, :field) } + [counted].compact
        request_names = record.fetch(:fields).map do |field, _|
          next bound.fetch(field).to_s if bound.key?(field)

          read_request.include?(field) ? variable(field) : '_'
        end
        reply_variable = lambda do |field|
          base = variable(field)
          record.fetch(:fields).any? { |name, _| variable(name) == base } ? "Reply#{base}" : base
        end
        shape = fields.empty? ? 'ok' : "{#{(['ok'] + fields.map { |field, _| reply_variable.call(field) }).join(', ')}}"
        tests = fields.map { |field, kind| "#{check(kind)}(#{reply_variable.call(field)})" } +
                qids_counts(fields, counted, reply_variable) +
                checks.map do |item|
                  "#{measure(item.fetch(:reply), reply_variable.call(item.dig(:reply, :field)))} =< " \
                    "#{measure(item.fetch(:request), variable(item.dig(:request, :field)))}"
                end
        "reply_shape(#{pattern(record.fetch(:name), ['_'] + request_names)}, #{shape}) ->\n    #{conjunction(tests)}"
      end

      # A reply's qids to a record with a place, Place: one for each of its
      # names, or the start's alone when it names none.
      def qids_counts(fields, place, reply_variable)
        return [] unless place

        fields.select { |_, kind| kind == Records::QIDS_KIND }.map do |field, _|
          "length(#{reply_variable.call(field)}) =:= max(1, length(element(3, #{variable(place)})))"
        end
      end

      def walked_replies(record)
        record.fetch(:places).map do |place|
          names = record.fetch(:fields).map { |field, _| field == place ? variable(field) : '_' }
          "reply_shape(#{pattern(record.fetch(:name), ['_'] + names)}, {walked, #{place}, WalkedCount, Met, Qids}) ->\n" \
            "    is_integer(WalkedCount) andalso WalkedCount < length(element(3, #{variable(place)}))\n" \
            "        andalso #{check(Records::QIDS_KIND)}(Qids)\n" \
            "        andalso ((Met =:= link andalso WalkedCount >= 0 andalso length(Qids) =:= WalkedCount + 1)\n" \
            "                 orelse (WalkedCount >= 1 andalso is_error({error, Met}) andalso length(Qids) =:= WalkedCount))"
        end
      end

      # held, for a record that holds: only on a work entry, since one on a
      # wait entry is handed to its keeper (docs/design-file-requests.md#admission).
      def held_reply(record)
        return [] unless record.fetch(:holds)

        names = record.fetch(:fields).map { '_' }
        ["reply_shape(#{pattern(record.fetch(:name), ['{work, _, _}'] + names)}, held) ->\n    true"]
      end

      # What each record changes, as the table marks it; writes/1 refuses a
      # record that changes anything on a read-only grant.
      def marks
        clauses = @records.map do |record|
          changes = record.fetch(:changes)
          read = changes.filter_map { |item| item[:when]&.fetch(:field) }
          names = record.fetch(:fields).map { |field, _| read.include?(field) ? variable(field) : '_' }
          body = changes.map { |item| item[:when] ? "[#{item.fetch(:what)} || #{condition(item[:when])}]" : "[#{item.fetch(:what)}]" }
          "changes(#{pattern(record.fetch(:name), ['_'] + names)}) ->\n    " +
            (body.empty? ? '[]' : body.join("\n        ++ "))
        end
        "%% What Record changes: bytes, size, names or attrs (docs/design-file-requests.md#the-file-record).\n" \
          "%% Record must have passed decode/1.\n" \
          "-spec changes(tuple()) -> [bytes | size | names | attrs].\n" + clauses.join(";\n") + '.'
      end

      # The pool each record takes its entry from, as its "waits" line says;
      # the sender reads it before the record has a tag.
      def pools
        clauses = @records.select { |record| record.fetch(:waits) }.map do |record|
          names = record.fetch(:fields).map { |field, _| field == record.fetch(:waits) ? 'true' : '_' }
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

      def kind_checks
        # A check by shift keeps a small integer's check inline in the JIT, where a
        # comparison with u64's maximum, a bignum, calls the emulator's general compare.
        bases = Protocols::INTEGER_BITS.select { |base, _| uses_base?(base) }
                                       .map { |base, bits| "is_#{base}(Value) ->\n    is_integer(Value) andalso Value bsr #{bits} =:= 0." }
        "%% The field kinds of the table. A uN is an integer with no bit set at or above bit N,\n" \
          "%% so shifting it right by N leaves 0; a negative one leaves -1.\n" + (bases + @kinds.map { |name, kind| kind_body(name, kind) }).join("\n\n")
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

      def kind_body(name, kind)
        case kind.fetch(:form)
        when 'integer' then "is_#{name}(Value) ->\n    #{integer_test(kind)}."
        when 'text' then "is_#{name}(Value) ->\n    #{conjunction(text_tests(kind))}."
        when 'tuple' then tuple_check(name, kind)
        when 'list' then list_check(name, kind)
        when 'map' then map_check(name, kind)
        when 'union' then union_check(name, kind)
        end
      end

# A packed list also gets packed_NAME/1, the bytes its entries take as
# 9P2000.L packs them: the fixed bytes of each and its closing text's.
def list_check(name, kind)
  text = "is_#{name}(Value) ->\n    is_list_of(fun #{check(kind.fetch(:element))}/1, Value, #{literal(kind.fetch(:max))})."
  return text unless kind[:packed]

  arity = @kinds.fetch(kind.fetch(:element)).fetch(:elements).size
  elements = (['_'] * (arity - 1) + ['Name']).join(', ')
  text + "\n\n%% #{name} as 9P2000.L packs them: #{literal(kind[:packed])} bytes for each, and its text's.\n" \
         "packed_#{name}(Entries) ->\n    packed_#{name}(Entries, 0).\n\n" \
         "packed_#{name}([{#{elements}} | Entries], Sum) ->\n" \
         "    packed_#{name}(Entries, Sum + #{literal(kind[:packed])} + byte_size(Name));\n" \
         "packed_#{name}([], Sum) ->\n    Sum."
end

def integer_test(kind)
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

      def tuple_check(name, kind)
        elements = kind.fetch(:elements).each_index.map { |index| "E#{index + 1}" }
        "is_#{name}({#{elements.join(', ')}}) ->\n    " +
          conjunction(kind.fetch(:elements).zip(elements).map { |element, item| "#{check(element)}(#{item})" }) +
          ";\nis_#{name}(_) ->\n    false."
      end

      # Every required key matched, each optional key checked where present,
      # and no other key: the map's size is the keys it holds of the table's.
      def map_check(name, kind)
        optional = kind.fetch(:optional)
        required = kind.fetch(:fields).reject { |field, _| optional.include?(field) }
        keys = required.map { |field, _| "#{field} := #{variable(field)}" }
                       .each_slice(4).map { |line| line.join(', ') }.join(",\n#{' ' * (name.size + 6)}")
        size = if optional.empty?
                 "map_size(Value) =:= #{required.size}"
               else
                 "map_size(Value) =:= #{required.empty? ? '' : "#{required.size} + "}length([Key || Key <- [#{optional.join(', ')}], is_map_key(Key, Value)])"
               end
        tests = [size] + required.map { |field, item| "#{check(item)}(#{variable(field)})" } +
                kind.fetch(:fields).select { |field, _| optional.include?(field) }
                    .map { |field, item| "optional(#{field}, fun #{check(item)}/1, Value)" }
        "is_#{name}(\#{#{keys}} = Value) ->\n    #{conjunction(tests)};\nis_#{name}(_) ->\n    false."
      end

      def union_check(name, kind)
        clauses = kind.fetch(:cases).map do |item|
          atom = item.fetch(:atoms).first
          fields = item.fetch(:fields)
          next "is_#{name}(#{atom}) ->\n    true" if fields.empty?

          elements = fields.each_index.map { |index| "E#{index + 1}" }
          "is_#{name}({#{([atom] + elements).join(', ')}}) ->\n    " +
            conjunction(fields.zip(elements).map { |field, item_name| "#{check(field)}(#{item_name})" })
        end
        (clauses + ["is_#{name}(_) ->\n    false."]).join(";\n")
      end

      def helpers
        lists = @kinds.values.any? { |kind| kind.fetch(:form) == 'list' }
        maps = @kinds.values.any? { |kind| kind.fetch(:form) == 'map' && !kind.fetch(:optional).empty? }
        utf8 = @kinds.values.any? { |kind| kind[:utf8] }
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
                "is_utf8(<<>>) ->\n    true;\nis_utf8(_) ->\n    false." : nil].compact.join("\n\n")
      end

      def check(kind) = "is_#{kind}"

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
