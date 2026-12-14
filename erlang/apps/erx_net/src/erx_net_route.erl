%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_net_route).
-moduledoc """
The route table and its longest-prefix lookup (docs/design-network-stack.md,
"Addresses and routes"). This is erXos's own code: the stack needs nothing
of FreeBSD's forwarding tables, only a small table on a host.

A row is one route of an interface process, learnt from its
configuration, a router advertisement or its DHCP client, or added by
root (docs/design-network-stack.md, "Routes root adds"), as its `source`
names. A learnt row is keyed by its prefix, prefix length and interface, a
manual row by its prefix and length alone (`key()`), as `erx_net_routes`
keys them, so the table holds at most one manual route of a prefix,
whichever interface wrote it, and a manual route and a learnt one of a
prefix are two rows (docs/design-network-stack.md, "One route per
prefix"). The table holds both families. Rows are stored with the bits
past their prefix cleared, so two rows for the same prefix written
differently are one row.

`lookup/2` returns the row with the longest prefix that contains the
destination, and among the rows of that prefix the one ranked first
(`rank/2`): an address's own subnet route (`connected`), so a link's own
traffic stays on it; then the route root added; then the lowest metric;
then the lowest stamp, which erx_net_tables gives each row as the moment
its interface first published a route of that prefix from the same
source, so the first interface to install a route keeps carrying its
traffic, as the first
DHCP interface to bind keeps the default route on FreeBSD
(docs/design-network-stack.md, "Addresses and routes"). The rank is the
row's own, so no order of puts or reads bears on it. `lookup/3` looks
only at one interface's rows, as a scoped destination (a link-local
address with its zone) needs; `exact/4` only at the rows of one prefix
and length.

A learnt row's key includes no gateway, so an interface learns one route
per prefix: a second gateway for the same prefix on the same interface
replaces the first, which suits the one installed default router of
`erx_nd6_rtr` and a static configuration's one gateway.

The table's own generation counts the changes of its rows and nothing
else; it serves its owner and tests. What a sender keeps is not this but
the configuration generation of `erx_net_gen`, with the path
`erx_net_frame` built from the published rows, and a sender builds its
path again when that generation moves (docs/design-network-stack.md,
"What owners publish"). The published route table holds each row with the
pid of the interface incarnation that wrote it (`published()`).
""".

-export([new/0, put/3, delete/2, delete_interface/2, lookup/2, lookup/3, exact/4, stamp/2,
         generation/1, rows/1, destination/3]).

-export_type([row/0, source/0, published/0, key/0, table/0]).

-doc """
A route: destinations within Prefix/Plen leave through interface Ifname,
to Gateway or, when it is `none`, directly to the destination on the link.
""".
-type row() :: #{prefix := erx_net_addr:addr(), plen := 0..128, ifname := term(),
                 gateway := erx_net_addr:addr() | none, metric := non_neg_integer(),
                 source := source()}.

-doc """
Where an interface has a route from: its static configuration, its DHCP
lease, a router advertisement, or root's `route add`.
""".
-type source() :: connected | static | dhcp | ra | manual.

-doc """
A row as the configuration reads it from `erx_net_routes`: the pid of the interface that
wrote it, its stamp, and the row.
""".
-type published() :: {pid(), stamp(), row()}.

-doc "The moment a row's interface first published a route of its prefix; the lowest ranks first among equals.".
-type stamp() :: integer().

-doc "A learnt row's key, with its interface, or a manual row's, its prefix alone.".
-type key() :: {Prefix :: erx_net_addr:addr(), Plen :: 0..128, Ifname :: term()}
             | {Prefix :: erx_net_addr:addr(), Plen :: 0..128}.

-doc """
The rows by key with their stamps, and an index from family and prefix
length to the masked prefixes of that length and the keys of their rows.
""".
-opaque table() :: #{gen := non_neg_integer(),
                     rows := #{key() => {stamp(), row()}},
                     index := #{{4 | 16, 0..128} => #{erx_net_addr:addr() => [key()]}}}.

-doc "An empty table at generation 0.".
-spec new() -> table().
new() -> #{gen => 0, rows => #{}, index => #{}}.

