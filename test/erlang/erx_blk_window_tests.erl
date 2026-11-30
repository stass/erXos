%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of a block window's tie to the device process it reached first
%% (erx_blk_window): once that process has ended, every request the window takes answers
%% eio, even when a new device process runs under the name erx_blk, since a reset by any
%% route may have dropped what the old process answered ok. A window opened after the
%% restart reaches the new process. The device process here is a stand-in registered as
%% erx_blk. test/host/erx_blk_test.rb runs them on stock's emulator.

-module(erx_blk_window_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-export([far_caller/0, recording_device/1]).

-define(SECTOR, 512).

%% Each case starts with no process named erx_blk, and ends whatever stand-in it left.
window_test_() ->
    {foreach, fun() -> ok end, fun(ok) -> end_registered() end,
     [fun a_window_whose_device_ended_answers_eio/0,
      fun a_window_opened_after_a_restart_reaches_the_new_device/0,
      fun a_window_binds_on_its_first_reach/0,
      fun a_system_window_takes_no_write/0]}.

end_registered() ->
    case whereis(erx_blk) of
        undefined -> ok;
        Device -> stop_device(Device)
    end.

%% A device process stand-in under the name erx_blk: it answers each call of the contract
%% (erx_blk) with success.
start_device() ->
    Device = spawn(fun device/0),
    true = register(erx_blk, Device),
    Device.

device() ->
    receive
        {'$gen_call', From, Request} ->
            gen_server:reply(From, answer(Request)),
            device()
    end.

answer({read, current, _Sector, Count, _Accepted}) -> {ok, <<0:(Count * ?SECTOR)/unit:8>>};
answer({write, current, _Sector, _Bytes, _Accepted}) -> ok;
answer({flush, current, _Accepted}) -> ok;
answer(info) -> {ok, #{transport => virtio_mmio, capacity => 64, max_sectors => 8, flush => true, detail => #{}}}.

%% Ends Device and waits until it has ended, so erx_blk names no process.
stop_device(Device) ->
    Monitor = monitor(process, Device),
    exit(Device, kill),
    receive {'DOWN', Monitor, process, Device, _} -> ok end.

window() ->
    {ok, Window} = erx_blk_window:start_link({data, 8, 16}, {8, own_domain}),
    Window.

%% A write answered ok before the device process was replaced, then a flush after: the
%% flush cannot vouch for that write, so it is eio, and so is every later request.
a_window_whose_device_ended_answers_eio() ->
    First = start_device(),
    Window = window(),
    ?assertEqual(ok, erx_blk_window:write(Window, 0, <<1:(?SECTOR)/unit:8>>)),
    stop_device(First),
    Second = start_device(),
    ?assertEqual({error, eio}, erx_blk_window:flush(Window)),
    ?assertEqual({error, eio}, erx_blk_window:write(Window, 0, <<1:(?SECTOR)/unit:8>>)),
    ?assertEqual({error, eio}, erx_blk_window:read(Window, 0, 1)),
    ?assertEqual({ok, #{role => data, sectors => 16, max_sectors => 8, fresh => false}}, erx_blk_window:info(Window)),
    unlink(Window),
    exit(Window, kill),
    stop_device(Second).

%% A window opened after the restart binds to the new device process.
a_window_opened_after_a_restart_reaches_the_new_device() ->
    stop_device(start_device()),
    Second = start_device(),
    Window = window(),
    ?assertEqual(ok, erx_blk_window:write(Window, 0, <<1:(?SECTOR)/unit:8>>)),
    ?assertEqual(ok, erx_blk_window:flush(Window)),
    ?assertEqual({ok, <<0:(?SECTOR)/unit:8>>}, erx_blk_window:read(Window, 0, 1)),
    unlink(Window),
    exit(Window, kill),
    stop_device(Second).

%% A window that has reached no device yet binds to the first one it finds: with none
%% running a request is eio and binds nothing, and the device started next serves it.
a_window_binds_on_its_first_reach() ->
    Window = window(),
    ?assertEqual({error, eio}, erx_blk_window:read(Window, 0, 1)),
    Device = start_device(),
    ?assertEqual(ok, erx_blk_window:flush(Window)),
    unlink(Window),
    exit(Window, kill),
    stop_device(Device).

%% The system window is read-only (PW1): a write answers erofs before it reaches a device,
%% so with no device process running it is erofs and not eio, and a read reaches the device.
a_system_window_takes_no_write() ->
    {ok, Window} = erx_blk_window:start_link({system, 8, 16}, {8, own_domain}),
    ?assertEqual({error, erofs}, erx_blk_window:write(Window, 0, <<1:(?SECTOR)/unit:8>>)),
    Device = start_device(),
    ?assertEqual({error, erofs}, erx_blk_window:write(Window, 0, <<1:(?SECTOR)/unit:8>>)),
    ?assertEqual({ok, <<0:(?SECTOR)/unit:8>>}, erx_blk_window:read(Window, 0, 1)),
    unlink(Window),
    exit(Window, kill),
    stop_device(Device).

%% A break (docs/design-recovery.md, "Promises across a break") sent by the device process
%% before its answer, as the USB mass-storage function sends one before the answers its
%% class reset precedes: the window takes it ahead of that answer though its call took
%% the answer first. A clean window carries on; one holding a write that no flush has
%% covered ends with {shutdown, break}, even when the answer is the flush's own ok.
breaking_device() ->
    receive
        {'$gen_call', From = {Window, _Tag}, Request} ->
            %% A flush arrives with its medium and its caller's acceptance time.
            _ = case Request of {flush, _Medium, _Stamp} -> erx_blk_window:break(Window); _ -> ok end,
            gen_server:reply(From, answer(Request)),
            breaking_device()
    end.

bound_window(Device) ->
    {ok, Window} = erx_blk_window:start_link({drive, 0, 64}, Device, {8, own_domain}),
    unlink(Window),
    Window.

a_clean_window_crosses_a_break_test() ->
    Device = spawn(fun breaking_device/0),
    Window = bound_window(Device),
    ?assertEqual(ok, erx_blk_window:flush(Window)),
    ok = erx_blk_window:break(Window),
    ?assertEqual({ok, <<0:?SECTOR/unit:8>>}, erx_blk_window:read(Window, 0, 1)),
    ?assert(is_process_alive(Window)),
    exit(Window, kill),
    exit(Device, kill).

an_unclean_window_ends_at_a_break_while_idle_test() ->
    Device = spawn(fun breaking_device/0),
    Window = bound_window(Device),
    Monitor = monitor(process, Window),
    ?assertEqual(ok, erx_blk_window:write(Window, 0, <<0:?SECTOR/unit:8>>)),
    ok = erx_blk_window:break(Window),
    receive {'DOWN', Monitor, process, Window, Reason} -> ?assertEqual({shutdown, break}, Reason)
    after 5000 -> error(window_not_ended)
    end,
    exit(Device, kill).

an_unclean_window_ends_at_a_break_before_its_flush_s_answer_test() ->
    Device = spawn(fun breaking_device/0),
    Window = bound_window(Device),
    Monitor = monitor(process, Window),
    ?assertEqual(ok, erx_blk_window:write(Window, 0, <<0:?SECTOR/unit:8>>)),
    ?assertEqual({error, eio}, erx_blk_window:flush(Window)),
    receive {'DOWN', Monitor, process, Window, Reason} -> ?assertEqual({shutdown, break}, Reason)
    after 5000 -> error(window_not_ended)
    end,
    exit(Device, kill).

%% A break sent just after a write's ok, both queued before the window runs again: the
%% window cannot tell which came first, so it ends, never crossing a break unclean.
an_answer_and_a_later_break_queued_together_end_the_window_test() ->
    Test = self(),
    Device = spawn(fun() ->
        receive
            {'$gen_call', From = {Window, _Tag}, _Write} ->
                erlang:suspend_process(Window),
                gen_server:reply(From, ok),
                erx_blk_window:break(Window),
                erlang:resume_process(Window),
                Test ! sent,
                breaking_device()
        end
    end),
    Window = bound_window(Device),
    Monitor = monitor(process, Window),
    ?assertEqual({error, eio}, erx_blk_window:write(Window, 0, <<0:?SECTOR/unit:8>>)),
    receive {'DOWN', Monitor, process, Window, Reason} -> ?assertEqual({shutdown, break}, Reason)
    after 5000 -> error(window_not_ended)
    end,
    receive sent -> ok after 5000 -> error(not_sent) end,
    exit(Device, kill).

%% A window's limit (docs/design-storage.md, "Data model"): the smaller of its transport's
%% and what the path to its client carries, here over a transport stand-in whose limit is
%% 1,024 sectors, an SD controller's. A client in the window's own domain gets the
%% transport's; a client in another domain, the vault's file system in a domain of its own
%% or the storage domain under a driver in a domain of its own, the whole sectors of half
%% of blk_window_frame_min, 128. The window names its limit in info and answers a read or
%% a write above it einval with nothing reaching the transport.
-define(TRANSPORT_MAX, 1024).

%% A transport stand-in bound to the window: it tells the test each request it gets and
%% answers it as start_device/0's does.
recording_device(Test) ->
    receive
        {'$gen_call', From, Request} ->
            Test ! {reached, Request},
            gen_server:reply(From, answer(Request)),
            recording_device(Test)
    end.

%% A window of Role over a recording transport for Client, and the transport.
limited_window(Role, Client) ->
    Test = self(),
    Device = spawn(fun() -> recording_device(Test) end),
    {ok, Window} = erx_blk_window:start_link({Role, 0, 4096}, Device, {?TRANSPORT_MAX, Client}),
    unlink(Window),
    {Window, Device}.

%% The requests the transport took so far, oldest first.
reached() ->
    receive {reached, Request} -> [Request | reached()] after 100 -> [] end.

a_client_in_the_window_s_own_domain_gets_the_transport_s_limit_test() ->
    {Window, Device} = limited_window(data, own_domain),
    ?assertMatch({ok, #{max_sectors := ?TRANSPORT_MAX}}, erx_blk_window:info(Window)),
    ?assertMatch({ok, <<_:(?TRANSPORT_MAX * ?SECTOR)/binary>>}, erx_blk_window:read(Window, 0, ?TRANSPORT_MAX)),
    ?assertMatch([{read, current, 0, ?TRANSPORT_MAX, _}], reached()),
    ?assertEqual({error, einval}, erx_blk_window:read(Window, 0, ?TRANSPORT_MAX + 1)),
    ?assertEqual([], reached()),
    [exit(P, kill) || P <- [Window, Device]].

a_client_in_another_domain_gets_half_the_frame_floor_test() ->
    [begin
         {Window, Device} = limited_window(Role, other_domain),
         ?assertMatch({ok, #{role := Role, max_sectors := 128}}, erx_blk_window:info(Window)),
         ?assertEqual({error, einval}, erx_blk_window:read(Window, 0, 129)),
         ?assertEqual({error, einval}, erx_blk_window:write(Window, 0, <<0:(129 * ?SECTOR)/unit:8>>)),
         ?assertEqual([], reached()),
         ?assertMatch({ok, <<_:(128 * ?SECTOR)/binary>>}, erx_blk_window:read(Window, 0, 128)),
         ?assertEqual(ok, erx_blk_window:write(Window, 0, <<0:(128 * ?SECTOR)/unit:8>>)),
         ?assertMatch([{read, current, 0, 128, _}, {write, current, 0, _, _}], reached()),
         [exit(P, kill) || P <- [Window, Device]]
     end || Role <- [vault, data]],
    %% A write of the limit from the longest caller names, and a read's reply of it, each
    %% fit one frame of blk_window_frame_min bytes.
    {Pid, Alias} = far_caller(),
    Bytes = binary:copy(<<0>>, 128 * ?SECTOR),
    ?assert(erlang:external_size({'$gen_call', {Pid, [alias | Alias]}, {write, 1 bsl 64 - 1, Bytes}})
            =< ?ERX_BLK_WINDOW_FRAME_MIN),
    ?assert(erlang:external_size({[alias | Alias], {ok, Bytes}}) =< ?ERX_BLK_WINDOW_FRAME_MIN).

%% A pid and an alias of another node whose name is the longest an atom holds, 255
%% characters of four UTF-8 bytes each, the alias of the most words a reference has:
%% the largest caller names a call's envelope can carry.
far_caller() ->
    Node = unicode:characters_to_binary(lists:duplicate(255, 16#1F600)),
    Atom = <<118, (byte_size(Node)):16, Node/binary>>,
    Pid = binary_to_term(<<131, 88, Atom/binary, 1:32, 0:32, 1:32>>),
    Alias = binary_to_term(<<131, 90, 5:16, Atom/binary, 1:32, 1:32, 2:32, 3:32, 4:32, 5:32>>),
    {Pid, Alias}.
