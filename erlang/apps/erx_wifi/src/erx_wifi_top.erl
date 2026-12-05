%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_top).
-moduledoc """
The WiFi application and its top supervisor (docs/design-wifi.md, "The WiFi domain"). The
release's boot script starts it before init's ready report, and it starts only the mint
of the `wifi` tree, which must name itself before that report: `erx_fs_mint` registered
as `erx_wifi_tree_mint` (erx_wifi_fs:start_mint/0), whose grants wait for the file
service that starts with the stack. The domain row's `-eval`,
`ok=erx_wifi_top:start_stack()`, which init runs once it holds the ready answer's facets,
starts the rest below this supervisor: `erx_wifi_sup`, the station and the chip process,
then the file service, `erx_wifi_fs`, which hands the station the tree's commands.

The supervisor is one_for_all with intensity 0: it restarts nothing. The mint's end, the
stack's or the file service's ends it, so the permanent application stops and the domain
with it, and the domain service's restart, which loads the firmware afresh and mints
every grant anew, is the one recovery. The grants are not its children: each is a child
of the `erx_fs_grants` its mint links to itself, and ends with the mint.
""".
-behaviour(application).
-behaviour(supervisor).

-export([start/2, stop/1]).
-export([start_stack/0]).
-export([start_link/0, init/1]).

-doc "The application's start: the supervisor and the mint below it.".
start(_Type, _Args) ->
    start_link().

stop(_State) ->
    ok.

-doc "Starts the supervisor, registered under its module's name, with the mint below it.".
-spec start_link() -> {ok, pid()}.
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

-doc """
Mounts the `wifi_etc` grant, the WiFi configuration, read-only at `/etc`, where the
station reads FreeBSD's `/etc/wpa_supplicant.conf` (docs/design-wifi.md, "The WiFi
domain"), and the `wifi_state` grant at its place, `/data/wifi`; then starts the
development key holder, erx_wifi_keys_dev, over the `keys` file there, only once that
mount has answered, so the holder never reads the place before the tree is there (the
data-loss rule, "Where the holder runs"); then starts `erx_wifi_sup` and `erx_wifi_fs`
below the supervisor, for the domain row's `-eval`. Any other answer than `ok` fails
the eval and so the domain's boot. The domain mounts no other facet in its namespace.
""".
-spec start_stack() -> ok.
start_stack() ->
    ok = erx_ns:mount({facet, wifi_etc}, <<"/etc">>, [ro]),
    {State, Options} = erx_ns:place(wifi_state),
    ok = erx_ns:mount({facet, wifi_state}, State, Options),
    {ok, _Holder} = supervisor:start_child(?MODULE, #{id => erx_wifi_keys_dev,
                                                      start => {erx_wifi_keys_dev, start_link,
                                                                [filename:join(State, <<"keys">>)]}}),
    {ok, _Stack} = supervisor:start_child(?MODULE, #{id => erx_wifi_sup, start => {erx_wifi_sup, start_link, []},
                                                      type => supervisor}),
    {ok, _Fs} = supervisor:start_child(?MODULE, #{id => erx_wifi_fs, start => {erx_wifi_fs, start_link, []}}),
    ok.

init([]) ->
    {ok, {#{strategy => one_for_all, intensity => 0, period => 1},
          [#{id => erx_wifi_tree_mint, start => {erx_wifi_fs, start_mint, []}}]}}.
