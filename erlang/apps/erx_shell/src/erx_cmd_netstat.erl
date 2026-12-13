%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_netstat).
-moduledoc """
`netstat -r [-n]`: lists the network stack's routes, as FreeBSD's `netstat -rn` lists
its routing table (usr.bin/netstat/route.c; docs/design-network-stack.md, "Routes root
adds"). The routes come from the `net` grant's `interfaces` operation through
erx_inet:call/1, which checks the answer (erx_sock_admit): every route of every
interface, with its gateway, metric and source. Any holder of `net` may read it.

The layout is FreeBSD's: `Routing tables`, then for each family that has a route a
blank line, `Internet:` or `Internet6:`, the column heads and a line per route, sorted
by prefix and length as FreeBSD's tree walk orders them. The destination column is 18
wide for IPv4 and 33 for IPv6, the gateway column 18 and 29, flags 6 and the interface
12, right-aligned and cut at 12, each column followed by a space and each text wider
than its column pushing the next one right, as p_sockaddr's protrusion does
(route.c:186-235, :366-397). A destination is `default` for a zero prefix of length 0,
the address alone for a host route (length 32 or 128), and `A.B.C.D/LEN` with its host
bits cleared otherwise (netname4, route.c:573-606). The gateway is the gateway's address,
or `link#IFNAME` for a route on the link, where FreeBSD prints `link#` and the
interface's index, which erXos interfaces do not have. The flags are `U` for every
route, `G` for one through a gateway, `H` for a host route, and `S` for a `static` or
`manual` route; an address's own subnet route (`connected`) and a lease's or a router
advertisement's carry no `S`, where FreeBSD marks `dhclient`'s routes `S` too. There is
no `Expire` value, since no route of the table expires. A link-local IPv6 prefix is
printed without FreeBSD's `%IFNAME` scope.

The rows are the interfaces' published routes and nothing else: `route get` of an
address of the stack answers a host route on `lo0` that no interface publishes, and
FreeBSD's table lists such a route for each address, so this listing has no such row
(docs/track/network-stack/route_control_build.dl). `-n` is accepted and changes nothing,
since no address is ever resolved to a name; any other flag, or no `-r`, is a usage
error: the other listings of FreeBSD's netstat are not offered. Interface names are
written through the field escape (erx_text:escape_field/1), although the answer check
already holds them to letters, digits, `.`, `-` and `_`.

lines/1 is the pure decision; run/2 reads the grant.
""".
-behaviour(erx_cmd).

-erx_command(netstat).
-erx_usage("netstat -r [-n]").
-erx_needs([net]).

-export([run/2]).
-export([lines/1]).

%% Column widths of netstat's -n layout, each followed by one space (route.c:186-235).
-define(FLAGS_WIDTH, 6).
-define(IFACE_WIDTH, 12).
-define(EXPIRE_WIDTH, 6).

-doc false.
run(Args, Ctx) ->
    case erx_cmd:getopt(Args, "rn") of
        {ok, Flags, []} ->
            case lists:member($r, Flags) of
                true -> show(Ctx);
                false -> {error, usage}
            end;
        _ ->
            {error, usage}
    end.

show(Ctx) ->
    case erx_inet:call(interfaces) of
        {ok, Interfaces} ->
            erx_cmd:write(Ctx, lines(Interfaces));
        {error, Reason} ->
            erx_cmd:report(Ctx, <<"network stack">>, Reason),
            {error, {reported, <<"1">>}}
    end.

