%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_net_grant_core).
-moduledoc """
The grant's decisions over its sockets and their buffers (docs/design-network-stack.md,
"Sockets act for one domain", the `sockets` and `buffers` limits of "The grant"). The
grant's sockets are those open here, so their count is the size of one map, and nothing
else keeps it: an open past the `sockets` limit, 1,024 by default, is refused with
`emfile`, as FreeBSD's `falloc` refuses past a process's descriptor limit, and every byte
of send and receive buffer a socket holds is reserved here first, and refused with
`enobufs` past the `buffers` limit, as FreeBSD's `chgsbsize` refuses past a user's
`RLIMIT_SBSIZE` (kern_resource.c). The `buffers` limit also counts what the network
domain's memory holds for a connection beyond its buffers, its heap floor (erx_tcp_conn's
heap_floor/0), reserved beside its buffers at its open and given back with them, so a peer
opens no more connections than the limit holds heaps for; a socket that holds no floor
reserves no heap. The count comes first, as a FreeBSD socket's descriptor is allocated
before its buffers are reserved.

A socket opens with both of its buffers and its heap reserved, none for a socket that holds
no buffer (a listener, a datagram or an echo socket), under a token only the grant and
the socket know, and each later reservation names that token and replaces what that
socket held of the buffer it names, so growing charges only the difference and shrinking
always fits.
Growth, what each socket holds beyond the sizes it opened with (none for a socket below
them, which frees nothing for its neighbours), takes at most half the
`buffers` limit, so the other half always admits new sockets however their neighbours
grew: a reservation that would take the growth past half is refused with `enobufs` while
room is left, where FreeBSD's `chgsbsize` refuses only at the limit
(docs/design-network-stack.md, "Sockets act for one domain"). A
socket the grant did not open, or a call with another token, reserves nothing. A
connection gives both of its buffers and its heap back in TIME-WAIT once its socket process is gone,
and then is none of the grant's sockets but one of its connections in TIME-WAIT until its
exit (the design's "TIME-WAIT"). Past the `time_wait` limit, 4,096 by default, the release
is refused and the connection skips TIME-WAIT, ending at once, as FreeBSD closed a
connection whose time-wait zone was full before 15; so connections a peer makes close
first hold no more of the network domain's processes than the two limits together.

An explicit bind of the grant, a listener's or a bound datagram socket's, may claim only the
ports `bind_ports/3` gives it from the grant's `ports`, `listen` and `addresses` limits; the
bind checks the port against them (erx_net_bind:avail/2), so there is one check of a port.
The grant's other limits and its account are not built.
""".

-export([new/1, room/1, admits/2, open/4, reserve/5, release/3, exited/2, bind_ports/3, bind_source/2]).
-export_type([sockets/0, sizes/0]).

%% The design's default `buffers` limit, 16 MiB across the grant's sockets.
-define(DEFAULT_BUFFERS, 16777216).
%% The design's default `sockets` limit.
-define(DEFAULT_SOCKETS, 1024).
%% The design's default `time_wait` limit.
-define(DEFAULT_TIME_WAIT, 4096).
%% The `ports` limit's default: FreeBSD reserves the ports below 1024 to privilege
%% (`ipport_reservedhigh`, in_pcb.c:132).
-define(DEFAULT_PORTS, [{1024, 65535}]).

