%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of the fake chip (test/erlang/apps/erx_wifi_fake_test/src/erx_bwfm_fake.erl; docs/design-wifi.md,
%% "Verification"): the bring-up core, erx_bwfm_boot, runs through it over the SDIO host
%% to a running firmware, and a small bus loop here, the cores' own calls in order
%% (status read and cleared, the mailbox, function 2's frames header first, `rearm`),
%% talks to the firmware through erx_bwfm_sdpcm, erx_bwfm_bcdc and erx_bwfm_event: control
%% replies by id, events, data both ways, glom, the window, and each fault of the plan;
%% and the air's join, refused authentication and disassociation under the host's mask.

-module(erx_bwfm_fake_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(CALL_MS, 30000).
-define(SDIO, 16#18002000).
-define(HEADERS, 12).
-define(AP, <<2, 0, 0, 0, 0, 9>>).
%% The events of a join and a leaving that have ABI rows.
-define(KINDS, [?ERX_BWFM_EVENT_SET_SSID, ?ERX_BWFM_EVENT_AUTH, ?ERX_BWFM_EVENT_ASSOC, ?ERX_BWFM_EVENT_LINK,
                ?ERX_BWFM_EVENT_DEAUTH_IND, ?ERX_BWFM_EVENT_DISASSOC]).

%% The bring-up runs to `up` through the fake, and the firmware it started has raised the
%% mailbox's firmware-ready bit: once the host's mask admits it and the client rearms, a
%% notice comes, and the status and mailbox read as the chip set them.
bring_up_runs_to_a_firmware_that_is_ready_test() ->
    Bus = up(#{}),
    ok = rearm(Bus),
    ok = notice(Bus),
    ?assertEqual(?ERX_BWFM_INT_HOST_MAILBOX, core(Bus, ?ERX_BWFM_SDIO_INT_STATUS) band ?ERX_BWFM_INT_HOST_MAILBOX),
    ?assertEqual(?ERX_BWFM_TO_HOST_FIRMWARE_READY bor (?ERX_BWFM_SDPCM_VERSION bsl ?ERX_BWFM_SDPCM_VERSION_SHIFT),
                 core(Bus, ?ERX_BWFM_SDIO_TO_HOST_MAILBOX_DATA)),
    ok = clear(Bus, ?ERX_BWFM_INT_HOST_MAILBOX),
    ?assertEqual(0, core(Bus, ?ERX_BWFM_SDIO_INT_STATUS)),
    done(Bus).

%% `fwready` silent: the firmware never says it is ready.
silent_firmware_never_raises_ready_test() ->
    Bus = up(#{plan => [{fwready, silent}]}),
    ?assertEqual(0, core(Bus, ?ERX_BWFM_SDIO_TO_HOST_MAILBOX_DATA)),
    done(Bus).

%% A get of `ver` is answered by its id with the firmware's text, and a set is stored and
%% read back.
control_is_answered_by_id_test() ->
    Bus = ready(up(#{})),
    {{reply, {ok, Ver}}, Bus1} = control(Bus, get, <<"ver">>, <<0:(64 * 8)>>),
    ?assertEqual({ok, <<"wl0: fake 7.45.0 FWID 01-0\n">>}, erx_bwfm_bcdc:text(Ver)),
    {{reply, {ok, _}}, Bus2} = control(Bus1, set, <<"cur_etheraddr">>, <<2, 9, 9, 9, 9, 9>>),
    {{reply, {ok, <<Address:6/binary, _/binary>>}}, Bus3} = control(Bus2, get, <<"cur_etheraddr">>, <<0:48>>),
    ?assertEqual(<<2, 9, 9, 9, 9, 9>>, Address),
    ?assertEqual([], bad(Bus3)),
    done(Bus3).

%% A reply of another id is dropped, and the request's own reply, which follows it, is
%% taken.
reply_of_another_id_is_dropped_test() ->
    Stale = fun(<<Command:32/little, Length:32/little, Flags:32/little, Status:32/little, Body/binary>> = Right) ->
                    [<<Command:32/little, Length:32/little, (Flags + 16#10000):32/little, Status:32/little,
                       0:(byte_size(Body) * 8)>>, Right]
            end,
    Bus = ready(up(#{plan => [{{control, <<"ver">>}, {wrong_once, Stale}}]})),
    {[{drop, bcdc_id}, {reply, {ok, Ver}}], Bus1} = control_all(Bus, get, <<"ver">>, <<0:(64 * 8)>>),
    ?assertMatch({ok, <<"wl0: fake", _/binary>>}, erx_bwfm_bcdc:text(Ver)),
    done(Bus1).

%% The firmware's error status ends the request with it.
firmware_error_status_is_answered_test() ->
    Bus = ready(up(#{plan => [{{control, <<"clmload">>}, {error, -23}}]})),
    {Answer, Bus1} = control(Bus, set, <<"clmload">>, <<1, 2, 3, 4>>),
    ?assertEqual({reply, {error, -23}}, Answer),
    done(Bus1).

%% A late request gets its reply after the delay; a silent one gets no frame.
late_and_silent_replies_test() ->
    Bus = ready(up(#{plan => [{{control, <<"clmver">>}, {late, 50}}, {{control, <<"ver">>}, silent}]})),
    Started = erlang:monotonic_time(millisecond),
    {{reply, {ok, _}}, Bus1} = control(Bus, get, <<"clmver">>, <<0:(32 * 8)>>),
    ?assert(erlang:monotonic_time(millisecond) - Started >= 50),
    Bus2 = request(Bus1, get, <<"ver">>, <<0:(64 * 8)>>),
    ?assertEqual(timeout, notice(Bus2, 200)),
    done(Bus2).

%% `gone`: the card stops answering, every command times out.
gone_card_answers_nothing_test() ->
    Bus = ready(up(#{plan => [{{control, <<"ver">>}, gone}]})),
    Bus1 = request(Bus, get, <<"ver">>, <<0:(64 * 8)>>),
    ?assertMatch({error, {0, _}, []}, run(Bus1, [{read, 0, ?ERX_SDIO_CCCR_IO_READY}])),
    done(Bus1).

%% An event and a data frame from the chip reach their decoders by channel.
event_and_data_frames_test() ->
    Bus = ready(up(#{})),
    ok = erx_bwfm_fake:event(card(Bus), #{type => 16, status => 1, address => <<2, 1, 1, 1, 1, 1>>}),
    ok = erx_bwfm_fake:data(card(Bus), ethernet(60)),
    {[{event, Event}, {data, Data}], Bus1} = frames(Bus),
    ?assertMatch({ok, #{kind := link, status := 1, address := <<2, 1, 1, 1, 1, 1>>}}, erx_bwfm_event:decode(Event)),
    ?assertEqual({ok, ethernet(60)}, erx_bwfm_bcdc:data(Data)),
    done(Bus1).

%% A glom's descriptor and superframe split into their subframes.
glom_splits_into_its_subframes_test() ->
    Bus = ready(up(#{})),
    ok = erx_bwfm_fake:glom(card(Bus), [{event, #{}}, {data, ethernet(40)}]),
    {[{event, _}, {data, Data}], Bus1} = frames(Bus),
    ?assertEqual({ok, ethernet(40)}, erx_bwfm_bcdc:data(Data)),
    done(Bus1).

%% The host sends as many data frames as the window allows, each taken; a window of 0
%% stalls it, and the next grant opens it again.
window_is_honoured_and_can_stall_test() ->
    Bus = ready(up(#{window => 5})),
    {{reply, {ok, _}}, Bus1} = control(Bus, get, <<"ver">>, <<0:(64 * 8)>>),
    Credit = erx_bwfm_sdpcm:credit(maps:get(window, Bus1)),
    Bus2 = lists:foldl(fun(N, B) -> send(B, data, <<(erx_bwfm_bcdc:data_header(0))/binary, (ethernet(N))/binary>>) end,
                       Bus1, lists:seq(20, 19 + Credit)),
    ?assertEqual([ethernet(N) || N <- lists:seq(20, 19 + Credit)], erx_bwfm_fake:sent(card(Bus2))),
    ?assertEqual([], bad(Bus2)),
    ok = erx_bwfm_fake:configure(card(Bus2), window, 0),
    {[empty], Bus3} = frames(Bus2),
    ?assertEqual(no_credit, erx_bwfm_sdpcm:encode(data, <<0:32>>, maps:get(window, Bus3))),
    ok = erx_bwfm_fake:configure(card(Bus3), window, 2),
    {[empty], Bus4} = frames(Bus3),
    ?assertEqual(2, erx_bwfm_sdpcm:credit(maps:get(window, Bus4))),
    done(Bus4).

%% A frame the test built malformed is dropped by the SDPCM core for its checksum, and
%% its unread rest, left at the head, is read and dropped as the next header.
malformed_frame_is_dropped_test() ->
    Bus = ready(up(#{})),
    ok = erx_bwfm_fake:raw(card(Bus), <<16:16/little, 0:16, 0, 0, 0, 12, 0, 0, 0:16, 16#FFFFFFFF:32>>),
    {[{drop, sdpcm_checksum}, {drop, sdpcm_checksum}], Bus1} = frames(Bus),
    done(Bus1).

%% A frame out of sequence or past the window is refused by the fake and logged.
the_fake_refuses_a_frame_past_its_window_test() ->
    Bus = ready(up(#{window => 1})),
    {{reply, {ok, _}}, Bus1} = control(Bus, get, <<"ver">>, <<0:(64 * 8)>>),
    Frame = fun(Seq) -> <<16:16/little, (bnot 16 band 16#FFFF):16/little, Seq, 2, 0, 12, 0, 0, 0:16,
                          (erx_bwfm_bcdc:data_header(0))/binary>> end,
    {ok, _} = run(Bus1, [{write, 2, 0, Frame(0), incr}, {write, 2, 0, Frame(1), incr}, {write, 2, 0, Frame(5), incr}]),
    ?assertMatch([{bad, {credit, 1, 1}}, {bad, {sequence, 5, 1}}], bad(Bus1)),
    done(Bus1).

%%% The air

%% A join's end is played as the mask the host set asks: under a mask of auth and
%% set_ssid alone, those two of the firmware's events, in order, from the BSS.
the_air_plays_only_what_the_mask_asks_for_test() ->
    Bus = masked(up(#{}), [?ERX_BWFM_EVENT_AUTH, ?ERX_BWFM_EVENT_SET_SSID]),
    {Events, Bus1} = join(Bus, ?AP),
    ?assertEqual([{auth, 0, 0, ?AP}, {set_ssid, 0, 0, ?AP}], Events),
    done(Bus1).

%% A BSS that refuses authentication: the auth fails and a set_ssid of status 1 ends the
%% join, both from no address, and nothing joins.
a_refused_authentication_ends_the_join_test() ->
    Bus = masked(up(#{}), ?KINDS),
    ok = erx_bwfm_fake:configure(card(Bus), refuse, [?AP]),
    {Events, Bus1} = join(Bus, ?AP),
    ?assertEqual([{auth, 1, 0, <<0:48>>}, {set_ssid, 1, 0, <<0:48>>}], Events),
    done(Bus1).

%% The station's own disassociation of the BSS it joined: the answer, then `disassoc` of
%% reason 8 and the link's loss, from the BSS.
the_stations_disassociation_ends_the_link_test() ->
    Bus = masked(up(#{}), ?KINDS),
    {Joined, Bus1} = join(Bus, ?AP),
    ?assertEqual([auth, assoc, link, set_ssid], [Kind || {Kind, 0, 0, ?AP} <- Joined]),
    #{control := Control} = Bus1,
    {ok, Request, Next} = erx_bwfm_bcdc:request(set, ?ERX_BWFM_COMMAND_DISASSOC, <<8:32/little, ?AP/binary>>,
                                                disassoc, Control),
    {Events, Bus2} = played(send(Bus1#{control := Next}, control, Request)),
    ?assertEqual([{disassoc, 0, 8, ?AP}, {link, 0, 0, ?AP}], Events),
    done(Bus2).

%% A firmware of `join` `held`: confirm/1 with nothing held is refused, the join is
%% answered and nothing more, held/1 names its BSS, and confirm/1 plays its end.
a_held_join_ends_when_confirmed_test() ->
    Bus = masked(up(#{join => held}), [?ERX_BWFM_EVENT_AUTH, ?ERX_BWFM_EVENT_SET_SSID]),
    ?assertError({badmatch, {error, nothing_held}}, erx_bwfm_fake:confirm(card(Bus))),
    {Answered, Bus1} = join(Bus, ?AP),
    ?assertEqual([], Answered),
    ?assertEqual(?AP, erx_bwfm_fake:held(card(Bus1))),
    ok = erx_bwfm_fake:confirm(card(Bus1)),
    ok = notice(Bus1),
    {Frames, Bus2} = frames(Bus1),
    ?assertEqual([{auth, 0, 0, ?AP}, {set_ssid, 0, 0, ?AP}], events(Frames)),
    done(Bus2).

%% The firmware's ready taken and its event mask set to Kinds' bits, as `event_msgs`:
%% bit Kind rem 8 of byte Kind div 8.
masked(Bus, Kinds) ->
    Mask = << <<(lists:sum([1 bsl (Kind rem 8) || Kind <- Kinds, Kind div 8 =:= Byte]))>>
              || Byte <- lists:seq(0, 23) >>,
    {{reply, {ok, _}}, Next} = control(ready(Bus), set, <<"event_msgs">>, Mask),
    Next.

%% A join of Bssid, the BSSID at offset 56 of `join`'s value, and the events that end it.
join(Bus, Bssid) ->
    played(request(Bus, set, <<"join">>, <<0:(56 * 8), Bssid/binary, 0:16>>)).

%% A request's reply, then the events the air played after it, each as its kind, status,
%% reason and address.
played(Sent) ->
    ok = notice(Sent),
    {[{control, Reply} | Played], #{control := Control} = Read} = frames(Sent),
    {{reply, {ok, _}}, Answered} = erx_bwfm_bcdc:reply(Reply, Control),
    {events(Played), Read#{control := Answered}}.

%% Frames that must all be events that decode, each as its kind, status, reason and
%% address.
events(Frames) ->
    lists:map(fun({event, Event}) ->
                      {ok, #{kind := Kind, status := Status, reason := Reason, address := Address}} =
                          erx_bwfm_event:decode(Event),
                      {Kind, Status, Reason, Address}
              end, Frames).

%%% The bus, in the order the chip process takes it

%% The bring-up through a fresh fake, the host attached to this process.
up(Options) ->
    _ = [done(#{host => Left}) || Left <- [whereis(erx_sdio_host)], is_pid(Left)],
    Card = erx_sdio_standin:card(erx_bwfm_fake:model(Options)),
    {ok, Host} = erx_sdio_host:start_link(Card),
    unlink(Host),
    {ok, #{ref := Ref}} = erx_sdio_host:attach(Host, self(), ?CALL_MS),
    {{up, _Chip}, _Now, _Lists} = erx_bwfm_tests:boot(Host, Ref, erx_bwfm_tests:files(1000)),
    #{card => Card, host => Host, ref => Ref, window => erx_bwfm_sdpcm:new(), control => erx_bwfm_bcdc:new()}.

%% The firmware's ready taken: its notice, the status cleared, the interrupt rearmed.
ready(Bus) ->
    ok = rearm(Bus),
    ok = notice(Bus),
    ok = clear(Bus, ?ERX_BWFM_INT_HOST_MAILBOX),
    ok = rearm(Bus),
    Bus.

done(#{host := Host}) ->
    MRef = monitor(process, Host),
    exit(Host, kill),
    receive {'DOWN', MRef, process, Host, _} -> ok end.

card(#{card := Card}) -> Card.

run(#{host := Host, ref := Ref}, Steps) ->
    erx_sdio_host:run(Host, Ref, Steps, ?CALL_MS).

rearm(Bus) ->
    {ok, [ok]} = run(Bus, [rearm]),
    ok.

notice(Bus) -> notice(Bus, 5000).

notice(#{ref := Ref}, Ms) ->
    receive {erx_sdio, Ref, interrupt} -> ok after Ms -> timeout end.

%% An SDIO core register through function 1's window, which the boot left elsewhere.
core(Bus, Offset) ->
    {ok, Results} = run(Bus, window() ++ [{read, 1, at(Offset), 4, incr}]),
    <<Word:32/little>> = lists:last(Results),
    Word.

clear(Bus, Bits) ->
    {ok, _} = run(Bus, window() ++ [{write, 1, at(?ERX_BWFM_SDIO_INT_STATUS), <<Bits:32/little>>, incr}]),
    ok.

window() ->
    [{write, 1, ?ERX_BWFM_F1_WINDOW_LOW, (?SDIO bsr 8) band 16#80},
     {write, 1, ?ERX_BWFM_F1_WINDOW_MID, (?SDIO bsr 16) band 16#FF},
     {write, 1, ?ERX_BWFM_F1_WINDOW_HIGH, (?SDIO bsr 24) band 16#FF}].

at(Offset) -> ((?SDIO + Offset) band ?ERX_BWFM_WINDOW_OFFSET_MASK) bor ?ERX_BWFM_WINDOW_ACCESS_4B.

%% A frame on Channel through the window.
send(#{window := Window} = Bus, Channel, Payload) ->
    {ok, Frame, Next} = erx_bwfm_sdpcm:encode(Channel, Payload, Window),
    {ok, [ok]} = run(Bus, [{write, 2, 0, Frame, incr}]),
    Bus#{window := Next}.

request(#{control := Control} = Bus, Kind, Name, Buffer) ->
    Command = case Kind of get -> ?ERX_BWFM_COMMAND_GET_VAR; set -> ?ERX_BWFM_COMMAND_SET_VAR end,
    {ok, Request, Next} = erx_bwfm_bcdc:request(Kind, Command, <<Name/binary, 0, Buffer/binary>>, Name, Control),
    send(Bus#{control := Next}, control, Request).

%% A request and the last answer the control core takes from the frames that follow.
control(Bus, Kind, Name, Buffer) ->
    {Answers, Next} = control_all(Bus, Kind, Name, Buffer),
    {lists:last(Answers), Next}.

control_all(Bus, Kind, Name, Buffer) ->
    Sent = request(Bus, Kind, Name, Buffer),
    ok = notice(Sent),
    {Frames, Read} = frames(Sent),
    lists:mapfoldl(fun({control, Bytes}, #{control := C} = B) ->
                           {Answer, Next} = erx_bwfm_bcdc:reply(Bytes, C),
                           {Answer, B#{control := Next}}
                   end, Read, Frames).

%% Function 2's frames, each read header first until the chip has none, then the status
%% cleared and the interrupt rearmed: each accepted frame, glom subframes in its place, or
%% its drop.
frames(Bus) ->
    {Frames, Read} = frames(Bus, []),
    ok = clear(Read, ?ERX_BWFM_INT_FRAME),
    ok = rearm(Read),
    {Frames, Read}.

frames(#{window := Window} = Bus, Acc) ->
    {ok, [Header]} = run(Bus, [{read, 2, 0, ?HEADERS, incr}]),
    case erx_bwfm_sdpcm:header(Header) of
        none -> {lists:reverse(Acc), Bus};
        {drop, _} = Drop -> frames(Bus, [Drop | Acc]);
        {ok, More} ->
            case erx_bwfm_sdpcm:frame(<<Header/binary, (rest(Bus, More))/binary>>, Window) of
                {{ok, Frame, 0}, Next} -> frames(Bus#{window := Next}, [Frame | Acc]);
                {{glom, Lengths}, Next} ->
                    {{ok, Subframes, 0}, Glommed} = erx_bwfm_sdpcm:glom(Lengths, rest(Bus, lists:sum(Lengths)), Next),
                    frames(Bus#{window := Glommed}, lists:reverse([F || {ok, F} <- Subframes]) ++ Acc);
                {Drop, Next} -> frames(Bus#{window := Next}, [Drop | Acc])
            end
    end.

rest(_Bus, 0) -> <<>>;
rest(Bus, Length) ->
    {ok, [Bytes]} = run(Bus, [{read, 2, 0, Length, incr}]),
    Bytes.

bad(#{card := Card}) ->
    [Entry || {bad, _} = Entry <- erx_bwfm_fake:log(Card)].

ethernet(Length) ->
    <<1:48, 2:48, 16#0800:16, << <<(N rem 256)>> || N <- lists:seq(1, Length - 14) >>/binary>>.
