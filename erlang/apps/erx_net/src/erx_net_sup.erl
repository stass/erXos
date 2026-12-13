%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_net_sup).
-moduledoc """
The stack's supervisors (docs/design-network-stack.md, "The process tree"), one module for
its three levels:

```text
erx_net_sup  (one_for_one, intensity 0)
 |- erx_net_tables
 |- erx_net_grants  (simple_one_for_one): the minted grants, temporary
 |- erx_net_interfaces  (one_for_one)
 |   |- link supervisor per interface, its id the interface's name  (rest_for_one)
 |       |- erx_net_driver over its transport
 |       |- erx_net_if
 |       |- erx_dhcp4, when the interface is configured for DHCP
 |- the runtime's children (erx_net_runtime:children/1): the node's grant `local`, and
    on erXos the mints of `net`, `network_ctl` and `network`
```

Every child of `erx_net_sup` is permanent and none is restarted: the end of any of them,
the interfaces supervisor giving up included, ends the stack and every grant with it.
Where the application is permanent, as in the network domain, the domain ends with it,
and the domain service's restart grants every client anew; where it is temporary, as in
the system domain, the node runs on without a stack. A restart at the top
would leave the minted grants dead, since they are temporary and not made again, and a
restarted mint would name itself after the domain's ready report, which no report
carries. The supervisors
are registered, `erx_net_grants` for erx_net:mint_grant/4 and `erx_net_interfaces` for the
driver-control facet, whose units name a link by its interface (erx_net_erxos).

Ordinary failures stay below the top. A link supervisor is a permanent child of
`erx_net_interfaces` under its interface's name, so a link restarts there, and a stop
through the driver-control facet (supervisor:terminate_child/2) keeps its place for the
start that builds it again (supervisor:restart_child/2).

A link is started by `start_link_sup/1` alone, at the stack's start and at every restart:
its driver first, then, once the driver runs, its interface and DHCP client. A driver whose
transport has nothing to drive answers `ignore`, and so does its link, so the stack runs
without that interface and no interface ever starts without its driver. The driver is the
link's significant child: its end, for any reason, ends the link (`auto_shutdown`), and the
interfaces supervisor starts the link again through `start_link_sup/1`, which resets the
device and restarts the interface and its DHCP client, which lose only soft state. An
interface's or DHCP client's crash is the link supervisor's to restart, and leaves the
driver running.

A driver lives a second at the least (erx_net_driver, "The hold"), so a link whose medium
fails at every start restarts once a second, and the interfaces supervisor's intensity is
what its links can reach that way, `erx_net_driver:starts_within/1` for each over its
period: a dead device or far end never makes it give up. What ends a link faster adds to
the count, and once the interfaces supervisor gives up, the stack ends: a transport whose
`init` fails at a restart, or an interface or DHCP client crashing past the link's own
intensity.

Listeners, datagram sockets under a grant and the port mapper join the tree as they are
written.

The configuration, a map: `interfaces`, a list of `#{name, transport := {Module, Config},
ip4, ingress}`; `clock` (`monotonic` when absent); `runtime`, the runtime seam's module
(`erx_net_local` when absent). The clock and the runtime are chosen before any process
starts; a module the build does not hold stops the start with `{error, {seam, Key,
Module}}`.

The stack always runs the loopback interface, `lo0`, over erx_net_loop, first among the
interfaces (docs/design-network-stack.md, "Loopback"). An entry of `interfaces` named `lo0`
gives only its addresses: a static `ip4`, an address and prefix length with no gateway, in
place of 127.0.0.1/8, and `ingress`. An `lo0` entry with any other key, or with any other
`ip4`, `dhcp` among them, stops the start before any process starts with `{error, {lo0,
Key}}`, as FreeBSD's `ifconfig_lo0` only sets lo0's addresses on the lo0 the kernel made.
`lo0` is the stack's own and no interface of the runtime's: the runtime's children are given
the interfaces other than `lo0`.
""".

-behaviour(supervisor).

