%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_net).
-moduledoc """
The stack's face towards its clients (docs/design-network-stack.md, "Running on a
development host", "Addresses and routes"):

* `local_grant/0` is what `erx_net_client`'s `grant` key names on a node that runs the
  stack itself, `{erx_net, local_grant, []}`;
* `mint_grant/4` starts the grant of another domain, the one function the network
  service's mint calls when the system domain introduces a client ("The grant's
  contract");
* `interfaces/0` is the read path of the interfaces' state, which `ifconfig` and
  `netstat -rn` show and the resolver reads its name servers from: each interface's own `status`
  answer (erx_net_if_core), in `inet`'s address forms. Each interface answers for itself,
  so an answer is one interface's state at one moment, and no reader depends on how the
  stack's tables lay out their rows. An interface that ends while it is asked is left
  out, since it no longer exists;
* `add_route/3` and `delete_route/2,3` add and delete the routes root adds
  (docs/design-network-stack.md, "Routes root adds"): each chooses the interface on the
  configuration snapshot every sender reads, and asks it, whose step decides;
* `route/1` is `route get`, the grant's `{route, Dst}`: the route a destination's packets
  take, read from that snapshot through erx_net_frame:way/4, the choice every sender's
  path makes, asking no interface.
""".

-export([local_grant/0, mint_grant/4, interfaces/0, add_route/3, delete_route/2, delete_route/3, route/1]).
-export([public/1]).

-export_type([interface/0]).

-doc """
One interface as `interfaces/0` answers it: its name, link-layer address (`none` for the
loopback interface, `lo0`, which has none) and MTU; its
link state; whether its IPv4 configuration is static or from DHCP; its addresses, each
with its prefix length and, for IPv4, its subnet's broadcast address; its routes, each
with its gateway or `none` for a route on the link, its metric and its source; and its lease's name servers and
search list, empty without a lease.
""".
-type interface() :: #{name := term(), lladdr := <<_:48>> | none, mtu := pos_integer(),
                       link := up | down, config := static | dhcp,
                       addrs := [#{addr := inet:ip_address(), plen := 0..128,
                                   broadcast => inet:ip4_address()}],
                       routes := [#{prefix := inet:ip_address(), plen := 0..128,
                                    gateway := inet:ip_address() | none, metric := non_neg_integer(),
                                    source := erx_net_route:source()}],
                       dns := [inet:ip4_address()], search := [binary()]}.

-doc "The node's own grant, `local`, which erx_net_sup started; its messages arrive bare, from the origin `local`.".
-spec local_grant() -> {ok, pid(), local} | {error, enotconn}.
local_grant() ->
    case whereis(erx_net_grant) of
        undefined -> {error, enotconn};
        Pid -> {ok, Pid, local}
    end.

-doc """
Starts the grant of the domain `Grantee` within `Limits`, through the runtime's
start_grant/2, under the stack's grant supervisor. The grant exports itself to `Grantee`
with send alone through `Exports`, the export table's module (erx_dist, or a host test's
stand-in), before its start returns (erx_net_grant:start_link/2), so the grantee can
reach the grant before anyone hands its pid out and can do nothing else with it; a
refused export is the answer, and no grant is left. The grant ends with `Connection`,
the port of this domain's connection to the grantee (erx_connections:connection/1), so
it never outlives the connection its grantee's calls arrive over. A grant is never
restarted, since the domain service grants a domain again only when either domain
restarts.
""".
-spec mint_grant(pos_integer(), port(), map(), module()) -> {ok, pid()} | {error, term()}.
mint_grant(Grantee, Connection, Limits, Exports)
  when is_integer(Grantee), Grantee > 0, is_port(Connection), is_map(Limits), is_atom(Exports) ->
    supervisor:start_child(erx_net_grants, [{Grantee, Connection, Exports}, Limits]).

