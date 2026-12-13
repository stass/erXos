%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_sock_admit).
-moduledoc """
The check of every message the client side takes from the network domain
(docs/design-network-stack.md, "Untrusted input", "Answers from the grant"), as far as
the grant's answers and its resolver change messages need it. Once the grant is in
another domain, everything it sends is untrusted: each check takes the term as it came
and answers what the caller may use, rebuilt from the parts it checked, or the name of
the check that refused it, never the term. The operation schema's generator will
produce this module from the reply types `abi/services/net.txt` declares; until it
exists it is hand-written with the generated module's signatures (Decisions, 10).

**Answers.** answer/3 checks the grant's reply to one call, which `gen` has already
taken out of its envelope, against the reply type of the call's operation:

* `tcp_connect`, `tcp_listen`, `udp_open` and `icmp_open`: `{ok, Socket}` with `Socket` a pid of the
  grant's own node, so a network domain cannot name a process of a third domain, nor a
  registered name that `gen_server:call/3` would follow, as a program's socket; the
  answer is `{ok, Pid}`;
* `interfaces`: `{ok, Interfaces}`, a proper list of at most 64 interfaces, each a map of
  `name`, 1 to 15 bytes, FreeBSD's `IFNAMSIZ`, of letters, digits, `.`, `-` and `_`;
  `lladdr`, six bytes, or `none` for the loopback interface; `mtu`, 1 to 65535; `link`, `up`
  or `down`; `config`, `static` or `dhcp`; and `addrs`, at most 64 addresses, each
  `#{addr, plen}` with an IPv4 or IPv6 address tuple and a prefix length within it, and an
  IPv4 `broadcast` beside an IPv4
  address; and `routes`, at most 256, each `#{prefix, plen, gateway, metric, source}` with an
  IPv4 or IPv6 prefix and a length within it, a gateway of the same family or `none`, a
  metric of 0 to 2^32 - 1 and one of the five sources. Each interface comes back rebuilt
  from those keys alone;
* `{route, Dst}`: `{ok, Route}`, a map of `prefix`, an IPv4 address tuple; `plen`, 0 to
  32; `gateway`, an IPv4 address tuple or `none`; `ifname`, an interface name as
  `interfaces` takes it; and `source`, `connected`, `static`, `dhcp`, `ra` or `manual`;
  rebuilt from those keys alone. Its errors are `enetunreach`, no route reaches `Dst`,
  and the grant's own;
* `resolver` and `watch_resolver`: `{ok, Map}` that erx_inet:resolver_config/1 takes,
  its search domains as strings;
* any of them: `{error, Reason}` with `Reason` from the operation's closed list.

An operation this module declares no reply type for is refused whatever it answers, so
a new operation of the grant reaches program code only with its check.

**Change messages.** change/3 checks a message the resolver loader takes against the
origin its grant was found with: `local`, the caller's own domain, whose messages
arrive bare, or the domain id `D` of the grant's domain, whose messages arrive as
`{erx_origin, D, Msg}`. `Msg` must be `{erx_net_resolver, Grant, Answer}` from that
very grant, and `Answer` passes the `resolver` reply type. A bare message from a grant
in another domain, an envelope of another domain, or a change from another grant is
refused.

**Pushes.** push/4 takes a message the socket process received, for its socket `Socket`
of kind `tcp`, `tcp_listen`, `udp` or `icmp`, whose grant's domain arrives by `Origin`. A message bare
from a `local` socket, or `{erx_origin, D, Msg}` with `D` the origin, and `Msg`
`{erx_net, Socket, Body}` from that very socket, is the socket's; anything else is
`unknown`, for the caller to drop and count. Of the socket's, `Body` must be one of the
pushes its kind's socket makes:

* any kind: `{reply, N, Result}`, `N` a request count, `Result` checked by result/2 once
  the socket process knows which request `N` was; a listener pushes nothing else;
* `tcp`: `{data, Pieces}`, a proper list of 1 to 64 binaries of 1 to 65,536 bytes in all,
  counted without walking past the 64th element, so a long list costs no more; `eof`;
  `{error, Reason}` with `Reason` one of the end reasons; and `{credit, Bytes}`, send
  credit of 1 byte to 2 MiB, more than the largest send buffer;
* `udp`: `{datagram, Ip, Port, Data}`, an IPv4 address tuple, a port and a binary of at
  most 65,527 bytes;
* `icmp`: `{echo, Ip, Ttl, Seq, Data}`, an echo reply: an IPv4 address tuple, a TTL from
  0 to 255, a sequence number from 0 to 65535 and a binary of at most 65,507 bytes.

A push of any other shape is refused (`push`), and the socket process aborts the socket.

**Replies.** result/2 checks a reply to a request of the socket protocol against its
kind's reply type, its errors from that kind's closed list:

* `shutdown`: `ok`, or `enotconn`, `badarg` or an end reason; `setopts`: `ok`;
  `getopts`: `{ok, Opts}`, the connection's own options as erx_tcp_conn_opts admits them; `sockname` and `peername`: `{ok, {Ip, Port}}`
  with an IPv4 address;
* `udp_send`: `ok`, or a refusal of the datagram's path or of the driver
  (`edestaddrreq`, `emsgsize`, `enobufs`, `enetunreach`, `ehostunreach`,
  `eaddrnotavail`, `einval`, `badarg`); `udp_connect`: `ok`;
* `echo_send`: `ok`, or a refusal of its path or of the driver;
* `{accept, Node}`, a listener's answer to `accept`, `Node` the listener's node: `{ok, Conn}`
  with `Conn` a pid of that node, as an open's socket is checked, so a network domain cannot
  hand a program a process of a third domain as its connection; or `econnaborted`,
  `timeout` or `badarg`;
* `close`: `ok`.

The errors of the replies answered at once (`setopts`, `getopts`, `sockname`,
`peername`, `udp_connect`, `close`) are `badarg` alone, the socket's refusal of a request
that breaks the protocol.
""".