-doc """
Adds Row with Stamp, replacing the row of the same key. Fails with `badarg`
unless the prefix is 4 or 16 bytes, Plen fits it and the gateway, if any, is
of the same family.
""".
-spec put(row(), stamp(), table()) -> table().
put(#{prefix := Prefix0, plen := Plen, gateway := Gateway, metric := Metric,
      source := _} = Row0, Stamp, #{rows := Rows} = T)
  when is_binary(Prefix0), is_integer(Plen), Plen >= 0, is_integer(Metric), Metric >= 0,
       is_integer(Stamp) ->
    Size = byte_size(Prefix0),
    case valid_family(Size) andalso Plen =< 8 * Size andalso valid_gateway(Gateway, Size) of
        true -> ok;
        false -> erlang:error(badarg)
    end,
    Prefix = erx_net_addr:masked(Prefix0, Plen),
    Row = Row0#{prefix := Prefix},
    Key = key(Row),
    Entry = {Stamp, Row},
    case Rows of
        #{Key := Entry} -> T;
        #{Key := _} -> bump(T#{rows := Rows#{Key := Entry}});
        #{} -> bump(index_add(Key, T#{rows := Rows#{Key => Entry}}))
    end;
put(_Row, _Stamp, _T) ->
    erlang:error(badarg).

