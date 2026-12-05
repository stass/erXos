%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% Host tests of erx_bwfm_bus, the bus and control of a running firmware as a pure core
%% (docs/design-wifi.md, "The bus" and "Control"), driven by a model chip that answers the
%% reads the core asks for: function 2 is a queue of frames, a read taking the head whole
%% (zeros past its end) or its first bytes; the interrupt status and the mailbox's data
%% word; each frame carrying the grant, the largest sequence number the chip takes. The
%% frames are erx_bwfm_fake's, built byte by byte.
%%
%% Every sequence of four inputs, and random longer ones, keep the core's invariants:
%%
%% * each pass ends with exactly one trigger, `rearm` or `more`, and reads fewer than twice
%%   32 frames, a glom's subframes each a frame, `more` once it has read 32;
%% * requests queue in order; one is on the wire at a time, its
%%   deadline armed as it goes, and no control frame is written while an earlier one waits
%%   for its reply;
%% * a reply is delivered only for a request whose frame was sent;
%% * every control frame written is inside the window the chip granted last;
%% * a deadline ends the process only for the request in flight.
%%
%% That a read is last and an end alone is the shape of next/3's answer. The model's time is
%% the chip's `now`, 0 but where a case sets it.

-module(erx_bwfm_bus_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(SDIO, 16#18002000).
-define(LIST, ?ERX_BWFM_LIST_FRAMES).
%% The chip's grant before any window event: 255 closes the window once the first request,
%% which the host's own start lets go, has gone.
-define(GRANT, 255).

-define(INPUTS, [notice, request, deadline, stale_deadline, reply, stale_reply, event, data, glom, bad, closed,
                 open, mailbox, ahead, refused, transmit]).

%% The model chip and what the test saw of the core.
-record(chip, {
    rx = [] :: [{binary(), byte() | none, pos_integer()}],  % frames queued, each with its grant and its frames
    partial = false :: boolean(),            % the head was read in part
    status = 0 :: non_neg_integer(),
    word = 0 :: non_neg_integer(),
    grant = ?GRANT :: byte(),                % what the chip's next frames grant
    granted = 0 :: byte(),                   % the grant of the last frame the core read whole
    writes = [] :: [{byte(), non_neg_integer()}],  % the control frames written: sequence, id
    handed = [] :: [data | control],         % frames and requests handed to the core, not yet written, oldest first
    data_writes = 0 :: non_neg_integer(),    % data frames written
    order = [] :: [data | control],          % the channel of each frame written, oldest first
    taken = [] :: [term()],                  % the events, EAPOL, data and sent effects, in order
    asked = 0 :: non_neg_integer(),          % the requests put in flight
    made = 0 :: non_neg_integer(),           % the requests made and not answered
    inflight = none :: none | held | sent,   % the request in flight, and whether its frame went
    replies = [] :: [atom()],                % the requests answered, by their name
    events = 0 :: non_neg_integer(),         % the events delivered
    frames = 0 :: non_neg_integer(),         % frames the pass started to read
    reads = [] :: [non_neg_integer()],       % function 2's read lengths, oldest first
    logged = 0 :: non_neg_integer(),         % the version effects
    triggers = 0 :: non_neg_integer(),       % rearm and more in the pass
    stopped = none :: none | term(),
    now = 0 :: integer()                     % the time each input is handed over at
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
    {Held, done, Holding} = next({request, get, v, <<0:32>>}, Bus),
    ?assertEqual([{deadline, 2}], Held),
    Asking = {Holding, Chip#chip{asked = 2, made = 1, inflight = held, handed = [control]}},
    {_, Waiting} = run([notice, notice], Asking),
    ?assertMatch([_], Waiting#chip.writes),
    {_, Opened} = run([open, notice], Asking),
    ?assertMatch([_, _], Opened#chip.writes).

%% A flood is read 32 frames a pass: `more` until the queue is empty, then the rearm;
%% each event is delivered once and none is dropped.
a_flood_is_read_32_frames_a_pass_test() ->
    {Bus, Chip} = run([]),
    Flooded = lists:foldl(fun(_, C) -> queue(event, C) end, Chip, lists:seq(1, 70)),
    {Bus1, C1} = pass(next(notice, Bus), Flooded#chip{frames = 0, triggers = 0}),
    {Bus2, C2} = pass(next(notice, Bus1), C1#chip{frames = 0, triggers = 0}),
    {Bus3, C3} = pass(next(notice, Bus2), C2#chip{frames = 0, triggers = 0}),
    ?assertEqual([?LIST, ?LIST, 70 - 2 * ?LIST], [C1#chip.frames, C2#chip.frames, C3#chip.frames]),
    ?assertEqual(70, C3#chip.events),
    ?assertEqual([], erx_wifi_counts:to_list(erx_bwfm_bus:counts(Bus3))).

%% A request made while one is in flight waits, and goes, with its deadline, once the
%% first is answered; the replies come in the order of the requests.
requests_wait_in_order_test() ->
    {Bus, Chip} = run([{request, a}, {request, b}, {request, c}, open]),
    ?assertEqual({1, 3}, {Chip#chip.asked, Chip#chip.made}),
    {_, Answered} = run([reply, notice, reply, notice, reply, notice], {Bus, Chip}),
    ?assertEqual([a, b, c], Answered#chip.replies),
    ?assertEqual([0, 1, 2], [Id || {_Seq, Id} <- Answered#chip.writes]).

%% A request is taken only while no pass is reading: the chip process hands one over only
%% once the core waits for its next input.
a_request_while_a_pass_reads_is_refused_test() ->
    {Bus, _Chip} = run([]),
    {[], {read, _}, Reading} = next(notice, Bus),
    ?assertError(function_clause, next({request, get, v, <<0:32>>}, Reading)).

%% A reply that arrives while the request's frame is still held answers nothing sent: it
%% is dropped as unsolicited, and the request stays in flight.
a_reply_to_a_held_request_is_unsolicited_test() ->
    {Bus, Chip} = run([request, reply, notice, request]),
    ?assertEqual(held, Chip#chip.inflight),
    Held = Chip#chip{rx = [{frame(?ERX_BWFM_CHANNEL_CONTROL, reply(1), 0, ?GRANT), ?GRANT, 1}],
                     status = ?ERX_BWFM_INT_FRAME},
    {Dropped, After} = input(notice, Bus, Held),
    ?assertEqual([{bcdc_unsolicited, 1}], erx_wifi_counts:to_list(erx_bwfm_bus:counts(Dropped))),
    ?assertEqual({held, [v]}, {After#chip.inflight, After#chip.replies}).

%% The deadline of the request in flight ends the process; one whose request was answered
%% is ignored.
deadline_ends_only_the_request_in_flight_test() ->
    {Bus, _} = run([request]),
    ?assertEqual({[], {stop, {control_timeout, v}}, Bus}, next({deadline, 1}, Bus)),
    {Answered, _} = run([request, reply, notice]),
    ?assertEqual({[], done, Answered}, next({deadline, 1}, Answered)).

%% An earlier request's deadline, whose timer was not cancelled, is ignored while a
%% later request is in flight.
an_earlier_deadline_is_ignored_test() ->
    {Bus, _} = run([request, reply, notice, request]),
    ?assertEqual({[], done, Bus}, next({deadline, 1}, Bus)),
    ?assertMatch({[], {stop, {control_timeout, v}}, _}, next({deadline, 2}, Bus)).

%% A frame refused after its header ends the read-ahead the frame before it gave: the
%% next read is a header.
a_refused_frame_ends_the_read_ahead_test() ->
    {Bus, Chip} = run([]),
    Event = frame(?ERX_BWFM_CHANNEL_EVENT, erx_bwfm_fake:event_frame(#{}), 0, 0),
    Queued = Chip#chip{rx = [{frame(?ERX_BWFM_CHANNEL_DATA, data(), 3, 0), 0, 1}, {refused(48, 0), none, 1}, {Event, 0, 1}]},
    {Read, Done} = input(notice, Bus, Queued),
    ?assertMatch([12, _, 48, 12 | _], Done#chip.reads),
    ?assertEqual(1, Done#chip.events),
    ?assertEqual([{sdpcm_data_offset, 1}], erx_wifi_counts:to_list(erx_bwfm_bus:counts(Read))).

%% A firmware of another protocol version is logged once and counted at each ready bit.
a_version_mismatch_is_logged_once_and_counted_each_time_test() ->
    Word = ?ERX_BWFM_TO_HOST_FIRMWARE_READY bor ((?ERX_BWFM_SDPCM_VERSION - 1) bsl ?ERX_BWFM_SDPCM_VERSION_SHIFT),
    {Bus, Chip} = run([]),
    {Bus1, C1} = input(notice, Bus, Chip#chip{status = ?ERX_BWFM_INT_HOST_MAILBOX, word = Word}),
    {Bus2, C2} = input(notice, Bus1, C1#chip{status = ?ERX_BWFM_INT_HOST_MAILBOX, word = Word}),
    ?assertEqual(1, C2#chip.logged),
    ?assertEqual([{ready, 2}, {version_mismatch, 2}], erx_wifi_counts:to_list(erx_bwfm_bus:counts(Bus2))).

%% A read answered in another shape ends the process.
a_malformed_answer_ends_the_process_test() ->
    {Bus, _} = run([]),
    {[], {read, _}, Reading} = next(notice, Bus),
    ?assertMatch({[], {stop, {bus, malformed}}, _}, next({ran, [<<0:16>>]}, Reading)).

%% Each glom subframe counts against the pass's 32 frames: a flood of gloms of two
%% subframes each is read 16 gloms a pass.
a_glom_flood_counts_each_subframe_test() ->
    {Bus, Chip} = run([]),
    Flooded = lists:foldl(fun(_, C) -> queue(glom, C) end, Chip, lists:seq(1, 40)),
    {Bus1, C1} = pass(next(notice, Bus), Flooded#chip{frames = 0, triggers = 0}),
    {_Bus2, C2} = pass(next(notice, Bus1), C1#chip{frames = 0, triggers = 0}),
    ?assertEqual([?LIST, ?LIST], [C1#chip.frames, C2#chip.frames]).

%% A reply read past its request's deadline ends the process as the deadline's timer would,
%% however long the pass that read it took; one read at the deadline is taken.
a_reply_read_past_its_deadline_ends_the_process_test() ->
    {Bus, Chip} = run([request, reply]),
    Late = Chip#chip{now = ?ERX_BWFM_CONTROL_MS + 1, frames = 0, triggers = 0},
    {_, Ended} = pass(erx_bwfm_bus:next(notice, Late#chip.now, Bus), Late),
    ?assertEqual({control_timeout, v}, Ended#chip.stopped),
    OnTime = Chip#chip{now = ?ERX_BWFM_CONTROL_MS, frames = 0, triggers = 0},
    {_, Answered} = pass(erx_bwfm_bus:next(notice, OnTime#chip.now, Bus), OnTime),
    ?assertEqual({none, [v]}, {Answered#chip.stopped, Answered#chip.replies}).

%% The firmware's halt bit in the mailbox's data word ends the process, so the recovery
%% ladder restarts the chip.
a_firmware_halt_ends_the_process_test() ->
    {Bus, Chip} = run([]),
    Halted = Chip#chip{status = ?ERX_BWFM_INT_HOST_MAILBOX, word = ?ERX_BWFM_TO_HOST_FIRMWARE_HALT},
    {_, Ended} = pass(next(notice, Bus), Halted),
    ?assertEqual(firmware_halt, Ended#chip.stopped).

%% An isolated header-first frame with the interrupt status set costs six lists between the
%% domains (docs/design-wifi.md, "Performance"): the status, its clear, the header, the rest of the
%% frame, the empty header that ends the reads, and the rearm.
a_received_frame_costs_six_lists_test() ->
    {Bus, Chip} = run([event]),
    ?assertEqual(6, lists_of(next(notice, Bus), Chip)).

lists_of({Effects, Then, Bus}, Chip) ->
    Own = length([E || E <- Effects, E =:= rearm orelse is_tuple(E) andalso element(1, E) =:= write]),
    case Then of
        {read, Steps} ->
            {Answers, Read} = answer(Steps, apply_all(Effects, Chip)),
            Own + 1 + lists_of(next({ran, Answers}, Bus), Read);
        done ->
            Own
    end.

%% A pass's EAPOL frames are taken in their order among its events, for the station, and
%% its other data frames in one effect at its end, each the Ethernet frame behind its BCDC
%% header and a sub-binary of the frame read, its bytes padded to a word, never a copy.
a_pass_takes_eapol_in_order_and_its_data_in_one_effect_test() ->
    {Bus, Chip} = run([]),
    Data = frame(?ERX_BWFM_CHANNEL_DATA, <<(data())/binary, 0:(200 * 8)>>, 0, 0),
    Frames = [Data, frame(?ERX_BWFM_CHANNEL_EVENT, erx_bwfm_fake:event_frame(#{}), 0, 0),
              frame(?ERX_BWFM_CHANNEL_DATA, eapol(), 0, 0), Data],
    {_, Done} = input(notice, Bus, Chip#chip{rx = [{Frame, 0, 1} || Frame <- Frames]}),
    ?assertMatch([event, {eapol, <<2, 0, 0, 0, 0, 2>>, <<2, 3, 0, 0>>}, {data, [_, _]}], Done#chip.taken),
    [_, _, {data, Forwarded}] = Done#chip.taken,
    ?assertEqual([<<(ethernet())/binary, 0:(200 * 8)>>, <<(ethernet())/binary, 0:(200 * 8)>>], Forwarded),
    Read = (byte_size(Data) + 3) band bnot 3,
    ?assertEqual([Read, Read], [binary:referenced_byte_size(F) || F <- Forwarded]).

%% A frame handed over before a request reaches the chip before the request's frame, both
%% having waited for the window.
a_frame_goes_before_a_later_request_test() ->
    {_, Chip} = run([closed, notice, transmit, request, open, notice]),
    ?assertEqual({[], sent}, {Chip#chip.handed, Chip#chip.inflight}),
    ?assertEqual([data, control], Chip#chip.order).

%% A request put in flight before a frame reaches the chip before the frame, both having
%% waited for the window: a frame never overtakes a request made before it.
a_request_goes_before_a_later_frame_test() ->
    {_, Chip} = run([closed, notice, request, transmit, open, notice]),
    ?assertEqual({[], sent}, {Chip#chip.handed, Chip#chip.inflight}),
    ?assertEqual([control, data], Chip#chip.order).

%% Forgetting a link, as its port closes or it ends, drops its frames still waiting for the
%% window, counted `ether_port_closed`, and returns their credit; the station's still go.
forgetting_a_link_drops_its_waiting_frames_test() ->
    {Bus, Chip} = run([closed, notice]),
    Ref = make_ref(),
    {[], done, Queued} = next({transmit, Ref, [ethernet(), ethernet()]}, Bus),
    {[], done, Both} = next({transmit, {station, make_ref()}, [ethernet()]}, Queued),
    {[{sent, Ref, 2}], done, Forgot} = next({forget, Ref}, Both),
    ?assertEqual(2, erx_wifi_counts:count(ether_port_closed, erx_bwfm_bus:counts(Forgot))),
    ?assertEqual({[], done, Forgot}, next({forget, Ref}, Forgot)),
    {_, Done} = run([open, notice], {Forgot, Chip#chip{handed = [data]}}),
    ?assertEqual({[], 1, []}, {Done#chip.handed, Done#chip.data_writes, Done#chip.taken}).

%% Forgetting a connection, as it ends, drops its EAPOL frames still waiting for the window,
%% counted `stale`, returning no credit, so none reaches the chip after the connection's
%% end, toward its old BSS; the next connection's and a lent link's still go.
forgetting_a_connection_drops_its_waiting_frames_test() ->
    {Bus, Chip} = run([closed, notice]),
    {Old, New, Link} = {make_ref(), make_ref(), make_ref()},
    {[], done, Queued} = next({transmit, {station, Old}, [ethernet(), ethernet()]}, Bus),
    {[], done, Forgot} = next({forget, {station, Old}}, Queued),
    ?assertEqual([{stale, 2}], erx_wifi_counts:to_list(erx_bwfm_bus:counts(Forgot))),
    {[], done, Next} = next({transmit, {station, New}, [ethernet()]}, Forgot),
    {[], done, Both} = next({transmit, Link, [ethernet()]}, Next),
    {_, Done} = run([open, notice], {Both, Chip#chip{handed = [data, data]}}),
    ?assertEqual({[], 2}, {Done#chip.handed, Done#chip.data_writes}).

%% While the firmware holds the window shut, the station's frames wait up to the credit it
%% grants the chip process, one frame an indication; the next is dropped and counted
%% `eapol_queue_full`, however many the air's repeated message 1 draws from it. A lent
%% link's frames are bounded by its own credit, not this.
the_stations_waiting_frames_are_bounded_test() ->
    {Bus, Chip} = run([closed, notice]),
    Conn = {station, make_ref()},
    Filled = lists:foldl(fun(_, B) -> {[], done, Q} = next({transmit, Conn, [ethernet()]}, B), Q end,
                         Bus, lists:seq(1, ?ERX_WIFI_IND_CREDIT)),
    {[], done, Over} = next({transmit, Conn, [ethernet(), ethernet()]}, Filled),
    ?assertEqual([{eapol_queue_full, 2}], erx_wifi_counts:to_list(erx_bwfm_bus:counts(Over))),
    {[], done, Lent} = next({transmit, make_ref(), [ethernet()]}, Over),
    ?assertEqual([{eapol_queue_full, 2}], erx_wifi_counts:to_list(erx_bwfm_bus:counts(Lent))),
    Opened = queue(empty, Chip#chip{grant = (next_sequence(Chip) + 100) band 16#FF,
                                    handed = lists:duplicate(?ERX_WIFI_IND_CREDIT + 1, data)}),
    {_, Done} = input(notice, Lent, Opened),
    ?assertEqual({?ERX_WIFI_IND_CREDIT + 1, []}, {Done#chip.data_writes, Done#chip.handed}).

%% A data frame of an interface other than wlan0's, and one shorter than an Ethernet
%% header, are dropped and counted.
a_frame_of_another_interface_or_too_short_is_dropped_test() ->
    {Bus, Chip} = run([]),
    Other = erx_abi_layout:encode(bwfm_bcdc_data, #{flags => #{sum_good => 0, sum_needed => 0, version => ?ERX_BWFM_BCDC_VERSION},
                                                   priority => #{user_priority => 0}, flags2 => #{interface => 1},
                                                   data_offset => 0}),
    Frames = [frame(?ERX_BWFM_CHANNEL_DATA, <<Other/binary, (ethernet())/binary>>, 0, 0),
              frame(?ERX_BWFM_CHANNEL_DATA, <<(erx_bwfm_bcdc:data_header(0))/binary, 0:(13 * 8)>>, 0, 0)],
    {Read, Done} = input(notice, Bus, Chip#chip{rx = [{Frame, 0, 1} || Frame <- Frames]}),
    ?assertEqual([], Done#chip.taken),
    ?assertEqual([{bcdc_interface, 1}, {ether_short, 1}], erx_wifi_counts:to_list(erx_bwfm_bus:counts(Read))).

%% A link's frames go in lists of at most bwfm_list_frames as the window lets them, each
%% list's credit returned with it; a frame too long for SDPCM is dropped, counted, and its
%% credit returned too.
a_links_frames_go_in_lists_and_return_their_credit_test() ->
    {Bus, Chip} = run([closed, notice]),
    Ref = make_ref(),
    {[], done, Held} = next({transmit, Ref, lists:duplicate(40, ethernet()) ++ [<<0:(2048 * 8)>>]}, Bus),
    Opened = queue(empty, Chip#chip{grant = (next_sequence(Chip) + 100) band 16#FF, handed = lists:duplicate(41, data)}),
    {Sent, Done} = input(notice, Held, Opened),
    ?assertEqual([{sent, Ref, ?LIST}, {sent, Ref, 40 - ?LIST + 1}], Done#chip.taken),
    ?assertEqual({40, [data]}, {Done#chip.data_writes, Done#chip.handed}),
    ?assertEqual(1, erx_wifi_counts:count(sdpcm_too_long, erx_bwfm_bus:counts(Sent))).

%%% The driver

%% The core's next answer at the model's start time.
next(Input, Bus) ->
    erx_bwfm_bus:next(Input, 0, Bus).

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
    pass(next(notice, Bus), Chip#chip{frames = 0, triggers = 0});
input(request, Bus, Chip) ->
    input({request, v}, Bus, Chip);
input({request, Name}, Bus, #chip{made = Made} = Chip) ->
    {Effects, done, Next} = next({request, get, Name, <<0:32>>}, Bus),
    ?assertEqual([], [E || E <- Effects, not is_tuple(E) orelse not lists:member(element(1, E), [deadline, write])]),
    {Next, apply_all(Effects, Chip#chip{made = Made + 1})};
input(deadline, Bus, #chip{asked = 0} = Chip) ->
    {Bus, Chip};
input(deadline, Bus, #chip{inflight = none, asked = Asked} = Chip) ->
    ?assertEqual({[], done, Bus}, next({deadline, Asked}, Bus)),
    {Bus, Chip};
input(deadline, Bus, #chip{asked = Asked} = Chip) ->
    ?assertEqual({[], {stop, {control_timeout, v}}, Bus}, next({deadline, Asked}, Bus)),
    {Bus, Chip#chip{stopped = {control_timeout, v}}};
input(stale_deadline, Bus, #chip{asked = Asked} = Chip) when Asked >= 2 ->
    ?assertEqual({[], done, Bus}, next({deadline, Asked - 1}, Bus)),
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
input(transmit, Bus, #chip{handed = Handed} = Chip) ->
    {Effects, done, Next} = next({transmit, {station, make_ref()}, [ethernet()]}, Bus),
    {Next, apply_all(Effects, Chip#chip{handed = Handed ++ [data]})};
input(Frame, Bus, Chip) ->
    {Bus, queue(Frame, Chip)}.

%% A pass carried to its end: each list's effects applied, its read answered by the chip.
pass({Effects, Then, Bus}, Chip) ->
    Applied = apply_all(Effects, Chip),
    case Then of
        {stop, Why} ->
            {Bus, Applied#chip{stopped = Why}};
        {read, Steps} ->
            {Answers, Read} = answer(Steps, Applied),
            pass(erx_bwfm_bus:next({ran, Answers}, Read#chip.now, Bus), Read);
        done ->
            ?assertEqual(1, Applied#chip.triggers),
            ?assert(Applied#chip.frames < 2 * ?LIST),
            {Bus, Applied}
    end.

apply_all(Effects, Chip) ->
    lists:foldl(fun apply_one/2, Chip, Effects).

apply_one(Trigger, #chip{triggers = Triggers} = Chip) when Trigger =:= rearm; Trigger =:= more ->
    Chip#chip{triggers = Triggers + 1};
apply_one({deadline, Tag}, #chip{inflight = Inflight, asked = Asked, handed = Handed} = Chip) ->
    ?assertEqual({none, Asked + 1}, {Inflight, Tag}),
    Chip#chip{asked = Tag, inflight = held, handed = Handed ++ [control]};
apply_one({reply, Name, _Answer}, #chip{inflight = Inflight, made = Made, replies = Replies} = Chip) ->
    ?assertEqual(sent, Inflight),
    Chip#chip{inflight = none, made = Made - 1, replies = Replies ++ [Name]};
apply_one({event, #{kind := _}}, #chip{events = Events, taken = Taken} = Chip) ->
    Chip#chip{events = Events + 1, taken = Taken ++ [event]};
apply_one({eapol, _Source, _Body} = Effect, #chip{taken = Taken} = Chip) ->
    Chip#chip{taken = Taken ++ [Effect]};
apply_one({data, _Frames} = Effect, #chip{taken = Taken} = Chip) ->
    Chip#chip{taken = Taken ++ [Effect]};
apply_one({sent, _Owner, _N} = Effect, #chip{taken = Taken} = Chip) ->
    Chip#chip{taken = Taken ++ [Effect]};
apply_one({version, _}, #chip{logged = Logged} = Chip) ->
    Chip#chip{logged = Logged + 1};
apply_one({write, Steps}, Chip) ->
    lists:foldl(fun written/2, Chip, Steps).

%% A data frame written: the oldest handed over, inside the chip's grant.
written({write, 2, 0, <<_:4/binary, Seq, ?ERX_BWFM_CHANNEL_DATA, _/binary>>, incr},
        #chip{granted = Granted, handed = Handed, data_writes = Data, order = Order} = Chip) ->
    ?assertMatch([data | _], Handed),
    ?assert(inside(Granted, Seq)),
    Chip#chip{handed = tl(Handed), data_writes = Data + 1, order = Order ++ [data]};
%% A control frame written: the one in flight, not sent before, the oldest handed over, so
%% after every data frame handed over before it and before every one after, inside the
%% chip's grant.
written({write, 2, 0, <<_:4/binary, Seq, _:7/binary, _:8/binary, Flags:32/little, _/binary>>, incr},
        #chip{inflight = Inflight, granted = Granted, writes = Writes, handed = Handed, order = Order} = Chip) ->
    ?assertEqual(held, Inflight),
    ?assertMatch([control | _], Handed),
    ?assert(inside(Granted, Seq)),
    Chip#chip{inflight = sent, handed = tl(Handed), writes = Writes ++ [{Seq, Flags bsr 16}], order = Order ++ [control]};
written(_Step, Chip) ->
    Chip.

%% Whether the sequence number Seq is inside the chip's grant.
inside(Granted, Seq) ->
    Open = (Granted - Seq) band 16#FF,
    Open >= 1 andalso Open =< 127.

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
read(Length, #chip{rx = [{Head, Grant, Weight} | Rest], partial = Partial, frames = Frames} = Chip) ->
    Started = Chip#chip{frames = Frames + case Partial of true -> 0; false -> Weight end},
    case Length >= byte_size(Head) of
        true ->
            Granted = case Grant of none -> Chip#chip.granted; _ -> Grant end,
            {<<Head/binary, 0:((Length - byte_size(Head)) * 8)>>,
             Started#chip{rx = Rest, partial = false, granted = Granted}};
        false ->
            <<Read:Length/binary, Left/binary>> = Head,
            {Read, Started#chip{rx = [{Left, Grant, Weight} | Rest], partial = true}}
    end.

%%% The chip's frames

%% Each queued frame with the frames the core counts it as: a glom its two subframes.
queue(Kind, #chip{rx = Rx, grant = Grant} = Chip) ->
    Weight = case Kind of glom -> 2; _ -> 1 end,
    Chip#chip{rx = Rx ++ [{Bytes, G, Weight} || {Bytes, G} <- frames(Kind, Grant, Chip)],
              status = Chip#chip.status bor ?ERX_BWFM_INT_FRAME}.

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
    Super = erx_bwfm_fake:sdpcm_header(?ERX_BWFM_CHANNEL_GLOM, lists:sum(Lengths), #{grant => Grant}),
    [{iolist_to_binary([Descriptor, Super | Subframes]), Grant}].

%% A frame on Channel: the next frame's length in 16-byte units, the data right after the
%% headers, and the grant.
frame(Channel, Payload, Next, Grant) ->
    Headers = erx_bwfm_fake:sdpcm_header(Channel, 12 + byte_size(Payload), #{next => Next, grant => Grant}),
    <<Headers/binary, Payload/binary>>.

%% A data frame of Length bytes that passes its header's check and is refused for its data
%% offset, past the frame; its grant must not move the window.
refused(Length, Grant) ->
    Headers = erx_bwfm_fake:sdpcm_header(?ERX_BWFM_CHANNEL_DATA, Length, #{offset => 255, grant => Grant}),
    <<Headers/binary, 0:((Length - 12) * 8)>>.

%% A control reply to the get of Id, its body within what the request allows.
reply(Id) ->
    Flags = (Id band ?ERX_BWFM_BCDC_CONTROL_FLAGS_ID_MAX) bsl 16,
    erx_bwfm_fake:bcdc_reply(?ERX_BWFM_COMMAND_GET_VAR, 4, Flags, 0, <<"v7", 0, 0>>).

data() ->
    <<(erx_bwfm_bcdc:data_header(0))/binary, (ethernet())/binary>>.

%% A broadcast IPv4 Ethernet frame's header, and an EAPOL frame from an access point.
ethernet() ->
    <<16#ff:48, 2, 0, 0, 0, 0, 1, 16#08, 0>>.

eapol() ->
    <<(erx_bwfm_bcdc:data_header(0))/binary, 2, 0, 0, 0, 0, 1, 2, 0, 0, 0, 0, 2, 16#88, 16#8e, 2, 3, 0, 0>>.

last_id(#chip{writes = []}) -> 0;
last_id(#chip{writes = Writes}) -> element(2, lists:last(Writes)).

%% The sequence number of the host's next frame: 255 first, one more each frame written.
next_sequence(#chip{writes = Writes, data_writes = Data}) ->
    (16#FF + length(Writes) + Data) band 16#FF.
