%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The `wifi` tree's `ctl` through a real erx_fs grant of erx_wifi_fs_tree over the file
%% service erx_wifi_fs (docs/design-wifi.md, "Control and inspection"; docs/design-files.md,
%% "Waiting requests"), with a stand-in station registered as erx_wifi_station that
%% tells the test each command it takes and answers when the test says. Each wait the
%% cases assert on has a deadline of 1 s.
-module(erx_wifi_fs_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(NOFID, 16#ffffffff).

%% Fixtures --------------------------------------------------------------------

%% The service, a stand-in station and a grant of the tree with fid 1 at the root.
service() ->
    [kill(Old) || Name <- [erx_wifi_fs, erx_wifi_station], Old <- [whereis(Name)], is_pid(Old)],
    Test = self(),
    Station = spawn(fun() -> station_loop(Test) end),
    true = register(erx_wifi_station, Station),
    {ok, Fs} = erx_wifi_fs:start_link(),
    unlink(Fs),
    Grant = started(erx_fs:start_link(erx_wifi_fs_tree, Fs, rw)),
    unlink(pid(Grant)),
    {ok, _} = call(Grant, {attach, 1, ?NOFID, <<"user">>, <<"wifi">>, 0}),
    #{fs => Fs, grant => Grant, station => Station}.

stop(#{grant := Grant} = Service) ->
    [kill(Pid) || Pid <- maps:values(Service#{grant := pid(Grant)}), is_process_alive(Pid)],
    ok.

kill(Pid) ->
    Monitor = monitor(process, Pid),
    exit(Pid, kill),
    receive {'DOWN', Monitor, _, _, _} -> ok end.

%% The stand-in station: each ctl call is told to the test with its caller, whom the test
%% answers with answer/2.
station_loop(Test) ->
    receive {'$gen_call', From, {ctl, Command}} -> Test ! {ctl, From, Command} end,
    station_loop(Test).

%% The command the station took next and its caller, or none within Timeout.
taken(Timeout) ->
    receive {ctl, From, Command} -> {Command, From} after Timeout -> none end.

answer(From, Answer) ->
    gen_server:reply(From, Answer).

%% ctl opened for writing at Fid.
open_ctl(Grant, Fid) ->
    {ok, _} = call(Grant, {walk, 1, Fid, [<<"ctl">>]}),
    {ok, _, _} = call(Grant, {lopen, Fid, ?ERX_P9_O_WRONLY}),
    ok.

%% A write of Bytes to ctl at a fresh fid, sent: its alias.
write(Grant, Fid, Bytes) ->
    ok = open_ctl(Grant, Fid),
    send(Grant, {write, Fid, 0, Bytes}).

%% A write the tree refuses or answers without the station.
write_now(Grant, Fid, Bytes) ->
    reply_within(write(Grant, Fid, Bytes), 1000).

call(Grant, Request) ->
    case reply_within(send(Grant, Request), 1000) of
        none -> erlang:error({no_reply, Request});
        Reply -> Reply
    end.

send(Grant, Request) ->
    Alias = alias([reply]),
    to(Grant, {erx_9p, Alias, self(), Request}),
    Alias.

reply_within(Alias, Timeout) ->
    receive {erx_9p, Alias, Reply} -> Reply after Timeout -> none end.

%% Cases -----------------------------------------------------------------------

%% A scan is answered at the scan's end, not when the station takes it, and a second
%% scan written meanwhile waits too, without the first holding up the grant.
a_scan_is_answered_at_the_scans_end_test() ->
    #{grant := Grant} = S = service(),
    First = write(Grant, 2, <<"scan\n">>),
    {scan, FirstFrom} = taken(1000),
    ?assertEqual(none, reply_within(First, 200)),
    Second = write(Grant, 3, <<"scan">>),
    {scan, SecondFrom} = taken(1000),
    answer(FirstFrom, ok),
    answer(SecondFrom, ok),
    ?assertMatch({ok, 5, _}, reply_within(First, 1000)),
    ?assertMatch({ok, 4, _}, reply_within(Second, 1000)),
    stop(S).

%% The station's refusal fails the write: enxio for a scan with the radio down.
the_stations_refusal_fails_the_write_test() ->
    #{grant := Grant} = S = service(),
    Write = write(Grant, 2, <<"scan">>),
    {scan, From} = taken(1000),
    answer(From, {error, enxio}),
    ?assertEqual({error, enxio}, reply_within(Write, 1000)),
    stop(S).

%% `country CC` reaches the station as two upper-case letters and is answered when the
%% station answers; ebusy and einval from the station fail the write.
country_is_answered_when_the_station_answers_test() ->
    #{grant := Grant} = S = service(),
    Write = write(Grant, 2, <<"country DE\n">>),
    {{country, <<"DE">>}, From} = taken(1000),
    ?assertEqual(none, reply_within(Write, 200)),
    answer(From, ok),
    ?assertMatch({ok, 11, _}, reply_within(Write, 1000)),
    [begin
         Refused = write(Grant, Fid, <<"country\tFR">>),
         {{country, <<"FR">>}, Again} = taken(1000),
         answer(Again, {error, Error}),
         ?assertEqual({error, Error}, reply_within(Refused, 1000))
     end || {Fid, Error} <- [{3, ebusy}, {4, einval}]],
    stop(S).

%% A country that is not exactly two letters A to Z, and any malformed line, fail with
%% einval and never reach the station.
malformed_lines_never_reach_the_station_test() ->
    #{grant := Grant} = S = service(),
    Lines = [<<"country de">>, <<"country DEU">>, <<"country D">>, <<"country">>, <<"country D1">>,
             <<"country DE extra">>, <<"Country DE">>, <<"scan now">>, <<"scan\n\n">>, <<"sc\ran">>,
             <<"scan", 0>>, <<>>, <<"\n">>, <<"country DE", 16#7f>>, <<"fly">>],
    [?assertEqual({Line, {error, einval}}, {Line, write_now(Grant, Fid, Line)})
     || {Fid, Line} <- lists:zip(lists:seq(2, length(Lines) + 1), Lines)],
    ?assertEqual(none, taken(200)),
    stop(S).

%% A line over svc_ctl_max fails with einval, though its words are a command.
a_line_over_svc_ctl_max_never_reaches_the_station_test() ->
    #{grant := Grant} = S = service(),
    Long = <<"scan", (binary:copy(<<" ">>, ?ERX_SVC_CTL_MAX - 4))/binary, "\n">>,
    ?assertEqual({error, einval}, write_now(Grant, 2, Long)),
    ?assertEqual(none, taken(200)),
    Longest = binary:part(Long, 0, ?ERX_SVC_CTL_MAX),
    Write = write(Grant, 3, Longest),
    {scan, From} = taken(1000),
    answer(From, ok),
    ?assertMatch({ok, ?ERX_SVC_CTL_MAX, _}, reply_within(Write, 1000)),
    stop(S).

%% Every command of the table reaches the station as erx_wifi_sta:command() names it: an
%% SSID of 32 bytes, bytes past 0x7f among them, is taken whole, a copy; `-` is every
%% known network, and `open` alone a network of that name.
every_command_of_the_table_reaches_the_station_test() ->
    #{grant := Grant} = S = service(),
    Longest = binary:copy(<<16#e9>>, ?ERX_IEEE80211_SSID_MAX),
    Commands = [{<<"ssid home">>, {ssid, <<"home">>}}, {<<"ssid\thome open\n">>, {ssid_open, <<"home">>}},
                {<<"ssid open">>, {ssid, <<"open">>}}, {<<"ssid -">>, ssid_any}, {<<"leave">>, leave},
                {<<"names">>, names}, {<<"reconfigure\n">>, reconfigure},
                {<<"ssid ", Longest/binary>>, {ssid, Longest}}],
    [begin
         _ = write(Grant, Fid, Line),
         {Taken, From} = taken(1000),
         ?assertEqual({Line, Command}, {Line, Taken}),
         answer(From, ok)
     end || {Fid, {Line, Command}} <- lists:zip(lists:seq(2, length(Commands) + 1), Commands)],
    {ok, {ssid, Copy}} = erx_wifi_fs:parse(0, <<"ssid ", Longest/binary>>),
    ?assertEqual(?ERX_IEEE80211_SSID_MAX, binary:referenced_byte_size(Copy)),
    stop(S).

%% An `ssid` line that names no SSID the table takes fails with einval and never reaches
%% the station: a name past 32 bytes, one with a control byte or DEL, `-` with `open`, a
%% missing or extra word; so do `leave`, `names` and `reconfigure` with a word after.
malformed_ssid_lines_never_reach_the_station_test() ->
    #{grant := Grant} = S = service(),
    Lines = [<<"ssid ", (binary:copy(<<"a">>, ?ERX_IEEE80211_SSID_MAX + 1))/binary>>,
             <<"ssid ho", 27, "[2Jme">>, <<"ssid home", 16#7f>>, <<"ssid ho\rme open">>, <<"ssid - open">>,
             <<"ssid">>, <<"ssid home open now">>, <<"ssid home closed">>, <<"SSID home">>, <<"leave home">>,
             <<"names now">>, <<"reconfigure all">>],
    [?assertEqual({Line, {error, einval}}, {Line, write_now(Grant, Fid, Line)})
     || {Fid, Line} <- lists:zip(lists:seq(2, length(Lines) + 1), Lines)],
    ?assertEqual(none, taken(200)),
    stop(S).

%% ctl opens for writing alone, and the root lists it.
ctl_opens_for_writing_alone_test() ->
    #{grant := Grant} = S = service(),
    {ok, _} = call(Grant, {walk, 1, 2, [<<"ctl">>]}),
    ?assertEqual({error, eacces}, call(Grant, {lopen, 2, 0})),
    ?assertEqual({error, eacces}, call(Grant, {lopen, 2, ?ERX_P9_O_RDWR})),
    ?assertEqual({error, enoent}, call(Grant, {walk, 1, 3, [<<"status">>]})),
    stop(S).

%% A flush of a write the station holds waits for the station's answer, which settles it;
%% a grant that ends drops its writes, and the station's late answer ends nothing.
a_flushed_scan_is_settled_by_the_stations_answer_test() ->
    #{grant := Grant, fs := Fs} = S = service(),
    Write = write(Grant, 2, <<"scan">>),
    {scan, From} = taken(1000),
    Flush = send(Grant, {flush, Write}),
    ?assertEqual(none, reply_within(Flush, 200)),
    answer(From, ok),
    ?assertMatch({ok, 4, _}, reply_within(Write, 1000)),
    ?assertEqual(ok, reply_within(Flush, 1000)),
    _ = write(Grant, 3, <<"scan">>),
    {scan, Late} = taken(1000),
    kill(pid(Grant)),
    answer(Late, ok),
    %% The service has taken the late answer, which it ignores, before this call.
    ?assertEqual({error, einval}, gen_server:call(Fs, ping, 1000)),
    ?assert(is_process_alive(Fs)),
    stop(S).

%% The station's end ends the file service, and so the domain.
the_stations_end_ends_the_file_service_test() ->
    #{grant := Grant, fs := Fs, station := Station} = S = service(),
    Monitor = monitor(process, Fs),
    _ = write(Grant, 2, <<"scan">>),
    {scan, _} = taken(1000),
    exit(Station, kill),
    ?assertMatch({'DOWN', Monitor, _, _, _}, receive {'DOWN', Monitor, _, _, _} = Down -> Down after 1000 -> none end),
    stop(S).

%% The top supervisor starts only the mint, which names itself before the stack starts.
the_top_starts_the_mint_alone_test() ->
    {ok, {_Flags, Children}} = erx_wifi_top:init([]),
    ?assertEqual([erx_wifi_tree_mint], [Id || #{id := Id} <- Children]).

%% Grants ----------------------------------------------------------------

%% A grant as its owner's start answered it, {Owner, GrantNo}.
started({ok, Owner, Handle}) ->
    {Owner, erx_fs:handle_number(Handle)}.

pid({Owner, _No}) -> Owner.

%% A frame sent to a grant, as a client of the owner's own domain sends it.
to({Owner, No}, Frame) ->
    Owner ! {No, Frame}.