key(#{source := manual, prefix := Prefix, plen := Plen}) -> {Prefix, Plen};
key(#{prefix := Prefix, plen := Plen, ifname := Ifname}) -> {Prefix, Plen, Ifname}.

valid_family(Size) -> Size =:= 4 orelse Size =:= 16.

valid_gateway(none, _Size) -> true;
valid_gateway(Gateway, Size) -> is_binary(Gateway) andalso byte_size(Gateway) =:= Size.

-doc "Removes the row of Key, if there is one.".
-spec delete(key(), table()) -> table().
delete(Key, #{rows := Rows} = T) ->
    case maps:is_key(Key, Rows) of
        true -> bump(index_remove(Key, T#{rows := maps:remove(Key, Rows)}));
        false -> T
    end.

-doc "Removes every row of interface Ifname, as when it goes down.".
-spec delete_interface(term(), table()) -> table().
delete_interface(Ifname, #{rows := Rows} = T) ->
    lists:foldl(fun delete/2, T, [Key || Key := {_, #{ifname := If}} <- Rows, If =:= Ifname]).

-doc "The row with the longest prefix containing Dst, or `none`.".
-spec lookup(erx_net_addr:addr(), table()) -> {ok, row()} | none.
lookup(Dst, T) -> find(Dst, fun(_Row) -> true end, T).

-doc "As `lookup/2`, over the rows of interface Ifname alone.".
-spec lookup(erx_net_addr:addr(), term(), table()) -> {ok, row()} | none.
lookup(Dst, Ifname, T) -> find(Dst, fun(#{ifname := If}) -> If =:= Ifname end, T).

-doc """
The row of exactly Prefix/Plen ranked first, through Gateway (`none` for a row on the
link) unless it is `any`, or
`none`; never a row of a longer or shorter prefix (docs/design-network-stack.md,
"Routes root adds": what `delete` removes).
""".
-spec exact(erx_net_addr:addr(), 0..128, erx_net_addr:addr() | none | any, table()) ->
          {ok, row()} | none.
exact(Prefix, Plen, Gateway, #{rows := Rows, index := Index}) when is_binary(Prefix) ->
    Bucket = maps:get({byte_size(Prefix), Plen}, Index, #{}),
    case [Entry || Key <- maps:get(erx_net_addr:masked(Prefix, Plen), Bucket, []),
                   {_, #{gateway := G}} = Entry <- [maps:get(Key, Rows)],
                   Gateway =:= any orelse G =:= Gateway] of
        [] -> none;
        Candidates -> {ok, best(Candidates)}
    end.

-doc "The stamp of the row of Key, or `none` when the table holds no such row.".
-spec stamp(key(), table()) -> {ok, stamp()} | none.
stamp(Key, #{rows := Rows}) ->
    case Rows of
        #{Key := {Stamp, _}} -> {ok, Stamp};
        #{} -> none
    end.

-doc "The count of changes to the table's rows, not the configuration generation.".
-spec generation(table()) -> non_neg_integer().
generation(#{gen := Gen}) -> Gen.

-doc "Every row, in no particular order.".
-spec rows(table()) -> [row()].
rows(#{rows := Rows}) -> [Row || {_, Row} <- maps:values(Rows)].

-doc """
Whether an IPv4 route other than a subnet route may take the masked
destination Prefix/Plen on an interface whose addresses have Subnets: not
inside 0.0.0.0/8 other than the default, 127.0.0.0/8 or 224.0.0.0/3, which
are this host's own or groups and which no router reaches for it
(`reserved`), and not one of the subnets' own prefixes, whose route the
address's configuration owns (`subnet`). A route a DHCP lease installs and
one root adds pass this one rule (docs/design-network-stack.md, "Routes
root adds").
""".
-spec destination(<<_:32>>, 0..32, [{<<_:32>>, 0..32}]) -> ok | {refused, reserved | subnet}.
destination(<<0, _:24>>, Plen, _Subnets) when Plen >= 8 -> {refused, reserved};
destination(<<127, _:24>>, Plen, _Subnets) when Plen >= 8 -> {refused, reserved};
destination(<<7:3, _:29>>, Plen, _Subnets) when Plen >= 3 -> {refused, reserved};
destination(Prefix, Plen, Subnets) ->
    case lists:member({Prefix, Plen}, Subnets) of
        true -> {refused, subnet};
        false -> ok
    end.

%% Walks the prefix lengths present for Dst's family from the longest
%% down and returns the best row of the first length whose bucket holds
%% Dst's prefix and a row Keep admits.
find(Dst, Keep, #{rows := Rows, index := Index}) when is_binary(Dst) ->
    Size = byte_size(Dst),
    Plens = lists:sort(fun erlang:'>='/2, [Plen || {S, Plen} <- maps:keys(Index), S =:= Size]),
    find_longest(Plens, Dst, Keep, Rows, Index).

find_longest([], _Dst, _Keep, _Rows, _Index) ->
    none;
find_longest([Plen | Plens], Dst, Keep, Rows, Index) ->
    Bucket = maps:get({byte_size(Dst), Plen}, Index),
    case [Entry || Key <- maps:get(erx_net_addr:masked(Dst, Plen), Bucket, []),
                   {_, Row} = Entry <- [maps:get(Key, Rows)], Keep(Row)] of
        [] -> find_longest(Plens, Dst, Keep, Rows, Index);
        Candidates -> {ok, best(Candidates)}
    end.

%% The stamped row of one prefix that ranks first.
best(Candidates) ->
    [{_, Row} | _] = lists:keysort(1, [{rank(Stamp, Row), Row} || {Stamp, Row} <- Candidates]),
    Row.

%% A row's rank among the rows of its prefix, the lowest first: an address's own subnet
%% route, so a link's own traffic stays on it; then the route root added; then the lowest
%% metric; then the lowest stamp (docs/design-network-stack.md, "Addresses and routes").
%% A route a lease or an advertisement puts on the link, without a gateway, ranks as
%% learnt, behind root's.
rank(Stamp, #{source := connected, metric := Metric}) -> {0, Metric, Stamp};
rank(Stamp, #{source := manual, metric := Metric}) -> {1, Metric, Stamp};
rank(Stamp, #{metric := Metric}) -> {2, Metric, Stamp}.

index_add(Key, #{index := Index} = T) ->
    {Prefix, Slot} = slot(Key),
    Bucket = maps:get(Slot, Index, #{}),
    T#{index := Index#{Slot => Bucket#{Prefix => [Key | maps:get(Prefix, Bucket, [])]}}}.

index_remove(Key, #{index := Index} = T) ->
    {Prefix, Slot} = slot(Key),
    #{Slot := #{Prefix := Keys} = Bucket} = Index,
    Bucket2 = case lists:delete(Key, Keys) of
                  [] -> maps:remove(Prefix, Bucket);
                  Rest -> Bucket#{Prefix := Rest}
              end,
    Index2 = case map_size(Bucket2) of
                 0 -> maps:remove(Slot, Index);
                 _ -> Index#{Slot := Bucket2}
             end,
    T#{index := Index2}.

%% A key's masked prefix and the index slot of its family and length.
slot({Prefix, Plen}) -> {Prefix, {byte_size(Prefix), Plen}};
slot({Prefix, Plen, _Ifname}) -> {Prefix, {byte_size(Prefix), Plen}}.

bump(#{gen := Gen} = T) -> T#{gen := Gen + 1}.