-doc "Every interface, in the order of their names; `enotconn` when the stack is not running.".
-spec interfaces() -> {ok, [interface()]} | {error, enotconn}.
interfaces() ->
    case whereis(erx_net_tables) of
        undefined ->
            {error, enotconn};
        _ ->
            {ok, [public(Status) || {_Name, Pid} <- lists:sort(erx_net_tables:interfaces()),
                                    {ok, Status} <- [status(Pid)]]}
    end.

-doc """
Adds root's route to Prefix/Plen through Gateway on the interface whose address's subnet
holds Gateway, the most specific mask winning, as FreeBSD's `ifa_ifwithnet` chooses it
(sys/net/if.c:1933-2015); answered once that interface has published it, or refused
having changed nothing (docs/design-network-stack.md, "Routes root adds", "Refusals").
A prefix that an address's subnet route (`connected`) holds is `eexist`, as is one a
manual route holds, which the interface's claim finds; a gateway on no address's subnet
`enetunreach`; an interface that ends before it answers, `enetunreach`, since its rows
end with it, whether it ended for its own reasons or crashed on the request, which its
supervisor's report shows. The choice is made on the published rows and can be stale;
the interface's own admission decides, and the ranking settles a subnet route published
since.
""".
-spec add_route(inet:ip4_address(), 0..32, inet:ip4_address()) ->
          ok | {error, einval | enetunreach | eexist | enospc | enotconn}.
add_route(Prefix, Plen, Gateway) ->
    case {binary_address(Prefix), plen(Plen), binary_address(Gateway)} of
        {{ok, P}, {ok, L}, {ok, G}} -> on_configuration(fun(Snap) -> add(P, L, G, Snap) end);
        _ -> {error, einval}
    end.

