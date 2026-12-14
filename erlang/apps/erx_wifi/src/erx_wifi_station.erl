%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_station).
-moduledoc """
The station (docs/design-wifi.md, "The station"): the process around erx_wifi_sta's
pure step, which decides everything. The process performs the step's actions, sending a
request to the chip process, answering a `ctl` writer or logging a refused start; owns
the step's timers, one for each deadline (erx_wifi_sta:deadline()); and gives each step the
time and a fresh reference, and an EAPOL frame's step 32 random bytes, message 2's SNonce.

erx_wifi_sup starts it before the chip process, which sends it `{chip, Description}`
once its firmware runs and before it offers `wlan0` ("The chip's description"), to the
station's registered name, so a chip process that finds no station ends instead of
leaving `/proc` without its chip. The chip process's indications (erx_wifi_mlme) arrive
as messages too, and the station's requests go to the chip process's registered name.

The description is kept as the chip process sent it and none of it is parsed: the
firmware's texts stay the bytes the firmware sent, which reach a sink only through that
sink's escaping function. view/1 answers erx_wifi_sta's view; ctl/1 is a `ctl` write,
answered when the step answers it.

The station reads the configuration, `/etc/wpa_supplicant.conf` in the domain's own
namespace, where erx_wifi_top mounts the read-only `wifi_etc` grant, as it starts and
for each `reconfigure` the step asks it to (read_conf/1): never more than
`wifi_conf_max` + 1 bytes, enough for erx_wpa_conf to tell a file past the limit, so a
larger file costs no more than that to refuse.
""".
-behaviour(gen_server).

-export([start_link/0, start_link/1, view/1, ctl/1, read_conf/1]).
-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2, format_status/1]).
-export_type([view/0]).

-include("generated/erx_abi.hrl").

-doc "What the station reports: erx_wifi_sta's view.".
-type view() :: erx_wifi_sta:view().

-doc "Starts the station, registered under its module's name, with the default options.".
-spec start_link() -> {ok, pid()}.
start_link() ->
    start_link(#{}).

-define(CONF, <<"/etc/wpa_supplicant.conf">>).

-doc """
Starts the station, registered under its module's name. Options: `chip`, where the
station's requests go (erx_bwfm's registered name by default); `conf`, what reads the
configuration (read_conf/1 of `/etc/wpa_supplicant.conf` by default); `names`, `mark`
and `keys`, what asks the key holder for its names, asks it to mark an SSID SAE-only
and performs a join's request to it, each answering at once: by default
erx_wifi_keys's names/0, mark/1 and ask/1, the holder's `wpa_key` facet.
""".
-spec start_link(#{chip => pid() | atom(), conf => fun(() -> erx_wifi_sta:read()),
                   names => fun(() -> erx_wifi_sta:names()),
                   mark => fun((binary()) -> erx_wifi_sta:names() | {error, no_entry}),
                   keys => fun((erx_wpa_holder:key_operation()) -> erx_wpa_holder:answer())}) -> {ok, pid()}.
start_link(Options) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, Options, []).

-doc "The station's view, answered within Wait milliseconds or exiting as gen_server:call/3 does.".
-spec view(timeout()) -> view().
view(Wait) ->
    gen_server:call(?MODULE, view, Wait).

-doc """
One `ctl` command, answered when the station answers it: `scan` at the scan's end,
`country` when the chip process has started the radio or refused the country.
""".
-spec ctl(erx_wifi_sta:command()) -> erx_wifi_sta:answer().
ctl(Command) ->
    gen_server:call(?MODULE, {ctl, Command}, infinity).

-doc """
The first bytes of the file at Path, at most `wifi_conf_max` + 1 of them, read until the
file ends or that many have come, since a read may answer fewer than it asked for; or why
the file could not be opened or read.
""".
-spec read_conf(file:name_all()) -> erx_wifi_sta:read().
read_conf(Path) ->
    case file:open(Path, [read, binary]) of
        {ok, File} ->
            try read_upto(File, ?ERX_WIFI_CONF_MAX + 1, [])
            after file:close(File)
            end;
        {error, _} = Failed ->
            Failed
    end.

read_upto(_File, 0, Read) ->
    {ok, iolist_to_binary(Read)};
read_upto(File, Left, Read) ->
    case file:read(File, Left) of
        {ok, Bytes} -> read_upto(File, Left - byte_size(Bytes), [Read, Bytes]);
        eof -> {ok, iolist_to_binary(Read)};
        {error, _} = Failed -> Failed
    end.

init(Options) ->
    %% The station holds PTK, GTK and IGTK while a protected link is up (docs/design-wifi.md,
    %% "What diagnostics carry"): a crash dump of the domain leaves out its state and no trace reaches it.
    process_flag(sensitive, true),
    Conf = maps:get(conf, Options, fun() -> read_conf(?CONF) end),
    Station = #{sta => erx_wifi_sta:new(), chip => maps:get(chip, Options, erx_bwfm), conf => Conf,
                names => maps:get(names, Options, fun erx_wifi_keys:names/0),
                mark => maps:get(mark, Options, fun erx_wifi_keys:mark/1),
                keys => maps:get(keys, Options, fun erx_wifi_keys:ask/1),
                entropy => maps:get(entropy, Options, fun crypto:strong_rand_bytes/1), timers => #{}},
    {ok, Station, {continue, conf}}.

