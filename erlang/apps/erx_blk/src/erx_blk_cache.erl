%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_blk_cache).
-moduledoc """
A volume's metadata cache (docs/design-storage.md, "The metadata cache"):
what the medium holds at each address the volume read or wrote, as the
block's bytes and the forms its kinds decode to.

An entry is keyed by its block's address and changes only through the
volume's one write path: written/4 replaces the entry at an address
with the bytes a write answered ok put there, and discarded/3 removes
the entries of a range, so no entry disagrees with the medium and
nothing else invalidates anything. A form is made only by its kind's
decoder, from the entry's bytes, the first time it is needed: by admit/3
for the kind a read was made for, and by form/3 from the bytes already
held for any other; a written block enters as its bytes alone.

Each kind is of a class, metadata or data, and each class has a share
of its own, so a stream of data evicts data and never metadata. Which
share holds an entry follows from the kind it entered as. A data share
of 0 keeps a data block until the next trim alone. A form whose decoder
failed is the failure, and its entry leaves at the next trim, so the
next request reads the block again.

Each class is held in two least-recently-used segments: probation,
which every block enters, and protected. A hit in probation moves the
block to its class's protected, and one in protected to protected's most
recent end, unless the block entered or moved since the last trim: a
step run again from the start meets its own blocks again, and that is
no reuse, and a move within protected costs an order row, so a hit
that changes nothing writes nothing. So protected is ordered by first
hit since the trim, and a block hit again and again while no trim
follows a change moves once.
Protected holds at most three quarters of its class's share,
its least recently used entries going back to probation's most recent
end when a promotion passes that, and trim/1 evicts probation's least
recently used entry first. So a walk or a stream that meets many blocks
once passes through probation and leaves the protected ones in place.

The charge is the bytes of the blocks held, each copied out of the run
it arrived in, plus the memory of both tables as ETS reports it, in
words times the word size. Each entry also carries its weight, its
block's bytes and the growth of both tables' memory its insertion
and its forms made, so the segments divide the charge rather
than the blocks alone: the data share bounds the weight of the data
segments, and the metadata share the rest of the charge, and trim/1
evicts until each is within its share. The tables are private to the
process that made them, so only the volume reaches them, and they end
with it.
""".

-export([new/1, give_away/2, form/3, admit/3, written/4, discarded/3, trim/1, charge/1, entries/1]).
-export_type([cache/0, kind/0, kinds/0, form/0, shares/0]).

-record(cache, {entries :: ets:tid(), order :: ets:tid(), kinds :: kinds(),
                shares :: shares()}).
