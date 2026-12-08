%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_mlme).
-moduledoc """
The seam's translation for the radio's start, the scan and the join as a pure core
(docs/design-wifi.md, "The seam to the station" and "The country"): for each
input the chip process hands it, the effects the process carries out, in order,
and what it does then. erx_bwfm keeps only the effects: it hands the control
requests to the bus, sends the indications to the station and arms the scan's
deadline.

The inputs are the station's requests (erx_wifi_mlme:request/0), the bus's reply
to this core's control request in flight, an escan_result event with its data
decoded by erx_bwfm_bss, any other event's record, an EAPOL frame the data path
received, and the scan's deadline, each with the chip process's monotonic time in
ms when it is handed over.

* `{start, Country}` sets `country` to `{Country, 0, Country}` and then issues
  `up`, and is answered `started`; a refused `country` is answered
  `{start_refused, Status}` and the interface stays down; a refused `up` ends
  the process as `{control, up, Status}`, as every refused setting of the
  bring-up does. The station sends a start only while the radio is down: a
  new country while it is up is the station's `ebusy`.
* `{scan, Ref, Spec}` is one escan, passive unless Spec names SSIDs, under a
  fresh sync id kept for Ref. Sync ids are taken in turn from 1 to 65,535 and
  never 0, the abort's, so an id comes back only after 65,535 later scans. The
  station sends a scan only once its last has ended. A Spec naming more than
  `wifi_networks_max` SSIDs, one a configured block, is answered `aborted` at once, with no escan, and
  counted as `scan_ssids`, so no escan outgrows a control frame.
* An escan_result event carrying the kept sync id gives a `scan_result` for each
  of its records, then by its status: success ends the scan `ok`, abort ends it
  `aborted`, partial carries on, and any other status is counted by its name
  and the scan carries on, since a status not known here is no evidence of an
  end. An event of any other sync id, the abort's echo among them, is dropped
  as `unexpected_event`, and data erx_bwfm_bss refused is counted by its reason,
  `bss_` first. An event of another kind concerns no request the core serves
  and is counted as `unexpected_event`.
* An escan the firmware refuses ends its scan `aborted` at once.
* A scan not ended `wifi_scan_ms` after the station asked for it times out at
  the first input handed over at or after that time, its deadline's timer among
  them, so a result queued ahead of the timer cannot stretch the scan; a timer
  that fires after its scan ended finds nothing to end. The core asks the
  firmware to abort the scan with an escan whose one channel is the chanspec
  0xffff under sync id 0, which it never keeps, unless the scan's own escan was
  never sent, in which case it is withdrawn; then it answers the scan `timeout`.
  The firmware's answer to the abort is only counted if refused, and its later
  results are dropped.

Each scan is answered by exactly one `scan_end`, which forgets its sync id.

The counts' keys are a closed set, so a firmware that sends arbitrary statuses
cannot grow them without bound: an event's status is counted by its
name in bwfm.txt's `bwfm_event_status` (`escan_status_no_networks`), any number
it does not name as `escan_status_other`, and a refused escan or abort by its request alone
(`escan_refused`, `abort_refused`), since no source names a control reply's
statuses.

Credit: the core starts with none; the station grants `wifi_ind_credit` units
when the chip process first describes itself and returns spent ones with
`{credit, N}`. Each `scan_result` spends one; a
result that finds none is dropped and counted as `ind_dropped_scan_result`.
Units returned past the grant are dropped and counted as `over_credit`, so the
results waiting in the station's mailbox stay within the grant whatever it sends.

Control: the core makes one request at a time and the next only once the bus
has answered the last, so the bus's queue holds at most one of the core's; the
requests behind it wait here, in order.

The join ("One connection, and what tags an event" and "An early EAPOL frame"):

* `{connect, Ref, Bss, AKM, PMF, Elements}` makes Ref and the BSS's address the one
  connection, in place of any earlier one, and sets the security variables of
  erx_bwfm_rsn:settings/3, `wpaie` first, then `join` with the BSS's SSID, address
  and channel, a 20 MHz chanspec of the control channel, and brcmfmac's dwell times
  for a join given its channel: an open join is six control requests. A refused one
  answers `{connect_confirm, Ref, {failed, Status}}` and withdraws the connect's
  requests behind it.
* `set_ssid` with status success from the BSS's address confirms a pending connect:
  an open one `{ok, not_requested}` at once, a protected one `{ok, Sent}` once
  `assoc_info` and `assoc_req_ies` are read and erx_bwfm_rsn:sent/2 takes them. A
  refused read fails it with its status, and replies that fail sent/2's checks fail
  it `malformed`, the check counted by its name. While the connect is pending,
  `set_ssid` with any other status, from any address, or `link` with status
  `no_networks` fails it with the event's status; `auth` and `assoc` failures from
  the BSS are counted as `auth_failed` and `assoc_failed` and never confirm; each is
  logged while the connect is pending with the event's status and reason, the BSS's
  address and the join's channel, so a board run tells a BSS that never answered,
  status 2 (F22), from another failure. The latest such failure of a pending connect
  names the cause the connect then fails with, in place of the ending event's status
  ("Failure memory"): `no_answer` for the firmware's timeout, `refused_temporarily`
  for status `fail` whose reason is 802.11's status 30, an association rejected
  temporarily, and none for any other. A connect takes at most one confirmation.
* SAE, through the firmware's external authentication ("SAE and protected management
  frames"; cyw/core.c:101-352): the firmware's `ext_auth_req` naming the BSS while the
  connect is pending is an `auth_request`, once per connection, as every indication but
  the three repeatable ones answers at most once; `{auth_frame, Ref, Frame}` for the
  connection sets `mgmt_frame` to the frame's body for the BSS on the join's channel
  under a fresh packet id, which the connection keeps, the last frame's alone; the
  first transmit status of the kept id is an `auth_tx`, `ok` for `mgmt_frame_txs` with
  status success, `failed` for any other status or for `mgmt_frame_txs_oc`, the
  off-channel dwell's end, and a refused `mgmt_frame` is `failed` at once; an
  `ext_auth_frame_rx` from the BSS while the connect is pending is an `auth_frame`,
  spending a unit of credit, or dropped as `ind_dropped_auth_frame` without one; and
  `{auth_result, Ref, ok | failed}` sets `auth_status` with success or failure, the
  BSS's address and the SSID, a refusal counted as `auth_status_refused`. The verdict
  is not withdrawn when its connection ends, so a failed exchange's verdict reaches the
  firmware before the station's disassociation, as brcmfmac and wpa_supplicant send
  it. Packet ids
  are taken in turn from 1 to 2^32 - 1, so an id comes back only after that many
  later frames.
* `deauth`, `deauth_ind`, `disassoc_ind`, and `link` without the link bit, from the
  BSS's address, end the connection: one `{disconnected, Ref, By, Reason}`, By `ap`
  for the two `_ind` events, which the access point's frames raise, else
  `firmware`, and the event's reason; then the connection is forgotten, with its
  requests not yet sent, settings, reads, keys and EAPOL frames alike, and a
  `forget` effect drops its EAPOL frames the data path still holds. A `join`
  refused after a late `set_ssid` of an earlier join confirmed the connect ends it
  the same way, `firmware` with reason 0. OpenBSD's `disassoc` and a `link` with the link
  bit concern the connection but end nothing.
* `{disconnect, Ref, Reason}` for the connection sends `BWFM_C_DISASSOC` with the
  reason's number and the BSS's address and forgets the connection the same way, so
  the station's own leaving is answered by no `disconnected`, whatever events it raises.
* `{set_keys, Ref, Id, Keys}` for the connection sends one `wsec_key` per key and
  answers `{set_keys_confirm, Ref, Id, ok}` once the last is taken, or `refused` at
  the first refused, the id's other requests withdrawn: one confirmation per id.
  `{delete_keys, Ref}` clears every key installed since the last, whichever
  connection installed them, since the station deletes its keys after the link ended.
* `{eapol, Ref, Frame}` for the connection goes to the BSS's address in turn with
  the core's control requests, so a message 4 the station sends before its
  `set_keys` reaches the bus before the first `wsec_key`.
* An EAPOL frame the data path received from the BSS's address is an `eapol` of the
  connection, spending a unit of credit, or dropped as `ind_dropped_eapol` without
  one. Before the confirmation the newest such frame is held, an older one giving
  way to it, and indicated right after the confirmation; it belongs to the
  connection and is dropped with it, however the connection ends.

Which layer counts what: this core counts as `unexpected_event` a firmware event
that concerns neither its scan nor its connection, an event of another address
among them, as `unexpected_eapol` an EAPOL frame of no connection or of another
address, and as `stale` a request of the station's under a reference that is
not the connection's. A frame that does not decode never reaches it:
erx_bwfm_event counts it by its `event_` reason. The station's join counts its own
`stale`, an indication under a reference not its join's, and `malformed`, an
EAPOL-Key frame that does not decode.

Keys: a `set_keys`'s keys are in the buffers of its requests while they wait here
and on the bus, so the chip process shows a summary of the core, never the core
(erx_bwfm:format_status/1).
""".