-export([answer/3, change/3, push/4, result/2]).

-export_type([operation/0, origin/0, kind/0, result_kind/0, check/0, push/0, end_reason/0]).

-doc "An operation of the grant whose reply this module checks.".
-type operation() :: tcp_connect | tcp_listen | udp_open | icmp_open | route | interfaces | resolver
                   | watch_resolver.

-doc "How the grant's domain's messages arrive: bare (`local`) or in an envelope naming that domain.".
-type origin() :: local | term().

-doc """
The check that refused a term: `operation`, an operation with no declared reply type;
`shape`, a term of none of the reply's forms; `socket`, an open's socket that is not a
pid of the grant's node, or an accepted connection not of its listener's; `interface`, an interface the interfaces check refuses;
`route`, a route answer the route check refuses; `reason`, an error reason outside the operation's closed list;
`resolver`, a resolver answer the resolver check refuses; `origin`, a change message
without the grant's envelope or from another grant; `push`, a socket's push of none of
the protocol's shapes. The socket process adds its own checks of a push: `reply`, a
reply to no request in flight; `credit`, data past the credit outstanding or send credit
past 2 MiB outstanding; `order`, data
or `eof` after `eof`.
""".
-type check() :: operation | shape | socket | interface | route | reason | resolver | origin | push | reply | credit | order.

-doc "A socket's kind: a TCP connection, a TCP listener, a UDP datagram socket or an ICMP echo socket.".
-type kind() :: tcp | tcp_listen | udp | icmp.

-doc "What a request was, for result/2: the reply type its result is checked against.".
-type result_kind() :: shutdown | setopts | getopts | sockname | peername | udp_send | udp_connect
                     | echo_send | close | {accept, node()}.

