%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_dhcp4).
-moduledoc """
The DHCP client process of one interface (docs/design-network-stack.md, "Addresses and
routes", "The driver"): the effect layer around erx_dhcp4_core. It starts after its
interface, under their link supervisor, takes the interface's link-layer address and MTU
from the interface's published row, and attaches to it with `{dhcp_attach, self()}`, to
which the interface answers with the link's state.

It passes on to the core only replies whose transaction id is the core's (`xid/1`), which
the core checks again; sends each action to the interface as `{dhcp, self(), Action}`, where the
interface frames messages and configures leases; and arms the clock at the core's
deadline, which the core keeps in milliseconds.

The client starts with the link down and sends nothing until the interface reports it up,
as `dhclient` waits for the link before it starts (`sbin/dhclient/dhclient.c:466-480`):
a DISCOVER sent into a link still negotiating is lost, and the next would wait out a
retransmission. A link that comes up after it was down reboots the core, as `dhclient`
starts again from INIT-REBOOT when the link comes up (`dhclient.c:302-309`): it asks
again for the lease it holds, and a link that came up on another network drops the old
address when that network refuses it or no server confirms it (erx_dhcp4_core:reboot/2).

Each lease configured is one log line, `dhcp: Name bound to Address`, as `dhclient` notes
each binding (`dhclient.c:921`); the address is written as integers, so no text of a
server reaches the log.
""".

-behaviour(gen_server).

-include("erx_dhcp4_wire.hrl").

-export([start_link/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-record(state, {name :: term(),
                iface :: pid(),
                core :: erx_dhcp4_core:core(),
                link = down :: up | down,
                armed = infinity :: erx_net_clock:armed()}).

-doc "Starts the client of interface `Name`, which must have published its row.".
-spec start_link(term()) -> {ok, pid()} | {error, term()}.
start_link(Name) ->
    gen_server:start_link(?MODULE, Name, []).

-doc false.
init(Name) ->
    {ok, #{pid := If, lladdr := Lladdr, mtu := Mtu}} = erx_net_tables:interface(Name),
    If ! {dhcp_attach, self()},
    %% The core stands unarmed, answering only xid/1, until the link is reported up,
    %% which reboots it.
    {ok, #state{name = Name, iface = If, core = fresh(Lladdr, Mtu)}}.

-doc false.
handle_call(_Request, _From, S) ->
    {reply, {error, enotsup}, S}.

-doc false.
handle_cast(_Msg, S) ->
    {noreply, S}.

-doc false.
handle_info({erx_net_if, {reply, #dhcp4{xid = Xid} = Msg}}, #state{core = Core} = S) ->
    case erx_dhcp4_core:xid(Core) of
        Xid -> {noreply, arm(step({reply, Msg}, S))};
        _ -> {noreply, S}
    end;
handle_info({erx_net_if, {link, up}}, #state{link = down, core = Core} = S) ->
    {noreply, arm(S#state{link = up, core = erx_dhcp4_core:reboot(Core, now_ms())})};
handle_info({erx_net_if, {link, State}}, S) ->
    {noreply, S#state{link = State}};
handle_info({erx_net_clock, hint}, S) ->
    %% The core ignores a timeout before its deadline, so a stale hint changes nothing.
    {noreply, arm(step(timeout, S#state{armed = erx_net_clock:hinted(S#state.armed)}))};
handle_info(_Msg, S) ->
    {noreply, S}.

fresh(Lladdr, Mtu) ->
    Gen = erx_net_rand:new(erx_net_clock:entropy(16)),
    erx_dhcp4_core:new(Lladdr, Mtu, Gen, now_ms()).

step(Event, #state{name = Name, iface = If, core = Core0} = S) ->
    {Core, Actions} = erx_dhcp4_core:step(Event, Core0, now_ms()),
    lists:foreach(fun(Action) -> report(Name, Action), If ! {dhcp, self(), Action} end, Actions),
    S#state{core = Core}.

report(Name, {configure, #{addr := <<A, B, C, D>>}}) ->
    logger:notice("dhcp: ~w bound to ~ts", [Name, inet:ntoa({A, B, C, D})]);
report(_Name, _Action) ->
    ok.

arm(#state{core = Core, armed = Armed} = S) ->
    Next = case erx_dhcp4_core:next_deadline(Core) of
               infinity -> infinity;
               Ms -> Ms * 1000
           end,
    S#state{armed = erx_net_clock:arm_by(Next, Armed)}.

now_ms() ->
    erx_net_clock:now() div 1000.