-include("generated/erx_abi.hrl").

-export([new/0, next/3, counts/1, connection/1, leaving/1]).

-export_type([mlme/0, input/0, results/0, effect/0, then/0, reason/0]).

%% The sync id of the abort's escan, which no scan takes (docs/design-wifi.md, "A scan
%% always ends").
-define(ABORT_ID, 0).
-define(SYNC_ID_MAX, 16#ffff).
-define(PACKET_ID_MAX, 16#ffffffff).

%% A scan in flight: the station's reference, its sync id and its absolute deadline in ms.
-record(scan, {ref :: reference(), id :: 1..?SYNC_ID_MAX, due :: integer()}).

%% What a control request of the core's is for, so that its reply is understood.
%% The join's: a setting or `join` of the connect Ref, its association reads, a
%% `wsec_key` of install Id with whether more of the id follow, a deletion, the
%% station's own disassociation.
-type purpose() :: country | up | {escan, 1..?SYNC_ID_MAX} | abort
                 | {connect, reference()} | {assoc_info, reference()} | {assoc_req_ies, reference(), binary()}
                 | {install, reference(), pos_integer(), more | last} | delete | disassoc
                 | {auth_frame, reference(), 1..?PACKET_ID_MAX} | {auth_status, reference()}.

%% A request waiting for the bus: a control request, or an EAPOL frame for an address,
%% which waits in turn with them and is sent without an answer.
-type waiting() :: {purpose(), erx_bwfm_bus:kind(), atom(), binary()}
                 | {{frame, reference()}, erx_wifi_mlme:bssid(), binary()}.

%% The one connection: the station's reference, the BSS's address, SSID and the channel
%% its join named, whether its join is protected, where its confirmation stands, the
%% cause the BSS's latest failed `auth` or `assoc` names while the connect is pending,
%% the newest EAPOL frame from the BSS before the confirmation, whether the firmware's
%% external-authentication request was indicated, and the packet id of the last
%% authentication frame sent whose transmit status has not come.
-record(conn, {ref :: reference(), bssid :: erx_wifi_mlme:bssid(), ssid :: binary(), channel :: pos_integer(),
               protected :: boolean(),
               phase = pending :: pending | reading | confirmed | failed,
               cause = none :: none | erx_wifi_mlme:transient(),
               held = none :: none | binary(),
               requested = false :: boolean(),
               tx = none :: none | 1..?PACKET_ID_MAX}).

-record(mlme, {
    asked = none :: none | purpose(),                % the request the bus holds
    waiting = [] :: [waiting()],                     % behind it, oldest first
    scan = none :: none | #scan{},
    conn = none :: none | #conn{},
    installed = [] :: [erx_wifi_mlme:slot()],        % the slots set since the last deletion
    last_id = 0 :: 0..?SYNC_ID_MAX,                  % the sync id taken last
    last_packet = 0 :: 0..?PACKET_ID_MAX,            % the packet id taken last
    credit = 0 :: 0..?ERX_WIFI_IND_CREDIT,
    counts = erx_wifi_counts:new() :: erx_wifi_counts:counts()
}).
-doc "The seam's start and scan: the requests, the scan in flight, the credit and the drops.".
-opaque mlme() :: #mlme{}.

-doc """
An escan_result event's data as erx_bwfm_bss decodes it: the sync id its
results' header carries and its records, or a drop with its reason, one of a
closed set that carries none of the firmware's values.
""".
-type results() :: {0..?SYNC_ID_MAX, [erx_wifi_mlme:bss()]} | {drop, erx_bwfm_bss:reason()}.
-doc """
What the chip process hands the core: a request of the station's; the reply to
the core's request the bus holds; an escan_result event's status with its
decoded data; an event of another kind; an EAPOL frame received from an address;
or the scan's deadline.
""".
-type input() :: {request, erx_wifi_mlme:request()} | {reply, erx_bwfm_bus:answer()}
               | {escan_result, non_neg_integer(), results()} | {event, erx_bwfm_event:event()}
               | {eapol, erx_wifi_mlme:bssid(), binary()} | deadline.
-doc """
What the chip process carries out: a control request for the bus, an EAPOL frame
of the connection Ref for the data path to send to an address, the connection's end,
whose frames the data path still holds it drops, an indication for the station, a
line for the log, or a timer that hands the core `deadline` at the absolute
monotonic time Due in ms.
""".
-type effect() :: {request, erx_bwfm_bus:kind(), atom(), binary()}
                | {eapol, reference(), erx_wifi_mlme:bssid(), binary()} | {forget, reference()}
                | {indicate, erx_wifi_mlme:indication()} | {log, io:format(), [term()]} | {deadline, integer()}.
-doc "What the process does after the effects: wait for the next input, or end.".
-type then() :: done | {stop, reason()}.
-doc "Why the core ends the process: `up` refused with the firmware's status.".
-type reason() :: {control, up, integer()}.

-doc "The core of a chip process whose firmware has just been brought up, with no credit until the station grants it.".
-spec new() -> mlme().
new() ->
    #mlme{}.

-doc "The effects that follow Input, handed over at Now ms, what the process does then, and the core after it.".
-spec next(input(), integer(), mlme()) -> {[effect()], then(), mlme()}.
next(Input, Now, Mlme) ->
    try
        {Expired, Expiring} = expire(Now, Mlme),
        {Effects, Next} = step(Input, Now, Expiring),
        {Expired ++ Effects, done, Next}
    catch
        throw:{stop, Why} -> {[], {stop, Why}, Mlme}
    end.

-doc "What the core dropped or passed over, each reason with its count.".
-spec counts(mlme()) -> erx_wifi_counts:counts().
counts(#mlme{counts = Counts}) ->
    Counts.

-doc """
The reference of the connection the core holds, from its connect until it ends, or
`none`: what the chip process's leave as the stack stops disconnects
(docs/design-wifi.md, "Leaving as the stack stops").
""".
-spec connection(mlme()) -> reference() | none.
connection(#mlme{conn = #conn{ref = Ref}}) -> Ref;
connection(#mlme{conn = none}) -> none.

-doc "Whether the station's own disassociation waits for its reply: asked of the bus or waiting behind its request.".
-spec leaving(mlme()) -> boolean().
leaving(#mlme{asked = Asked, waiting = Waiting}) ->
    Asked =:= disassoc orelse lists:keymember(disassoc, 1, Waiting).

%%% The inputs

step({request, {start, Country}}, _Now, Mlme) ->
    Code = <<Country/binary, 0, 0>>,
    ask(country, set, country, erx_abi_layout:encode(bwfm_country, #{country_abbrev => Code, rev => 0, ccode => Code}),
        Mlme);
step({request, {scan, Ref, #{ssids := Ssids}}}, _Now, Mlme) when length(Ssids) > ?ERX_WIFI_NETWORKS_MAX ->
    {[{indicate, {scan_end, Ref, aborted}}], count(scan_ssids, Mlme)};
step({request, {scan, Ref, #{ssids := Ssids}}}, Now, #mlme{scan = none, last_id = Last} = Mlme) ->
    Id = Last rem ?SYNC_ID_MAX + 1,
    Due = Now + ?ERX_WIFI_SCAN_MS,
    {Asked, Scanning} = ask({escan, Id}, set, escan, escan(Id, [], Ssids),
                            Mlme#mlme{scan = #scan{ref = Ref, id = Id, due = Due}, last_id = Id}),
    {Asked ++ [{deadline, Due}], Scanning};
step({request, {credit, N}}, _Now, #mlme{credit = Credit} = Mlme) when Credit + N =< ?ERX_WIFI_IND_CREDIT ->
    {[], Mlme#mlme{credit = Credit + N}};
step({request, {credit, _N}}, _Now, Mlme) ->
    {[], count(over_credit, Mlme#mlme{credit = ?ERX_WIFI_IND_CREDIT})};
step({reply, Answer}, _Now, #mlme{asked = Purpose} = Mlme) when Purpose =/= none ->
    {Effects, Answered} = answered(Purpose, Answer, Mlme#mlme{asked = none}),
    {Sent, Next} = send(Answered),
    {Effects ++ Sent, Next};
step({escan_result, _Status, {drop, Reason}}, _Now, Mlme) ->
    {[], count(Reason, Mlme)};
step({escan_result, Status, {Id, Records}}, _Now, #mlme{scan = #scan{id = Id}} = Mlme) ->
    {Results, Spent} = results(Records, Mlme),
    {Ends, Next} = ended(Status, Spent),
    {Results ++ Ends, Next};
step({escan_result, _Status, {_OtherId, _Records}}, _Now, Mlme) ->
    {[], count(unexpected_event, Mlme)};
step({request, {connect, Ref, Bss, Akm, Pmf, Elements}}, _Now, Mlme) ->
    #{bssid := Bssid, ssid := Ssid, channel := Channel} = Bss,
    Settings = [{{connect, Ref}, set, Name, Value} || {Name, Value} <- erx_bwfm_rsn:settings(Akm, Pmf, Elements)],
    Join = {{connect, Ref}, set, join, join(Ssid, Bssid, Channel)},
    {Forgets, #mlme{waiting = Waiting} = Forgot} = forget(Mlme),
    Conn = #conn{ref = Ref, bssid = Bssid, ssid = Ssid, channel = Channel, protected = Akm =/= none},
    then(Forgets, send(Forgot#mlme{conn = Conn, waiting = Waiting ++ Settings ++ [Join]}));
step({request, {auth_frame, Ref, Body}}, _Now, #mlme{conn = #conn{ref = Ref} = Conn, last_packet = Last} = Mlme) ->
    Id = Last rem ?PACKET_ID_MAX + 1,
    ask({auth_frame, Ref, Id}, set, mgmt_frame, mgmt_frame(Conn, Id, Body),
        Mlme#mlme{conn = Conn#conn{tx = Id}, last_packet = Id});
step({request, {auth_result, Ref, Result}}, _Now, #mlme{conn = #conn{ref = Ref} = Conn} = Mlme) ->
    ask({auth_status, Ref}, set, auth_status, auth_status(Conn, Result), Mlme);
step({request, {disconnect, Ref, Reason}}, _Now, #mlme{conn = #conn{ref = Ref, bssid = Bssid}} = Mlme) ->
    Value = erx_abi_layout:encode(bwfm_scb_val, #{val => erx_abi_enums:value(ieee80211_reason, Reason), ea => Bssid}),
    {Forgets, Forgot} = forget(Mlme),
    then(Forgets, ask(disassoc, {set, ?ERX_BWFM_COMMAND_DISASSOC}, disassoc, Value, Forgot));
step({request, {set_keys, Ref, Id, Keys}}, _Now, #mlme{conn = #conn{ref = Ref, bssid = Bssid}} = Mlme) ->
    install(Ref, Id, Bssid, Keys, Mlme);
step({request, {delete_keys, _Ref}}, _Now, #mlme{installed = Installed, waiting = Waiting} = Mlme) ->
    Deletions = [{delete, set, wsec_key, Value} || Value <- erx_bwfm_rsn:deletions(Installed)],
    send(Mlme#mlme{installed = [], waiting = Waiting ++ Deletions});
step({request, {eapol, Ref, Frame}}, _Now, #mlme{conn = #conn{ref = Ref, bssid = Bssid}, waiting = Waiting} = Mlme) ->
    send(Mlme#mlme{waiting = Waiting ++ [{{frame, Ref}, Bssid, Frame}]});
step({request, {Kind, _Ref, _}}, _Now, Mlme)
  when Kind =:= disconnect; Kind =:= eapol; Kind =:= auth_frame; Kind =:= auth_result ->
    {[], count(stale, Mlme)};
step({request, {set_keys, _Ref, _Id, _Keys}}, _Now, Mlme) ->
    {[], count(stale, Mlme)};
step({eapol, Bssid, Frame}, _Now, #mlme{conn = #conn{bssid = Bssid, phase = confirmed}} = Mlme) ->
    eapol(Frame, Mlme);
step({eapol, Bssid, Frame}, _Now, #mlme{conn = #conn{bssid = Bssid, phase = Phase} = Conn} = Mlme)
  when Phase =:= pending; Phase =:= reading ->
    {[], Mlme#mlme{conn = Conn#conn{held = Frame}}};
step({eapol, _Source, _Frame}, _Now, Mlme) ->
    {[], count(unexpected_eapol, Mlme)};
%% A transmit status names its frame by the packet id alone (cyw/core.c:337-339).
step({event, #{kind := Kind, status := Status, packet_id := Id}}, _Now,
     #mlme{conn = #conn{ref = Ref, tx = Id} = Conn} = Mlme) ->
    Sent = case {Kind, Status} of
               {mgmt_frame_txs, ?ERX_BWFM_EVENT_STATUS_SUCCESS} -> ok;
               _NotAcknowledged -> failed
           end,
    {[{indicate, {auth_tx, Ref, Sent}}], Mlme#mlme{conn = Conn#conn{tx = none}}};
step({event, #{address := Bssid} = Event}, _Now, #mlme{conn = #conn{bssid = Bssid}} = Mlme) ->
    bss_event(Event, Mlme);
step({event, #{kind := set_ssid, status := Status}}, _Now, #mlme{conn = #conn{phase = pending}} = Mlme)
  when Status =/= ?ERX_BWFM_EVENT_STATUS_SUCCESS ->
    pending_failed(Status, Mlme);
step({event, _Event}, _Now, Mlme) ->
    {[], count(unexpected_event, Mlme)};
step(deadline, _Now, Mlme) ->
    {[], Mlme}.

%% What a reply to the request for Purpose leads to.
answered(country, {ok, _}, Mlme) ->
    ask(up, {set, ?ERX_BWFM_COMMAND_UP}, up, <<1:32/little>>, Mlme);
answered(country, {error, Status}, Mlme) ->
    {[{indicate, {start_refused, Status}}], Mlme};
answered(up, {ok, _}, Mlme) ->
    {[{indicate, started}], Mlme};
answered(up, {error, Status}, _Mlme) ->
    throw({stop, {control, up, Status}});
answered({escan, _Id}, {ok, _}, Mlme) ->
    {[], Mlme};
answered({escan, Id}, {error, _Status}, #mlme{scan = #scan{id = Id}} = Mlme) ->
    finish(aborted, count(escan_refused, Mlme));
answered({escan, _Ended}, {error, _Status}, Mlme) ->
    {[], count(escan_refused, Mlme)};
answered(abort, {ok, _}, Mlme) ->
    {[], Mlme};
answered(abort, {error, _Status}, Mlme) ->
    {[], count(abort_refused, Mlme)};
answered(Purpose, Answer, Mlme) ->
    join_reply(Purpose, Answer, Mlme).

%% The kept scan's results, each spending a unit of credit or dropped without one.
results(Records, Mlme) ->
    {Results, Spent} = lists:foldl(fun result/2, {[], Mlme}, Records),
    {lists:reverse(Results), Spent}.

result(Bss, {Results, #mlme{credit = Credit, scan = #scan{ref = Ref}} = Mlme}) when Credit > 0 ->
    {[{indicate, {scan_result, Ref, Bss}} | Results], Mlme#mlme{credit = Credit - 1}};
result(_Bss, {Results, Mlme}) ->
    {Results, count(ind_dropped_scan_result, Mlme)}.

%% What an event's status does to the kept scan (docs/design-wifi.md, "The seam to the station").
ended(?ERX_BWFM_EVENT_STATUS_SUCCESS, Mlme) ->
    finish(ok, Mlme);
ended(?ERX_BWFM_EVENT_STATUS_ABORT, Mlme) ->
    finish(aborted, Mlme);
ended(?ERX_BWFM_EVENT_STATUS_PARTIAL, Mlme) ->
    {[], Mlme};
ended(Status, Mlme) ->
    {[], count(reason(Status), Mlme)}.

%%% The join

%% An event from the connection's BSS, by its kind and the connection's phase.
bss_event(#{kind := set_ssid, status := ?ERX_BWFM_EVENT_STATUS_SUCCESS},
       #mlme{conn = #conn{protected = false, phase = pending}} = Mlme) ->
    confirm({ok, not_requested}, Mlme);
bss_event(#{kind := set_ssid, status := ?ERX_BWFM_EVENT_STATUS_SUCCESS},
       #mlme{conn = #conn{ref = Ref, protected = true, phase = pending} = Conn} = Mlme) ->
    ask({assoc_info, Ref}, get, assoc_info, <<0:(?ERX_BWFM_ASSOC_INFO_MAX * 8)>>,
        Mlme#mlme{conn = Conn#conn{phase = reading}});
bss_event(#{kind := Kind, status := Status}, #mlme{conn = #conn{phase = pending}} = Mlme)
  when Kind =:= set_ssid;
       Kind =:= link, Status =:= ?ERX_BWFM_EVENT_STATUS_NO_NETWORKS ->
    pending_failed(Status, Mlme);
bss_event(#{kind := ext_auth_req}, #mlme{conn = #conn{ref = Ref, phase = pending, requested = false} = Conn} = Mlme) ->
    {[{indicate, {auth_request, Ref}}], Mlme#mlme{conn = Conn#conn{requested = true}}};
bss_event(#{kind := ext_auth_frame_rx, data := Body},
          #mlme{credit = Credit, conn = #conn{ref = Ref, phase = pending}} = Mlme) when Credit > 0 ->
    {[{indicate, {auth_frame, Ref, Body}}], Mlme#mlme{credit = Credit - 1}};
bss_event(#{kind := ext_auth_frame_rx}, #mlme{conn = #conn{phase = pending}} = Mlme) ->
    {[], count(ind_dropped_auth_frame, Mlme)};
bss_event(#{kind := auth, status := Status} = Event, Mlme) when Status =/= ?ERX_BWFM_EVENT_STATUS_SUCCESS ->
    {failure_log(Event, Mlme), count(auth_failed, with_cause(Event, Mlme))};
bss_event(#{kind := assoc, status := Status} = Event, Mlme) when Status =/= ?ERX_BWFM_EVENT_STATUS_SUCCESS ->
    {failure_log(Event, Mlme), count(assoc_failed, with_cause(Event, Mlme))};
bss_event(#{kind := Kind, reason := Reason, link := Link}, #mlme{conn = #conn{ref = Ref}} = Mlme)
  when Kind =:= deauth; Kind =:= deauth_ind; Kind =:= disassoc_ind; Kind =:= link, not Link ->
    then([{indicate, {disconnected, Ref, by(Kind), Reason}}], forget(Mlme));
bss_event(#{kind := Kind}, Mlme) when Kind =:= auth; Kind =:= assoc; Kind =:= disassoc; Kind =:= link ->
    {[], Mlme};
bss_event(#{kind := _Other}, Mlme) ->
    {[], count(unexpected_event, Mlme)}.

%% The log line of a failed `auth` or `assoc` from the connection's BSS while its connect
%% is pending, none after, so a connection logs no more lines than its join raises: the
%% firmware's status, whose timeout, 2, is a BSS that never answered (F22), and its
%% reason, which F22 has seen only as zero (what a refusing BSS puts there is
%% UNVERIFIED); the BSS's address and the channel the join named. Every value is a
%% number or an address, so no byte the air sent reaches the log as text.
failure_log(#{kind := Kind, status := Status, reason := Reason},
            #mlme{conn = #conn{bssid = Bssid, channel = Channel, phase = pending}}) ->
    [{log, "~s failed from ~s on channel ~b: status ~b, reason ~b",
      [Kind, erx_bwfm:address_text(Bssid), Channel, Status, Reason]}];
failure_log(_Event, _Mlme) ->
    [].

%% The connection with the cause a failed `auth` or `assoc` from its BSS names while its
%% connect is pending, in place of an earlier one's: the firmware's timeout is a BSS that
%% did not answer; its `fail` with 802.11's status 30 in the reason, an association
%% rejected temporarily, is an access point that still holds a protected association
%% with the station and asks it to come back (wpa_supplicant 2.12, sme.c, lines
%% 4918-4931). That the reason carries the access point's status code is what the board
%% shows (F22); no source read says so. Any other failure names no cause.
with_cause(#{status := Status, reason := Reason}, #mlme{conn = #conn{phase = pending} = Conn} = Mlme) ->
    Mlme#mlme{conn = Conn#conn{cause = cause(Status, Reason)}};
with_cause(_Event, Mlme) ->
    Mlme.

cause(?ERX_BWFM_EVENT_STATUS_TIMEOUT, _Reason) -> no_answer;
cause(?ERX_BWFM_EVENT_STATUS_FAIL, ?ERX_IEEE80211_STATUS_ASSOC_REJECTED_TEMPORARILY) -> refused_temporarily;
cause(_Status, _Reason) -> none.

%% Who ended the link: the access point's frames raise the two _ind events.
by(deauth_ind) -> ap;
by(disassoc_ind) -> ap;
by(_Kind) -> firmware.

%% What a reply to one of the join's requests leads to. A refused setting or `join`
%% fails the connect in every phase before its confirmation: `pending`, and `reading`,
%% which a `set_ssid` reported before the join's requests are all answered enters. After
%% the confirmation a refused `join` ends the connection; any other reply of a connection since
%% forgotten or replaced, or a setting, read or deletion taken, changes nothing.
join_reply({connect, Ref}, {error, Status}, #mlme{conn = #conn{ref = Ref, phase = Phase}} = Mlme)
  when Phase =:= pending; Phase =:= reading ->
    connect_failed(Status, Mlme);
join_reply({assoc_info, Ref}, {ok, Info}, #mlme{conn = #conn{ref = Ref, phase = reading}} = Mlme) ->
    ask({assoc_req_ies, Ref, Info}, get, assoc_req_ies, <<0:(?ERX_BWFM_ASSOC_INFO_MAX * 8)>>, Mlme);
join_reply({assoc_req_ies, Ref, Info}, {ok, Ies}, #mlme{conn = #conn{ref = Ref, phase = reading}} = Mlme) ->
    case erx_bwfm_rsn:sent(Info, Ies) of
        {ok, Sent} -> confirm({ok, Sent}, Mlme);
        {error, Check} -> connect_failed(malformed, count(Check, Mlme))
    end;
join_reply({assoc_info, Ref}, {error, Status}, #mlme{conn = #conn{ref = Ref, phase = reading}} = Mlme) ->
    connect_failed(Status, Mlme);
join_reply({assoc_req_ies, Ref, _Info}, {error, Status}, #mlme{conn = #conn{ref = Ref, phase = reading}} = Mlme) ->
    connect_failed(Status, Mlme);
join_reply({install, Ref, Id, last}, {ok, _}, Mlme) ->
    {[{indicate, {set_keys_confirm, Ref, Id, ok}}], Mlme};
join_reply({connect, Ref}, {error, _Status}, #mlme{conn = #conn{ref = Ref, phase = confirmed}} = Mlme) ->
    then([{indicate, {disconnected, Ref, firmware, 0}}], forget(Mlme));
join_reply({install, Ref, Id, _More}, {error, _Status}, #mlme{waiting = Waiting} = Mlme) ->
    Left = [Request || Request <- Waiting, not of_install(Ref, Id, Request)],
    {[{indicate, {set_keys_confirm, Ref, Id, refused}}], Mlme#mlme{waiting = Left}};
join_reply(delete, {error, _Status}, Mlme) ->
    {[], count(delete_refused, Mlme)};
join_reply(disassoc, {error, _Status}, Mlme) ->
    {[], count(disassoc_refused, Mlme)};
join_reply({auth_frame, Ref, Id}, {error, _Status}, #mlme{conn = #conn{ref = Ref, tx = Id} = Conn} = Mlme) ->
    {[{indicate, {auth_tx, Ref, failed}}], Mlme#mlme{conn = Conn#conn{tx = none}}};
join_reply({auth_status, _Ref}, {error, _Status}, Mlme) ->
    {[], count(auth_status_refused, Mlme)};
join_reply(_Purpose, _Answer, Mlme) ->
    {[], Mlme}.

of_install(Ref, Id, {{install, Ref, Id, _More}, _Kind, _Name, _Buffer}) -> true;
of_install(_Ref, _Id, _Request) -> false.

%% The pending connect's one confirmation, after which a protected connection's held
%% EAPOL frame follows it.
confirm(Result, #mlme{conn = #conn{ref = Ref, held = Held} = Conn} = Mlme) ->
    Confirmed = Mlme#mlme{conn = Conn#conn{phase = confirmed, held = none}},
    case Held of
        none ->
            {[{indicate, {connect_confirm, Ref, Result}}], Confirmed};
        Frame ->
            {Indicated, Next} = eapol(Frame, Confirmed),
            {[{indicate, {connect_confirm, Ref, Result}} | Indicated], Next}
    end.

%% The pending connect failed by the firmware's event with Status: with the cause its
%% BSS's latest failed `auth` or `assoc` named, or else with the status.
pending_failed(Status, #mlme{conn = #conn{cause = none}} = Mlme) ->
    connect_failed(Status, Mlme);
pending_failed(_Status, #mlme{conn = #conn{cause = Cause}} = Mlme) ->
    connect_failed(Cause, Mlme).

%% The pending connect failed: its one confirmation, its requests not yet sent
%% withdrawn and its held frame dropped; the connection stays, for the station's
%% `disconnect`, but takes no other confirmation.
connect_failed(Status, #mlme{conn = #conn{ref = Ref} = Conn} = Mlme) ->
    Withdrawn = withdraw(Ref, Mlme),
    {[{indicate, {connect_confirm, Ref, {failed, Status}}}], Withdrawn#mlme{conn = Conn#conn{phase = failed, held = none}}}.

%% No connection, and the requests of the one forgotten that are not yet sent
%% withdrawn; its held frame goes with it, and the data path drops its EAPOL frames
%% still waiting there, so none reaches the chip after the connection's end.
forget(#mlme{conn = none} = Mlme) ->
    {[], Mlme};
forget(#mlme{conn = #conn{ref = Ref}} = Mlme) ->
    {[{forget, Ref}], (withdraw(Ref, Mlme))#mlme{conn = none}}.

%% Effects, then those of the step that follows them.
then(Effects, {More, Mlme}) ->
    {Effects ++ More, Mlme}.

withdraw(Ref, #mlme{waiting = Waiting} = Mlme) ->
    Mlme#mlme{waiting = [Request || Request <- Waiting, of_connection(element(1, Request)) =/= Ref]}.

%% The connection a waiting request serves, by the reference its purpose carries.
of_connection({connect, Ref}) -> Ref;
of_connection({assoc_info, Ref}) -> Ref;
of_connection({assoc_req_ies, Ref, _Info}) -> Ref;
of_connection({install, Ref, _Id, _More}) -> Ref;
of_connection({frame, Ref}) -> Ref;
of_connection({auth_frame, Ref, _Id}) -> Ref;
of_connection(_Purpose) -> none.

%% One `wsec_key` per key of install Id, the last marked so that its answer confirms
%% the id; an install of no keys is confirmed at once.
install(Ref, Id, _Bssid, [], Mlme) ->
    {[{indicate, {set_keys_confirm, Ref, Id, ok}}], Mlme};
install(Ref, Id, Bssid, Keys, #mlme{waiting = Waiting, installed = Installed} = Mlme) ->
    Last = length(Keys),
    Requests = [{{install, Ref, Id, more_or_last(N, Last)}, set, wsec_key, erx_bwfm_rsn:install(Bssid, Key)}
                || {N, Key} <- lists:enumerate(Keys)],
    Slots = [Slot || #{slot := Slot} <- Keys],
    send(Mlme#mlme{waiting = Waiting ++ Requests, installed = lists:uniq(Installed ++ Slots)}).

more_or_last(Last, Last) -> last;
more_or_last(_N, _Last) -> more.

%% A received EAPOL frame of the confirmed connection, within the credit.
eapol(Frame, #mlme{credit = Credit, conn = #conn{ref = Ref}} = Mlme) when Credit > 0 ->
    {[{indicate, {eapol, Ref, Frame}}], Mlme#mlme{credit = Credit - 1}};
eapol(_Frame, Mlme) ->
    {[], count(ind_dropped_eapol, Mlme)}.

%% The extended join parameters: the SSID, the join scan's dwell times, brcmfmac's for
%% a join given its channel (cfg80211.c:2616-2635), the BSS's address and one chanspec,
%% the control channel at 20 MHz in its band.
join(Ssid, Bssid, Channel) ->
    Band = case Channel =< 14 of
               true -> ?ERX_BWFM_CHANSPEC_BAND_2G;
               false -> ?ERX_BWFM_CHANSPEC_BAND_5G
           end,
    erx_abi_layout:encode(bwfm_ext_join_params,
                          #{ssid => ssid(Ssid), scan_type => ?ERX_BWFM_JOIN_SCAN_TYPE_DEFAULT,
                            nprobes => ?ERX_BWFM_JOIN_ACTIVE_TIME div ?ERX_BWFM_JOIN_PROBE_INTERVAL,
                            active_time => ?ERX_BWFM_JOIN_ACTIVE_TIME, passive_time => ?ERX_BWFM_JOIN_PASSIVE_TIME,
                            home_time => ?ERX_BWFM_SCAN_COUNT_DEFAULT, bssid => Bssid, chanspec_num => 1,
                            chanspec => #{channel => Channel, sideband => 0, bandwidth => ?ERX_BWFM_CHANSPEC_BW_20,
                                          radio_band => Band}}).

%% The variable mgmt_frame that sends an Authentication frame's Body to the connection's
%% BSS on its join's channel under packet Id: brcmfmac's parameters for the frame,
%% version 0 and a dwell of 4000 ms, then the body (cyw/core.c:134-171).
mgmt_frame(#conn{bssid = Bssid, channel = Channel}, Id, Body) ->
    Params = erx_abi_layout:encode(bwfm_mf_params,
                                   #{version => 0, dwell_time => ?ERX_BWFM_MGMT_FRAME_DWELL_MS,
                                     len => byte_size(Body), frame_control => ?ERX_BWFM_FRAME_CONTROL_AUTH,
                                     channel => Channel, da => Bssid, bssid => Bssid, packet_id => Id}),
    <<Params/binary, Body/binary>>.

%% The variable auth_status with the station's verdict on the exchange with the
%% connection's BSS: success or failure, its address and the SSID, the PMKID zero
%% (cyw/core.c:197-230).
auth_status(#conn{bssid = Bssid, ssid = Ssid}, Result) ->
    Flags = case Result of
                ok -> ?ERX_BWFM_EXTAUTH_SUCCESS;
                failed -> ?ERX_BWFM_EXTAUTH_FAIL
            end,
    erx_abi_layout:encode(bwfm_auth_req_status,
                          #{flags => Flags, peer => Bssid, ssid_len => byte_size(Ssid),
                            ssid => <<Ssid/binary, 0:((32 - byte_size(Ssid)) * 8)>>, pmkid => <<0:128>>}).

%%% The deadline

%% The timeout of a scan whose deadline Now has reached, before the input is taken.
expire(Now, #mlme{scan = #scan{due = Due}} = Mlme) when Now >= Due ->
    time_out(Mlme);
expire(_Now, Mlme) ->
    {[], Mlme}.

%% The kept scan's own end: the firmware asked to abort it under the id no scan keeps, or
%% its escan withdrawn if it never went, then `timeout`.
time_out(#mlme{scan = #scan{id = Id}, waiting = Waiting} = Mlme) ->
    {Abort, Aborting} =
        case lists:keytake({escan, Id}, 1, Waiting) of
            {value, _Unsent, Left} -> {[], Mlme#mlme{waiting = Left}};
            false -> ask(abort, set, escan, escan(?ABORT_ID, [?ERX_BWFM_CHANSPEC_ABORT], []), Mlme)
        end,
    {Ends, Next} = finish(timeout, Aborting),
    {Abort ++ Ends, Next}.

%% The kept scan's one `scan_end`, after which its sync id is forgotten.
finish(End, #mlme{scan = #scan{ref = Ref}} = Mlme) ->
    {[{indicate, {scan_end, Ref, End}}], Mlme#mlme{scan = none}}.

%%% Control

%% A request for Purpose: sent now if the bus holds none of the core's, else after those waiting.
ask(Purpose, Kind, Name, Buffer, #mlme{waiting = Waiting} = Mlme) ->
    send(Mlme#mlme{waiting = Waiting ++ [{Purpose, Kind, Name, Buffer}]}).

send(#mlme{asked = none, waiting = [{{frame, Ref}, Destination, Frame} | Waiting]} = Mlme) ->
    {Sent, Next} = send(Mlme#mlme{waiting = Waiting}),
    {[{eapol, Ref, Destination, Frame} | Sent], Next};
send(#mlme{asked = none, waiting = [{Purpose, Kind, Name, Buffer} | Waiting]} = Mlme) ->
    {[{request, Kind, Name, Buffer}], Mlme#mlme{asked = Purpose, waiting = Waiting}};
send(Mlme) ->
    {[], Mlme}.

%% An escan request: version 0's parameters, the channels and the SSIDs probed for, each a
%% bwfm_ssid behind the channels padded to 4 bytes; passive without SSIDs, else active,
%% every count and time the firmware's. Byte for byte OpenBSD's start and abort, the
%% abort's one chanspec unpadded (bwfm.c:2138-2192, 2265-2288).
escan(Id, Channels, Ssids) ->
    Default = ?ERX_BWFM_SCAN_COUNT_DEFAULT,
    Type = case Ssids of
               [] -> ?ERX_BWFM_SCAN_TYPE_PASSIVE;
               [_ | _] -> ?ERX_BWFM_SCAN_TYPE_ACTIVE
           end,
    Params = erx_abi_layout:encode(bwfm_escan_params,
                                   #{version => ?ERX_BWFM_ESCAN_VERSION, action => ?ERX_BWFM_ESCAN_ACTION_START,
                                     sync_id => Id, ssid => ssid(<<>>), bssid => <<16#ffffffffffff:48>>,
                                     bss_type => ?ERX_BWFM_BSS_TYPE_ANY, scan_type => Type,
                                     nprobes => Default, active_time => Default, passive_time => Default,
                                     home_time => Default,
                                     channel_num => #{channels => length(Channels), ssids => length(Ssids)}}),
    Chanspecs = << <<Chanspec:16/little>> || Chanspec <- Channels >>,
    Pad = case Ssids of
              [] -> 0;
              [_ | _] -> (4 - byte_size(Chanspecs) rem 4) rem 4
          end,
    iolist_to_binary([Params, Chanspecs, <<0:(Pad * 8)>>
                      | [erx_abi_layout:encode(bwfm_ssid, ssid(Ssid)) || Ssid <- Ssids]]).

ssid(Ssid) ->
    #{length => byte_size(Ssid), ssid => <<Ssid/binary, 0:((32 - byte_size(Ssid)) * 8)>>}.

%% A status the scan carries on past as a count names it: escan_status_ and its name in
%% bwfm_event_status, else escan_status_other. abi/inspection.txt declares the first as
%% escan_status_@bwfm_event_status, so every name the enum gives is a declared reason.
reason(Status) ->
    case erx_abi_enums:name(bwfm_event_status, Status) of
        {ok, Name} -> binary_to_existing_atom(<<"escan_status_", (atom_to_binary(Name))/binary>>);
        error -> escan_status_other
    end.

count(Reason, #mlme{counts = Counts} = Mlme) ->
    Mlme#mlme{counts = erx_wifi_counts:bump(Reason, Counts)}.
