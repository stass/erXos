%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_top).
-moduledoc """
The WiFi application and its top supervisor (docs/design-wifi.md, "The WiFi domain"). The
release's boot script starts it before init's ready report, and it starts only the two
mints, which must name themselves before that report: the `wpa_admin` facet's,
erx_wpa_admin_facet, whose facets find the key holder at each request, and the `wifi`
tree's, `erx_fs_mint` registered as `erx_wifi_tree_mint` (erx_wifi_fs:start_mint/0),
whose grants wait for the file service that starts with the stack. The domain row's `-eval`,
`ok=erx_wifi_top:start_stack()`, which init runs once it holds the domain's facets,
starts the rest below this supervisor: `erx_wifi_sup`, the station and the chip process,
then the file service, `erx_wifi_fs`, which hands the station the tree's commands.

The supervisor is one_for_all with intensity 0: it restarts nothing. A mint's end, the
stack's or the file service's ends it, so the permanent application stops and the domain
with it, and the domain service's restart, which loads the firmware afresh and mints
every grant anew, is the one recovery. The grants are not its children: each is a child
of the `erx_fs_grants` its mint links to itself, and ends with the mint.
""".
-behaviour(application).
-behaviour(supervisor).

-export([start/2, stop/1]).
-export([start_stack/0, start_stack/1]).
-export([start_link/0, init/1]).

-doc "The application's start: the supervisor and the mints below it.".
start(_Type, _Args) ->
    start_link().

stop(_State) ->
    ok.

-doc "Starts the supervisor, registered under its module's name, with the mint below it.".
-spec start_link() -> {ok, pid()}.
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

-doc """
Waits for the `wifi_etc` and `wifi_state` grants in the domain's facet registry
(await_grants/1), then mounts `wifi_etc`, the WiFi configuration, read-only at `/etc`, where
the station reads FreeBSD's `/etc/wpa_supplicant.conf` (docs/design-wifi.md, "The WiFi
domain"), and `wifi_state` at its place, `/data/wifi`; then starts the development key
holder, erx_wifi_keys_dev, over the `keys` file there, so the holder never reads the
place before the tree is there (the data-loss rule, "Where the holder runs"); then
starts `erx_wifi_sup` and `erx_wifi_fs` below the supervisor, for the domain row's
`-eval`. A mount of a facet the registry does not hold yet answers `ok` and its every
read `eio` (erx_ns), so the wait comes first. Any other answer than `ok` fails the eval
and so the domain's boot. The domain mounts no other facet in its namespace.
""".
-spec start_stack() -> ok.
start_stack() ->
    start_stack(#{}).

-doc """
start_stack/0 with the stand-ins of Options, which a hosted test sets: `top`, the
supervisor the three start below (this module's); `mount`, the namespace's mount
(erx_ns:mount/3); `holder`, the holder's start from its file's path
(erx_wifi_keys_dev:start_link/1); and `stack`, erx_wifi_sup's options. The wait for the
grants is the registry's whatever Options holds.
""".
-spec start_stack(#{top => pid() | atom(), mount => fun((term(), binary(), [erx_ns:option()]) -> ok),
                    holder => fun((binary()) -> {ok, pid()}), stack => map()}) -> ok.
start_stack(Options) ->
    Top = maps:get(top, Options, ?MODULE),
    Mount = maps:get(mount, Options, fun erx_ns:mount/3),
    Holder = maps:get(holder, Options, fun erx_wifi_keys_dev:start_link/1),
    ok = await_grants([wifi_etc, wifi_state]),
    ok = Mount({facet, wifi_etc}, <<"/etc">>, [ro]),
    {State, Rights} = erx_ns:place(wifi_state),
    ok = Mount({facet, wifi_state}, State, Rights),
    {ok, _Holder} = supervisor:start_child(Top, #{id => erx_wifi_keys_dev,
                                                  start => {erlang, apply, [Holder, [filename:join(State, <<"keys">>)]]}}),
    {ok, _Stack} = supervisor:start_child(Top, #{id => erx_wifi_sup, type => supervisor,
                                                 start => {erx_wifi_sup, start_link, [maps:get(stack, Options, #{})]}}),
    {ok, _Fs} = supervisor:start_child(Top, #{id => erx_wifi_fs, start => {erx_wifi_fs, start_link, []}}),
    ok.

%% Returns once the registry holds a facet of each of Names, the storage domain's grants,
%% which reach the domain once that domain is ready, whenever that is. The wait has no
%% deadline (docs/design-recovery.md, "WiFi"), and a grant not held at once is logged as
%% awaited, so a grant that never comes shows as a wait in the log, never as an eio.
await_grants(Names) ->
    lists:foreach(fun await_grant/1, Names).

await_grant(Name) ->
    case erx_facets:find(Name) of
        Facet when is_pid(Facet) -> ok;
        _None -> logger:notice("wifi: waiting for the ~ts grant", [Name])
    end,
    {ok, _Facet} = erx_facets:await(Name, none, infinity),
    ok.

init([]) ->
    {ok, {#{strategy => one_for_all, intensity => 0, period => 1},
          [#{id => erx_wpa_admin_facet, start => {erx_wpa_admin_facet, start_link, []}},
           #{id => erx_wifi_tree_mint, start => {erx_wifi_fs, start_mint, []}}]}}.
