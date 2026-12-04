%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% Host tests of erx_bwfm_bus, the bus and control of a running firmware as a pure core
%% (docs/design-wifi.md, "The bus" and "Control"), driven by a model chip that answers the
%% reads the core asks for: function 2 is a queue of frames, a read taking the head whole
%% (zeros past its end) or its first bytes; the interrupt status and the mailbox's data
%% word; each frame carrying the grant, the largest sequence number the chip takes.
%%
%% Every sequence of four inputs, and random longer ones, keep the core's invariants:
%%
%% * a read is the last action of a list, and so is the end;
%% * each pass ends with exactly one trigger, `rearm` or `more`, and reads at most 32 frames;
%% * one request in flight: a second is answered `busy`, and no control frame is written
%%   while an earlier one waits for its reply;
%% * every control frame written is inside the window the chip granted last;
%% * a deadline ends the process only for the request in flight.

-module(erx_bwfm_bus_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(SDIO, 16#18002000).
-define(LIST, ?ERX_BWFM_LIST_FRAMES).
%% The chip's grant before any window event: 255 closes the window once the first request,
%% which the host's own start lets go, has gone.
-define(GRANT, 255).

-define(INPUTS, [notice, request, deadline, stale_deadline, reply, stale_reply, event, data, glom, bad, closed,
                 open, mailbox, ahead, refused]).

%% The model chip and what the test saw of the core.
-record(chip, {
    rx = [] :: [{binary(), byte() | none}],  % frames queued, each with its grant
    partial = false :: boolean(),            % the head was read in part
    status = 0 :: non_neg_integer(),
    word = 0 :: non_neg_integer(),
    grant = ?GRANT :: byte(),                % what the chip's next frames grant
    granted = 0 :: byte(),                   % the grant of the last frame the core read whole
    writes = [] :: [{byte(), non_neg_integer()}],  % the control frames written: sequence, id
    asked = 0 :: non_neg_integer(),          % the requests the core took
    inflight = none :: none | held | sent,   % the request in flight, and whether its frame went
    frames = 0 :: non_neg_integer(),         % frames the pass started to read
    reads = [] :: [non_neg_integer()],       % function 2's read lengths, oldest first
    logged = 0 :: non_neg_integer(),         % the version actions
    triggers = 0 :: non_neg_integer(),       % rearm and more in the pass
    stopped = none :: none | term()
}).

%%% The invariants, exhaustively and at random

every_sequence_of_four_inputs_keeps_the_invariants_test_() ->
    {timeout, 300, fun() ->
        Runs = [run(Inputs) || Inputs <- sequences(4)],
        ?assertEqual(round(math:pow(length(?INPUTS), 4)), length(Runs))
    end}.

random_sequences_keep_the_invariants_test_() ->
    {timeout, 120, fun() ->
        _ = rand:seed(exsss, {7, 11, 13}),
        Inputs = list_to_tuple(?INPUTS),
        [run([element(rand:uniform(tuple_size(Inputs)), Inputs) || _ <- lists:seq(1, 16)])
         || _ <- lists:seq(1, 3000)]
    end}.

%%% Cases

%% The first request goes on the host's own start; the reply closes the window, so the
%% second is held, with its deadline armed, until a frame opens the window.
no_credit_holds_a_request_until_the_window_opens_test() ->
    {Bus, Chip} = run([request, reply, notice]),
    ?assertMatch([_], Chip#chip.writes),
    {Held, Holding} = erx_bwfm_bus:next({request, get, v, <<0:32>>}, Bus),
    ?assertEqual([{deadline, 2}], Held),
    Asking = {Holding, Chip#chip{asked = 2, inflight = held}},
    {_, Waiting} = run([notice, notice], Asking),
    ?assertMatch([_], Waiting#chip.writes),
    {_, Opened} = run([open, notice], Asking),
    ?assertMatch([_, _], Opened#chip.writes).

%% A flood is read 32 frames a pass: `more` until the queue is empty, then the rearm.
a_flood_is_read_32_frames_a_pass_test() ->
    {Bus, Chip} = run([]),
    Flooded = lists:foldl(fun(_, C) -> queue(event, C) end, Chip, lists:seq(1, 70)),
    {Bus1, C1} = pass(erx_bwfm_bus:next(notice, Bus), Flooded#chip{frames = 0, triggers = 0}),
    {Bus2, C2} = pass(erx_bwfm_bus:next(notice, Bus1), C1#chip{frames = 0, triggers = 0}),
    {Bus3, C3} = pass(erx_bwfm_bus:next(notice, Bus2), C2#chip{frames = 0, triggers = 0}),
    ?assertEqual([?LIST, ?LIST, 70 - 2 * ?LIST], [C1#chip.frames, C2#chip.frames, C3#chip.frames]),
    ?assertEqual(#{unexpected_event => 70}, erx_bwfm_bus:counts(Bus3)).

%% A second request while one is in flight is answered busy and changes nothing.
a_second_request_is_answered_busy_test() ->
    {Bus, _} = run([request]),
    ?assertEqual({[{reply, w, busy}], Bus}, erx_bwfm_bus:next({request, set, w, <<>>}, Bus)).

%% The deadline of the request in flight ends the process; one whose request was answered
%% is ignored.
deadline_ends_only_the_request_in_flight_test() ->
    {Bus, _} = run([request]),
    ?assertEqual({[{stop, {control_timeout, v}}], Bus}, erx_bwfm_bus:next({deadline, 1}, Bus)),
    {Answered, _} = run([request, reply, notice]),
    ?assertEqual({[], Answered}, erx_bwfm_bus:next({deadline, 1}, Answered)).

%% An earlier request's deadline, whose timer was not cancelled, is ignored while a
%% later request is in flight.
an_earlier_deadline_is_ignored_test() ->
    {Bus, _} = run([request, reply, notice, request]),
    ?assertEqual({[], Bus}, erx_bwfm_bus:next({deadline, 1}, Bus)),
    ?assertMatch({[{stop, {control_timeout, v}}], _}, erx_bwfm_bus:next({deadline, 2}, Bus)).

%% A frame refused after its header ends the read-ahead the frame before it gave: the
%% next read is a header.
a_refused_frame_ends_the_read_ahead_test() ->
    {Bus, Chip} = run([]),
    Event = frame(?ERX_BWFM_CHANNEL_EVENT, erx_bwfm_fake:event_frame(#{}), 0, 0),
    Queued = Chip#chip{rx = [{frame(?ERX_BWFM_CHANNEL_DATA, data(), 3, 0), 0}, {refused(48, 0), none}, {Event, 0}]},
    {Read, Done} = input(notice, Bus, Queued),
    ?assertMatch([12, _, 48, 12 | _], Done#chip.reads),
    ?assertEqual(#{port_closed => 1, {sdpcm, data_offset} => 1, unexpected_event => 1}, erx_bwfm_bus:counts(Read)).

%% A firmware of another protocol version is logged once and counted at each ready bit.
a_version_mismatch_is_logged_once_and_counted_each_time_test() ->
    Word = ?ERX_BWFM_TO_HOST_FIRMWARE_READY bor ((?ERX_BWFM_SDPCM_VERSION - 1) bsl ?ERX_BWFM_SDPCM_VERSION_SHIFT),
    {Bus, Chip} = run([]),
    {Bus1, C1} = input(notice, Bus, Chip#chip{status = ?ERX_BWFM_INT_HOST_MAILBOX, word = Word}),
    {Bus2, C2} = input(notice, Bus1, C1#chip{status = ?ERX_BWFM_INT_HOST_MAILBOX, word = Word}),
    ?assertEqual(1, C2#chip.logged),
    ?assertEqual(#{ready => 2, version_mismatch => 2}, erx_bwfm_bus:counts(Bus2)).

%% A read answered in another shape ends the process.
a_malformed_answer_ends_the_process_test() ->
    {Bus, _} = run([]),
    {_, Reading} = erx_bwfm_bus:next(notice, Bus),
    ?assertMatch({[{stop, {bus, malformed}}], _}, erx_bwfm_bus:next({ran, [<<0:16>>]}, Reading)).

%%% The driver

sequences(0) -> [[]];
sequences(N) -> [[Input | Rest] || Input <- ?INPUTS, Rest <- sequences(N - 1)].

%% Inputs run from a started bus; the bus and the model chip after them.
run(Inputs) ->
    {Arm, Bus} = erx_bwfm_bus:start(?SDIO),
    ?assertMatch([{write, [_, _, _, rearm]}], Arm),
    run(Inputs, {Bus, #chip{}}).

run(Inputs, Start) ->
    lists:foldl(fun(_Input, {_Bus, #chip{stopped = Why}} = Stopped) when Why =/= none -> Stopped;
                   (Input, {Bus, Chip}) -> input(Input, Bus, Chip)
                end, Start, Inputs).

input(notice, Bus, Chip) ->
    pass(erx_bwfm_bus:next(notice, Bus), Chip#chip{frames = 0, triggers = 0});
input(request, Bus, #chip{inflight = none, asked = Asked} = Chip) ->
    {[{deadline, Tag} | Actions], Next} = erx_bwfm_bus:next({request, get, v, <<0:32>>}, Bus),
    ?assertEqual(Asked + 1, Tag),
    ?assertEqual([], [A || A <- Actions, not is_tuple(A) orelse element(1, A) =/= write]),
    {Next, apply_all(Actions, Chip#chip{asked = Tag, inflight = held})};
input(request, Bus, Chip) ->
    ?assertEqual({[{reply, v, busy}], Bus}, erx_bwfm_bus:next({request, get, v, <<0:32>>}, Bus)),
    {Bus, Chip};
input(deadline, Bus, #chip{asked = 0} = Chip) ->
    {Bus, Chip};
input(deadline, Bus, #chip{inflight = none, asked = Asked} = Chip) ->
    ?assertEqual({[], Bus}, erx_bwfm_bus:next({deadline, Asked}, Bus)),
    {Bus, Chip};
input(deadline, Bus, #chip{asked = Asked} = Chip) ->
    ?assertEqual({[{stop, {control_timeout, v}}], Bus}, erx_bwfm_bus:next({deadline, Asked}, Bus)),
    {Bus, Chip#chip{stopped = {control_timeout, v}}};
input(stale_deadline, Bus, #chip{asked = Asked} = Chip) when Asked >= 2 ->
    ?assertEqual({[], Bus}, erx_bwfm_bus:next({deadline, Asked - 1}, Bus)),
    {Bus, Chip};
input(stale_deadline, Bus, Chip) ->
    {Bus, Chip};
input(mailbox, Bus, #chip{status = Status} = Chip) ->
    Word = ?ERX_BWFM_TO_HOST_FIRMWARE_READY bor (?ERX_BWFM_SDPCM_VERSION bsl ?ERX_BWFM_SDPCM_VERSION_SHIFT),
    {Bus, Chip#chip{status = Status bor ?ERX_BWFM_INT_HOST_MAILBOX, word = Word}};
input(closed, Bus, Chip) ->
    {Bus, queue(empty, Chip#chip{grant = next_sequence(Chip)})};
input(open, Bus, Chip) ->
    {Bus, queue(empty, Chip#chip{grant = (next_sequence(Chip) + 8) band 16#FF})};
input(Frame, Bus, Chip) ->
    {Bus, queue(Frame, Chip)}.

%% A pass carried to its end: each list checked, its reads answered by the chip.
pass({Actions, Bus}, Chip) ->
    {Reads, Others} = lists:partition(fun({read, _}) -> true; (_) -> false end, Actions),
    ?assert(Reads =:= [] orelse lists:last(Actions) =:= hd(Reads)),
    ?assert(length(Reads) =< 1),
    ?assertNot(Actions =/= [] andalso lists:keymember(stop, 1, lists:droplast(Actions))),
    Applied = apply_all(Others, Chip),
    case {Reads, Applied} of
        {_, #chip{stopped = Why}} when Why =/= none ->
            {Bus, Applied};
        {[{read, Steps}], _} ->
            {Answers, Read} = answer(Steps, Applied),
            pass(erx_bwfm_bus:next({ran, Answers}, Bus), Read);
        {[], #chip{triggers = Triggers, frames = Frames}} ->
            ?assertEqual(1, Triggers),
            ?assert(Frames =< ?LIST),
            {Bus, Applied}
    end.

apply_all(Actions, Chip) ->
    lists:foldl(fun apply_one/2, Chip, Actions).

apply_one({stop, Why}, Chip) ->
    Chip#chip{stopped = Why};
apply_one(Trigger, #chip{triggers = Triggers} = Chip) when Trigger =:= rearm; Trigger =:= more ->
    Chip#chip{triggers = Triggers + 1};
apply_one({reply, v, Answer}, #chip{inflight = Inflight} = Chip) ->
    ?assertNotEqual(none, Inflight),
    ?assertNotEqual(busy, Answer),
    Chip#chip{inflight = none};
apply_one({version, _}, #chip{logged = Logged} = Chip) ->
    Chip#chip{logged = Logged + 1};
apply_one({write, Steps}, Chip) ->
    lists:foldl(fun written/2, Chip, Steps).

%% A control frame written: the one in flight, not sent before, inside the chip's grant.
written({write, 2, 0, <<_:4/binary, Seq, _:7/binary, _:8/binary, Flags:32/little, _/binary>>, incr},
        #chip{inflight = Inflight, granted = Granted, writes = Writes} = Chip) ->
    ?assertEqual(held, Inflight),
    Open = (Granted - Seq) band 16#FF,
    ?assert(Open >= 1 andalso Open =< 127),
    Chip#chip{inflight = sent, writes = Writes ++ [{Seq, Flags bsr 16}]};
written(_Step, Chip) ->
    Chip.

%% The chip's answers to one list.
answer([{read, 1, _, 4, incr}], #chip{status = Status} = Chip) ->
    {[<<Status:32/little>>], Chip#chip{status = 0}};
answer(Steps, Chip) ->
    lists:mapfoldl(fun step/2, Chip, Steps).

step({read, 1, _, 4, incr}, #chip{word = Word} = Chip) ->
    {<<Word:32/little>>, Chip#chip{word = 0}};
step({read, 2, 0, Length, incr}, Chip) ->
    f2_read(Length, Chip);
step(_Write, Chip) ->
    {ok, Chip}.

%% Function 2's read: the head whole and zeros past it, or its first Length bytes; a frame
%% read whole moves the grant the core holds.
f2_read(Length, #chip{reads = Reads} = Chip) ->
    read(Length, Chip#chip{reads = Reads ++ [Length]}).

read(Length, #chip{rx = []} = Chip) ->
    {<<0:(Length * 8)>>, Chip};
read(Length, #chip{rx = [{Head, Grant} | Rest], partial = Partial, frames = Frames} = Chip) ->
    Started = Chip#chip{frames = Frames + case Partial of true -> 0; false -> 1 end},
    case Length >= byte_size(Head) of
        true ->
            Granted = case Grant of none -> Chip#chip.granted; _ -> Grant end,
            {<<Head/binary, 0:((Length - byte_size(Head)) * 8)>>,
             Started#chip{rx = Rest, partial = false, granted = Granted}};
        false ->
            <<Read:Length/binary, Left/binary>> = Head,
            {Read, Started#chip{rx = [{Left, Grant} | Rest], partial = true}}
    end.

%%% The chip's frames

queue(Kind, #chip{rx = Rx, grant = Grant} = Chip) ->
    Chip#chip{rx = Rx ++ frames(Kind, Grant, Chip), status = Chip#chip.status bor ?ERX_BWFM_INT_FRAME}.

frames(empty, Grant, _Chip) ->
    [{frame(?ERX_BWFM_CHANNEL_CONTROL, <<>>, 0, Grant), Grant}];
frames(reply, Grant, Chip) ->
    [{frame(?ERX_BWFM_CHANNEL_CONTROL, reply(last_id(Chip)), 0, Grant), Grant}];
frames(stale_reply, Grant, Chip) ->
    [{frame(?ERX_BWFM_CHANNEL_CONTROL, reply(last_id(Chip) + 1), 0, Grant), Grant}];
frames(event, Grant, _Chip) ->
    [{frame(?ERX_BWFM_CHANNEL_EVENT, erx_bwfm_fake:event_frame(#{}), 0, Grant), Grant}];
frames(data, Grant, _Chip) ->
    [{frame(?ERX_BWFM_CHANNEL_DATA, data(), 0, Grant), Grant}];
frames(bad, _Grant, _Chip) ->
    [{<<24:16/little, 0:16, 0:64>>, none}];
frames(ahead, Grant, _Chip) ->
    %% The second frame's 48 bytes in the first's read-ahead, three 16-byte units.
    Second = frame(?ERX_BWFM_CHANNEL_DATA, <<(data())/binary, 0:((48 - 12 - byte_size(data())) * 8)>>, 0, Grant),
    [{frame(?ERX_BWFM_CHANNEL_DATA, data(), 3, Grant), Grant}, {Second, Grant}];
frames(refused, Grant, _Chip) ->
    [{refused(16, (Grant + 64) band 16#FF), none}];
frames(glom, Grant, _Chip) ->
    %% The subframes' grants are not the window's: only the superframe's moves it.
    Other = (Grant + 100) band 16#FF,
    Subframes = [frame(?ERX_BWFM_CHANNEL_EVENT, erx_bwfm_fake:event_frame(#{}), 0, Other),
                 frame(?ERX_BWFM_CHANNEL_DATA, data(), 0, Other)],
    [First | Rest] = [byte_size(S) || S <- Subframes],
    Lengths = [12 + First | Rest],
    Descriptor = frame(?ERX_BWFM_CHANNEL_GLOM bor 16#80, << <<L:16/little>> || L <- Lengths >>, 0, Grant),
    Super = header(?ERX_BWFM_CHANNEL_GLOM, lists:sum(Lengths), 0, Grant),
    [{iolist_to_binary([Descriptor, Super | Subframes]), Grant}].

frame(Channel, Payload, Next, Grant) ->
    <<(header(Channel, 12 + byte_size(Payload), Next, Grant))/binary, Payload/binary>>.

%% The hardware and software headers: the length and its complement, the channel, the
%% next frame's length in 16-byte units, the data right after, and the grant.
header(Channel, Length, Next, Grant) ->
    <<Length:16/little, (bnot Length band 16#FFFF):16/little, 0, Channel, Next, 12, 0, Grant, 0:16>>.

%% A data frame of Length bytes that passes its header's check and is refused for its data
%% offset, past the frame; its grant must not move the window.
refused(Length, Grant) ->
    <<Length:16/little, (bnot Length band 16#FFFF):16/little, 0, ?ERX_BWFM_CHANNEL_DATA, 0, 255, 0, Grant, 0:16,
      0:((Length - 12) * 8)>>.

%% A control reply to the request of Id, its body within what the request allows.
reply(Id) ->
    Header = erx_abi_layout:encode(bwfm_bcdc_control,
                                   #{command => ?ERX_BWFM_COMMAND_GET_VAR, length => 4,
                                     flags => #{error => 0, set => 0, interface => 0,
                                                id => Id band ?ERX_BWFM_BCDC_CONTROL_FLAGS_ID_MAX},
                                     status => 0}),
    <<Header/binary, "v7", 0, 0>>.

data() ->
    <<(erx_bwfm_bcdc:data_header(0))/binary, 16#ff:48, 2, 0, 0, 0, 0, 1, 16#08, 0>>.

last_id(#chip{writes = []}) -> 0;
last_id(#chip{writes = Writes}) -> element(2, lists:last(Writes)).

%% The sequence number of the host's next frame: 255 first, one more each frame written.
next_sequence(#chip{writes = Writes}) ->
    (16#FF + length(Writes)) band 16#FF.
