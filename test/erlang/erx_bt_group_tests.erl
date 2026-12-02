%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The cases of the controller group (docs/design-bluetooth.md, "Verification": the
%% controller group's row, the link's backlog through the group and the identity
%% address's), over erx_bt_line_model, the real store and no GATT table, and of erx_bt_adv. test/host/erx_bt_group_test.rb runs them on
%% stock's emulator, with erx_bytes's host stand-in, and seeds the rows' faults.
%%
%% The Bluetooth ladder (docs/design-recovery.md, the Bluetooth table, and "Order of
%% work"): each rung, deadline and bound, the fault that triggers it, where it is
%% injected and the seed that removes it (test/host/erx_bt_hci_test.rb and
%% erx_bt_group_test.rb hold the seeds).
%%   rung or bound                  fault                       layer: case                                      seed
%%   command deadline               a command not answered      1: a_command_the_controller_never_allows_...     the deadline armed only once the controller allows the command
%%   line reset deadline            ctl never answers           1: a_line_reset_that_never_ends_stops_test       the line's reset under no deadline
%%   disconnect deadline            no Disconnection Complete   1: a_disconnect_not_completed_by_its_deadline_.. the taken deadline never armed
%%   idle probe                     controller silent at ready  1: an_idle_core_probes_the_controller_test       the idle probe removed
%%                                                              2: a_silent_controller_is_noticed_by_the_probe_  (the core's seed)
%%   the group's hold               data answers eio at once    2: a_broken_line_restarts_the_group_once_pe..    the writer's hold removed
%%                                  garbage from the controller 2: garbage_from_the_controller_restarts_the_...  the controller process's hold removed
%%   the group's intensity          data answers eio at once    2: a_broken_line_restarts_the_group_once_pe..    the intensity not derived from the hold
%%   final verdict, not restarted   a patch file refused        2: a_refused_patch_file_is_a_final_verdict_t..    the verdict restarted
%%                                  ctl answers etimedout       1: a_timed_out_line_reset_is_a_final_verdict..   the timed-out reset taken as transient
%%   a refusal on the ladder        ctl answers eio             1: another_line_reset_refusal_stops_test         every refusal taken as final
%%                                                              2: a_refused_line_reset_restarts_the_group_t..   every refusal taken as final
%%                                  versions that disagree      1: a_disagreeing_second_version_stops_test       the second answer not compared
%%                                  another manufacturer        1: a_patch_for_another_controller_is_a_fina..    the verdict restarted
%%   the launch window              bytes after Launch RAM      2: a_controller_restarting_into_its_patch_re..   the restart read as H4
%%   QEMU: line_silent              the relay stops forwarding  3: the bluetooth suite's cell, to write          the idle probe removed
-module(erx_bt_group_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").
-define(GAP, #{name => <<"erxos">>, appearance => 0}).

-define(WAIT_MS, 3000).
%% What the stand-in registry answers erx_gatt_srv:advertised/0.
-define(ADVERTISED, #{uuids => [<<16#0F, 16#18>>], name => <<"erxos-test">>, appearance => 16#03C1}).

%% The group reaches ready from its start and again after the controller process is
%% killed; each start's first read of data comes after ctl's answer; the identity address
%% LE Set Random Address writes is the same before and after the restart.
group_reaches_ready_and_keeps_the_address_test() ->
    with_group(#{}, fun(Model) ->
        First = await_address(Model, 1),
        Hci = whereis(erx_bt_hci),
        exit(Hci, kill),
        await(fun() -> is_ready() andalso whereis(erx_bt_hci) =/= Hci end),
        ?assertEqual(First, await_address(Model, 2)),
        Log = erx_bt_line_model:log(Model),
        ?assertNot(lists:member(read_at_reset, Log)),
        ?assertEqual(lists:duplicate(2, [reset, reset_done, read]), starts(Log))
    end).

%% A framing error ends the controller process, which counts it first: the count is the
%% incarnation's, kept past the restart. A link's dropped frame outlives the link.
counts_survive_the_controller_and_the_link_test() ->
    Self = self(),
    Keeper = spawn(fun() -> ok = erx_bt_counters:start(), Self ! kept, receive stop -> ok end end),
    receive kept -> ok end,
    try
        with_group(#{}, fun(Model) ->
            Link = connect(Model, 16#40),
            erx_bt_line_model:inject(Model, <<2, (16#40 bor (2 bsl 12)):16/little, 5:16/little,
                                              1:16/little, 16#0041:16/little, 1>>),
            await(fun() -> counted(dropped_frames) =:= {ok, 1} end),
            exit(Link, kill),
            Hci = whereis(erx_bt_hci),
            erx_bt_line_model:inject(Model, <<16#FF>>),
            await(fun() -> is_ready() andalso whereis(erx_bt_hci) =/= Hci end),
            ?assertEqual({ok, 1}, counted(framing_errors)),
            ?assertEqual({ok, 1}, counted(dropped_frames))
        end)
    after
        Keeper ! stop,
        persistent_term:erase(erx_bt_counters)
    end.

counted(Counter) ->
    {ok, _Keeper, Attrs} = erx_bt_counters:read(),
    maps:get(Counter, Attrs).

%% The controller advertises what the registry answers, erx_gatt_srv:advertised/0: the
%% service UUIDs in the advertising data, the name and appearance in the scan response.
advertising_is_the_registrys_test() ->
    with_group(#{}, fun(Model) ->
        #{advertising_data := Data, scan_response_data := Scan} = erx_bt_adv:data(?ADVERTISED),
        Written = [{write, erx_h4:command(Opcode, Parameters)}
                   || Command <- [{le_set_advertising_data, Data}, {le_set_scan_response_data, Scan}],
                      {Opcode, Parameters} <- [erx_hci:command(Command)]],
        await(fun() -> Written -- erx_bt_line_model:log(Model) =:= [] end)
    end).

%% A link process killed while connected is its disconnect: one HCI_Disconnect of its
%% handle with reason 0x13 on data.
a_killed_link_is_disconnected_test() ->
    with_group(#{}, fun(Model) ->
        Link = connect(Model, 16#40),
        exit(Link, kill),
        Disconnect = disconnect(16#40, 16#13),
        await(fun() -> lists:member({write, Disconnect}, erx_bt_line_model:log(Model)) end),
        timer:sleep(50),
        ?assertEqual(1, length([W || {write, W} <- erx_bt_line_model:log(Model), W =:= Disconnect]))
    end).

%% A link_down ends the link process and nothing after it reaches a process.
link_down_ends_the_link_test() ->
    with_group(#{}, fun(Model) ->
        Link = connect(Model, 16#40),
        Monitor = monitor(process, Link),
        erx_bt_line_model:inject(Model, <<4, 16#05, 4, 0, 16#40, 0, 16#13>>),
        receive {'DOWN', Monitor, process, Link, _} -> ok after ?WAIT_MS -> error(link_not_ended) end,
        erx_bt_line_model:inject(Model, <<2, 16#40, 16#20, 1, 0, 7>>),
        timer:sleep(50),
        ?assertEqual([], supervisor:which_children(erx_bt_link_sup)),
        ?assert(is_ready())
    end).

%% Each live handle's completions reach its link: with a share of one, the link hands
%% its second packet over only once Number Of Completed Packets returns the first. Two
%% LE signaling commands, Information Requests (L2CAP 4.10), each make one packet, the
%% link's Command Reject (4.1).
completions_reach_the_link_test() ->
    with_group(#{credits => 1}, fun(Model) ->
        _Link = connect(Model, 16#40),
        erx_bt_line_model:inject(Model, binary:copy(information_request(16#40), 2)),
        await(fun() -> acl_writes(Model) =:= 1 end),
        timer:sleep(50),
        ?assertEqual(1, acl_writes(Model)),
        erx_bt_line_model:inject(Model, <<4, 16#13, 5, 1, 16#40, 0, 1, 0>>),
        await(fun() -> acl_writes(Model) =:= 2 end)
    end).

%% A link held at its start, inside its resolve call to a store that never answers, is
%% sent its backlog, bt_link_backlog (32) of the controller's messages, and no more: the
%% next of 8 ACL packets beyond it cuts it off, HCI_Disconnect with 0x14 (Low Resources) is written once, and
%% the model's Disconnection Complete ends the link at link_down. Tracing what enters
%% the link's mailbox counts the messages whether or not the link takes them.
a_link_held_at_its_start_is_cut_at_its_backlog_test() ->
    with_store(fun holding_store/0, fun() ->
        with_controller_group(#{}, fun(Model) ->
            Link = connect(Model, 16#40),
            Monitor = monitor(process, Link),
            1 = erlang:trace(Link, true, ['receive']),
            erx_bt_line_model:inject(Model, binary:copy(information_request(16#40), ?ERX_BT_LINK_BACKLOG + 8)),
            receive {'DOWN', Monitor, process, Link, Reason} -> ?assertEqual(shutdown, Reason)
            after ?WAIT_MS -> error(link_not_ended)
            end,
            ?assertEqual([disconnect(16#40, 16#14)],
                         [W || {write, <<1, 16#0406:16/little, _/binary>> = W} <- erx_bt_line_model:log(Model)]),
            ?assertEqual(?ERX_BT_LINK_BACKLOG, received_from_controller(Link))
        end)
    end).

%% A data that answers eio ends the writer at the bring-up's first command, at every start
%% (docs/design-recovery.md, "A driver lives at least its hold"): the writer lives its
%% hold first, so the group starts at most once per hold, and the group's intensity,
%% derived from the hold, never gives up; over seven and a half holds the group is still
%% up and has reset the line eight times at the most.
a_broken_line_restarts_the_group_once_per_hold_test_() ->
    {timeout, 30, fun() ->
        with_store(fun() ->
            Model = erx_bt_line_model:start(#{answers => broken}),
            {ok, Group} = erx_bt_host_sup:start_link(erx_bt_line_model:open(Model)),
            unlink(Group),
            timer:sleep(7 * ?ERX_BT_CONTROLLER_HOLD_MS + ?ERX_BT_CONTROLLER_HOLD_MS div 2),
            Resets = resets(Model),
            ?assert(is_process_alive(Group)),
            ?assert(Resets >= 6),
            ?assert(Resets =< 8),
            end_group(Group),
            erx_bt_line_model:stop(Model)
        end)
    end}.

%% The line's reset answering etimedout, its power notification timed out for the boot, is
%% a final verdict: over three and a half holds the line is reset once, the controller
%% process is the first one and its facts show the verdict.
a_timed_out_line_reset_is_a_final_verdict_test_() ->
    {timeout, 30, fun() ->
        over_refusing_line(etimedout, fun(Model, Group, Hci) ->
            ?assertEqual(1, refused_resets(Model)),
            ?assertEqual({true, Hci}, {is_process_alive(Group), whereis(erx_bt_hci)}),
            ?assertMatch(#{core := #{verdict := {line_reset_refused, etimedout}}}, erx_bt_hci:facts())
        end)
    end}.

%% Any other refusal of the line's reset, eio (a notification answered otherwise once, a
%% driver start failing once, the line's server ending during the reset), stays on the
%% ladder: the group restarts at its hold, so over three and a half holds the line is
%% asked to reset more than once and the group is still up.
a_refused_line_reset_restarts_the_group_test_() ->
    {timeout, 30, fun() ->
        over_refusing_line(eio, fun(Model, Group, _Hci) ->
            ?assert(refused_resets(Model) >= 2),
            ?assert(is_process_alive(Group))
        end)
    end}.

%% Runs Check on the model, the group and its first controller process after three and a
%% half holds of a line whose ctl answers every reset {error, Refused}.
over_refusing_line(Refused, Check) ->
    with_store(fun() ->
        Model = erx_bt_line_model:start(#{ctl => Refused}),
        {ok, Group} = erx_bt_host_sup:start_link(erx_bt_line_model:open(Model)),
        unlink(Group),
        Hci = whereis(erx_bt_hci),
        try
            timer:sleep(3 * ?ERX_BT_CONTROLLER_HOLD_MS + ?ERX_BT_CONTROLLER_HOLD_MS div 2),
            Check(Model, Group, Hci)
        after
            end_group(Group),
            erx_bt_line_model:stop(Model)
        end
    end).

refused_resets(Model) ->
    length([refused || reset_refused <- erx_bt_line_model:log(Model)]).

%% A patch file the reader refuses is a final verdict (docs/design-recovery.md, "What ends
%% a ladder"): over three and a half holds the line is never reset, the group and its
%% controller process are still the first ones, and the core's facts show the verdict.
a_refused_patch_file_is_a_final_verdict_test_() ->
    {timeout, 30, fun() ->
        with_store(fun() ->
            %% erx_bt_patch reads under erx_bt's priv directory, which the host build has
            %% not; an empty application directory on the code path gives it one.
            Ebin = filename:join([os:getenv("TMPDIR", "/tmp"), "erx_bt_group_tests", "erx_bt", "ebin"]),
            ok = filelib:ensure_path(Ebin),
            true = code:add_patha(Ebin),
            ok = application:set_env(erx_bt, patch, "absent.hcd"),
            ok = application:set_env(erx_bt, patch_manufacturer, 15),
            Model = erx_bt_line_model:start(#{}),
            try
                %% Trapped, so a start that fails is this case failing, not its process killed.
                Trapped = process_flag(trap_exit, true),
                Started = erx_bt_host_sup:start_link(erx_bt_line_model:open(Model)),
                process_flag(trap_exit, Trapped),
                {ok, Group} = Started,
                unlink(Group),
                Hci = whereis(erx_bt_hci),
                try
                    timer:sleep(3 * ?ERX_BT_CONTROLLER_HOLD_MS + ?ERX_BT_CONTROLLER_HOLD_MS div 2),
                    ?assertEqual(0, resets(Model)),
                    ?assert(is_process_alive(Group)),
                    ?assertEqual(Hci, whereis(erx_bt_hci)),
                    ?assertMatch(#{core := #{verdict := {patch_refused, _, _}}, ready := none}, erx_bt_hci:facts())
                after
                    end_group(Group)
                end
            after
                erx_bt_line_model:stop(Model),
                application:unset_env(erx_bt, patch),
                application:unset_env(erx_bt, patch_manufacturer),
                code:del_path(Ebin)
            end
        end)
    end}.

%% A controller restarting into its patch (docs/design-bluetooth.md, "The bring-up", step
%% 4): Launch RAM's answer comes with a byte no H4 packet starts with, in the same read,
%% as the Pi 4's controller puts on the line what is no H4 while it restarts. The
%% bring-up reaches ready at its first start, with the patched HCI_Reset straight after
%% the launch.
a_controller_restarting_into_its_patch_reaches_ready_test_() ->
    Launch = <<1, 16#FC4E:16/little, 4, 16#FFFFFFFF:32>>,
    Patch = <<16#FC4C:16/little, 5, 0:32, 7, 16#FC4E:16/little, 4, 16#FFFFFFFF:32>>,
    {timeout, 60, fun() ->
        with_patch(Patch, fun() ->
            with_store(fun() ->
                Model = erx_bt_line_model:start(#{launch => <<0>>}),
                {ok, Group} = erx_bt_host_sup:start_link(erx_bt_line_model:open(Model)),
                unlink(Group),
                try
                    await_within(?ERX_BT_PATCH_MINIDRIVER_MS + ?ERX_BT_PATCH_LAUNCH_MS + ?WAIT_MS, fun is_ready/0),
                    ?assertEqual(1, resets(Model)),
                    Writes = [W || {write, W} <- erx_bt_line_model:log(Model)],
                    ?assertMatch([Launch, <<1, 16#0C03:16/little, 0>> | _],
                                 lists:dropwhile(fun(W) -> W =/= Launch end, Writes))
                after
                    end_group(Group),
                    erx_bt_line_model:stop(Model)
                end
            end)
        end)
    end}.

%% Runs Case with the row naming a patch file of Bytes for the model's manufacturer, 15,
%% in the priv directory of an empty erx_bt application directory put first on the code
%% path, since the host build has none.
with_patch(Bytes, Case) ->
    Dir = filename:join([os:getenv("TMPDIR", "/tmp"), "erx_bt_group_tests", "erx_bt"]),
    Ebin = filename:join(Dir, "ebin"),
    ok = filelib:ensure_path(Ebin),
    ok = filelib:ensure_path(filename:join(Dir, "priv")),
    ok = file:write_file(filename:join([Dir, "priv", "patch.hcd"]), Bytes),
    true = code:add_patha(Ebin),
    ok = application:set_env(erx_bt, patch, "patch.hcd"),
    ok = application:set_env(erx_bt, patch_manufacturer, 15),
    try
        Case()
    after
        application:unset_env(erx_bt, patch),
        application:unset_env(erx_bt, patch_manufacturer),
        code:del_path(Ebin)
    end.

%% A controller that dies while the group is ready and only advertising
%% (docs/design-recovery.md, the Bluetooth table): once nothing has been outstanding for
%% the probe interval the probe, Read Local Version Information, is written; it meets no
%% answer, so at its deadline the controller process stops and the group starts again,
%% which reaches ready once the controller answers.
a_silent_controller_is_noticed_by_the_probe_test_() ->
    {timeout, 60, fun() ->
        with_group(#{}, fun(Model) ->
            await(fun() -> lists:member({write, <<1, 16#200A:16/little, 1, 1>>}, erx_bt_line_model:log(Model)) end),
            erx_bt_line_model:answers(Model, silent),
            Probes = fun() -> [W || {write, <<1, 16#1001:16/little, 0>> = W} <- erx_bt_line_model:log(Model)] end,
            %% The bring-up wrote the same command once, to identify the controller.
            await_within(?ERX_BT_PROBE_INTERVAL_MS + 1000, fun() -> length(Probes()) =:= 2 end),
            erx_bt_line_model:answers(Model, good),
            await_within(?ERX_BT_COMMAND_TIMEOUT_MS + ?ERX_BT_CONTROLLER_HOLD_MS + 1000,
                         fun() -> resets(Model) =:= 2 end),
            await(fun is_ready/0)
        end)
    end}.

%% A controller that answers garbage: the controller process stops at the first byte no
%% H4 packet starts with, every bring-up meets the same, and the group starts again once
%% per hold without giving up; it is ready again once the controller answers well.
garbage_from_the_controller_restarts_the_group_at_its_pace_test_() ->
    {timeout, 30, fun() ->
        with_group(#{}, fun(Model) ->
            erx_bt_line_model:answers(Model, garbage),
            erx_bt_line_model:inject(Model, <<16#FF>>),
            timer:sleep(3 * ?ERX_BT_CONTROLLER_HOLD_MS + ?ERX_BT_CONTROLLER_HOLD_MS div 2),
            Resets = resets(Model),
            ?assert(Resets >= 3),
            ?assert(Resets =< 5),
            erx_bt_line_model:answers(Model, good),
            await_within(2 * ?ERX_BT_CONTROLLER_HOLD_MS + 1000, fun is_ready/0)
        end)
    end}.

%% Ending the group leaves none of its registered processes behind: the helper returns
%% only once the supervisor, the link supervisor, the line's reader and writer and the
%% controller process are gone, so the next start never finds one registered. Checked
%% straight after each of many starts, with a link connected so the link supervisor has a
%% child to end.
group_teardown_leaves_nothing_registered_test() ->
    Names = [erx_bt_host_sup, erx_bt_link_sup, erx_bt_line_rx, erx_bt_line_tx, erx_bt_hci],
    with_store(fun() ->
        [begin
             with_controller_group(#{}, fun(Model) -> connect(Model, 16#40) end),
             ?assertEqual([], [Name || Name <- Names, whereis(Name) =/= undefined])
         end || _ <- lists:seq(1, 50)]
    end).

%% The identity address: 10,000 drawn from the generator all have the static form.
static_addresses_test() ->
    [begin
         {ok, <<2#11:2, Random:46>>} = erx_bt_store:static_address(<<(rand:uniform(1 bsl 48) - 1):48>>),
         ?assert(Random =/= 0 andalso Random =/= 1 bsl 46 - 1)
     end || _ <- lists:seq(1, 10000)],
    ?assertEqual(retry, erx_bt_store:static_address(<<0:48>>)),
    ?assertEqual(retry, erx_bt_store:static_address(<<16#3F, 16#FF, 16#FF, 16#FF, 16#FF, 16#FF>>)).

%% erx_bt_adv: the Flags alone with no UUIDs; the lists of each width; the name whole or
%% shortened at a character boundary; the appearance only where it fits.
advertising_data_test() ->
    ?assertEqual(#{advertising_data => <<2, 1, 6>>, scan_response_data => <<3, 9, "bt", 3, 16#19, 16#C1, 3>>},
                 erx_bt_adv:data(#{uuids => [], name => <<"bt">>, appearance => 16#03C1})),
    #{advertising_data := Data} = erx_bt_adv:data(#{uuids => [<<16#0F, 16#18>>, <<5, 0:112, 16#80>>], name => <<>>, appearance => 0}),
    ?assertEqual(<<2, 1, 6, 3, 3, 16#0F, 16#18, 17, 7, 5, 0:112, 16#80>>, Data),
    %% A 128-bit UUID of a value below 0x10000 is listed at its width, beside a 16-bit one
    %% of the same value.
    #{advertising_data := Same} = erx_bt_adv:data(#{uuids => [<<5, 0>>, <<5, 0:120>>], name => <<>>, appearance => 0}),
    ?assertEqual(<<2, 1, 6, 3, 3, 5, 0, 17, 7, 5, 0:120>>, Same),
    %% The sets the manifest check's test (test/host/manifest_domains_test.rb,
    %% test_a_ble_served_set_has_distinct_uuids_and_fits_the_advertising_data) admits and
    %% refuses: a 128-bit UUID and four 16-bit ones fill 31 octets, a fifth is badarg, so the
    %% check and this module count alike.
    Shorts = [<<N, 16#FE>> || N <- lists:seq(0, 4)],
    Fits = #{uuids => [<<1:128>> | lists:sublist(Shorts, 4)], name => <<>>, appearance => 0},
    #{advertising_data := Full} = erx_bt_adv:data(Fits),
    ?assertEqual(?ERX_HCI_ADVERTISING_DATA_MAX, byte_size(Full)),
    ?assertError(badarg, erx_bt_adv:data(Fits#{uuids := [<<1:128>> | Shorts]})),
    ?assertError(badarg, erx_bt_adv:data(Fits#{uuids := [<<5, 0:120>> | Shorts]})),
    Long = binary:copy(<<"a">>, 28),
    #{scan_response_data := Short} = erx_bt_adv:data(#{uuids => [], name => <<Long/binary, "\xc3\xa9\xc3\xa9">>,
                                                       appearance => 0}),
    ?assertEqual(<<29, 8, Long/binary>>, Short),
    ?assertError(badarg, erx_bt_adv:data(#{uuids => [<<0:120, 16#80>>, <<0:120, 16#40>>], name => <<>>, appearance => 0})).

%% Helpers.

%% Runs Case with the store, the group over a fresh model, ready, then ends them.
with_group(Options, Case) ->
    with_store(fun() -> with_controller_group(Options, Case) end).

%% Runs Case with the controller group (erx_bt_host_sup) over a fresh model, ready, then
%% ends both.
with_controller_group(Options, Case) ->
    Model = erx_bt_line_model:start(Options),
    {ok, Group} = erx_bt_host_sup:start_link(erx_bt_line_model:open(Model)),
    unlink(Group),
    try
        await(fun is_ready/0),
        Case(Model)
    after
        end_group(Group),
        erx_bt_line_model:stop(Model)
    end.

%% Kills the group's supervisor and returns once it and every process under it have
%% exited: killing it ends its children only as each receives the signal, and the link
%% supervisor ends its own children before it exits, so a next start races the names.
end_group(Group) ->
    Monitors = [monitor(process, Pid) || Pid <- [Group | group_processes(Group)]],
    exit(Group, kill),
    [receive {'DOWN', Monitor, process, _, _} -> ok after ?WAIT_MS -> error(group_not_ended) end
     || Monitor <- Monitors],
    ok.

%% The group's children (a child the group is restarting has no pid), and the links
%% under the link supervisor.
group_processes(Group) ->
    Children = [Pid || {_, Pid, _, _} <- supervisor:which_children(Group), is_pid(Pid)],
    Links = [Pid || {_, Pid, _, _} <- supervisor:which_children(erx_bt_link_sup), is_pid(Pid)],
    Children ++ Links.

%% The store, and a stand-in for the registry, which answers `advertised` with
%% ?ADVERTISED and each link's `join` with the GAP and GATT services alone, and takes
%% what the links send it.
with_store(Case) -> with_store(fun erx_bt_store:start_link/0, Case).

%% The same with the store StartStore starts, which registers it as erx_bt_store and
%% answers {ok, Pid}.
with_store(StartStore, Case) ->
    {ok, Store} = StartStore(),
    unlink(Store),
    Registry = spawn(fun registry/0),
    true = register(erx_gatt_srv, Registry),
    try Case()
    after
        exit(Registry, kill),
        exit(Store, kill),
        wait_unregistered(erx_gatt_srv),
        wait_unregistered(erx_bt_store)
    end.

registry() ->
    receive
        {'$gen_call', From, advertised} -> gen_server:reply(From, ?ADVERTISED);
        {'$gen_call', From, {join, _Conn, _Info}} -> gen_server:reply(From, #{table => erx_gatt_db:build(?GAP, []), values => #{}});
        _ -> ok
    end,
    registry().

%% A stand-in for the store that answers the identity address and holds every link's
%% resolve call unanswered.
holding_store() ->
    {ok, Address} = erx_bt_store:static_address(<<16#C1, 2, 3, 4, 5, 6>>),
    Store = spawn(fun() -> holding_store(Address) end),
    true = register(erx_bt_store, Store),
    {ok, Store}.

holding_store(Address) ->
    receive
        {'$gen_call', From, address} -> gen_server:reply(From, Address);
        _ -> ok
    end,
    holding_store(Address).

%% The controller's messages traced entering Link's mailbox, once every trace message of
%% Link's has been delivered; the case has traced Link's 'receive' before the first.
received_from_controller(Link) ->
    Ref = erlang:trace_delivered(Link),
    receive {trace_delivered, Link, Ref} -> received_from_controller(Link, 0) end.

received_from_controller(Link, Count) ->
    receive
        {trace, Link, 'receive', {hci, _}} -> received_from_controller(Link, Count + 1);
        {trace, Link, 'receive', _} -> received_from_controller(Link, Count)
    after 0 -> Count
    end.

wait_unregistered(Name) -> await(fun() -> whereis(Name) =:= undefined end).

is_ready() ->
    try erx_bt_hci:facts() of #{ready := Ready} -> Ready =/= none
    catch exit:_ -> false
    end.

%% The address the Nth LE Set Random Address wrote.
await_address(Model, N) ->
    Addresses = fun() -> [A || {write, <<1, 16#2005:16/little, 6, A:6/binary>>} <- erx_bt_line_model:log(Model)] end,
    await(fun() -> length(Addresses()) >= N end),
    lists:nth(N, Addresses()).

%% Each start's line events up to its first read.
starts(Log) ->
    Events = [E || E <- Log, lists:member(E, [reset, reset_done, read, read_at_reset])],
    [lists:sublist(Start, 3) || Start <- split_at_resets(Events)].

split_at_resets([]) -> [];
split_at_resets([reset | Rest]) ->
    {Start, Later} = lists:splitwith(fun(E) -> E =/= reset end, Rest),
    [[reset | Start] | split_at_resets(Later)].

%% A connection on Handle from the model controller, and its link process.
connect(Model, Handle) ->
    erx_bt_line_model:inject(Model, <<4, 16#3E, 19, 1, 0, Handle:16/little, 1, 0, 1, 2, 3, 4, 5, 6,
                                      24:16/little, 0:16, 400:16/little, 0>>),
    await(fun() -> length(supervisor:which_children(erx_bt_link_sup)) =:= 1 end),
    [{_, Link, _, _}] = supervisor:which_children(erx_bt_link_sup),
    Link.

%% An ACL packet for Handle holding one LE signaling Information Request (L2CAP 4.10),
%% which the link answers with one packet, its Command Reject (4.1).
information_request(Handle) ->
    Request = <<6:16/little, 5:16/little, 16#0A, 1, 2:16/little, 1:16/little>>,
    <<2, (Handle bor 16#2000):16/little, (byte_size(Request)):16/little, Request/binary>>.

%% HCI_Disconnect of Handle with Reason as the controller process writes it.
disconnect(Handle, Reason) -> <<1, 16#0406:16/little, 3, Handle:16/little, Reason>>.

acl_writes(Model) -> length([W || {write, <<2, _/binary>> = W} <- erx_bt_line_model:log(Model)]).

await(Done) -> await(Done, ?WAIT_MS div 10).

await_within(Milliseconds, Done) -> await(Done, Milliseconds div 10).

%% The line resets the model has answered or begun, one per start of the group.
resets(Model) -> length([reset || reset <- erx_bt_line_model:log(Model)]).

await(_Done, 0) -> error(timeout);
await(Done, Tries) ->
    case Done() of
        true -> ok;
        false -> timer:sleep(10), await(Done, Tries - 1)
    end.

%% proc_lib's crash report hands format_status/1 the reason alone (docs/design-log.md,
%% "Reports carry no term"), and the controller's and a link's callbacks answer it
%% without crashing, since a crashed callback shows no reason at all. The Bluetooth
%% domain takes the report filter, which hides the reason's terms.
format_status_takes_a_reason_alone_test() ->
    Status = #{reason => {badmatch, <<1, 2, 3>>}},
    [?assertMatch(#{reason := _}, Mod:format_status(Status)) || Mod <- [erx_bt_hci, erx_bt_link]].
