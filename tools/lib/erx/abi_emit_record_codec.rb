# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'abi_emit_erlang'
require_relative 'abi_record_layout'

module Erx
  module ABI
    # Emits erx_file_record, the Erlang codec of the record's binary form
    # (docs/design-file-requests.md#the-records-binary-form): decode/3 and
    # decode_reply/3 from bytes to the terms abi/protocols/file.txt declares,
    # encode/2 and encode_reply/3 back. Each operation's layout, from
    # RecordLayout, is a table of nodes the module's one walk reads and
    # writes. The codec refuses only what cannot become a term or is not the
    # one encoding: it encodes every term it builds and compares the bytes,
    # so a padding byte, a byte of a member the form lacks, or the room a
    # smaller case leaves that is not zero is refused by construction; every
    # other rule is erx_file_grammar's, which it calls on each term.
    class RecordCodecEmitter
      OUTPUT = 'otp/erts/preloaded/src/%s.erl'

      def self.outputs(schema)
        schema.protocols.select { |protocol| protocol.key?(:records) }.to_h do |protocol|
          emitter = new(protocol)
          [format(OUTPUT, emitter.module_name), emitter.emit]
        end.freeze
      end

      def initialize(protocol)
        @protocol = protocol
        @layout = RecordLayout.of(protocol)
      end

      def module_name = "#{@protocol.fetch(:name)}_record"
      def grammar = @protocol.fetch(:module)

      def emit
        [ErlangEmitter::NOTICE.chomp, header, tables, WALK.gsub('GRAMMAR', grammar)].join("\n\n") + "\n"
      end

      private

      def header
        statuses = @protocol.fetch(:statuses)
        <<~ERLANG.chomp
          %% The binary form of #{@protocol.fetch(:name)}'s records and replies (docs/design-file-requests.md#the-records-binary-form),
          %% generated from #{@protocol.fetch(:source)}. A record's bytes are its head, exactly its operation's
          %% size, and its tail, exactly the sum of the head's sizes; a reply's are its head and tail
          %% alike. The tag is the carrier's, never the bytes'.
          -module(#{module_name}).
          -export([decode/3, encode/2, decode_reply/3, encode_reply/3, version/0]).

          -define(VERSION, #{@layout.fetch(:version)}).
          -define(WAIT, #{statuses.fetch('wait')}).
          -define(HELD, #{statuses.fetch('held')}).
          -define(WALKED, #{statuses.fetch('walked')}).
          -define(WALKED_SIZE, #{@layout.fetch(:walked_size)}).
          -define(QIDS, #{term(qids_packed)}).
        ERLANG
      end

      def qids_packed
        @layout.fetch(:operations).each do |operation|
          operation.reply.each { |member| return member.node.element if member.node.is_a?(RecordLayout::List) && member.name == 'qids' }
        end
        raise ArgumentError, 'a record protocol answers qids'
      end

      def tables
        operations = @layout.fetch(:operations)
        [clauses('operation', operations.map { |op| [op.number.to_s, "{#{op.name}, #{op.size}, #{members(op.fields)}}"] }, 'throw(einval)'),
         clauses('number', operations.map { |op| [op.name, op.number.to_s] }, 'error(badarg)'),
         clauses('reply_layout', operations.map { |op| [op.name, "{#{op.reply_size}, #{members(op.reply)}}"] }, 'error(badarg)'),
         clauses('places', operations.map { |op| [op.name, "[#{op.places.join(', ')}]"] }, 'error(badarg)'),
         clauses('errno', @protocol.fetch(:errnos).map { |name, number| [number.to_s, name] }, 'throw(einval)'),
         clauses('errno_number', @protocol.fetch(:errnos).map { |name, number| [name, number.to_s] }, 'error(badarg)')].join("\n\n")
      end

      def clauses(name, rows, fallback)
        (rows.map { |head, body| "#{name}(#{head}) ->\n    #{body}" } + ["#{name}(_) ->\n    #{fallback}"]).join(";\n") + '.'
      end

      def members(list)
        "[#{list.map { |m| "{#{m.name}, #{m.mark || 'both'}, #{term(m.node)}, #{m.when_field || 'none'}}" }.join(', ')}]"
      end

      L = RecordLayout
      def term(node)
        case node
        in L::Int then "{int, #{node.offset}, #{node.width * 8}, #{node.signed}, [#{node.named.map { |v, a, _| "{#{v}, #{a}}" }.join(', ')}]}"
        in L::Bool then "{bool, #{node.offset}}"
        in L::Atoms then "{atoms, #{node.offset}, [#{node.cases.map { |n, a, _| "{#{n}, #{a}}" }.join(', ')}]}"
        in L::Flags then "{flags, #{node.offset}, #{node.width * 8}, [#{node.bits.map { |n, m| "{#{n}, #{m}}" }.join(', ')}]}"
        in L::Union then "{union, #{node.offset}, [#{node.cases.map { |n, a, _, nodes| "{#{n}, #{a}, [#{nodes.map { |x| term(x) }.join(', ')}]}" }.join(', ')}]}"
        in L::Tuple then "{tuple, [#{node.members.map { |x| term(x) }.join(', ')}]}"
        in L::Map then "{map, #{node.mask_offset || 'none'}, [#{node.fields.map { |k, b, x| "{#{k}, #{b.nil? ? 'required' : b}, #{term(x)}}" }.join(', ')}]}"
        in L::Text then "{text, #{node.offset}}"
        in L::List then "{list, #{node.offset}, #{term(node.element)}}"
        in L::PackedInt then "{pint, #{node.width * 8}}"
        in L::PackedText then 'ptext'
        in L::PackedTuple then "{ptuple, [#{node.members.map { |x| term(x) }.join(', ')}]}"
        end
      end

      WALK = <<~'ERLANG'
        version() ->
            ?VERSION.

        %% {ok, Record} for a record's bytes in Form, its Tag the carrier's, or {error, einval}.
        -spec decode(caller | owner, term(), binary()) -> {ok, tuple()} | {error, einval}.
        decode(Form, Tag, Bytes) when is_binary(Bytes) ->
            try
                {Name, Size, Members} = case Bytes of
                                            <<Number:16/little, ?VERSION:16/little, _/binary>> -> operation(Number);
                                            _ -> throw(einval)
                                        end,
                {Head, Tail} = take(Size, Bytes),
                Values = case values([Node || {_, _, Node, _} <- present(Form, Members)], Head, Tail) of
                             {Taken, <<>>} -> Taken;
                             _ -> throw(einval)
                         end,
                Record = list_to_tuple([Name, Tag | Values]),
                encode(Form, Record) =:= Bytes orelse throw(einval),
                GRAMMAR:decode(Form, Record)
            catch
                throw:einval -> {error, einval}
            end.

        %% A record's bytes, its tag dropped: every byte that holds no value is zero.
        -spec encode(caller | owner, tuple()) -> binary().
        encode(Form, Record) ->
            [Name, _Tag | Values] = tuple_to_list(Record),
            Number = number(Name),
            {Name, Size, Members} = operation(Number),
            {Patches, Tail} = puts([Node || {_, _, Node, _} <- present(Form, Members)], Values),
            iolist_to_binary([assemble(Size, [{0, <<Number:16/little, ?VERSION:16/little>>} | Patches]), Tail]).

        %% {ok, Reply} for a reply's bytes to Record in Form, or {error, eio}.
        -spec decode_reply(caller | owner, tuple(), binary()) -> {ok, term()} | {error, eio}.
        decode_reply(Form, Record, Bytes) when is_binary(Bytes) ->
            try
                Reply = reply(Form, Record, Bytes),
                encode_reply(Form, Record, Reply) =:= Bytes orelse throw(einval),
                GRAMMAR:decode_reply(Form, Record, Reply)
            catch
                throw:einval -> {error, eio}
            end.

        %% A reply's bytes to Record in Form. An error names none of a record's fields,
        %% so it is also the reply to bytes that decoded to no record, none.
        -spec encode_reply(caller | owner, tuple(), term()) -> binary();
                          (caller | owner, none, {error, atom()}) -> binary().
        encode_reply(_Form, _Record, {error, Errno}) ->
            <<(errno_number(Errno)):32/little-signed, 0:32>>;
        encode_reply(_Form, _Record, held) ->
            <<?HELD:32/little-signed, 0:32>>;
        encode_reply(_Form, _Record, wait) ->
            <<?WAIT:32/little-signed, 0:32>>;
        encode_reply(_Form, Record, {walked, Field, Count, Met, Qids}) ->
            Index = index(Field, places(element(1, Record)), 0),
            MetNumber = case Met of link -> 0; _ -> errno_number(Met) end,
            Packed = packs(?QIDS, Qids),
            iolist_to_binary([assemble(?WALKED_SIZE, [{0, <<?WALKED:32/little-signed>>}, {8, <<Index, Count>>},
                                                      {12, <<MetNumber:32/little-signed>>},
                                                      {16, <<(iolist_size(Packed)):32/little>>}]), Packed]);
        encode_reply(Form, Record, Reply) ->
            Values = case Reply of ok -> []; _ -> tl(tuple_to_list(Reply)) end,
            {Size, Members} = reply_layout(element(1, Record)),
            {Patches, Tail} = puts([Node || {_, _, Node, _} <- answered(Form, Record, Members)], Values),
            iolist_to_binary([assemble(Size, Patches), Tail]).

        reply(Form, Record, <<0:32, 0:32, _/binary>> = Bytes) ->
            {Size, Members} = reply_layout(element(1, Record)),
            {Head, Tail} = take(Size, Bytes),
            case values([Node || {_, _, Node, _} <- answered(Form, Record, Members)], Head, Tail) of
                {[], <<>>} -> ok;
                {Values, <<>>} -> list_to_tuple([ok | Values]);
                _ -> throw(einval)
            end;
        reply(_Form, Record, <<?WALKED:32/little-signed, 0:32, Index, Count, _:16, Met:32/little-signed,
                                 Size:32/little, _:32, Packed/binary>>) ->
            Field = case lists:nthtail(min(Index, length(places(element(1, Record)))), places(element(1, Record))) of
                        [F | _] -> F;
                        [] -> throw(einval)
                    end,
            Size =:= byte_size(Packed) orelse throw(einval),
            Met > 0 orelse Met =:= 0 orelse throw(einval),
            {walked, Field, Count, case Met of 0 -> link; _ -> errno(Met) end, elements(?QIDS, Packed, [])};
        reply(_Form, _Record, <<?HELD:32/little-signed, 0:32>>) ->
            held;
        reply(_Form, _Record, <<?WAIT:32/little-signed, 0:32>>) ->
            wait;
        reply(_Form, _Record, <<Errno:32/little-signed, 0:32>>) when Errno > 0 ->
            {error, errno(Errno)};
        reply(_Form, _Record, _) ->
            throw(einval).

        %% The members of a form: those marked with it and those marked with neither.
        present(Form, Members) ->
            [Member || {_, Mark, _, _} = Member <- Members, Mark =:= both orelse Mark =:= Form].

        %% A reply's members in Form that Record answers: a field answered "when" a
        %% boolean request field only when that field is true.
        answered(Form, Record, Members) ->
            {_, _, RequestMembers} = operation(number(element(1, Record))),
            Request = lists:zip([Name || {Name, _, _, _} <- present(Form, RequestMembers)],
                                tl(tl(tuple_to_list(Record)))),
            [Member || {_, _, _, When} = Member <- present(Form, Members),
                       When =:= none orelse proplists:get_value(When, Request) =:= true].

        index(Field, [Field | _], Index) -> Index;
        index(Field, [_ | Rest], Index) -> index(Field, Rest, Index + 1).

        take(Size, Bytes) ->
            case Bytes of
                <<Taken:Size/binary, Rest/binary>> -> {Taken, Rest};
                _ -> throw(einval)
            end.

        int(Head, Offset, Bits, false) ->
            <<_:Offset/binary, Value:Bits/little, _/binary>> = Head,
            Value;
        int(Head, Offset, Bits, true) ->
            <<_:Offset/binary, Value:Bits/little-signed, _/binary>> = Head,
            Value.

        values(Nodes, Head, Tail) ->
            {Values, Rest} = lists:foldl(fun(Node, {Acc, T}) -> {V, T1} = value(Node, Head, T), {[V | Acc], T1} end,
                                         {[], Tail}, Nodes),
            {lists:reverse(Values), Rest}.

        value({int, Offset, Bits, Signed, Named}, Head, Tail) ->
            Value = int(Head, Offset, Bits, Signed),
            {case lists:keyfind(Value, 1, Named) of {_, Atom} -> Atom; false -> Value end, Tail};
        value({bool, Offset}, Head, Tail) ->
            case int(Head, Offset, 8, false) of
                0 -> {false, Tail};
                1 -> {true, Tail};
                _ -> throw(einval)
            end;
        value({atoms, Offset, Cases}, Head, Tail) ->
            case lists:keyfind(int(Head, Offset, 8, false), 1, Cases) of
                {_, Atom} -> {Atom, Tail};
                false -> throw(einval)
            end;
        value({flags, Offset, Bits, Flags}, Head, Tail) ->
            Value = int(Head, Offset, Bits, false),
            Value band bnot lists:foldl(fun({_, Mask}, All) -> All bor Mask end, 0, Flags) =:= 0 orelse throw(einval),
            {[Name || {Name, Mask} <- Flags, Value band Mask =/= 0], Tail};
        value({union, Offset, Cases}, Head, Tail) ->
            case lists:keyfind(int(Head, Offset, 8, false), 1, Cases) of
                {_, Atom, []} -> {Atom, Tail};
                {_, Atom, Nodes} -> {Values, Rest} = values(Nodes, Head, Tail), {list_to_tuple([Atom | Values]), Rest};
                false -> throw(einval)
            end;
        value({tuple, Nodes}, Head, Tail) ->
            {Values, Rest} = values(Nodes, Head, Tail),
            {list_to_tuple(Values), Rest};
        value({map, MaskOffset, Fields}, Head, Tail) ->
            Mask = case MaskOffset of none -> 0; _ -> int(Head, MaskOffset, 32, false) end,
            Mask band bnot lists:foldl(fun({_, required, _}, All) -> All; ({_, Bit, _}, All) -> All bor (1 bsl Bit) end,
                                       0, Fields) =:= 0 orelse throw(einval),
            lists:foldl(fun({Key, Bit, Node}, {Map, T}) when Bit =:= required; Mask band (1 bsl Bit) =/= 0 ->
                                {V, T1} = value(Node, Head, T),
                                {Map#{Key => V}, T1};
                           (_, Acc) -> Acc
                        end, {#{}, Tail}, Fields);
        value({text, Offset}, Head, Tail) ->
            take(int(Head, Offset, 32, false), Tail);
        value({list, Offset, Packed}, Head, Tail) ->
            {Bytes, Rest} = take(int(Head, Offset, 32, false), Tail),
            {elements(Packed, Bytes, []), Rest}.

        %% A list's elements, packed as 9P2000.L packs them, filling its bytes exactly.
        elements(_Packed, <<>>, Acc) ->
            lists:reverse(Acc);
        elements(Packed, Bytes, Acc) ->
            {Value, Rest} = unpack(Packed, Bytes),
            elements(Packed, Rest, [Value | Acc]).

        unpack({pint, Bits}, Bytes) ->
            case Bytes of
                <<Value:Bits/little, Rest/binary>> -> {Value, Rest};
                _ -> throw(einval)
            end;
        unpack(ptext, Bytes) ->
            case Bytes of
                <<Length:16/little, Text:Length/binary, Rest/binary>> -> {Text, Rest};
                _ -> throw(einval)
            end;
        unpack({ptuple, Members}, Bytes) ->
            {Values, Rest} = lists:foldl(fun(Member, {Acc, B}) -> {V, B1} = unpack(Member, B), {[V | Acc], B1} end,
                                         {[], Bytes}, Members),
            {list_to_tuple(lists:reverse(Values)), Rest}.

        %% Each node's value as patches of the head and bytes of the tail.
        puts(Nodes, Values) ->
            {Patches, Tails} = lists:unzip([write_node(Node, Value) || {Node, Value} <- lists:zip(Nodes, Values)]),
            {lists:append(Patches), Tails}.

        write_node({int, Offset, Bits, Signed, Named}, Value) ->
            Number = case lists:keyfind(Value, 2, Named) of {N, _} -> N; false -> Value end,
            {[{Offset, case Signed of true -> <<Number:Bits/little-signed>>; false -> <<Number:Bits/little>> end}], []};
        write_node({bool, Offset}, Value) ->
            {[{Offset, case Value of true -> <<1>>; false -> <<0>> end}], []};
        write_node({atoms, Offset, Cases}, Value) ->
            {Number, _} = lists:keyfind(Value, 2, Cases),
            {[{Offset, <<Number>>}], []};
        write_node({flags, Offset, Bits, Flags}, Value) ->
            Mask = lists:foldl(fun(Name, All) -> {_, M} = lists:keyfind(Name, 1, Flags), All bor M end, 0, Value),
            {[{Offset, <<Mask:Bits/little>>}], []};
        write_node({union, Offset, Cases}, Value) when is_atom(Value) ->
            {Number, _, []} = lists:keyfind(Value, 2, Cases),
            {[{Offset, <<Number>>}], []};
        write_node({union, Offset, Cases}, Value) ->
            [Atom | Values] = tuple_to_list(Value),
            {Number, _, Nodes} = lists:keyfind(Atom, 2, Cases),
            {Patches, Tail} = puts(Nodes, Values),
            {[{Offset, <<Number>>} | Patches], Tail};
        write_node({tuple, Nodes}, Value) ->
            puts(Nodes, tuple_to_list(Value));
        write_node({map, MaskOffset, Fields}, Value) ->
            Held = [{Key, Bit, Node} || {Key, Bit, Node} <- Fields, is_map_key(Key, Value)],
            Mask = lists:foldl(fun({_, required, _}, All) -> All; ({_, Bit, _}, All) -> All bor (1 bsl Bit) end, 0, Held),
            {Patches, Tail} = puts([Node || {_, _, Node} <- Held], [map_get(Key, Value) || {Key, _, _} <- Held]),
            {case MaskOffset of none -> Patches; _ -> [{MaskOffset, <<Mask:32/little>>} | Patches] end, Tail};
        write_node({text, Offset}, Value) ->
            {[{Offset, <<(byte_size(Value)):32/little>>}], Value};
        write_node({list, Offset, Packed}, Value) ->
            Bytes = packs(Packed, Value),
            {[{Offset, <<(iolist_size(Bytes)):32/little>>}], Bytes}.

        packs(Packed, Values) ->
            iolist_to_binary([pack(Packed, Value) || Value <- Values]).

        pack({pint, Bits}, Value) -> <<Value:Bits/little>>;
        pack(ptext, Value) -> [<<(byte_size(Value)):16/little>>, Value];
        pack({ptuple, Members}, Value) -> [pack(M, V) || {M, V} <- lists:zip(Members, tuple_to_list(Value))].

        %% A head of Size bytes: each patch at its offset, zero in every other byte.
        assemble(Size, Patches) ->
            {Bytes, At} = lists:foldl(fun({Offset, Patch}, {Acc, At}) ->
                                              {[Acc, <<0:((Offset - At) * 8)>>, Patch], Offset + byte_size(Patch)}
                                      end, {[], 0}, lists:keysort(1, Patches)),
            [Bytes, <<0:((Size - At) * 8)>>].
      ERLANG
    end
  end
end