%% An entry of the entries table; it is kept past a trim while its segment
%% is not step and its class's share has room for it. Its place in the
%% order is {Segment, Tick}. The tick is a field of its own, an immediate
%% integer, so a move within a segment updates it in place, where a new
%% boxed place would make ETS copy the whole entry, forms and all, anew.
-record(entry, {address :: non_neg_integer(), bytes :: binary(), segment :: segment(),
                tick :: tick(), forms :: #{kind() => form()}, weight :: non_neg_integer()}).

-opaque cache() :: #cache{}.
-type kind() :: atom().
-type form() :: {ok, term()} | {error, term()}.
-type decoder() :: fun((binary()) -> form()).
-type class() :: metadata | data.
-type kinds() :: #{kind() => {class(), decoder()}}.
-type shares() :: #{class() => non_neg_integer()}.
%% A class's probation or protected, or step, which holds a form its
%% decoder refused until the next trim.
-type segment() :: {class(), probation | protected} | step.
%% An order key: the segment and when the entry last moved there. The
%% order table also holds a counter row for each segment, keyed
%% {counter, Segment}, and the mark row, keyed mark: the tick of the
%% last trim, and whether a counter changed since. A trim after no
%% change writes no mark, so the last trim is the last that followed a
%% change; a
%% segment's entries follow its first key, {Segment, 0}, and nothing else
%% does, since keys compare by their segment first.
-type place() :: {segment(), tick()}.
%% When an entry last moved, or a trim was made: a monotonic unique integer,
%% counted across the node, and immediate until the node has made 2^59 of them.
-type tick() :: pos_integer().

-define(SEGMENTS, [{metadata, probation}, {metadata, protected}, {data, probation}, {data, protected}, step]).
%% A segment's counter row: {Key, Bytes of its blocks, Weight of its entries}.
-define(COUNTER_BYTES, 2).
-define(COUNTER_WEIGHT, 3).
%% The mark row: {mark, Tick of the last trim that followed a change, Changed since it}.
-define(MARK_TICK, 2).
-define(MARK_CHANGED, 3).
%% Both tables are reachable only by the process that made them.
-define(ACCESS, private).

-doc """
A cache of the given kinds, each metadata or data with its decoder, that
trims each class to its share in bytes, its tables owned by the calling
process.
""".
-spec new(#{kinds := kinds(), shares := #{metadata := non_neg_integer(), data := non_neg_integer()}}) -> cache().
new(#{kinds := Kinds, shares := #{metadata := _, data := _} = Shares}) ->
    Order = ets:new(erx_blk_cache_order, [ordered_set, ?ACCESS]),
    ets:insert(Order, [{mark, 0, false} | [{{counter, Segment}, 0, 0} || Segment <- ?SEGMENTS]]),
    #cache{entries = ets:new(erx_blk_cache_entries, [set, ?ACCESS, {keypos, #entry.address}]),
           order = Order, kinds = Kinds, shares = Shares}.


-doc """
Cache handed to Process, which uses it from then on, and the calling process, which
made it, no more: its tables pass to Process, and end with it. Process takes the one
'ETS-TRANSFER' message of each table, which it may drop.
""".
-spec give_away(cache(), pid()) -> ok.
give_away(#cache{entries = Entries, order = Order}, Process) ->
    true = ets:give_away(Entries, Process, erx_blk_cache),
    true = ets:give_away(Order, Process, erx_blk_cache),
    ok.

-doc """
The form of kind Kind of the block at Address: {ok, Form}, or {error,
Failure} when its decoder refused the bytes, made from the bytes held
when the entry has no form of that kind yet; miss when the cache holds
no bytes there. The entry's first hit since the last trim moves it: from
probation to protected, and within protected to its most recent end.
""".
-spec form(cache(), non_neg_integer(), kind()) -> form() | miss.
form(#cache{entries = Entries} = Cache, Address, Kind) ->
    case ets:lookup(Entries, Address) of
        [] ->
            miss;
        [#entry{forms = #{Kind := Form}} = Entry] ->
            touch(Cache, Entry),
            Form;
        [#entry{bytes = Bytes, forms = Forms} = Entry] ->
            Form = decode(Cache, Kind, Bytes),
            Decoded = reweigh(Cache, Entry, Forms#{Kind => Form}),
            case Form of
                {ok, _} -> touch(Cache, Decoded);
                {error, _} -> move(Cache, Decoded, step)
            end,
            Form
    end.

-doc """
Takes Bytes, read from the medium at Address for kind Kind, with that
kind's form decoded. Bytes the cache already holds there are the
medium's, since every write replaces them, so they are kept and only
the missing form is made from them.
""".
-spec admit(cache(), {non_neg_integer(), kind()}, binary()) -> ok.
admit(Cache, {Address, Kind}, Bytes) ->
    case form(Cache, Address, Kind) of
        miss ->
            Own = own(Bytes),
            Form = decode(Cache, Kind, Own),
            Segment = case Form of
                          {ok, _} -> entry_segment(Cache, Kind);
                          {error, _} -> step
                      end,
            enter(Cache, Address, Own, Segment, #{Kind => Form});
        _Held ->
            ok
    end.

-doc """
Takes Bytes, which a write answered ok put at Address as kind Kind, over
whatever the cache held there, with no form: the first use decodes them.
""".
-spec written(cache(), non_neg_integer(), kind(), binary()) -> ok.
written(Cache, Address, Kind, Bytes) ->
    enter(Cache, Address, own(Bytes), entry_segment(Cache, Kind), #{}).

-doc "Removes the entries of the Count blocks from First, which a discard covered.".
-spec discarded(cache(), non_neg_integer(), non_neg_integer()) -> ok.
discarded(#cache{entries = Entries} = Cache, First, Count) ->
    Addresses = case Count =< ets:info(Entries, size) of
                    true ->
                        lists:seq(First, First + Count - 1);
                    false ->
                        %% Only the keys leave the table, never the entries. The
                        %% head is a match pattern, not an entry, so it is built
                        %% as a tuple, not as an #entry{} its wildcards would break.
                        Head = erlang:make_tuple(record_info(size, entry), '_',
                                                 [{1, entry}, {#entry.address, '$1'}]),
                        ets:select(Entries, [{Head,
                                              [{'>=', '$1', First}, {'<', '$1', First + Count}],
                                              ['$1']}])
                end,
    lists:foreach(fun(Address) -> remove(Cache, Address) end, Addresses).

-doc """
Removes every entry a decoder refused, then, for each class, evicts its
probation's least recently used entries, and its protected's once its
probation is empty, until the class is within its share or holds
nothing. A trim leaves each class so and the step segment empty, and
only a change to a segment's counters undoes that, so a trim when
none changed since the last would evict nothing and makes only the
one read that shows it; it leaves the mark, so what entered or moved
since the last such trim still counts as having done so.
""".
-spec trim(cache()) -> ok.
trim(#cache{order = Order} = Cache) ->
    case ets:lookup_element(Order, mark, ?MARK_CHANGED) of
        false ->
            ok;
        true ->
            drop_segment(Cache, step),
            evict(Cache, data),
            evict(Cache, metadata),
            ets:insert(Order, {mark, tick(), false}),
            ok
    end.

-doc """
The charge in bytes: the blocks' bytes and both tables' memory as ETS
reports it.
""".
-spec charge(cache()) -> non_neg_integer().
charge(#cache{entries = Entries, order = Order}) ->
    Blocks = lists:sum([ets:lookup_element(Order, {counter, S}, ?COUNTER_BYTES) || S <- ?SEGMENTS]),
    Blocks + (ets:info(Entries, memory) + ets:info(Order, memory)) * erlang:system_info(wordsize).

-doc """
Every entry, by address: its bytes and the forms made of them, for an
inspection of what the cache holds against the medium.
""".
-spec entries(cache()) -> [{non_neg_integer(), binary(), #{kind() => form()}}].
entries(#cache{entries = Entries}) ->
    lists:sort([{A, Bytes, Forms} || #entry{address = A, bytes = Bytes, forms = Forms} <- ets:tab2list(Entries)]).

%%% Entries and their order

decode(#cache{kinds = Kinds}, Kind, Bytes) ->
    {_Class, Decoder} = maps:get(Kind, Kinds),
    Decoder(Bytes).

%% The segment a block entering as Kind takes: its class's probation.
entry_segment(#cache{kinds = Kinds}, Kind) ->
    {Class, _Decoder} = maps:get(Kind, Kinds),
    {Class, probation}.

%% Bytes as a binary of their own, copied when they are part of a larger
%% one, so neither the entry nor a form decoded from it keeps a run alive.
own(Bytes) ->
    case binary:referenced_byte_size(Bytes) > byte_size(Bytes) of
        true -> binary:copy(Bytes);
        false -> Bytes
    end.

%% Puts Own, bytes own/1 made, at Address in Segment with Forms, over any
%% entry there, weighed by its bytes and the table memory it added.
enter(#cache{entries = Entries, order = Order} = Cache, Address, Own, Segment, Forms) ->
    remove(Cache, Address),
    Tick = tick(),
    Before = ets:info(Entries, memory),
    OrderBefore = ets:info(Order, memory),
    ets:insert(Entries, #entry{address = Address, bytes = Own, segment = Segment, tick = Tick,
                               forms = Forms, weight = 0}),
    ets:insert(Order, {{Segment, Tick}, Address}),
    Weight = byte_size(Own) + table_growth(Entries, Before) + table_growth(Order, OrderBefore),
    ets:update_element(Entries, Address, {#entry.weight, Weight}),
    count(Cache, Segment, byte_size(Own), Weight),
    ok.

%% Entry with Forms in place of its forms, its weight grown by what that
%% added to the table, as the entry now is.
reweigh(#cache{entries = Entries} = Cache, #entry{address = Address, segment = Segment,
                                                  weight = Weight} = Entry, Forms) ->
    Before = ets:info(Entries, memory),
    ets:update_element(Entries, Address, {#entry.forms, Forms}),
    Growth = table_growth(Entries, Before),
    ets:update_element(Entries, Address, {#entry.weight, Weight + Growth}),
    count(Cache, Segment, 0, Growth),
    Entry#entry{forms = Forms, weight = Weight + Growth}.

table_growth(Table, Before) ->
    (ets:info(Table, memory) - Before) * erlang:system_info(wordsize).

%% A hit's move. An entry that entered or moved since the last trim stays
%% where it is, so probation is ordered by entry and protected by first
%% hit since the trim; a step entry stays too.
touch(_Cache, #entry{segment = step}) ->
    ok;
touch(#cache{order = Order} = Cache, #entry{tick = Tick} = Entry) ->
    case Tick > ets:lookup_element(Order, mark, ?MARK_TICK) of
        true -> ok;
        false -> reuse(Cache, Entry)
    end.

%% The move of an entry's first hit since the last trim: from probation to
%% its class's protected, then demoting protected's least recently used
%% entries while protected passes its part of the class's share; within
%% protected, to its most recent end.
reuse(Cache, #entry{segment = {Class, probation}} = Entry) ->
    move(Cache, Entry, {Class, protected}),
    demote(Cache, Class);
reuse(Cache, #entry{segment = {_, protected} = Protected} = Entry) ->
    move(Cache, Entry, Protected).

move(#cache{entries = Entries, order = Order} = Cache,
     #entry{address = Address, bytes = Bytes, segment = From, tick = OldTick, weight = Weight}, To) ->
    Tick = tick(),
    %% A move within a segment swaps an order row for one of the same
    %% shape and the entry's immediate tick for another in place, so the
    %% tables' memory, and with it the charge, stays put.
    ets:delete(Order, {From, OldTick}),
    ets:insert(Order, {{To, Tick}, Address}),
    case From =:= To of
        true ->
            ets:update_element(Entries, Address, {#entry.tick, Tick});
        false ->
            ets:update_element(Entries, Address, [{#entry.segment, To}, {#entry.tick, Tick}]),
            count(Cache, From, -byte_size(Bytes), -Weight),
            count(Cache, To, byte_size(Bytes), Weight)
    end.

%% A class's protected holds at most three quarters of its share by weight.
demote(#cache{order = Order, shares = Shares} = Cache, Class) ->
    case ets:lookup_element(Order, {counter, {Class, protected}}, ?COUNTER_WEIGHT) > maps:get(Class, Shares) * 3 div 4 of
        true ->
            {_Place, Address} = oldest(Cache, {Class, protected}),
            [Entry] = ets:lookup(Cache#cache.entries, Address),
            move(Cache, Entry, {Class, probation}),
            demote(Cache, Class);
        false ->
            ok
    end.

evict(#cache{shares = Shares} = Cache, Class) ->
    case held(Cache, Class) > maps:get(Class, Shares) andalso victim(Cache, Class) of
        {_Place, Address} -> remove(Cache, Address), evict(Cache, Class);
        _NoneOrWithin -> ok
    end.

%% What Class holds against its share: the data segments' weight, and for
%% metadata the rest of the charge.
held(Cache, data) ->
    weight(Cache, {data, probation}) + weight(Cache, {data, protected});
held(Cache, metadata) ->
    charge(Cache) - held(Cache, data).

weight(#cache{order = Order}, Segment) -> ets:lookup_element(Order, {counter, Segment}, ?COUNTER_WEIGHT).

%% The entry an eviction of Class takes: its probation's least recently
%% used, else its protected's, else none.
victim(Cache, Class) ->
    case oldest(Cache, {Class, probation}) of
        none -> oldest(Cache, {Class, protected});
        Oldest -> Oldest
    end.

drop_segment(Cache, Segment) ->
    case oldest(Cache, Segment) of
        none -> ok;
        {_, Address} -> remove(Cache, Address), drop_segment(Cache, Segment)
    end.

%% The least recently used entry of Segment, as {Place, Address}, or none.
-spec oldest(cache(), segment()) -> {place(), non_neg_integer()} | none.
oldest(#cache{order = Order}, Segment) ->
    case ets:next(Order, {Segment, 0}) of
        {Segment, _} = Place -> {Place, ets:lookup_element(Order, Place, 2)};
        _ -> none
    end.

remove(#cache{entries = Entries, order = Order} = Cache, Address) ->
    case ets:take(Entries, Address) of
        [] ->
            ok;
        [#entry{bytes = Bytes, segment = Segment, tick = Tick, weight = Weight}] ->
            ets:delete(Order, {Segment, Tick}),
            count(Cache, Segment, -byte_size(Bytes), -Weight),
            ok
    end.

%% Every change to a segment's counters is made here, so the mark row
%% records it for the next trim/1.
count(#cache{order = Order}, Segment, Bytes, Weight) ->
    ets:update_counter(Order, {counter, Segment}, [{?COUNTER_BYTES, Bytes}, {?COUNTER_WEIGHT, Weight}]),
    ets:update_element(Order, mark, {?MARK_CHANGED, true}),
    ok.

-spec tick() -> tick().
tick() -> erlang:unique_integer([monotonic, positive]).
