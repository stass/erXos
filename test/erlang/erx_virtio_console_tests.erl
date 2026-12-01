%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of erx_virtio_console:format_status/1: a crash report of the Bluetooth line's
%% driver shows no byte of the controller's traffic, which carries keys during pairing
%% (docs/design-bluetooth.md, "Security"), whether the bytes sit in the reason, the last
%% message, the log or the core the state holds. The driver runs in the system domain,
%% where no report filter runs (docs/design-log.md, "Reports carry no term"). Then the
%% driver over a PCIe function the test plays (test/erlang/stand_in/erx_device.erl) and a pci
%% facet it plays (docs/design-virtio-pci.md, "The drivers"; "Host tests", the drivers'
%% hosted row and the record's name). test/host/erx_virtio_console_test.rb runs them on
%% stock's emulator.

-module(erx_virtio_console_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(MARKER, <<"MARKER-KEY-0123456789">>).

%% The driver's #state{} is private to it, so this tuple spells its layout: dev, transport,
%% irq, rx, tx, owner and a core holding a write of the marker. A field added to the record
%% makes the state view answer hidden, which the second case notices.
state() ->
    {_Done, Core} = erx_virtio_console_core:write(make_ref(), ?MARKER, erx_virtio_console_core:new(16, 4096)),
    {state, 1, virtio_mmio, irq, 2, 3, self(), Core}.

status(Message) ->
    erx_virtio_console:format_status(
      #{reason => {badmatch, ?MARKER}, state => state(), message => Message,
        log => [{in, {erx_console_output, make_ref(), ?MARKER}}]}).

%% The keys whose value still holds the marker.
leaking(Status) ->
    [Key || Key := Value <- Status, binary:match(term_to_binary(Value), ?MARKER) =/= nomatch].

format_status_shows_no_byte_of_the_traffic_test() ->
    Status = status({erx_console_output, make_ref(), ?MARKER}),
    ?assertEqual([], leaking(Status)),
    ?assertMatch(#{reason := badmatch, log := []}, Status).

%% The views keep what is not traffic: the state's handles and owner, and a write's length.
format_status_keeps_the_state_and_the_writes_length_test() ->
    Size = byte_size(?MARKER),
    #{state := State, message := Message} = status({erx_console_output, make_ref(), ?MARKER}),
    ?assertMatch({state, 1, virtio_mmio, irq, 2, 3, _, redacted}, State),
    ?assertMatch({erx_console_output, _, {bytes, Size}}, Message).

%% The views are total: a write of an iolist and a state of another shape are hidden, not
%% a raise, which would leave gen_server's report with the raw reason and message.
format_status_hides_what_the_views_do_not_know_test() ->
    Status = erx_virtio_console:format_status(
               #{state => {other, ?MARKER}, message => {erx_console_output, make_ref(), [?MARKER]}}),
    ?assertEqual(#{state => hidden, message => hidden}, Status).

%% --- Over a PCIe function (docs/design-virtio-pci.md, "The drivers") ----------------

%% The place of the PCIe function the cases play.
-define(PLACE, {0, 0, 4, 0}).

%% A PCI console record, which has a place and no path, played by Player.
pci_console(Player) ->
    #{peripheral => virtio_pci, place => ?PLACE, windows => #{4 => {object, 1, 0, 16384}},
      regions => #{}, lines => [{object, 2}], memory => {object, 3, 262144}, coherent => true,
      stand_in => Player}.

%% The driver the line tree's child starts for a PCI console (erx_uart_sup), over a played
%% function: it is opened before the device, the negotiation pauses at reset, the function
%% masters only then and the negotiation continues; a write goes out, is answered once the
%% device returns its buffer, and a byte the device writes comes in, the interrupt status
%% the ISR's.
a_pci_console_is_opened_mastered_and_served_test_() ->
    {timeout, 10, fun() ->
        with_facet(ok, fun() ->
            process_flag(trap_exit, true),
            Test = self(),
            Player = spawn_link(fun() -> put(test, Test), console([], []) end),
            {ok, {_, [#{id := Id, start := {erx_line, start_link, [Driver, none]}}]}} =
                erx_uart_sup:init({services, [{line, pci_console(Player)}]}),
            ?assertEqual({line_tree, ?PLACE}, Id),
            {ok, Pid} = Driver(Test, grant),
            %% A system message is taken only after the bring-up, which follows the start.
            _ = sys:get_state(Pid),
            ?assertEqual([{pci, {open, ?PLACE}}, {negotiate, 0}, {pci, {master, ?PLACE}},
                          {negotiate, continue}], events()),
            Pid ! {erx_console_output, write1, <<"out">>},
            ?assertEqual({erx_console_written, write1}, next(erx_console_written)),
            ?assertEqual([{sent, <<"out">>}], events()),
            Player ! {input, <<"in">>},
            ?assertEqual({erx_console_input, <<"in">>}, next(erx_console_input)),
            ?assertEqual(isr_status, status_read(Player)),
            [begin unlink(P), exit(P, kill) end || P <- [Pid, Player]]
        end)
    end}.

%% The start returns before the domain's pci grant is installed, as a domain's grants
%% arrive after its ready answer, and the bring-up after the start takes the grant once it
%% arrives (erx_pci): the function is opened and a write goes out.
a_pci_console_started_before_its_grant_comes_up_once_granted_test_() ->
    {timeout, 10, fun() ->
        process_flag(trap_exit, true),
        erx_pci_grant:clear(),
        _ = erx_pci_grant:agent(),
        Test = self(),
        Facet = spawn(fun() -> pci_facet(Test, ok) end),
        Player = spawn_link(fun() -> put(test, Test), console([], []) end),
        try
            {ok, Pid} = erx_virtio_console:start_link(pci_console(Player), Test),
            ok = erx_pci_grant:grant(Facet),
            Pid ! {erx_console_output, write1, <<"out">>},
            ?assertEqual({erx_console_written, write1}, next(erx_console_written)),
            ?assertMatch([{pci, {open, ?PLACE}} | _], events()),
            [begin unlink(P), exit(P, kill) end || P <- [Pid, Player]]
        after
            erx_pci_grant:clear(),
            exit(Facet, kill)
        end
    end}.

%% The record's name: a PCI console whose function cannot be opened logs its place, where a
%% device-tree console logs its path. The start has returned by then: the bring-up's
%% failure ends the driver with `{not_driven, Reason}`.
a_pci_console_logs_its_place_test_() ->
    {timeout, 10, fun() ->
        with_facet({error, unavailable}, fun() ->
            process_flag(trap_exit, true),
            register(erx_log_debug, self()),
            try
                {ok, Pid} = erx_virtio_console:start_link(pci_console(self()), self()),
                ?assertMatch({not_driven, {pci_open, {pci, unavailable}}},
                             receive {'EXIT', Pid, Reason} -> Reason after 5000 -> timeout end),
                ?assertMatch(<<"erx_virtio_console: {0,0,4,0} not driven: ", _/binary>>,
                             receive {erx_log_debug, Line} -> Line after 5000 -> timeout end)
            after
                unregister(erx_log_debug)
            end
        end)
    end}.

%% Runs Case with a pci facet that tells the test each request and answers Answer.
with_facet(Answer, Case) ->
    Test = self(),
    Facet = spawn(fun() -> pci_facet(Test, Answer) end),
    erx_pci_grant:grant(Facet),
    try Case()
    after
        erx_pci_grant:clear(),
        exit(Facet, kill)
    end.

pci_facet(Test, Answer) ->
    receive
        {'$gen_call', From, Request} ->
            Test ! {event, {pci, Request}},
            gen_server:reply(From, Answer),
            pci_facet(Test, Answer)
    end.

events() ->
    receive {event, Event} -> [Event | events()] after 0 -> [] end.

next(Tag) ->
    receive {Tag, _} = Message -> Message after 5000 -> timeout end.

status_read(Player) ->
    Player ! {status_read, self()},
    receive {status_read, Register} -> Register after 5000 -> timeout end.

-define(RX, ?ERX_VIRTIO_CONSOLE_QUEUE_RECEIVE).
-define(TX, ?ERX_VIRTIO_CONSOLE_QUEUE_TRANSMIT).

%% The played virtio console function: Rx holds the receive tags posted, oldest first, and
%% Tx the transmit tags the device has read and not yet returned. A transmit post is told to
%% the test and fires the line; the test's {input, Bytes} fills the oldest receive buffer
%% and fires the line.
console(Rx, Tx) ->
    receive
        {input, Bytes} ->
            put(input, Bytes),
            get(driver) ! {erx_irq, {stand_in, self()}, 0},
            console(Rx, Tx);
        {status_read, Asker} ->
            Asker ! {status_read, get(status_read)},
            console(Rx, Tx);
        {erx_device, Driver, {post, ?RX, Tag, [{in, _Size}]}} ->
            put(driver, Driver),
            Driver ! {erx_device, ok},
            console(Rx ++ [Tag], Tx);
        {erx_device, Driver, {post, ?TX, Tag, [{out, Bytes}]}} ->
            get(test) ! {event, {sent, iolist_to_binary(Bytes)}},
            Driver ! {erx_device, ok},
            Driver ! {erx_irq, {stand_in, self()}, 0},
            console(Rx, Tx ++ [Tag]);
        {erx_device, Driver, {complete, ?TX}} ->
            Driver ! {erx_device, {ok, [{Tag, <<>>} || Tag <- Tx]}},
            console(Rx, []);
        {erx_device, Driver, {complete, ?RX}} ->
            case erase(input) of
                undefined ->
                    Driver ! {erx_device, {ok, []}},
                    console(Rx, Tx);
                Bytes ->
                    [Tag | Rest] = Rx,
                    Driver ! {erx_device, {ok, [{Tag, Bytes}]}},
                    console(Rest, Tx)
            end;
        {erx_device, Driver, Call} ->
            Driver ! {erx_device, answer(Call)},
            console(Rx, Tx)
    end.

answer({read, Status}) when Status =:= isr_status; Status =:= interrupt_status ->
    put(status_read, Status),
    1;
answer({read, _Register}) -> 0;
answer({write, _Register, _Value}) -> ok;
answer({ack, _Line}) -> ok;
answer({queue_create, Queue, _Size, _BufferSize}) -> {ok, Queue};
%% The function's negotiation pauses at reset and continues with the features asked first.
answer({negotiate, continue}) ->
    get(test) ! {event, {negotiate, continue}},
    {ok, get(wanted)};
answer({negotiate, Wanted}) ->
    get(test) ! {event, {negotiate, Wanted}},
    put(wanted, Wanted),
    reset.