-export([start_link/1, runtime/0]).
-export([init/1, start_link_sup/1]).

-define(RUNTIME, {?MODULE, runtime}).
-define(LINKS_PERIOD_S, 5).
-define(LOOPBACK, lo0).

-type interface() :: #{name := term(), transport := {module(), map()},
                       ip4 := dhcp | map(), ingress => map()}.
%% The configuration's entry for lo0, which gives only its addresses.
-type loopback() :: #{name := lo0, ip4 => map(), ingress => map()}.

-doc "Chooses the seams and starts the stack with its interfaces.".
-spec start_link(#{interfaces := [interface() | loopback()], clock => erx_net_clock:source(),
                   runtime => module()}) -> {ok, pid()} | {error, term()}.
start_link(#{interfaces := Configured} = Config) ->
    Runtime = maps:get(runtime, Config, erx_net_local),
    maybe
        {ok, Loopback, Others} ?= with_loopback(Configured),
        ok ?= erx_net_clock:select(maps:get(clock, Config, monotonic)),
        {module, Runtime} ?= code:ensure_loaded(Runtime),
        ok = persistent_term:put(?RUNTIME, Runtime),
        supervisor:start_link(?MODULE, {stack, Loopback, Others})
    else
        {error, {lo0, _}} = Refused -> Refused;
        {error, {seam, _, _}} = Seam -> Seam;
        {error, {clock, _}} = Clock -> Clock;
        {error, _} -> {error, {seam, runtime, Runtime}}
    end.

-doc "The runtime seam's module this node's stack runs on.".
-spec runtime() -> module().
runtime() ->
    persistent_term:get(?RUNTIME).

-doc false.
init({stack, Loopback, Others}) ->
    Children = [#{id => erx_net_tables, start => {erx_net_tables, start_link, []}},
                #{id => erx_net_grants, type => supervisor,
                  start => {supervisor, start_link, [{local, erx_net_grants}, ?MODULE, grants]}},
                #{id => erx_net_interfaces, type => supervisor,
                  start => {supervisor, start_link, [{local, erx_net_interfaces}, ?MODULE,
                                                     {interfaces, Loopback ++ Others}]}}
                | [#{id => Id, start => Start, restart => permanent}
                   || {Id, Start} <- (runtime()):children(Others)]],
    {ok, {#{strategy => one_for_one, intensity => 0, period => 1}, Children}};
init(grants) ->
    Grant = #{id => grant, start => {runtime(), start_grant, []}, restart => temporary},
    {ok, {#{strategy => simple_one_for_one}, [Grant]}};
init({interfaces, Interfaces}) ->
    Children = [#{id => Name, type => supervisor, start => {?MODULE, start_link_sup, [If]},
                  restart => permanent}
                || #{name := Name} = If <- Interfaces],
    Intensity = length(Interfaces) * erx_net_driver:starts_within(?LINKS_PERIOD_S),
    {ok, {#{strategy => one_for_one, intensity => Intensity, period => ?LINKS_PERIOD_S},
          Children}};
init({link, #{name := Name, transport := {Transport, TransportConfig}}}) ->
    Driver = #{id => driver, start => {erx_net_driver, start_link, [Name, Transport, TransportConfig]},
               restart => temporary, significant => true},
    {ok, {#{strategy => rest_for_one, auto_shutdown => any_significant}, [Driver]}}.

%% The configured interfaces split into the loopback interface, as the stack runs it, and
%% the others; or {error, {lo0, Key}} for the first key a configured lo0 may not give. A
%% pure function of the configuration.
%%
%% lo0 runs over erx_net_loop with 127.0.0.1/8, and a configured lo0 gives only its name,
%% a static ip4 with no gateway in place of that address, and ingress. As on FreeBSD, the
%% kernel's vnet_loif_init creates lo0 itself (if_loop.c:143-155), and network.subr gives
%% it 127.0.0.1/8 unless ifconfig_lo0, which only sets addresses, says otherwise
%% (libexec/rc/network.subr:684-690). A second configured lo0 is left for the interfaces
%% supervisor to refuse as it refuses any repeated name.
-spec with_loopback([interface() | loopback()]) ->
          {ok, [interface()], [interface()]} | {error, {lo0, term()}}.
with_loopback(Configured) ->
    {Loopbacks, Others} =
        lists:partition(fun(#{name := Name}) -> Name =:= ?LOOPBACK end, Configured),
    case [Key || Lo0 <- Loopbacks, {Key, _} = Pair <- maps:to_list(Lo0),
                 not loopback_key(Pair)] of
        [Key | _] ->
            {error, {lo0, Key}};
        [] ->
            Default = #{name => ?LOOPBACK, transport => {erx_net_loop, #{}},
                        ip4 => #{addr => <<127, 0, 0, 1>>, plen => 8}},
            %% With no lo0 configured, the stack's own lo0 is the default as it stands.
            Given = case Loopbacks of
                        [] -> [#{}];
                        _ -> Loopbacks
                    end,
            {ok, [maps:merge(Default, Lo0) || Lo0 <- Given], Others}
    end.

%% Whether a configured lo0 may give the key and value: its name, a static ip4 of an
%% address and prefix length alone, or ingress.
loopback_key({name, _}) -> true;
loopback_key({ip4, Ip4}) -> is_map(Ip4) andalso maps:without([addr, plen], Ip4) =:= #{};
loopback_key({ingress, _}) -> true;
loopback_key({_Key, _Value}) -> false.

-doc """
Starts one interface's link supervisor with its driver, then, once the driver runs, the
interface and its DHCP client after it, in the `rest_for_one` order of the design. A
driver that answered `ignore` is no child, which leaves nothing to run, and the link
answers `ignore`.
""".
-spec start_link_sup(interface()) -> {ok, pid()} | ignore | {error, term()}.
start_link_sup(#{name := Name, ip4 := Ip4} = If) ->
    IfConfig = maps:with([ip4, ingress], If),
    Rest = [#{id => interface, start => {erx_net_if, start_link, [Name, IfConfig]}}
            | [#{id => erx_dhcp4, start => {erx_dhcp4, start_link, [Name]}} || Ip4 =:= dhcp]],
    maybe
        {ok, Sup} ?= supervisor:start_link(?MODULE, {link, If}),
        case supervisor:which_children(Sup) of
            [{driver, Driver, worker, _}] when is_pid(Driver) -> start_children(Sup, Driver, Rest);
            [] -> stop_link(Sup, ignore)
        end
    end.

%% The link's children after its driver, in order; one that fails ends the link, and its
%% reason is the link's. A child that failed because the driver ended under it, a driver
%% crashing in its first second, leaves a link that is ending already: it is answered as
%% started, and its parent restarts it as any link whose driver ended, so that a driver's
%% end never fails a link's start, the stack's own start included.
start_children(Sup, _Driver, []) ->
    {ok, Sup};
start_children(Sup, Driver, [Child | Rest]) ->
    case start_child(Sup, Child) of
        {ok, _Pid} ->
            start_children(Sup, Driver, Rest);
        %% The driver is the link supervisor's significant child, so with the driver gone
        %% the supervisor is ending or has ended, which is why its child failed or its
        %% call did; its parent sees it end.
        {error, _Reason} = Error ->
            case is_process_alive(Driver) of
                true -> stop_link(Sup, Error);
                false -> {ok, Sup}
            end
    end.

%% supervisor:start_child/2, with a supervisor that ended under the call, after its driver,
%% answered as an error rather than raised.
start_child(Sup, Child) ->
    try supervisor:start_child(Sup, Child)
    catch exit:Reason -> {error, Reason}
    end.

%% Ends a link supervisor the caller, its parent, has not taken as a child, unlinked first
%% so that its end reaches the parent as no exit signal, and answers Answer.
stop_link(Sup, Answer) ->
    unlink(Sup),
    ok = proc_lib:stop(Sup),
    Answer.