-doc "A socket's push, as push/4 admits it.".
-type push() :: {reply, non_neg_integer(), term()} | {data, [binary(), ...]} | eof
              | {credit, pos_integer()}
              | {error, end_reason()}
              | {datagram, inet:ip4_address(), inet:port_number(), binary()}
              | {echo, inet:ip4_address(), 0..255, 0..16#ffff, binary()}.

-doc "Why a socket ended: its last push.".
-type end_reason() :: closed | econnreset | econnaborted | econnrefused | etimedout
                    | ehostunreach | enetunreach | enoprotoopt | epipe | timeout.

%% The error reasons each operation may answer: the stack's refusals of that request
%% (the error table of docs/design-network-stack.md, "Refusals and error results"), and
%% `badarg`, the grant's refusal of a request it does not take.
-define(OPEN_REASONS, [eacces, emfile, enobufs, eaddrinuse, eaddrnotavail, einval, enotsup, badarg]).
-define(CONNECT_REASONS, [econnrefused, etimedout, enetunreach, ehostunreach, enoprotoopt, econnreset, closed, timeout
                          | ?OPEN_REASONS]).
-define(RESOLVER_REASONS, [eacces, badarg]).
-define(INTERFACES_REASONS, [enotconn, eacces, badarg]).
-define(ROUTE_REASONS, [enetunreach | ?INTERFACES_REASONS]).
-define(SOURCES, [connected, static, dhcp, ra, manual]).
%% A datagram's or an echo request's refusals of a send: its path's (erx_net_frame:path/3,
%% `eacces` for a broadcast destination as FreeBSD refuses one without SO_BROADCAST; udp/5,
%% echo/5), the driver's full credit, and the socket protocol's `badarg`.
-define(DATAGRAM_REASONS, [edestaddrreq, emsgsize, enobufs, enetunreach, ehostunreach, eaddrnotavail, eacces,
                           einval, badarg]).