%% An address's subnet route ranks first among its prefix's rows, so the first row of the
%% prefix is one exactly when an address holds the prefix.
add(Prefix, Plen, Gateway, Snap) ->
    Held = erx_net_route:exact(Prefix, Plen, any, erx_net_frame:routes(Snap)),
    case {Held, erx_net_frame:on_link(Gateway, Snap)} of
        {{ok, #{source := connected}}, _} -> {error, eexist};
        {_, none} -> {error, enetunreach};
        {_, {ok, Pid}} -> ask(Pid, {add, #{prefix => Prefix, plen => Plen, gateway => Gateway}})
    end.

-doc """
Deletes the route of exactly Prefix/Plen that the lookup ranks first, a learnt route as
well as a manual one: its interface is asked to delete the row through that row's
gateway, so the row deleted is the one the lookup ranks first. `esrch` when none is in
the table, `ebusy` from its interface when it is an address's own subnet route
(docs/design-network-stack.md, "Routes root adds").
""".
-spec delete_route(inet:ip4_address(), 0..32) ->
          ok | {error, einval | enetunreach | esrch | ebusy | enotconn}.
delete_route(Prefix, Plen) ->
    delete(Prefix, Plen, any).

-doc "As `delete_route/2`, the route of that prefix through Gateway.".
-spec delete_route(inet:ip4_address(), 0..32, inet:ip4_address()) ->
          ok | {error, einval | enetunreach | esrch | ebusy | enotconn}.
delete_route(Prefix, Plen, Gateway) ->
    case binary_address(Gateway) of
        {ok, G} -> delete(Prefix, Plen, G);
        error -> {error, einval}
    end.

-doc """
The route `Dst` takes (docs/design-network-stack.md, "Routes root adds", `route get`):
the route row erx_net_frame:way/4 chose for it, as for a socket's packet, the configuration
snapshot read once and no interface asked. A stack address answers its host route on the loopback
interface. It stops before socket permissions, source choice and neighbour resolution,
so it names the selection, not a promise of delivery. `enetunreach` when no route
reaches `Dst`; `einval` for anything but an IPv4 address tuple.
""".
-spec route(inet:ip4_address()) ->
          {ok, #{prefix := inet:ip4_address(), plen := 0..32, gateway := inet:ip4_address() | none,
                 ifname := term(), source := erx_net_route:source()}}
          | {error, einval | enetunreach | enotconn}.
route(Dst) ->
    case binary_address(Dst) of
        {ok, D} -> on_configuration(fun(Snap) -> route_on(D, Snap) end);
        error -> {error, einval}
    end.

%% Without `via` every way has a route: only a multicast sent `via` an interface has none.
route_on(Dst, Snap) ->
    case erx_net_frame:way(Dst, none, #{}, Snap) of
        {ok, #{route := #{prefix := Prefix, plen := Plen, gateway := Gateway, ifname := Ifname,
                          source := Source}}} ->
            {ok, #{prefix => address(Prefix), plen => Plen, gateway => address(Gateway), ifname => Ifname,
                   source => Source}};
        {error, enetunreach} = Error ->
            Error
    end.

delete(Prefix, Plen, Gateway) ->
    case {binary_address(Prefix), plen(Plen)} of
        {{ok, P}, {ok, L}} -> on_configuration(fun(Snap) -> delete(P, L, Gateway, Snap) end);
        _ -> {error, einval}
    end.

%% The row the lookup ranks first of the prefix, through Gateway unless it is `any`, asked
%% of its interface by its own gateway. A row of the snapshot has its interface there,
%% since snapshot/3 keeps only the rows of current interfaces.
delete(Prefix, Plen, Gateway, Snap) ->
    case erx_net_route:exact(Prefix, Plen, Gateway, erx_net_frame:routes(Snap)) of
        none ->
            {error, esrch};
        {ok, #{ifname := Ifname, gateway := Via}} ->
            {ok, Pid} = erx_net_frame:interface_pid(Ifname, Snap),
            ask(Pid, {delete, #{prefix => Prefix, plen => Plen, gateway => Via}})
    end.

%% Decide reads the configuration snapshot every sender builds its path from, the one
%% read of the stack's rows.
on_configuration(Decide) ->
    case whereis(erx_net_tables) of
        undefined ->
            {error, enotconn};
        _ ->
            {_Gen, Snap} = erx_net_tables:configuration(),
            Decide(Snap)
    end.

%% The interface's answer; one that ends before it answers, however it ends, is
%% `enetunreach`, since its rows end with it and the route with them.
ask(Pid, Request) ->
    try
        erx_net_if:route(Pid, Request)
    catch
        exit:_ -> {error, enetunreach}
    end.

binary_address({_, _, _, _} = Address) ->
    Parts = tuple_to_list(Address),
    case lists:all(fun(Part) -> is_integer(Part) andalso Part >= 0 andalso Part =< 255 end, Parts) of
        true -> {ok, list_to_binary(Parts)};
        false -> error
    end;
binary_address(_) ->
    error.

plen(Plen) when is_integer(Plen), Plen >= 0, Plen =< 32 -> {ok, Plen};
plen(_) -> error.

%% The interface's answer, or `gone` when it ended before it answered, however it ended:
%% no exit of an interface reaches the caller.
status(Pid) ->
    try
        erx_net_if:admin(Pid, status)
    catch
        exit:_ ->
            gone
    end.

-doc """
One interface as `interfaces/0` answers it, from the status its process answers: each
address, gateway and name server a tuple, and each route its prefix, length, gateway,
metric and source.
""".
-spec public(map()) -> interface().
public(#{addrs := Addrs, routes := Routes, dns := Dns} = Status) ->
    Status#{addrs := [public_addr(Row) || Row <- Addrs],
            routes := [#{prefix => address(Prefix), plen => Plen, gateway => address(Gateway), metric => Metric,
                         source => Source}
                       || #{prefix := Prefix, plen := Plen, gateway := Gateway, metric := Metric,
                            source := Source} <- Routes],
            dns := [address(Server) || Server <- Dns]}.

public_addr(#{addr := Addr, plen := Plen} = Row) ->
    Public = #{addr => address(Addr), plen => Plen},
    case Row of
        #{broadcast := Broadcast} -> Public#{broadcast => address(Broadcast)};
        #{} -> Public
    end.

address(<<A, B, C, D>>) -> {A, B, C, D};
address(<<A:16, B:16, C:16, D:16, E:16, F:16, G:16, H:16>>) -> {A, B, C, D, E, F, G, H};
address(none) -> none.
