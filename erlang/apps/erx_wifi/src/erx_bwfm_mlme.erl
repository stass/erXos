%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_mlme).
-moduledoc """
The seam's translation for the radio's start and the scan as a pure core
(docs/design-wifi.md, "The seam to the station" and "The country"): for each
input the chip process hands it, the effects the process carries out, in order,
and what it does then. erx_bwfm keeps only the effects: it hands the control
requests to the bus, sends the indications to the station and arms the scan's
deadline.

The inputs are the station's requests (erx_wifi_mlme:request/0), the bus's reply
to this core's control request in flight, an escan_result event with its data
decoded by erx_bwfm_bss, the kind of any other event, and the scan's deadline,
each with the chip process's monotonic time in ms when it is handed over.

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
  `wifi_scan_ssids` SSIDs is answered `aborted` at once, with no escan, and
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
""".

-include("generated/erx_abi.hrl").

-export([new/0, next/3, counts/1]).

-export_type([mlme/0, input/0, results/0, effect/0, then/0, reason/0]).

%% The sync id of the abort's escan, which no scan takes (docs/design-wifi.md, "A scan
%% always ends").
-define(ABORT_ID, 0).
-define(SYNC_ID_MAX, 16#ffff).

%% A scan in flight: the station's reference, its sync id and its absolute deadline in ms.
-record(scan, {ref :: reference(), id :: 1..?SYNC_ID_MAX, due :: integer()}).

%% What a control request of the core's is for, so that its reply is understood.
-type purpose() :: country | up | {escan, 1..?SYNC_ID_MAX} | abort.

-record(mlme, {
    asked = none :: none | purpose(),                % the request the bus holds
    waiting = [] :: [{purpose(), erx_bwfm_bus:kind(), atom(), binary()}],  % behind it, oldest first
    scan = none :: none | #scan{},
    last_id = 0 :: 0..?SYNC_ID_MAX,                  % the sync id taken last
    credit = 0 :: 0..?ERX_WIFI_IND_CREDIT,
    counts = #{} :: #{atom() => pos_integer()}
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
decoded data; the kind of an event of another kind; or the scan's deadline.
""".
-type input() :: {request, erx_wifi_mlme:request()} | {reply, erx_bwfm_bus:answer()}
               | {escan_result, non_neg_integer(), results()} | {event, erx_bwfm_event:kind()} | deadline.
-doc """
What the chip process carries out: a control request for the bus, an indication
for the station, or a timer that hands the core `deadline` at the absolute
monotonic time Due in ms.
""".
-type effect() :: {request, erx_bwfm_bus:kind(), atom(), binary()} | {indicate, erx_wifi_mlme:indication()}
                | {deadline, integer()}.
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
-spec counts(mlme()) -> #{atom() => pos_integer()}.
counts(#mlme{counts = Counts}) ->
    Counts.

%%% The inputs

step({request, {start, Country}}, _Now, Mlme) ->
    Code = <<Country/binary, 0, 0>>,
    ask(country, set, country, erx_abi_layout:encode(bwfm_country, #{country_abbrev => Code, rev => 0, ccode => Code}),
        Mlme);
step({request, {scan, Ref, #{ssids := Ssids}}}, _Now, Mlme) when length(Ssids) > ?ERX_WIFI_SCAN_SSIDS ->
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
step({event, _Kind}, _Now, Mlme) ->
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
    {[], count(abort_refused, Mlme)}.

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
%% bwfm_event_status, else escan_status_other.
reason(?ERX_BWFM_EVENT_STATUS_FAIL) -> escan_status_fail;
reason(?ERX_BWFM_EVENT_STATUS_TIMEOUT) -> escan_status_timeout;
reason(?ERX_BWFM_EVENT_STATUS_NO_NETWORKS) -> escan_status_no_networks;
reason(?ERX_BWFM_EVENT_STATUS_NO_ACK) -> escan_status_no_ack;
reason(?ERX_BWFM_EVENT_STATUS_UNSOLICITED) -> escan_status_unsolicited;
reason(?ERX_BWFM_EVENT_STATUS_ATTEMPT) -> escan_status_attempt;
reason(?ERX_BWFM_EVENT_STATUS_NEWSCAN) -> escan_status_newscan;
reason(?ERX_BWFM_EVENT_STATUS_NEWASSOC) -> escan_status_newassoc;
reason(?ERX_BWFM_EVENT_STATUS_QUIET_11H) -> escan_status_quiet_11h;
reason(?ERX_BWFM_EVENT_STATUS_SUPPRESS) -> escan_status_suppress;
reason(?ERX_BWFM_EVENT_STATUS_NOCHANS) -> escan_status_nochans;
reason(?ERX_BWFM_EVENT_STATUS_CS_ABORT) -> escan_status_cs_abort;
reason(?ERX_BWFM_EVENT_STATUS_ERROR) -> escan_status_error;
reason(_Status) -> escan_status_other.

count(Reason, #mlme{counts = Counts} = Mlme) when ?ERX_IS_WIFI_COUNT_REASON(Reason) ->
    Mlme#mlme{counts = maps:update_with(Reason, fun(N) -> N + 1 end, 1, Counts)}.