-define(MAX_INTERFACES, 64).
-define(MAX_ADDRS, 64).
%% An interface's routes: one per address (64), its lease's (erx_dhcp4_core's 32), its
%% manual ones (64), and room for router advertisements'.
-define(MAX_ROUTES, 256).
-define(MAX_METRIC, 16#ffffffff).
-define(IFNAMSIZ, 15).
%% The largest UDP payload and the largest echo data of an IPv4 datagram.
-define(MAX_UDP, 65527).
-define(MAX_ECHO_DATA, 65507).
%% The ends of a connection: `closed` without an error, or the error that ended it, an
%% ICMP soft error among them (`enoprotoopt` for a parameter problem: erx_tcp_icmp,
%% erx_icmp4, erx_icmp6).
-define(END_REASONS, [closed, econnreset, econnaborted, econnrefused, etimedout, ehostunreach, enetunreach, enoprotoopt,
                      epipe, timeout]).
%% The most send credit a connection may hold out, past the largest send buffer FreeBSD's
%% sbreserve allows (sb_max_adj, about 1.78 MiB).
-define(MAX_SEND_CREDIT, 2097152).
-define(SHUTDOWN_REASONS, [enotconn, badarg | ?END_REASONS]).
%% A listener's answers to an accept: a connection that ended before it was handed out,
%% the deadline, and the socket protocol's `badarg`.
-define(ACCEPT_REASONS, [econnaborted, timeout, badarg]).
-define(PIECE, 65536).
-define(MAX_PIECES, 64).
-define(IS_BYTE(X), (is_integer(X) andalso X >= 0 andalso X =< 255)).

-doc """
Checks the grant's answer `Answer` to a call of `Operation`, the grant being `Grant`;
answers the reply rebuilt from its checked parts, or the check that refused it.
""".
-spec answer(atom(), pid(), term()) -> {ok, term()} | {refused, check()}.
answer(Operation, Grant, Answer) when is_atom(Operation), is_pid(Grant) ->
    case reply_type(Operation) of
        {ok, Type} -> admit(Type, Grant, Answer);
        none -> {refused, operation}
    end.

-doc """
Checks `Message`, taken by the resolver loader, as a change message of `Grant`, whose
domain's messages arrive by `Origin`; answers the checked resolver, or the check that
refused it.
""".
-spec change(origin(), pid(), term()) -> {ok, erx_inet:resolver()} | {refused, check()}.
change(local, Grant, {erx_net_resolver, Grant, Answer}) ->
    resolver(Answer);
change(Origin, Grant, {erx_origin, D, {erx_net_resolver, Grant, Answer}}) when Origin =/= local, D =:= Origin ->
    resolver(Answer);
change(_Origin, _Grant, _Message) ->
    {refused, origin}.

-doc """
Takes `Message`, received by the socket process of `Socket`, a socket of kind `Kind`
whose grant's domain's messages arrive by `Origin`: the push it carries, `unknown` when
it is not that socket's, or the check that refused it.
""".
-spec push(kind(), origin(), pid(), term()) -> {ok, push()} | unknown | {refused, check()}.
push(Kind, local, Socket, {erx_net, Socket, Body}) ->
    body(Kind, Body);
push(Kind, Origin, Socket, {erx_origin, D, {erx_net, Socket, Body}}) when Origin =/= local, D =:= Origin ->
    body(Kind, Body);
push(_Kind, _Origin, _Socket, _Message) ->
    unknown.

body(_Kind, {reply, N, Result}) when is_integer(N), N >= 0 -> {ok, {reply, N, Result}};
body(tcp, {data, Pieces}) ->
    case pieces(Pieces, 0, 0) of
        ok -> {ok, {data, Pieces}};
        error -> {refused, push}
    end;
body(tcp, eof) -> {ok, eof};
%% erx-seed: net-sock-credit-bound
body(tcp, {credit, Bytes}) when is_integer(Bytes), Bytes > 0, Bytes =< ?MAX_SEND_CREDIT ->
    {ok, {credit, Bytes}};
body(tcp, {error, Reason}) ->
    case lists:member(Reason, ?END_REASONS) of
        true -> {ok, {error, Reason}};
        false -> {refused, push}
    end;
body(udp, {datagram, {A, B, C, D}, Port, Data})
  when ?IS_BYTE(A), ?IS_BYTE(B), ?IS_BYTE(C), ?IS_BYTE(D), is_integer(Port), Port >= 0, Port =< 16#ffff,
       %% erx-seed: net-sock-push-bound
       is_binary(Data), byte_size(Data) =< ?MAX_UDP ->
    {ok, {datagram, {A, B, C, D}, Port, Data}};
body(icmp, {echo, {A, B, C, D}, Ttl, Seq, Data})
  when ?IS_BYTE(A), ?IS_BYTE(B), ?IS_BYTE(C), ?IS_BYTE(D), ?IS_BYTE(Ttl), is_integer(Seq), Seq >= 0,
       Seq =< 16#ffff, is_binary(Data), byte_size(Data) =< ?MAX_ECHO_DATA ->
    {ok, {echo, {A, B, C, D}, Ttl, Seq, Data}};
body(_Kind, _) -> {refused, push}.

%% A proper list of at most ?MAX_PIECES binaries, of 1 to ?PIECE bytes in all.
pieces([], Count, Bytes) when Count > 0, Bytes > 0 -> ok;
pieces([Piece | Rest], Count, Bytes) when is_binary(Piece), Count < ?MAX_PIECES,
                                          Bytes + byte_size(Piece) =< ?PIECE ->
    pieces(Rest, Count + 1, Bytes + byte_size(Piece));
pieces(_, _, _) -> error.

-doc """
Checks `Result`, a socket's reply to a request of kind `Kind`, against that kind's reply
type; answers it rebuilt from its checked parts, or the check that refused it.
""".
-spec result(result_kind(), term()) -> {ok, term()} | {refused, check()}.
%% erx-seed: net-sock-accept-node
result({accept, Node}, {ok, Conn}) when is_pid(Conn), node(Conn) =:= Node ->
    {ok, {ok, Conn}};
result({accept, _Node}, {ok, _}) ->
    {refused, socket};
result(Kind, ok) when Kind =:= shutdown; Kind =:= setopts; Kind =:= udp_send;
                      Kind =:= udp_connect; Kind =:= echo_send; Kind =:= close ->
    {ok, ok};
result(getopts, {ok, Opts} = Answer) ->
    case erx_tcp_conn_opts:is_options(Opts) of
        true -> {ok, Answer};
        false -> {refused, shape}
    end;
result(Kind, {ok, {{A, B, C, D}, Port}})
  when (Kind =:= sockname orelse Kind =:= peername), ?IS_BYTE(A), ?IS_BYTE(B), ?IS_BYTE(C), ?IS_BYTE(D),
       is_integer(Port), Port >= 0, Port =< 16#ffff ->
    {ok, {ok, {{A, B, C, D}, Port}}};
result(Kind, {error, Reason}) ->
    case lists:member(Reason, reasons(Kind)) of
        true -> {ok, {error, Reason}};
        false -> {refused, reason}
    end;
result(_Kind, _Result) ->
    {refused, shape}.

%% The closed list of errors each kind of request may be answered with.
reasons(shutdown) -> ?SHUTDOWN_REASONS;
reasons(Kind) when Kind =:= udp_send; Kind =:= echo_send -> ?DATAGRAM_REASONS;
reasons({accept, _}) -> ?ACCEPT_REASONS;
reasons(_) -> [badarg].

%% The reply type of each operation: what its `ok` carries, and its error reasons.
reply_type(tcp_connect) -> {ok, {socket, ?CONNECT_REASONS}};
reply_type(tcp_listen) -> {ok, {socket, ?OPEN_REASONS}};
reply_type(udp_open) -> {ok, {socket, ?OPEN_REASONS}};
reply_type(icmp_open) -> {ok, {socket, ?OPEN_REASONS}};
reply_type(interfaces) -> {ok, {interfaces, ?INTERFACES_REASONS}};
reply_type(route) -> {ok, {route, ?ROUTE_REASONS}};
reply_type(resolver) -> {ok, {resolver, ?RESOLVER_REASONS}};
reply_type(watch_resolver) -> {ok, {resolver, ?RESOLVER_REASONS}};
reply_type(_) -> none.

admit({Carried, _}, Grant, {ok, Value}) ->
    case carried(Carried, Grant, Value) of
        {ok, Checked} -> {ok, {ok, Checked}};
        {refused, _} = Refused -> Refused
    end;
admit({_, Reasons}, _Grant, {error, Reason}) ->
    case lists:member(Reason, Reasons) of
        true -> {ok, {error, Reason}};
        false -> {refused, reason}
    end;
admit(_Type, _Grant, _Answer) ->
    {refused, shape}.

%% What an `ok` answer carries, checked: a socket's pid, a route, a resolver or the interfaces.
carried(socket, Grant, Pid) -> socket(Grant, Pid);
carried(route, _Grant, Answer) -> route(Answer);
carried(resolver, _Grant, Answer) -> resolver(Answer);
carried(interfaces, _Grant, Interfaces) -> interfaces(Interfaces, 0, []).

%% A proper list of at most ?MAX_INTERFACES interfaces, each rebuilt from its checked keys.
interfaces([], _Count, Acc) ->
    {ok, lists:reverse(Acc)};
interfaces([If | Rest], Count, Acc) when Count < ?MAX_INTERFACES ->
    case interface(If) of
        {ok, Checked} -> interfaces(Rest, Count + 1, [Checked | Acc]);
        error -> {refused, interface}
    end;
interfaces(_, _, _) ->
    {refused, interface}.

interface(#{name := Name, lladdr := Lladdr, mtu := Mtu, link := Link, config := Config,
            addrs := Addrs, routes := Routes})
  when (Lladdr =:= none orelse bit_size(Lladdr) =:= 48), is_binary(Name), byte_size(Name) >= 1,
       %% erx-seed: net-sock-ifname-bound
       byte_size(Name) =< ?IFNAMSIZ, is_integer(Mtu), Mtu >= 1,
       Mtu =< 16#ffff, (Link =:= up orelse Link =:= down), (Config =:= static orelse Config =:= dhcp) ->
    maybe
        true ?= ifname(Name),
        {ok, Checked} ?= addrs(Addrs, 0, []),
        {ok, CheckedRoutes} ?= routes(Routes, 0, []),
        {ok, #{name => Name, lladdr => Lladdr, mtu => Mtu, link => Link, config => Config, addrs => Checked,
               routes => CheckedRoutes}}
    else
        _ -> error
    end;
