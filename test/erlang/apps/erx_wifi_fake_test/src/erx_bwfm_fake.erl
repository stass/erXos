%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_fake).
-moduledoc """
The fake chip (docs/design-wifi.md, "Verification", "The fake chip and its
air"): a CYW43455 behind the `sdio` interface, past its bring-up. It is the
stand-in card's chip (test/erlang/erx_sdio_standin.erl, `chip`), which plays
the CCCR, function 1's window into the backplane, the cores' reset and halt
registers, the RAM the read-back returns, the clocks and KSO; model/1 gives
that chip with a firmware, the part this module plays: what starts when the
CR4 is released from its halt with a vector at address 0.

The firmware raises the mailbox's firmware-ready bit as it starts, holds the
SDIO core's interrupt status and host mask, and drives the card interrupt
while a status bit the mask admits is set and the CCCR enables function 1's
interrupt and the master. Function 2 carries SDPCM both ways. Each frame the
host writes is checked byte by byte against what the chip took: length and
complement, headers, data offset, the sequence number the chip expects next
and the window granted by the last frame the host read; a frame that fails,
or a control request whose BCDC length is not its body's, is logged and
dropped. A control request is answered by its id from the firmware's variables (`ver`,
`clmver`, `cap`, `cur_etheraddr`, `clmload_status` and any variable set),
a set stored, `clmload` chunks checked and kept, a refused chunk's status left
for `clmload_status`, `BWFM_C_GET_VERSION` answered with the io type (`io_type`,
802.11ac's 2 unless given), any other command answered with its own bytes; a data
frame whose BCDC header is of version 2 is kept for sent/1. An `escan` that starts a
scan (a sync id other than 0) is answered, then the air plays: each BSS record of
`air`, bytes the test built, as a partial event (status 8) of one record under the
scan's sync id, all queued at once, so the host reads them a list at a time, then the
end, a success event (status 0) of the header alone. An `escan` of sync id 0, the
abort, is answered and nothing more: what the firmware sends after an abort is
unverified (F19). A `join` is answered, then ended in the order the Pi 4's firmware
ended an open join (history commit 6bf17ff), or failed as it failed an authentication;
a firmware of `join` `held` answers a join and plays nothing until confirm/1 plays its
end, so a test can act between the two (a second join while one is held is noted bad
and plays nothing). `BWFM_C_DISASSOC` is answered, then followed by `disassoc` of
reason 8 and the link's loss, as the board's were (it saw them before the answer too); an access point's
deauthentication is deauth/2's. Of each, only the events the mask the host set asks
for are sent. Each data frame the host sends goes to `peer`, the access point, whose
answers are queued behind it, and so does `{joined, Bssid, Ies}`, Ies the request's elements, as a join ends (the scripted
air, erx_wifi_air, starts its handshake there). The frames the chip sends, each a
whole SDPCM frame with the next sequence number and the window the chip
grants, are read from a queue as a FIFO: a read takes the head frame's next
bytes, zeros past its end, and a frame read to its end leaves the queue; a
frame the host stops reading part way stays at the head, its rest read next
(the fake's choice: neither driver uses the chip's read-terminate bit, so
what a chip does with an abandoned frame is unverified).

Everything the firmware sends is built here byte by byte, never through the
generated codecs the driver uses, so the fake does not share a bug with the
code under test.

The faults are erx_fault_plan's, asked at each exchange: `fwready`, the
firmware's start (`{error, _}` raises the firmware-halted bit instead, a
`{wrong_once, Word}` puts Word in the mailbox); `{control, Name}`, each
control request, Name the variable's name for a get or set of one, else the
command's number (`{error, Status}` answers the firmware's error status, a
`{wrong_once, Answer}` queues Answer, a list of BCDC replies, or Answer
applied to the right reply's bytes, in its place); and `data`, each data
frame the host sends (`silent` drops it); and `scan_end`, each scan's end event
(`silent` is a scan the firmware never ends, `{error, Status}` an end of that status).
`silent` sends nothing, `{late, Ms}`
sends the answer Ms late, and `gone` takes the card away: every command
after it times out. The window the chip grants is `window` frames past the
one it expects; configure/3 with 0 stalls the host, and every change sends
an empty frame that carries the new grant.
""".

-include("generated/erx_abi.hrl").

%% The card and the test's knobs.
-export([model/1, configure/3, event/2, events/2, data/2, glom/2, raw/2, deauth/2, auth_frame/2, held/1, confirm/1,
         sent/1, log/1, leaves/1, event_frame/1]).
%% The firmware's model, which the stand-in card calls as the chip.
%% The frames the chip sends, built byte by byte, for every test of the bus.
-export([sdpcm_header/3, bcdc_reply/5]).
-export([firmware/1, started/1, core_read/2, core_write/3, f2_read/2, f2_write/2, level/1, gone/1, info/2]).