%% The start's read comes after init/1 has answered, so the supervisor goes on to start the
%% chip process while the read waits for the data volume's mount (docs/design-startup.md,
%% "The pending root"); requests queue behind it.
handle_continue(conf, #{conf := Conf} = Station) ->
    {noreply, step({conf, start, Conf()}, Station)}.

handle_call(view, _From, #{sta := Sta} = Station) ->
    {reply, erx_wifi_sta:view(Sta), Station};
handle_call({ctl, Command}, From, Station) ->
    {noreply, step({ctl, From, Command}, Station)}.

handle_cast(_Request, Station) ->
    {noreply, Station}.

%% A timer's deadline, taken only from the timer of its kind last set: a cancelled one's
%% message may already be queued.
handle_info({timeout, Timer, Kind}, #{timers := Timers} = Station) when is_reference(Timer) ->
    case Timers of
        #{Kind := Timer} -> {noreply, step({deadline, Kind}, Station#{timers := maps:remove(Kind, Timers)})};
        #{} -> {noreply, Station}
    end;
handle_info(Indication, Station) ->
    {noreply, step(Indication, Station)}.

%% The station's state holds the join machine's keys and nonces: a crash report and
%% sys:get_status show none of it, nor any message, which may carry an EAPOL frame.
format_status(Status) ->
    erx_report:status(Status, #{state => fun no_sta/1}).

no_sta(#{sta := _} = Station) -> Station#{sta := redacted};
no_sta(_Station) -> hidden.

%% One step, its actions performed in order; a request to the key holder is answered
%% after the step's other actions, so the answer's step, and the timers it sets, come
%% after them and before anything else in the mailbox.
step(Event, #{sta := Sta, entropy := Entropy} = Station) ->
    Ctx = nonce(Event, Entropy, #{now => erlang:monotonic_time(millisecond), ref => make_ref()}),
    {Next, Actions} = erx_wifi_sta:step(Sta, Event, Ctx),
    {Asks, Others} = lists:partition(fun asks_holder/1, Actions),
    lists:foldl(fun act/2, Station#{sta := Next}, Others ++ Asks).

%% The random bytes a step may use: the SNonce of message 2 of the 4-way handshake,
%% drawn only for an EAPOL frame, the one event whose step can answer message 1.
nonce({eapol, _Ref, _Frame}, Entropy, Ctx) -> Ctx#{random => Entropy(?ERX_WPA_NONCE_SIZE)};
nonce(_Event, _Entropy, Ctx) -> Ctx.

asks_holder({names, _For}) -> true;
asks_holder({keys, _Ref, _Request}) -> true;
asks_holder({mark, _Ssid}) -> true;
asks_holder(_Action) -> false.

act({chip, Request}, #{chip := Chip} = Station) ->
    Chip ! Request,
    Station;
act({reply, From, Answer}, Station) ->
    gen_server:reply(From, Answer),
    Station;
act({timer, Kind, Ms}, #{timers := Timers} = Station) ->
    case Timers of
        #{Kind := Old} -> erlang:cancel_timer(Old);
        #{} -> ok
    end,
    Station#{timers := Timers#{Kind => erlang:start_timer(Ms, self(), Kind)}};
act({read_conf, From}, #{conf := Conf} = Station) ->
    step({conf, From, Conf()}, Station);
%% The key holder's answers are the next step's event, before anything else the mailbox
%% holds ("Concurrency and ordering").
act({names, For}, #{names := Names} = Station) ->
    step({names, For, Names()}, Station);
act({keys, Ref, Request}, #{keys := Keys} = Station) ->
    step({key, Ref, Keys(Request)}, Station);
act({mark, Ssid}, #{mark := Mark} = Station) ->
    step({marked, Ssid, Mark(Ssid)}, Station);
%% The SSID came from the air, so it reaches the log through the line escape.
act({log, {mark_pending, Ssid}}, Station) ->
    logger:notice("wifi: mark pending for ~ts: the key holder has not written it", [erx_text:escape_line(Ssid)]),
    Station;
act({log, {mark_not_recorded, Ssid}}, Station) ->
    logger:notice("wifi: mark not recorded for ~ts: the key holder did not answer", [erx_text:escape_line(Ssid)]),
    Station;
act({log, {start_refused, Status}}, Station) ->
    logger:notice("wifi: the firmware refused the country, status ~b", [Status]),
    Station;
act({log, {conf_refused, Refusal}}, Station) ->
    %% A refusal's key is erx_wpa_conf's: at most 20 bytes of a-z, 0-9 and _, or an atom,
    %% so no byte of the file reaches the log.
    logger:notice("wifi: /etc/wpa_supplicant.conf not taken (~ts); the configuration is unchanged~ts",
                  [erx_wifi_records:conf_refusal(Refusal), secret_hint(Refusal)]),
    Station;
%% Both elements in hex, so no byte the firmware answered reaches the log as text. An
%% RSN element holds no key: at most PMKIDs, which the association request sends in clear.
act({log, {sent_rsn_differs, Own, Sent}}, Station) ->
    logger:notice("wifi: the association request's RSN element is not the station's: station ~s, sent ~s",
                  [binary:encode_hex(Own, lowercase), sent_hex(Sent)]),
    Station.

sent_hex(none) -> "none";
sent_hex(Sent) -> binary:encode_hex(Sent, lowercase).

secret_hint({config, _, secret_in_file}) -> "; a network's secret is given with wlankey";
secret_hint(_Refusal) -> "".
