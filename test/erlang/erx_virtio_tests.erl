%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of erx_virtio, the virtio drivers' transport calls (docs/design-virtio-pci.md,
%% "The drivers"): identify/3, interrupt/3 and negotiate/4 over funs that answer from a map
%% or a script and record what they are asked, in place of the device, and a pci facet the
%% test plays (test/erlang/stand_in/erx.erl finds it). test/host/erx_virtio_test.rb runs
%% them on stock's emulator.

-module(erx_virtio_tests).

-include_lib("eunit/include/eunit.hrl").

-define(MAGIC, 16#74726976).
-define(BLOCK, 2).
-define(GPU, 16).
-define(MMIO, #{peripheral => virtio_blk}).
-define(PLACE, {0, 0, 3, 0}).
-define(PCI, #{peripheral => virtio_pci_blk, place => ?PLACE}).

%% The transport's three identification words, as erx_device:read/2 would read them.
identify(Magic, Version, DeviceId, Wanted) ->
    Words = #{magic => Magic, version => Version, device_id => DeviceId},
    case erx_virtio:identify(?MMIO, fun(Register) -> maps:get(Register, Words) end, Wanted) of
        {ok, virtio_mmio} -> ok;
        Refused -> Refused
    end.

the_wanted_device_is_identified_test_() ->
    [?_assertEqual(ok, identify(?MAGIC, 2, ?BLOCK, ?BLOCK)),
     ?_assertEqual(ok, identify(?MAGIC, 2, ?GPU, ?GPU))].

each_refusal_names_the_word_that_disagreed_test_() ->
    [?_assertEqual({error, {magic, 0}}, identify(0, 2, ?BLOCK, ?BLOCK)),
     ?_assertEqual({error, {version, 1}}, identify(?MAGIC, 1, ?GPU, ?GPU)),
     ?_assertEqual({error, {device_id, ?BLOCK}}, identify(?MAGIC, 2, ?BLOCK, ?GPU))].

%% QEMU's empty transport offers the legacy interface unless told otherwise: it is still no
%% device, not a device of the wrong version.
an_empty_transport_is_no_device_whatever_its_version_test_() ->
    [?_assertEqual({error, no_device}, identify(?MAGIC, 2, 0, ?BLOCK)),
     ?_assertEqual({error, no_device}, identify(?MAGIC, 1, 0, ?GPU))].

%% A transport that is not virtio-mmio at all is refused by its magic first, empty or not.
a_wrong_magic_comes_first_test() ->
    ?assertEqual({error, {magic, 0}}, identify(0, 1, 0, ?BLOCK)).

%% A PCIe function's kind is the one the device service matched to its vendor and device id,
%% so its transport follows from its record, without a read.
a_function_s_transport_is_its_record_s_without_a_read_test() ->
    ?assertEqual({ok, virtio_pci},
                 erx_virtio:identify(?PCI, fun(Register) -> error({read, Register}) end, ?BLOCK)).

%% Virtio-mmio's interrupt status is read and written back to the acknowledge; virtio-pci's
%% ISR status is read once, which clears it, and nothing is written. Both answer the status
%% word, whose bit 1 is a configuration change.
interrupt_reads_each_transport_s_status_test_() ->
    [?_assertEqual({2, [{read, interrupt_status}, {write, interrupt_ack, 2}]}, interrupt(virtio_mmio, 2)),
     ?_assertEqual({3, [{read, interrupt_status}, {write, interrupt_ack, 3}]}, interrupt(virtio_mmio, 7)),
     ?_assertEqual({2, [{read, isr_status}]}, interrupt(virtio_pci, 2)),
     ?_assertEqual({3, [{read, isr_status}]}, interrupt(virtio_pci, 3))].

%% Virtio-mmio's negotiation is one call; virtio-pci's pauses at reset, the function is let
%% master the bus, and it continues.
negotiate_on_mmio_is_one_call_test() ->
    ?assertEqual({{ok, 5}, [{negotiate, 5}]}, negotiate(virtio_mmio, ?MMIO, [{ok, 5}])).

negotiate_on_pci_masters_between_its_two_calls_test() ->
    ?assertEqual({{ok, 5}, [{negotiate, 5}, {pci, {master, ?PLACE}}, {negotiate, continue}]},
                 negotiate(virtio_pci, ?PCI, [reset, {ok, 5}])).

%% A refused first half is the answer and the function is not let master; a refused master
%% is the answer and the negotiation does not continue.
negotiate_on_pci_stops_at_each_refusal_test_() ->
    [?_assertEqual({{error, ebusy}, [{negotiate, 5}]}, negotiate(virtio_pci, ?PCI, [{error, ebusy}])),
     ?_assertEqual({{error, {pci, gone}}, [{negotiate, 5}, {pci, {master, ?PLACE}}]},
                   negotiate(virtio_pci, ?PCI, [reset], {error, gone}))].

%% An answer of the other transport's shape is refused: features without the reset would run
%% the function without its master, and a reset on virtio-mmio has nothing to continue.
negotiate_refuses_an_answer_of_the_wrong_shape_test_() ->
    [?_assertEqual({{error, {negotiate, {ok, 5}}}, [{negotiate, 5}]}, negotiate(virtio_pci, ?PCI, [{ok, 5}])),
     ?_assertEqual({{error, {negotiate, reset}}, [{negotiate, 5}]}, negotiate(virtio_mmio, ?MMIO, [reset]))].

%% The status word Raw reads as through Transport, and what was read and written.
interrupt(Transport, Raw) ->
    Self = self(),
    Read = fun(Register) -> Self ! {access, {read, Register}}, Raw end,
    Write = fun(Register, Value) -> Self ! {access, {write, Register, Value}}, ok end,
    Status = erx_virtio:interrupt(Transport, Read, Write),
    {Status, accesses()}.

%% negotiate/4 over a Negotiate fun answering Answers in turn and a pci facet answering
%% Master, with every call made, in order.
negotiate(Transport, Spec, Answers) -> negotiate(Transport, Spec, Answers, ok).

negotiate(Transport, Spec, Answers, Master) ->
    Self = self(),
    Facet = spawn_link(fun() -> facet(Self, Master) end),
    persistent_term:put({erx, pci}, Facet),
    put(answers, Answers),
    Negotiate = fun(Wanted) ->
                        Self ! {access, {negotiate, Wanted}},
                        [Answer | Rest] = get(answers),
                        put(answers, Rest),
                        Answer
                end,
    try
        Answer = erx_virtio:negotiate(Transport, Negotiate, Spec, 5),
        {Answer, accesses()}
    after
        persistent_term:erase({erx, pci}),
        unlink(Facet),
        exit(Facet, kill)
    end.

%% The pci facet: each call is reported to the test and answered Answer.
facet(Test, Answer) ->
    receive
        {'$gen_call', From, Request} ->
            Test ! {access, {pci, Request}},
            gen_server:reply(From, Answer),
            facet(Test, Answer)
    end.

accesses() ->
    receive {access, Access} -> [Access | accesses()] after 0 -> [] end.
