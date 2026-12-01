%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The virtio network driver over a PCIe function (docs/design-virtio-pci.md, "The
%% drivers"; "Host tests", the drivers' hosted row), over a virtio-net device the test
%% plays (test/erlang/stand_in/erx_device.erl) and a pci facet it plays: the function is
%% opened before the device, the negotiation pauses at reset, the function masters only
%% then and the negotiation continues; a frame goes out and one comes in, and a
%% configuration change the ISR's bit 1 reports is the link's change. The driver's
%% callbacks run in the test process, as erx_net_driver's link runs them in its own.
%% test/host/erx_virtio_net_test.rb runs the cases on stock's emulator.

-module(erx_virtio_net_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

%% The place of the PCIe function the case plays.
-define(PLACE, {0, 0, 5, 0}).
-define(WANTED, ((1 bsl ?ERX_VIRTIO_NET_F_MAC) bor (1 bsl ?ERX_VIRTIO_NET_F_MTU)
                 bor (1 bsl ?ERX_VIRTIO_NET_F_STATUS))).
-define(HDR, ?ERX_VIRTIO_NET_HDR_SIZE).
%% The played device's address, its configuration's mac bytes.
-define(MAC, <<1, 2, 3, 4, 5, 6>>).
-define(LINK_UP, 1).
%% The ISR's bits (virtio 1.2, section 4.1.4.5): a queue interrupt and a configuration change.
-define(ISR_QUEUE, 1).
-define(ISR_CONFIG, 2).

a_pci_function_is_opened_mastered_and_served_test_() ->
    {timeout, 10, fun() ->
        Test = self(),
        Facet = spawn_link(fun() -> pci_facet(Test) end),
        persistent_term:put({erx, pci}, Facet),
        Player = spawn_link(fun() -> put(test, Test), put(link, ?LINK_UP), device([]) end),
        try
            {ok, Info, T0} = erx_virtio_net:init(#{record => spec(Player)}),
            ?assertEqual([{pci, {open, ?PLACE}}, {negotiate, ?WANTED}, {pci, {master, ?PLACE}},
                          {negotiate, continue}], events()),
            ?assertMatch(#{lladdr := ?MAC, mtu := 1500, state := up}, Info),
            Out = frame(16#aa),
            {{1, []}, T1} = erx_virtio_net:transmit([Out], T0),
            ?assertEqual([{sent, [Out]}], events()),
            In = frame(16#bb),
            Player ! {input, In, ?ISR_QUEUE bor ?ISR_CONFIG, 0},
            {Events, _T2} = erx_virtio_net:event({erx_irq, {stand_in, Player}, 0}, T1),
            ?assertEqual([{link, down}, {frames, [In]}], Events),
            ?assertEqual(isr_status, status_read(Player))
        after
            persistent_term:erase({erx, pci}),
            [begin unlink(Pid), exit(Pid, kill) end || Pid <- [Facet, Player]]
        end
    end}.

%% A PCI net record, played by Player.
spec(Player) ->
    #{peripheral => virtio_pci_net, place => ?PLACE, windows => #{4 => {object, 1, 0, 16384}},
      regions => #{}, lines => [{object, 2}], memory => {object, 3, 262144}, coherent => true,
      stand_in => Player}.

%% An Ethernet frame of 60 bytes, each Byte.
frame(Byte) -> binary:copy(<<Byte>>, 60).

%% The pci facet the case plays: every request is told to the test, then answered ok. The
%% played device tells the test each negotiation the same way, so the test's mailbox holds
%% the driver's calls of both in the order it made them.
pci_facet(Test) ->
    receive
        {'$gen_call', From, Request} ->
            Test ! {event, {pci, Request}},
            gen_server:reply(From, ok),
            pci_facet(Test)
    end.

events() ->
    receive {event, Event} -> [Event | events()] after 0 -> [] end.

status_read(Player) ->
    Player ! {status_read, self()},
    receive {status_read, Register} -> Register after 5000 -> timeout end.

%% The played virtio-net function: Rx holds the receive tags posted, oldest first. The
%% test's {input, Frame, Isr, Link} sets the ISR's next read and the link status, and puts
%% Frame in the oldest receive buffer the next drain returns.
device(Rx) ->
    receive
        {input, Frame, Isr, Link} ->
            put(isr, Isr),
            put(link, Link),
            put(input, Frame),
            device(Rx);
        {status_read, Asker} ->
            Asker ! {status_read, get(status_read)},
            device(Rx);
        {erx_device, Driver, {post, ?ERX_VIRTIO_NET_QUEUE_RX, Requests}} ->
            Driver ! {erx_device, {ok, length(Requests)}},
            device(Rx ++ [Tag || {Tag, _Segments} <- Requests]);
        {erx_device, Driver, {post_frame, ?ERX_VIRTIO_NET_QUEUE_TX, _Header, Entries}} ->
            get(test) ! {event, {sent, [iolist_to_binary(Frame) || {_Tag, Frame} <- Entries]}},
            Driver ! {erx_device, {ok, length(Entries)}},
            device(Rx);
        {erx_device, Driver, {complete, ?ERX_VIRTIO_NET_QUEUE_RX}} ->
            case erase(input) of
                undefined ->
                    Driver ! {erx_device, {ok, []}},
                    device(Rx);
                Frame ->
                    [Tag | Rest] = Rx,
                    Driver ! {erx_device, {ok, [{Tag, <<0:(?HDR * 8), Frame/binary>>}]}},
                    device(Rest)
            end;
        {erx_device, Driver, Call} ->
            Driver ! {erx_device, answer(Call)},
            device(Rx)
    end.

answer({read, isr_status}) ->
    put(status_read, isr_status),
    case get(isr) of undefined -> ?ISR_QUEUE; Isr -> Isr end;
answer({read, interrupt_status}) ->
    put(status_read, interrupt_status),
    ?ISR_QUEUE;
answer({read, {mac, Index}}) -> binary:at(?MAC, Index);
answer({read, link_status}) -> get(link);
answer({read, mtu}) -> 1500;
answer({read, _Register}) -> 0;
answer({write, _Register, _Value}) -> ok;
answer({ack, _Line}) -> ok;
answer({queue_create, Queue, _Size, _BufferSize}) -> {ok, Queue};
answer({complete, _Queue}) -> {ok, []};
%% The function's negotiation pauses at reset and continues with the features asked first.
answer({negotiate, continue}) ->
    get(test) ! {event, {negotiate, continue}},
    {ok, get(wanted)};
answer({negotiate, Wanted}) ->
    get(test) ! {event, {negotiate, Wanted}},
    put(wanted, Wanted),
    reset.
