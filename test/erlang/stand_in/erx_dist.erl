%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% erXos's erx_dist as the host tests of a protocol owner that checks a frame's origin
%% see it on stock's emulator: owner/1 answers the creation a pid or reference carries,
%% as the BIF erx_dist:owner/1 does, so a name a test builds for another node is that
%% domain's. Stock delivers every message bare, so a test plays the connection and puts
%% a frame of another domain in the envelope of edit 16 itself. export/3 takes every
%% export, as the export table of a domain with no peers to refuse would.

-module(erx_dist).

-export([owner/1, export/3, send_notify/2, refuse/2]).

-spec export(pid(), [send], pos_integer()) -> ok.
export(_Pid, _Rights, _Peer) ->
    ok.

-spec owner(pid() | reference()) -> non_neg_integer().
owner(Pid) when is_pid(Pid) ->
    %% A host test stands a process in for another domain's by naming its domain.
    case persistent_term:get({erx_dist, Pid}, undefined) of
        undefined -> creation(Pid);
        Domain -> Domain
    end;
owner(Ref) when is_reference(Ref) ->
    creation(Ref).

creation(Pid) when is_pid(Pid) ->
    %% NEW_PID_EXT behind its node's SMALL_ATOM_UTF8_EXT, as stock writes it.
    <<131, 88, 119, Length, _Node:Length/binary, _Id:32, _Serial:32, Creation:32>> = term_to_binary(Pid),
    Creation;
creation(Ref) when is_reference(Ref) ->
    %% NEWER_REFERENCE_EXT, likewise.
    <<131, 90, _Count:16, 119, Length, _Node:Length/binary, Creation:32, _Ids/binary>> = term_to_binary(Ref),
    Creation.

%% erx_dist:send_notify/2 over a stand-in connection: a domain refuse/2 set refusing
%% refuses every send to its names, and once refuse/2 sets it taking sends again each
%% sender it refused receives {erx_lane_ready, Node} once, Node being the refused
%% name's, as ERTS's notify sends it.
-spec send_notify(pid() | reference(), term()) -> ok | nosuspend.
send_notify(Dest, Message) ->
    Domain = owner(Dest),
    case persistent_term:get({?MODULE, refusing, Domain}, false) of
        false ->
            erlang:send(Dest, Message),
            ok;
        true ->
            Waiting = persistent_term:get({?MODULE, waiting, Domain}, []),
            persistent_term:put({?MODULE, waiting, Domain}, lists:usort([{self(), node(Dest)} | Waiting])),
            nosuspend
    end.

-spec refuse(non_neg_integer(), boolean()) -> ok.
refuse(Domain, true) ->
    persistent_term:put({?MODULE, refusing, Domain}, true);
refuse(Domain, false) ->
    persistent_term:put({?MODULE, refusing, Domain}, false),
    Waiting = persistent_term:get({?MODULE, waiting, Domain}, []),
    _ = persistent_term:erase({?MODULE, waiting, Domain}),
    lists:foreach(fun({Sender, Node}) -> Sender ! {erx_lane_ready, Node} end, Waiting).