-define(CHIPCOMMON, 16#18000000).
-define(CHIP_ID(Rev), (16#4345 bor (Rev bsl 16) bor (16#1 bsl 28))).
-define(ROM, 16#18109000).
-define(SDIO, 16#18002000).
-define(CR4, 16#18003000).
-define(WRAPPERS, [16#18100000, 16#18101000, 16#18102000, 16#18103000]).
-define(BANKS, [16#3F, 16#27F, 16#27F, 16#21F]).
-define(HEADERS, 12).
%% The fake's own answer to a variable it does not hold or a buffer too short for one,
%% not a number taken from any firmware.
-define(UNKNOWN, -1).
%% The firmware's `join` event (1), which the station's mask does not ask for: no ABI row.
-define(JOIN, 1).

%%% The card

-doc """
The card model of the chip, as erx_sdio_fake_card:new/1 takes it, which
erx_sdio_standin:card/1 plays in hosted mode and erx_sdio_fake_host on
`virt`: the ROM names the common, 802.11, SDIO
(revision 21, so KSO runs) and CR4 cores with their wrappers, the CR4's
four banks give 800 KiB, and a PMU sits in the common core (of revision 28
unless given, a synthetic value). Options set the waits' lateness (`late`),
the chip id, the ROM pointer, the banks, the common core's and the PMU's
capabilities, the save-and-restore word, a byte stored corrupt, and the
firmware's: `plan`, its erx_fault_plan rules, `window`, `vars`, overriding
its variables, `io_type`, `air` and `join` (`played`, the default, or `held`).
""".
model(Options) ->
    Rom = iolist_to_binary(
            [[erx_bwfm_fake_bytes:component(Id, 0, 1, Rev), erx_bwfm_fake_bytes:address(Base, 0),
              erx_bwfm_fake_bytes:address(Wrapper, 2)]
             || {{Id, Rev, Base}, Wrapper} <- lists:zip([{16#800, 40, ?CHIPCOMMON}, {16#812, 7, 16#18001000},
                                                         {16#829, 21, ?SDIO}, {16#83E, 1, ?CR4}], ?WRAPPERS)]
            ++ [<<16#F:32/little>>]),
    Banks = maps:get(banks, Options, ?BANKS),
    Pointer = maps:get(rom_pointer, Options, ?ROM),
    Words = maps:from_list([{Pointer + 4 * N, W} || {N, W} <- lists:enumerate(0, [W || <<W:32/little>> <= Rom])]),
    Cap = case length(Banks) of 4 -> 16#13; N -> N end,
    #{functions => 2,
      backplane => Words#{?CHIPCOMMON => maps:get(id, Options, ?CHIP_ID(6)),
                          ?CHIPCOMMON + ?ERX_BWFM_CHIP_ROM_POINTER => Pointer,
                          ?CHIPCOMMON + ?ERX_BWFM_CHIP_CAPABILITIES => maps:get(capabilities, Options,
                                                                                ?ERX_BWFM_CHIP_PMU),
                          ?CHIPCOMMON + ?ERX_BWFM_PMU_CAPABILITIES => maps:get(pmu_capabilities, Options, 28),
                          ?CR4 + ?ERX_BWFM_CR4_CAP => Cap},
      chip => #{late => maps:get(late, Options, #{}), wrappers => ?WRAPPERS, cr4 => ?CR4, banks => Banks,
                pmu => ?CHIPCOMMON, sr => maps:get(sr, Options, ?ERX_BWFM_PMU_SR_ENABLED),
                corrupt => maps:get(corrupt, Options, none), sdio => ?SDIO,
                cr4_wrapper => lists:last(?WRAPPERS), firmware => firmware(Options)}}.

-doc """
Sets the firmware's `window` (0 stalls the host), `air`, `peer` (the access point's
answers: a function from an Ethernet frame the host sent to the frames the access
point sends back, queued behind it) or `refuse` (the BSSIDs that refuse
authentication), or adds a fault plan rule (`rule`).
""".
configure(Card, Key, Value) -> call(Card, {configure, Key, Value}).
-doc "Queues an event frame of Fields (event_frame/1).".
event(Card, Fields) -> call(Card, {queue, [{event, Fields}]}).
-doc "Queues an event frame for each of FieldsList at once, so one notice finds them all.".
events(Card, FieldsList) -> call(Card, {queue, [{event, Fields} || Fields <- FieldsList]}).
-doc "Queues a data frame carrying Ethernet, behind a BCDC data header.".
data(Card, Ethernet) -> call(Card, {queue, [{data, Ethernet}]}).
-doc "Queues a glom descriptor and its superframe of Subframes, each `{event, Fields}` or `{data, Ethernet}`.".
glom(Card, Subframes) -> call(Card, {queue, [{glom, Subframes}]}).
-doc "Queues Bytes as they are, a frame the test built.".
raw(Card, Bytes) -> call(Card, {queue, [{raw, Bytes}]}).
-doc """
The access point of the last join deauthenticates the station with Reason: a
`deauth_ind` (6) of Reason, then a `link` (16) with the link bit clear, those the
event mask asks for. The order is the fake's choice: the probe saw no access point
leave.
""".
deauth(Card, Reason) -> call(Card, {deauth, Reason}).
-doc """
The access point of the SAE exchange the firmware runs for the host sends the
station an Authentication frame of Body: an `ext_auth_frame_rx` (188) from its
address, if the event mask asks for it; nothing once the host set its verdict.
""".
auth_frame(Card, Body) -> call(Card, {auth_frame, Body}).
-doc "The BSSID of the join a firmware of `join` `held` has taken, once it has taken one.".
held(Card) ->
    case call(Card, {held, {self(), Card}}) of
        waiting -> receive {firmware_held, Card, Bssid} -> Bssid after 5000 -> error(no_join) end;
        {held, Bssid} -> Bssid;
        {error, _} = Refused -> error(Refused)
    end.
-doc "Plays the end of the held join, as a firmware of `join` `played` plays it at once.".
confirm(Card) ->
    ok = call(Card, confirm).
-doc "The Ethernet frames the host sent, oldest first.".
sent(Card) -> call(Card, sent).
-doc "What the firmware took and refused, oldest first.".
log(Card) -> call(Card, log).
-doc "The disassociations the firmware took, oldest first: each one's reason and address.".
leaves(Card) ->
    [{Reason, Address} || {command, ?ERX_BWFM_COMMAND_DISASSOC, <<Reason:32/little, Address:6/binary, _/binary>>}
                              <- log(Card)].

%% Card is the card's record, whose stand_in is the process that plays the card:
%% hosted mode's erx_sdio_standin player, or `virt`'s erx_sdio_fake_host.
call(#{stand_in := Player}, Message) ->
    Player ! {firmware, self(), Message},
    receive {firmware, Answer} -> Answer after 5000 -> error(no_answer) end.

-doc """
An event frame as the chip sends it on the event channel: the BCDC data
header, the Ethernet header to the broadcast address with Broadcom's
ethertype 0x886c, Broadcom's header and the event message, big-endian
(OpenBSD's bwfmreg.h:754-783), then the data, built byte by byte so that a
byte order or offset the generated layout got wrong fails. Fields: `type` (16, link), `status`, `reason`, `address`, `data`,
and, to build a malformed one, `ethertype`, `oui`, `subtype`, `length`, `name`.
""".
event_frame(Fields) ->
    Data = maps:get(data, Fields, <<>>),
    F = maps:merge(#{ethertype => 16#886c, oui => <<0, 16#10, 16#18>>, subtype => 1, type => 16,
                     status => 0, reason => 0, length => byte_size(Data), name => <<"wlan0", 0:88>>,
                     address => <<2, 0, 0, 0, 0, 1>>, flags => 0},
                   Fields),
    #{ethertype := Ethertype, oui := Oui, subtype := Subtype, type := Type, status := Status,
      reason := Reason, length := Length, name := Name, address := Address, flags := Flags} = F,
    <<16#20, 0, 0, 0,
      16#ff, 16#ff, 16#ff, 16#ff, 16#ff, 16#ff, 0, 16#10, 16#18, 1, 2, 3, Ethertype:16,
      16#8000:16, (Length + 48):16, 0, Oui/binary, Subtype:16,
      2:16, Flags:16, Type:32, Status:32, Reason:32, 0:32, Length:32, Address/binary, Name:16/binary, 0, 0,
      Data/binary>>.

%%% The firmware, as the stand-in's chip calls it

-doc "A firmware not yet started, under Options' `plan`, `window` and `vars`.".
firmware(Options) ->
    #{plan => erx_fault_plan:new(maps:get(plan, Options, [])), started => false, gone => false,
      status => 0, mask => 0, mailbox => 0, rx => [], clm => [], partial => false, seq => 0, expect => 16#FF,
      granted => 0, io_type => maps:get(io_type, Options, 2), air => maps:get(air, Options, []),
      window => maps:get(window, Options, 8), sent => [], log => [], peer => fun(_Ethernet) -> [] end,
      refuse => [], joined => none, sae => none, join => maps:get(join, Options, played), held => none,
      waiter => none,
      vars => maps:merge(#{<<"ver">> => <<"wl0: fake 7.45.0 FWID 01-0\n">>, <<"clmver">> => <<"fake clm 1">>,
                           <<"cap">> => <<"ap sta wme 802.11d 802.11h mfp">>,
                           <<"cur_etheraddr">> => <<2, 0, 0, 0, 0, 1>>, <<"clmload_status">> => <<0:32>>},
                         maps:get(vars, Options, #{}))}.

-doc "The firmware's start, when the CR4 leaves its halt with the vector written: once.".
started(#{started := true} = Fw) -> Fw;
started(Fw) -> exchange(fwready, Fw#{started := true}, fun ready/2).

ready(pass, Fw) -> mailbox(?ERX_BWFM_TO_HOST_FIRMWARE_READY bor (4 bsl 16), Fw);
ready({error, _Why}, Fw) -> mailbox(?ERX_BWFM_TO_HOST_FIRMWARE_HALT, Fw);
ready({wrong_once, Word}, Fw) -> mailbox(Word, Fw).

mailbox(Word, #{status := Status} = Fw) ->
    Fw#{mailbox := Word, status := Status bor ?ERX_BWFM_INT_HOST_MAILBOX}.

-doc "An SDIO core register's word, at its offset in the core, or `none` for the backplane's.".
core_read(?ERX_BWFM_SDIO_INT_STATUS, #{status := Status}) -> Status;
core_read(?ERX_BWFM_SDIO_HOST_INT_MASK, #{mask := Mask}) -> Mask;
core_read(?ERX_BWFM_SDIO_TO_HOST_MAILBOX_DATA, #{mailbox := Word}) -> Word;
core_read(_Offset, _Fw) -> none.

-doc "An SDIO core register written: the status clears the bits written, the mask is replaced.".
core_write(?ERX_BWFM_SDIO_INT_STATUS, Value, #{status := Status} = Fw) -> Fw#{status := Status band bnot Value};
core_write(?ERX_BWFM_SDIO_HOST_INT_MASK, Value, Fw) -> Fw#{mask := Value};
core_write(?ERX_BWFM_SDIO_TO_CHIP_MAILBOX, Value, Fw) -> note({to_chip_mailbox, Value}, Fw);
core_write(_Offset, _Value, Fw) -> Fw.

-doc "Whether the firmware asserts function 1's interrupt.".
level(#{gone := true}) -> false;
level(#{status := Status, mask := Mask}) -> Status band Mask =/= 0.

-doc "Whether the card has gone, so every command times out.".
gone(#{gone := Gone}) -> Gone.

-doc "Length bytes of function 2: the head frame's next bytes, zeros past its end.".
f2_read(Length, #{rx := []} = Fw) ->
    {<<0:(Length * 8)>>, Fw};
f2_read(Length, #{rx := [Head | Rest]} = Fw) ->
    Seen = seen(Head, Fw),
    case Length >= byte_size(Head) of
        true ->
            {<<Head/binary, 0:((Length - byte_size(Head)) * 8)>>, Seen#{rx := Rest, partial := false}};
        false ->
            <<Read:Length/binary, Left/binary>> = Head,
            {Read, Seen#{rx := [Left | Rest], partial := true}}
    end.

%% A frame's grant, its software header's largest sequence number, binds the host once the
%% host has read it, so the frames it sends are checked against the grant it holds.
seen(<<_:9/binary, Max, _/binary>>, #{partial := false} = Fw) -> Fw#{granted := Max};
seen(_Head, Fw) -> Fw.

-doc "A write to function 2: one SDPCM frame, padding after it.".
f2_write(<<Length:16/little, Check:16/little, Seq, Channel, _Next, Offset, _Flow, _Max, _:16, _/binary>> = Bytes,
         #{expect := Expect, granted := Granted} = Fw) ->
    Window = (Granted - Seq) band 16#FF,
    if
        Length bxor Check =/= 16#FFFF; Length < ?HEADERS; Length > byte_size(Bytes) -> note({bad, length}, Fw);
        Offset < ?HEADERS; Offset > Length -> note({bad, data_offset}, Fw);
        Seq =/= Expect -> note({bad, {sequence, Seq, Expect}}, Fw);
        Window < 1; Window > 127 -> note({bad, {credit, Seq, Granted}}, Fw);
        true -> taken(Channel, binary:part(Bytes, Offset, Length - Offset), Fw#{expect := (Seq + 1) band 16#FF})
    end;
f2_write(_Short, Fw) ->
    note({bad, short}, Fw).

-doc "A message to the firmware from the test or from its own late answers.".
info({configure, window, Window}, Fw) -> {ok, queue([empty], Fw#{window := Window})};
info({configure, air, Records}, Fw) -> {ok, Fw#{air := Records}};
info({configure, peer, Peer}, Fw) -> {ok, Fw#{peer := Peer}};
info({configure, refuse, Bssids}, Fw) -> {ok, Fw#{refuse := Bssids}};
info({deauth, Reason}, #{joined := Bssid} = Fw) when Bssid =/= none ->
    {ok, play([{?ERX_BWFM_EVENT_DEAUTH_IND, 0, Reason, 0}, {?ERX_BWFM_EVENT_LINK, 0, 0, 0}], Bssid, Fw#{joined := none})};
%% No join to end: the access point's deauthentication reaches no station.
info({deauth, _Reason}, Fw) -> {ok, Fw};
%% A received frame: the firmware's receive header, zeros, then the frame's
%% management header from the access point to the station, then its body.
info({auth_frame, Body}, #{sae := Bssid, vars := #{<<"cur_etheraddr">> := Sta}} = Fw) when Bssid =/= none ->
    Header = <<?ERX_BWFM_FRAME_CONTROL_AUTH:16/little, 0:16, Sta/binary, Bssid/binary, Bssid/binary, 0:16>>,
    Data = <<0:(?ERX_BWFM_RX_MGMT_HEADER_BYTES * 8), Header/binary, Body/binary>>,
    {ok, play_data([{?ERX_BWFM_EVENT_EXT_AUTH_FRAME_RX, Data}], Bssid, Fw)};
info({auth_frame, _Body}, Fw) -> {ok, Fw};
info({held, _Waiter}, #{join := played} = Fw) -> {{error, not_held}, Fw};
info({held, Waiter}, #{held := none} = Fw) -> {waiting, Fw#{waiter := Waiter}};
info({held, _Waiter}, #{held := Bssid} = Fw) -> {{held, Bssid}, Fw};
info(confirm, #{held := none} = Fw) -> {{error, nothing_held}, Fw};
info(confirm, #{held := Bssid} = Fw) -> {ok, join(Bssid, Fw#{held := none})};
info({configure, rule, Rule}, #{plan := Plan} = Fw) -> {ok, Fw#{plan := erx_fault_plan:add(Rule, Plan)}};
info({queue, Items}, Fw) -> {ok, queue(Items, Fw)};
info({late, Fun}, Fw) -> {ok, Fun(Fw)};
info(sent, #{sent := Sent} = Fw) -> {lists:reverse(Sent), Fw};
info(log, #{log := Log} = Fw) -> {lists:reverse(Log), Fw}.

%%% What the host sends

taken(?ERX_BWFM_CHANNEL_CONTROL, <<_Command:32/little, Length:32/little, _/binary>> = Bcdc, Fw)
  when Length =/= byte_size(Bcdc) - 16 ->
    note({bad, bcdc_length}, Fw);
taken(?ERX_BWFM_CHANNEL_CONTROL, <<Command:32/little, Length:32/little, Flags:32/little, _Status:32/little,
                                   Body/binary>>, Fw) ->
    Name = name(Command, Body),
    exchange({control, Name}, Fw, fun(Fault, F) -> control(Fault, Command, Length, Flags, Name, Body, F) end);
taken(?ERX_BWFM_CHANNEL_DATA, <<Flags, _Priority, _Flags2, _Words, _/binary>>, Fw) when Flags bsr 4 =/= 2 ->
    note({bad, bcdc_version}, Fw);
taken(?ERX_BWFM_CHANNEL_DATA, <<_Flags, _Priority, _Flags2, Words, Rest/binary>>, Fw) when Words * 4 =< byte_size(Rest) ->
    <<_:Words/binary-unit:32, Ethernet/binary>> = Rest,
    exchange(data, Fw, fun(pass, #{sent := Sent, peer := Peer} = F) ->
                                   queue([{data, Answer} || Answer <- Peer(Ethernet)], F#{sent := [Ethernet | Sent]});
                          (_Dropped, F) -> F
                       end);
taken(Channel, _Payload, Fw) ->
    note({bad, {payload, Channel}}, Fw).

%% A variable's name for a get or a set of one, the text before its zero; any other
%% command by its number.
name(Command, Body) when Command =:= ?ERX_BWFM_COMMAND_GET_VAR; Command =:= ?ERX_BWFM_COMMAND_SET_VAR ->
    hd(binary:split(Body, <<0>>));
name(Command, _Body) ->
    Command.

%% The reply to a control request, or the fault's answer in its place.
control(Fault, Command, Length, Flags, Name, Body, #{vars := Vars} = Fw) ->
    Set = (Flags bsr 1) band 1,
    {Status, Answer, Next} =
        case {Command, Set} of
            {?ERX_BWFM_COMMAND_GET_VAR, 0} ->
                case maps:find(Name, Vars) of
                    {ok, Value} when byte_size(Value) =< byte_size(Body) ->
                        {0, <<Value/binary, 0:((byte_size(Body) - byte_size(Value)) * 8)>>, Fw};
                    _ -> {?UNKNOWN, Body, Fw}
                end;
            {?ERX_BWFM_COMMAND_GET_VERSION, 0} ->
                #{io_type := IoType} = Fw,
                {0, <<IoType:32/little, 0:((byte_size(Body) - 4) * 8)>>, Fw};
            {?ERX_BWFM_COMMAND_SET_VAR, 1} ->
                case binary:split(Body, <<0>>) of
                    [<<"clmload">>, Chunk] -> clmload(Chunk, Body, Fw);
                    [Name, Value] -> {0, Body, note({set, Name, Value}, Fw#{vars := Vars#{Name => Value}})};
                    [_Unnamed] -> {?UNKNOWN, Body, note({bad, name}, Fw)}
                end;
            _ ->
                {0, Body, note({command, Command, Body}, Fw)}
        end,
    Reply = fun(S) -> bcdc_reply(Command, Length, Flags, S, Answer) end,
    case Fault of
        pass -> played(Name, Status, queue([{control, Reply(Status)}], refused(Name, Status, Next)));
        {error, Error} -> queue([{control, Reply(Error)}], refused(Name, Error, Next));
        {wrong_once, Wrong} -> queue([{control, R} || R <- wrong(erx_fault_plan:wrong_answer(Wrong, Reply(Status)))], Next)
    end.

%% A CLM chunk, checked as the firmware's loader would take it: the CLM's type, handler
%% version 1, a zero CRC, the length its chunk has, the beginning flag on the first chunk
%% alone and nothing after the end; a chunk that fails is answered with the fake's
%% status. The chunks are kept in order, `{clm, Chunks}` in the log once the end comes.
clmload(<<Flags:16/little, Type:16/little, Length:32/little, Crc:32/little, Chunk/binary>>, Body,
        #{clm := Loaded} = Fw)
  when Type =:= 2, Crc =:= 0, Length =:= byte_size(Chunk), Flags band 16#F000 =:= 16#1000,
       Flags band 16#0FF9 =:= 0, Loaded =/= done, (Flags band 2 =/= 0) =:= (Loaded =:= []) ->
    Chunks = Loaded ++ [Chunk],
    case Flags band 4 of
        0 -> {0, Body, Fw#{clm := Chunks}};
        _ -> {0, Body, note({clm, iolist_to_binary(Chunks)}, Fw#{clm := done})}
    end;
clmload(_Chunk, Body, Fw) ->
    {?UNKNOWN, Body, note({bad, clmload}, Fw)}.

%% A refused clmload leaves its status for clmload_status, as the firmware's loader keeps
%% the reason of its last failure (brcmfmac common.c:176-185).
refused(<<"clmload">>, Status, #{vars := Vars} = Fw) when Status =/= 0 ->
    Fw#{vars := Vars#{<<"clmload_status">> => <<Status:32/little-signed>>}};
refused(_Name, _Status, Fw) ->
    Fw.

%% What the air plays after a request's answer: a scan, a join (held for confirm/1, its
%% waiter told, where the join is `held`) or the station's own disassociation.
played(<<"join">>, 0, #{vars := #{<<"join">> := <<_:56/binary, Bssid:6/binary, _/binary>>}} = Fw) ->
    case Fw of
        #{join := held, held := Held} when Held =/= none ->
            note({bad, join_while_held}, Fw);
        #{join := held, waiter := Waiter} ->
            _ = [Pid ! {firmware_held, Card, Bssid} || {Pid, Card} <- [Waiter]],
            Fw#{held := Bssid, waiter := none};
        #{join := played} ->
            join(Bssid, Fw)
    end;
%% The SAE exchange's frames go to the access point and are acknowledged by their
%% packet id; the host's verdict on it, success, starts the association, and failure ends
%% the join with nothing more (the fake's choice: no board run has failed an exchange).
played(<<"mgmt_frame">>, 0, #{sae := Bssid, peer := Peer,
                              vars := #{<<"mgmt_frame">> := <<_Params:28/binary, Id:32/little, Body/binary>>}} = Fw)
  when Bssid =/= none ->
    [] = Peer({auth_frame, Bssid, Body}),
    play_data([{?ERX_BWFM_EVENT_MGMT_FRAME_TXS, <<Id:32/little>>}], Bssid, Fw);
played(<<"auth_status">>, 0, #{sae := Bssid, vars := #{<<"auth_status">> := <<Flags:16/little, _/binary>>}} = Fw)
  when Bssid =/= none ->
    case Flags of
        ?ERX_BWFM_EXTAUTH_SUCCESS -> associate(Bssid, Fw#{sae := none});
        _Failed -> Fw#{sae := none}
    end;
played(?ERX_BWFM_COMMAND_DISASSOC, 0, #{joined := Bssid} = Fw) when Bssid =/= none ->
    play([{?ERX_BWFM_EVENT_DISASSOC, 0, 8, 0}, {?ERX_BWFM_EVENT_LINK, 0, 0, 0}], Bssid, Fw#{joined := none});
played(Name, Status, Fw) ->
    scan(Name, Status, Fw).

%% An open join of the BSS at Bssid as the Pi 4's firmware ends it (history commit
%% 6bf17ff, pi4/2026-12-05-wifi-w3-probe): events 87, auth, 88, assoc, link with the link
%% bit, 59, 75, join (1) and set_ssid last, each of status 0, those the mask asks for.
%% A BSS that refuses authentication fails the auth and ends the join with a set_ssid of
%% status 1 and a zero address, as the board's failed authentication did; the auth's
%% status, 1, and its zero address are the fake's choice. The association request the
%% join sent carries the `wpaie` the host set with the firmware's own capabilities, as
%% the Pi 4's firmware sends 0x008c for the station's 0x0080 (sent_rsn/1), so
%% `assoc_info` answers its length, the four bytes of fixed fields counted, and
%% `assoc_req_ies` its elements; the peer is handed them with the join's end. A join
%% whose `auth` is SAE's first asks the host for the exchange, an `ext_auth_req` (187)
%% naming the BSS and the join's SSID, and associates once the host's verdict is success.
join(Bssid, #{refuse := Refusing, vars := #{<<"auth">> := <<?ERX_BWFM_AUTH_SAE:32/little>>} = Vars} = Fw) ->
    case lists:member(Bssid, Refusing) of
        false ->
            #{<<"join">> := <<Length:32/little, Ssid:32/binary, _/binary>>} = Vars,
            Request = <<0:16, Bssid/binary, Length:32/little, Ssid/binary, 0:128>>,
            play_data([{?ERX_BWFM_EVENT_EXT_AUTH_REQ, Request}], Bssid, Fw#{sae := Bssid});
        true -> associate(Bssid, Fw)
    end;
join(Bssid, Fw) ->
    associate(Bssid, Fw).

associate(Bssid, #{refuse := Refusing, vars := Vars} = Fw) ->
    case lists:member(Bssid, Refusing) of
        false ->
            Ies = sent_rsn(maps:get(<<"wpaie">>, Vars, <<>>)),
            Sent = Vars#{<<"assoc_info">> => <<(4 + byte_size(Ies)):32/little, 0:32>>, <<"assoc_req_ies">> => Ies},
            #{peer := Peer} = Joined =
                play([{87, 0, 0, 0}, {?ERX_BWFM_EVENT_AUTH, 0, 0, 0}, {88, 0, 0, 0}, {?ERX_BWFM_EVENT_ASSOC, 0, 0, 0},
                      {?ERX_BWFM_EVENT_LINK, 0, 0, ?ERX_BWFM_EVENT_FLAG_LINK}, {59, 0, 0, 0}, {75, 0, 0, 0}, {?JOIN, 0, 0, 0},
                      {?ERX_BWFM_EVENT_SET_SSID, 0, 0, 0}], Bssid, Fw#{joined := Bssid, vars := Sent}),
            queue([{data, Answer} || Answer <- Peer({joined, Bssid, Ies})], Joined);
        true -> play([{87, 0, 0, 0}, {?ERX_BWFM_EVENT_AUTH, 1, 0, 0}, {?ERX_BWFM_EVENT_SET_SSID, 1, 0, 0}], <<0:48>>, Fw)
    end.

%% The elements the host set as the firmware sends them in the association request:
%% the station's RSN element with the PTKSA replay counters of its capabilities set
%% (bits 2-3), the rest the station's, wherever it stands among them; every other
%% element, an RSNXE among them, and bytes past the last whole element go as given.
sent_rsn(<<?ERX_IEEE80211_EID_RSN, ?ERX_IEEE80211_RSN_STATION_SIZE, Head:?ERX_IEEE80211_RSN_STATION_OFF_CAPABILITIES/binary,
           Caps:16/little, Rest/binary>>) ->
    <<?ERX_IEEE80211_EID_RSN, ?ERX_IEEE80211_RSN_STATION_SIZE, Head/binary,
      (Caps bor ?ERX_IEEE80211_RSN_CAP_PTKSA_REPLAY):16/little, (sent_rsn(Rest))/binary>>;
sent_rsn(<<Id, Length, Body:Length/binary, Rest/binary>>) ->
    <<Id, Length, Body/binary, (sent_rsn(Rest))/binary>>;
sent_rsn(Tail) ->
    Tail.

%% Events of {Type, Status, Reason, Flags} from Address, those the event mask the host
%% set asks for queued in order.
play(Events, Address, Fw) ->
    queue([{event, #{type => Type, status => Status, reason => Reason, flags => Flags, address => Address}}
           || {Type, Status, Reason, Flags} <- Events, asked(Type, Fw)], Fw).

%% Events of {Type, Data}, of status 0, from Address, as play/3 queues them.
play_data(Events, Address, Fw) ->
    queue([{event, #{type => Type, address => Address, data => Data}} || {Type, Data} <- Events, asked(Type, Fw)], Fw).

%% Whether the mask the host set, `event_msgs` or `event_msgs_ext` behind its 4-byte
%% header, has Type's bit: bit Type rem 8 of byte Type div 8 (OpenBSD's bwfm.c:491). No
%% mask set asks for nothing.
asked(Type, #{vars := Vars}) ->
    Mask = case Vars of
               #{<<"event_msgs_ext">> := <<_Header:4/binary, Ext/binary>>} -> Ext;
               #{<<"event_msgs">> := Plain} -> Plain;
               #{} -> <<>>
           end,
    Type div 8 < byte_size(Mask) andalso (binary:at(Mask, Type div 8) bsr (Type rem 8)) band 1 =:= 1.

%% The air of an escan taken that starts a scan: its records as partial events, then its
%% end under the `scan_end` exchange.
scan(<<"escan">>, 0, #{vars := #{<<"escan">> := <<_Version:32, _Action:16, SyncId:16/little, _/binary>>}} = Fw)
  when SyncId =/= 0 ->
    #{air := Air} = Fw,
    Played = queue([{event, escan_event(8, SyncId, [Record])} || Record <- Air], Fw),
    exchange(scan_end, Played, fun(pass, F) -> queue([{event, escan_event(0, SyncId, [])}], F);
                                  ({error, Status}, F) -> queue([{event, escan_event(Status, SyncId, [])}], F)
                               end);
scan(_Name, _Status, Fw) ->
    Fw.

%% An escan_result event of Status carrying the results header, version 109, and Records.
escan_event(Status, SyncId, Records) ->
    Body = iolist_to_binary(Records),
    #{type => 69, status => Status,
      data => <<(12 + byte_size(Body)):32/little, 109:32/little, SyncId:16/little, (length(Records)):16/little,
                Body/binary>>}.

wrong(Replies) when is_list(Replies) -> Replies;
wrong(Reply) -> [Reply].

%% A BCDC reply: the request's command, length and flags, the error bit set with a
%% nonzero status, then the body.
bcdc_reply(Command, Length, Flags, Status, Body) ->
    Error = case Status of 0 -> 0; _ -> 1 end,
    <<Command:32/little, Length:32/little, (Flags bor Error):32/little, Status:32/little-signed, Body/binary>>.

%% A BCDC data header, version 2, no offset.
bcdc_data() -> <<16#20, 0, 0, 0>>.

%%% What the chip sends

%% Items queued as frames, in order: each carries the chip's next sequence number and
%% the window it grants past the frame it expects; a glom is its descriptor, then the
%% superframe, whose headers and first subframe the descriptor's first length counts.
queue(Items, Fw) ->
    lists:foldl(fun queue_one/2, Fw, Items).

queue_one({raw, Bytes}, #{rx := Rx, status := Status} = Fw) ->
    Fw#{rx := Rx ++ [Bytes], status := Status bor ?ERX_BWFM_INT_FRAME};
queue_one(empty, Fw) ->
    push(frame(?ERX_BWFM_CHANNEL_CONTROL, <<>>, Fw), Fw);
queue_one({glom, Subframes}, Fw) ->
    Payloads = [{Kind, payload(Kind, Item)} || {Kind, Item} <- Subframes],
    [First | Rest] = [?HEADERS + byte_size(Payload) || {_Kind, Payload} <- Payloads],
    Lengths = << <<L:16/little>> || L <- [?HEADERS + First | Rest] >>,
    Described = push(frame(?ERX_BWFM_CHANNEL_GLOM bor 16#80, Lengths, Fw), Fw),
    Super = header(?ERX_BWFM_CHANNEL_GLOM, ?HEADERS + First + lists:sum(Rest), Described),
    {Frames, Counted} = lists:mapfoldl(fun({Kind, Payload}, F) -> {frame(channel(Kind), Payload, F), next_seq(F)} end,
                                       next_seq(Described), Payloads),
    queue_one({raw, iolist_to_binary([Super | Frames])}, Counted);
queue_one({Kind, Item}, Fw) ->
    push(frame(channel(Kind), payload(Kind, Item), Fw), Fw).

%% A frame the chip built, which advances its sequence number.
push(Frame, Fw) ->
    queue_one({raw, Frame}, next_seq(Fw)).

%% A frame's payload: a control reply as built, an event from its fields, an Ethernet
%% frame behind a BCDC data header.
payload(control, Reply) -> Reply;
payload(event, Fields) -> event_frame(Fields);
payload(data, Ethernet) -> <<(bcdc_data())/binary, Ethernet/binary>>.

next_seq(#{seq := Seq} = Fw) -> Fw#{seq := (Seq + 1) band 16#FF}.

channel(control) -> ?ERX_BWFM_CHANNEL_CONTROL;
channel(event) -> ?ERX_BWFM_CHANNEL_EVENT;
channel(data) -> ?ERX_BWFM_CHANNEL_DATA.

frame(Channel, Payload, Fw) ->
    <<(header(Channel, ?HEADERS + byte_size(Payload), Fw))/binary, Payload/binary>>.

%% The chip's next frame's headers: its sequence number and its grant.
header(Channel, Length, #{seq := Seq} = Fw) ->
    sdpcm_header(Channel, Length, #{seq => Seq, grant => grant(Fw)}).

-doc """
The hardware and software headers of a frame of Length bytes on Channel: the
length and its complement, then Fields' sequence number, the next frame's length
in 16-byte units (`next`), the data's offset and the grant, by default 0, 0, the
headers' length and 0.
""".
sdpcm_header(Channel, Length, Fields) ->
    #{seq := Seq, next := Next, offset := Offset, grant := Grant} =
        maps:merge(#{seq => 0, next => 0, offset => ?HEADERS, grant => 0}, Fields),
    <<Length:16/little, (bnot Length band 16#FFFF):16/little, Seq, Channel, Next, Offset, 0, Grant, 0:16>>.

grant(#{expect := Expect, window := Window}) -> (Expect + Window) band 16#FF.

%%% Faults

%% An exchange of Kind under the plan: Act applied to `pass` or the fault, `silent`
%% sending nothing, `{late, Ms}` acting Ms later, `gone` taking the card away.
exchange(Kind, #{plan := Plan} = Fw, Act) ->
    {Fault, Next} = erx_fault_plan:ask(Kind, Plan),
    Asked = note({Kind, Fault}, Fw#{plan := Next}),
    case Fault of
        silent -> Asked;
        gone -> Asked#{gone := true};
        {late, Ms} ->
            Player = self(),
            _ = erlang:send_after(Ms, Player, {firmware, none, {late, fun(#{gone := true} = F) -> F;
                                                                               (F) -> Act(pass, F)
                                                                            end}}),
            Asked;
        _ -> Act(Fault, Asked)
    end.

note(Entry, #{log := Log} = Fw) -> Fw#{log := [Entry | Log]}.