-doc """
The listing of Interfaces, as the `interfaces` operation answers them, checked: the
title, then each family that has a route.
""".
-spec lines([map()]) -> iodata().
lines(Interfaces) ->
    Routes = lists:sort([{Prefix, Plen, Name, Route}
                         || #{name := Name, routes := Rs} <- Interfaces,
                            #{prefix := Prefix, plen := Plen} = Route <- Rs]),
    {Inet, Inet6} = lists:partition(fun({Prefix, _, _, _}) -> tuple_size(Prefix) =:= 4 end, Routes),
    [<<"Routing tables\n">>,
     family(<<"Internet">>, {18, 18}, Inet),
     family(<<"Internet6">>, {33, 29}, Inet6)].

family(_Name, _Widths, []) ->
    [];
family(Name, {Dst, Gw} = Widths, Routes) ->
    [$\n, Name, <<":\n">>,
     pad(<<"Destination">>, Dst), $\s, pad(<<"Gateway">>, Gw), $\s, pad(<<"Flags">>, ?FLAGS_WIDTH), $\s,
     right(<<"Netif">>, ?IFACE_WIDTH), $\s, right(<<"Expire">>, ?EXPIRE_WIDTH), $\n,
     [row(Widths, Ifname, Route) || {_, _, Ifname, Route} <- Routes]].

%% One route's line: each of the first three columns pads to its width less what the
%% column before it overran, or overruns in turn (p_sockaddr's protrusion).
row({DstWidth, GwWidth}, Ifname, #{prefix := Prefix, plen := Plen, gateway := Gateway, source := Source}) ->
    Name = erx_text:escape_field(Ifname),
    Host = Plen =:= bit_size(address_bytes(Prefix)),
    {Dst, Over1} = column(destination(Prefix, Plen, Host), DstWidth),
    {Gw, Over2} = column(gateway(Gateway, Name), GwWidth - Over1),
    Flags = [$U] ++ [$G || Gateway =/= none] ++ [$H || Host] ++ [$S || Source =:= static orelse Source =:= manual],
    [Dst, Gw, pad(list_to_binary(Flags), ?FLAGS_WIDTH - Over2), $\s, right(cut(Name, ?IFACE_WIDTH), ?IFACE_WIDTH), $\n].

%% A column's text and the space after it, and how far it overran Width; a negative
%% width, which an earlier overrun leaves, takes the text as it is (p_sockaddr).
column(Text, Width) when Width < 0 ->
    {[Text, $\s], 0};
column(Text, Width) ->
    {[pad(Text, Width), $\s], max(0, byte_size(Text) - Width)}.

destination(Prefix, 0, _Host) when Prefix =:= {0, 0, 0, 0}; Prefix =:= {0, 0, 0, 0, 0, 0, 0, 0} ->
    <<"default">>;
destination(Prefix, _Plen, true) ->
    list_to_binary(inet:ntoa(Prefix));
destination(Prefix, Plen, false) ->
    iolist_to_binary([inet:ntoa(masked(Prefix, Plen)), $/, integer_to_binary(Plen)]).

gateway(none, Name) -> iolist_to_binary([<<"link#">>, Name]);
gateway(Address, _Name) -> list_to_binary(inet:ntoa(Address)).

masked(Prefix, Plen) ->
    Bytes = address_bytes(Prefix),
    Bits = bit_size(Bytes),
    <<Kept:Plen, _/bitstring>> = Bytes,
    address(<<Kept:Plen, 0:(Bits - Plen)>>).

address_bytes({A, B, C, D}) -> <<A, B, C, D>>;
address_bytes({A, B, C, D, E, F, G, H}) -> <<A:16, B:16, C:16, D:16, E:16, F:16, G:16, H:16>>.

address(<<A, B, C, D>>) -> {A, B, C, D};
address(<<A:16, B:16, C:16, D:16, E:16, F:16, G:16, H:16>>) -> {A, B, C, D, E, F, G, H}.

pad(Text, Width) ->
    [Text, binary:copy(<<$\s>>, max(0, Width - byte_size(Text)))].

right(Text, Width) ->
    [binary:copy(<<$\s>>, max(0, Width - byte_size(Text))), Text].

cut(Text, Width) when byte_size(Text) > Width -> binary:part(Text, 0, Width);
cut(Text, _Width) -> Text.