interface(_) ->
    error.

%% route get's answer, rebuilt from its five keys.
route(#{prefix := {A, B, C, D} = Prefix, plen := Plen, gateway := Gateway, ifname := Name, source := Source})
  when ?IS_BYTE(A), ?IS_BYTE(B), ?IS_BYTE(C), ?IS_BYTE(D), is_integer(Plen), Plen >= 0, Plen =< 32,
       is_binary(Name), byte_size(Name) >= 1, byte_size(Name) =< ?IFNAMSIZ, is_atom(Source) ->
    %% erx-seed: net-sock-route-source
    case gateway(Gateway) andalso ifname(Name) andalso lists:member(Source, ?SOURCES) of
        true -> {ok, #{prefix => Prefix, plen => Plen, gateway => Gateway, ifname => Name, source => Source}};
        false -> {refused, route}
    end;
route(_) ->
    {refused, route}.

gateway(none) -> true;
gateway({A, B, C, D}) -> ?IS_BYTE(A) andalso ?IS_BYTE(B) andalso ?IS_BYTE(C) andalso ?IS_BYTE(D);
gateway(_) -> false.

ifname(Name) ->
    lists:all(fun(C) -> (C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z) orelse (C >= $0 andalso C =< $9)
                            orelse C =:= $. orelse C =:= $- orelse C =:= $_ end,
              binary_to_list(Name)).

addrs([], _Count, Acc) ->
    {ok, lists:reverse(Acc)};
addrs([Addr | Rest], Count, Acc) when Count < ?MAX_ADDRS ->
    case addr(Addr) of
        {ok, Checked} -> addrs(Rest, Count + 1, [Checked | Acc]);
        error -> error
    end;
addrs(_, _, _) ->
    error.

addr(#{addr := {A, B, C, D} = Ip, plen := Plen} = Addr)
  when ?IS_BYTE(A), ?IS_BYTE(B), ?IS_BYTE(C), ?IS_BYTE(D), is_integer(Plen), Plen >= 0, Plen =< 32 ->
    case Addr of
        #{broadcast := {E, F, G, H} = Broadcast} when ?IS_BYTE(E), ?IS_BYTE(F), ?IS_BYTE(G), ?IS_BYTE(H) ->
            {ok, #{addr => Ip, plen => Plen, broadcast => Broadcast}};
        #{broadcast := _} ->
            error;
        #{} ->
            {ok, #{addr => Ip, plen => Plen}}
    end;
addr(#{addr := Ip, plen := Plen})
  when tuple_size(Ip) =:= 8, is_integer(Plen), Plen >= 0, Plen =< 128 ->
    case lists:all(fun(W) -> is_integer(W) andalso W >= 0 andalso W =< 16#ffff end, tuple_to_list(Ip)) of
        true -> {ok, #{addr => Ip, plen => Plen}};
        false -> error
    end;
addr(_) ->
    error.

%% A proper list of at most ?MAX_ROUTES routes, each rebuilt from its five checked keys.
routes([], _Count, Acc) ->
    {ok, lists:reverse(Acc)};
routes([Route | Rest], Count, Acc) when Count < ?MAX_ROUTES ->
    case table_route(Route) of
        {ok, Checked} -> routes(Rest, Count + 1, [Checked | Acc]);
        error -> error
    end;
routes(_, _, _) ->
    error.

%% A route of an interface: a prefix and its length as an address is checked, a gateway of
%% the prefix's family or `none` on the link, its metric and one of the five sources.
table_route(#{prefix := Prefix, plen := Plen, gateway := Gateway, metric := Metric, source := Source})
  when is_integer(Metric), Metric >= 0, Metric =< ?MAX_METRIC ->
    %% erx-seed: net-sock-interfaces-route-source
    Fine = lists:member(Source, ?SOURCES) andalso addr(#{addr => Prefix, plen => Plen}) =/= error
        andalso (Gateway =:= none orelse
                 is_tuple(Gateway) andalso tuple_size(Gateway) =:= tuple_size(Prefix) andalso addr(#{addr => Gateway, plen => 0}) =/= error),
    case Fine of
        true -> {ok, #{prefix => Prefix, plen => Plen, gateway => Gateway, metric => Metric, source => Source}};
        false -> error
    end;
table_route(_) ->
    error.

%% An open's socket: a pid of the grant's node, so no other domain's process and no
%% registered name.
socket(Grant, Pid) when is_pid(Pid), node(Pid) =:= node(Grant) -> {ok, Pid};
socket(_Grant, _Socket) -> {refused, socket}.

resolver(Answer) ->
    case erx_inet:resolver_config(Answer) of
        {ok, Resolver} -> {ok, Resolver};
        {error, badarg} -> {refused, resolver}
    end.