-record(sockets, {sockets_limit :: non_neg_integer(),  % the most sockets open at once
                  buffers_limit :: non_neg_integer(),  % the most bytes they hold together
                  time_wait_limit :: non_neg_integer(),  % the most connections in TIME-WAIT
                  %% The sum of every size in `open`.
                  total = 0 :: non_neg_integer(),
                  %% The sum of each open socket's growth/1, at most half buffers_limit.
                  growth = 0 :: non_neg_integer(),
                  %% Each open socket's token, what it holds of each buffer, and the sum of
                  %% both at its open, from which its growth counts.
                  open = #{} :: #{term() => {reference(), sizes(), non_neg_integer()}},
                  %% The connections released into TIME-WAIT whose exit has not come.
                  time_wait = #{} :: #{term() => []}}).

-opaque sockets() :: #sockets{}.
%% What a socket holds of the `buffers` limit: its send and receive buffers, which it may
%% resize, and the heap floor it holds while the grant counts it, fixed at its open.
-type sizes() :: #{snd := non_neg_integer(), rcv := non_neg_integer(), heap := non_neg_integer()}.

-doc """
No sockets, within the `sockets`, `buffers` and `time_wait` limits of `Limits`, 1,024
sockets, 16 MiB and 4,096 connections in TIME-WAIT for a limit it does not name; a limit
that is not a non-negative integer is refused with `badarg`.
""".
-spec new(map()) -> {ok, sockets()} | {error, badarg}.
new(Limits) when is_map(Limits) ->
    Sockets = maps:get(sockets, Limits, ?DEFAULT_SOCKETS),
    Buffers = maps:get(buffers, Limits, ?DEFAULT_BUFFERS),
    TimeWait = maps:get(time_wait, Limits, ?DEFAULT_TIME_WAIT),
    case lists:all(fun(Limit) -> is_integer(Limit) andalso Limit >= 0 end, [Sockets, Buffers, TimeWait]) of
        true -> {ok, #sockets{sockets_limit = Sockets, buffers_limit = Buffers,
                              time_wait_limit = TimeWait}};
        false -> {error, badarg}
    end.

-doc "The bytes still free under the `buffers` limit, of buffers and heaps.".
-spec room(sockets()) -> non_neg_integer().
room(#sockets{buffers_limit = Limit, total = Total}) ->
    Limit - Total.

-doc """
Whether a new socket whose buffers and heap are `Sizes` would be admitted: `ok`, or
`{error, emfile}` with the `sockets` limit reached, else `{error, enobufs}` when its buffers
and its heap do not fit. open/4 decides the same; this asks before the socket is started.
""".
-spec admits(sizes(), sockets()) -> ok | {error, emfile | enobufs}.
admits(#{snd := Snd, rcv := Rcv, heap := Heap},
       #sockets{sockets_limit = SocketsLimit, buffers_limit = BuffersLimit, total = Total, open = Open}) ->
    if
        map_size(Open) >= SocketsLimit -> {error, emfile};
        Total + Snd + Rcv + Heap > BuffersLimit -> {error, enobufs};
        true -> ok
    end.

-doc """
Opens a new socket, one of the grant's sockets from now on, with its two buffers and its
heap reserved under `Token`, which every later call for the socket must name; refused as
admits/2 refuses, or with `badarg` for a socket already open, and then nothing is recorded.
""".
-spec open(term(), reference(), sizes(), sockets()) ->
          {ok, sockets()} | {error, emfile | enobufs | badarg}.
open(Socket, Token, #{snd := Snd, rcv := Rcv, heap := Heap} = Sizes, #sockets{open = Open} = S)
  when is_reference(Token), is_integer(Snd), Snd >= 0, is_integer(Rcv), Rcv >= 0,
       is_integer(Heap), Heap >= 0 ->
    case {is_map_key(Socket, Open), admits(Sizes, S)} of
        {true, _} -> {error, badarg};
        {false, ok} -> charge(Socket, none, {Token, Sizes, Snd + Rcv + Heap}, S);
        {false, {error, _} = Refused} -> Refused
    end.

-doc """
Sets what an open socket holds of one buffer to `Bytes`: refused with `enobufs` when the
growth does not fit under the `buffers` limit or would take the grant's growth past half
of it, and with `badarg` unless `Token` is the one the socket opened with.
""".
-spec reserve(term(), reference(), snd | rcv, non_neg_integer(), sockets()) ->
          {ok, sockets()} | {error, enobufs | badarg}.
reserve(Socket, Token, Kind, Bytes, #sockets{open = Open} = S)
  when (Kind =:= snd orelse Kind =:= rcv), is_integer(Bytes), Bytes >= 0 ->
    case Open of
        #{Socket := {Token, Sizes, Opened} = Before} ->
            charge(Socket, Before, {Token, Sizes#{Kind := Bytes}, Opened}, S);
        #{} ->
            {error, badarg}
    end.

-doc """
Gives back both buffers and the heap of an open socket that needs them no more, a connection in
TIME-WAIT whose socket process is gone, and its place among the grant's sockets, and counts
it among the connections in TIME-WAIT until its exit, so its token reserves nothing more.
Refused with `time_wait` at the `time_wait` limit: the connection then skips TIME-WAIT and
ends, and its exit releases what it holds. `badarg` unless `Token` is the one it opened
with. A refusal changes nothing.
""".
-spec release(term(), reference(), sockets()) -> {ok, sockets()} | {error, time_wait | badarg}.
release(Socket, Token, #sockets{open = Open, time_wait_limit = Limit, time_wait = TimeWait} = S) ->
    case Open of
        #{Socket := {Token, _, _}} when map_size(TimeWait) >= Limit ->
            {error, time_wait};
        #{Socket := {Token, _, _}} ->
            {ok, (exited(Socket, S))#sockets{time_wait = TimeWait#{Socket => []}}};
        #{} ->
            {error, badarg}
    end.

-doc """
Forgets a socket that ended, as its link reports it, releasing both of its buffers and its
place among the connections in TIME-WAIT, either or both (a connection in TIME-WAIT
adopted again holds both); one the grant does not count changes nothing.
""".
-spec exited(term(), sockets()) -> sockets().
exited(Socket, #sockets{total = Total, growth = Growth, open = Open0, time_wait = TimeWait} = S0) ->
    S = S0#sockets{time_wait = maps:remove(Socket, TimeWait)},
    case maps:take(Socket, Open0) of
        {Entry, Open} ->
            S#sockets{total = Total - held(Entry), growth = Growth - growth(Entry), open = Open};
        error ->
            S
    end.

-doc """
The ports an explicit bind of the grant whose limits are `Limits` may claim on the local
address `Local`, as the inclusive ranges erx_net_bind:avail/2 checks the port against: for a
bound datagram socket (`udp`) the `ports` limit, 1024 to 65535 by default; for a listener
(`tcp_listen`) the same narrowed by `listen`, which is `true` (every port of `ports`, the
default), `false`, or ranges of its own. Answers `{error, eacces}` for a listener when
`listen` is `false`, and for either when `addresses`, `all` by default, lists the IPv4
addresses the grant may bind and `Local` is not one of them; `any` is then refused too,
rather than taken as the listed addresses as a FreeBSD jail takes it, since a wildcard bind
would reach addresses the grant was not given (docs/design-network-stack.md, "The grant").
A limit of another shape, or a range in it that is not one, allows nothing, so a malformed
policy fails closed.
""".
-spec bind_ports(tcp_listen | udp, inet:ip4_address() | any, map()) ->
          {ok, erx_net_bind:ports()} | {error, eacces}.
bind_ports(Kind, Local, Limits) when (Kind =:= tcp_listen orelse Kind =:= udp), is_map(Limits) ->
    Ports = ranges(maps:get(ports, Limits, ?DEFAULT_PORTS)),
    case {address(Local, maps:get(addresses, Limits, all)), listen(Kind, Limits)} of
        {false, _} -> {error, eacces};          % an address the grant was not given
        {true, none} -> {error, eacces};        % a listener the grant may not open
        {true, all} -> {ok, Ports};
        {true, Listen} -> {ok, intersect(Ports, Listen)}
    end.

-doc """
Whether the grant whose limits are `Limits` may bind an echo socket to the source `Local`:
`any`, an unbound socket whose source the path chooses, as for a connect, always; an
address only when the `addresses` limit lets the grant bind it, as for bind_ports/3.
""".
-spec bind_source(inet:ip4_address() | any, map()) -> ok | {error, eacces}.
bind_source(any, Limits) when is_map(Limits) -> ok;
bind_source(Local, Limits) when is_map(Limits) ->
    case address(Local, maps:get(addresses, Limits, all)) of
        true -> ok;
        false -> {error, eacces}
    end.

%% The ports the `listen` limit lets a bind of Kind claim: all of `ports`, its own ranges, or
%% none, for `false` or a limit of another shape.
listen(udp, _Limits) -> all;
listen(tcp_listen, Limits) ->
    case maps:get(listen, Limits, true) of
        true -> all;
        Ranges when is_list(Ranges) -> ranges(Ranges);
        _ -> none
    end.

%% Whether the `addresses` limit lets the grant bind Local.
address(_Local, all) -> true;
address(any, Addresses) when is_list(Addresses) -> false;
address(Local, Addresses) when is_list(Addresses) -> lists:member(Local, proper(Addresses));
address(_Local, _) -> false.

%% The well-formed inclusive port ranges of a limit; anything else allows nothing.
ranges(Ranges) ->
    [{Lo, Hi} || {Lo, Hi} <- proper(Ranges), is_integer(Lo), is_integer(Hi), 1 =< Lo, Lo =< Hi, Hi =< 16#ffff].

%% A limit's list, or the empty list when it is not a proper list.
proper(List) when is_list(List), length(List) >= 0 -> List;
proper(_) -> [].

%% The ports both lists of ranges hold.
intersect(A, B) ->
    [{max(L1, L2), min(H1, H2)} || {L1, H1} <- A, {L2, H2} <- B, max(L1, L2) =< min(H1, H2)].

%% A socket's entry replaced by Entry, its old one Before (none at its open): the total
%% within the `buffers` limit, and the growth within half of it. An open adds no growth and
%% a shrink lowers it, so only a reservation that grows a buffer past its opened sizes can
%% meet the half.
charge(Socket, Before, Entry,
       #sockets{buffers_limit = Limit, total = Total0, growth = Growth0, open = Open} = S) ->
    Total = Total0 + held(Entry) - held(Before),
    Growth = Growth0 + growth(Entry) - growth(Before),
    case Total =< Limit andalso Growth =< Limit div 2 of
        true -> {ok, S#sockets{total = Total, growth = Growth, open = Open#{Socket => Entry}}};
        false -> {error, enobufs}
    end.

%% The bytes a socket's entry holds of the `buffers` limit: both buffers and its heap.
held(none) -> 0;
held({_, #{snd := Snd, rcv := Rcv, heap := Heap}, _}) -> Snd + Rcv + Heap.

%% What a socket holds beyond the sizes it opened with, 0 for a socket below them, so a
%% socket that shrank frees none of the half for its neighbours.
growth(none) -> 0;
growth({_, _, Opened} = Entry) -> max(0, held(Entry) - Opened).
