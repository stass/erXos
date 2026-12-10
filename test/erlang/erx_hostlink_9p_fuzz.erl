%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_hostlink_9p_fuzz).
-moduledoc """
The fuzz target of the host link's 9P bridge core, `erx_hostlink_9p`, run by
tools/fuzz/erx_hostlink_9p.rb on stock's emulator.

Each round drives a fresh bridge, with a pool of three fids and two stand-in
owners, through a run of events: 9P2000.L requests as a host sends them,
with random fids, tags and fields, some with their bytes flipped, cut or
replaced by random bytes; replies of the owners, well formed or not, to the
records the bridge sent and to references it never made; and owners that
end. After every step it checks what the bridge promises: it never crashes,
every message it sends the host is one 9P2000.L reply within the session's
msize, the record grammar takes every record it sends an owner without
raising, and its fid table, tags and requests stay within their bounds.

It also checks the order of the answers as a host sees them: it keeps the
tags the host has in use, from each message the bridge admitted (one it did
not count as discarded) until its answer. A version the bridge admits ends
every other tag in use, whose answers the host no longer awaits. An answer
on a tag not in use fails; a flush's answer fails while the request it
names, or an earlier flush of it, is unanswered. At each round's end the
owners answer everything they still hold, after which every message the
bridge admitted must have been answered and nothing be in flight.
""".

-export([run/1]).

-define(MSIZE, 8192).
-define(POOL, 3).
-define(ROUNDS, 400).
-define(STEPS, 300).
-define(NOFID, 16#ffffffff).
%% The counts of messages the bridge discards unanswered, or answers at once.
-define(DISCARDS, [tag_in_use, tags_full, not_request, malformed, versioning]).

%% The host's tags in use, each a request or a flush with the tag of the
%% request it ends in, at its place in the order; what the owners hold, as
%% {Owner, Ref, Record}, a cancel among them; the session's msize.
-record(fuzz, {bridge, owners, held = [], host = #{}, next = 0, msize = ?MSIZE}).

run([Seed]) ->
    rand:seed(exsss, {9, 4, list_to_integer(Seed)}),
    [A, B] = Owners = [spawn(fun() -> receive stop -> ok end end) || _ <- [a, b]],
    Trees = fun(<<"a">>) -> {ok, {A, 1}, <<"a">>}; (<<"b">>) -> {ok, {B, 1}, <<"b">>}; (_) -> error end,
    Options = #{trees => Trees, pool => ?POOL, ref => fun make_ref/0, clock => fun() -> {1, 2} end},
    lists:foreach(fun(_) -> round(#fuzz{bridge = erx_hostlink_9p:new(Options), owners = Owners}) end,
                  lists:seq(1, ?ROUNDS)),
    io:format("fuzz: ~b rounds ok~n", [?ROUNDS]).

round(F) ->
    F1 = host(erx_9p:encode(0, {version, ?MSIZE, <<"9P2000.L">>}), F),
    F2 = lists:foldl(fun(_, Acc) -> event(Acc) end, F1, lists:seq(1, ?STEPS)),
    #fuzz{host = Host, bridge = Bridge} = drain(F2),
    map_size(Host) =:= 0 orelse erlang:error({unanswered, Host}),
    #{awaited := 0, closing := 0} = erx_hostlink_9p:info(Bridge).

%% The owners answer what they still hold until they hold nothing.
drain(#fuzz{held = []} = F) -> F;
drain(#fuzz{held = [{_, Ref, _} | _]} = F) -> drain(reply(Ref, F)).

event(#fuzz{held = Held, owners = Owners} = F) ->
    case rand:uniform(40) of
        N when N =< 20, Held =/= [] -> reply(element(2, pick(Held)), F);
        37 -> step({reply, make_ref(), pick(answers())}, F);
        38 -> owner_down(pick(Owners), F);
        _ -> host(host_bytes(F), F)
    end.

owner_down(Owner, #fuzz{held = Held} = F) ->
    step({owner_down, Owner}, F#fuzz{held = [H || {O, _, _} = H <- Held, O =/= Owner]}).

%% An owner's answer to the record it holds under Ref; a cancel has none.
reply(Ref, #fuzz{held = Held} = F) ->
    {value, {_, _, Record}, Rest} = lists:keytake(Ref, 2, Held),
    case Record of
        {cancel, _} -> F#fuzz{held = Rest};
        _ -> step({reply, Ref, pick(answers())}, F#fuzz{held = Rest})
    end.

%% A host message: its tag is taken in use before the step when the bridge
%% may admit it; a step that discarded it, or answered it at once as one it
%% refuses, changed nothing else the host awaits.
host(Bytes, #fuzz{bridge = B, host = Host, next = Next, msize = Msize} = F) ->
    Taken = case erx_9p:decode(Bytes, Msize) of
                {ok, Tag, Request} when not is_map_key(Tag, Host), element(1, Request) =/= reply ->
                    (case Request of
                         {version, M, _} when M >= 4096 -> #{};
                         _ -> Host
                     end)#{Tag => taken(Request, Host, Next)};
                {error, {malformed, Tag}} when not is_map_key(Tag, Host) ->
                    Host#{Tag => {request, Next}};
                _ ->
                    Host
            end,
    F1 = step({host, Bytes}, F#fuzz{host = Taken, next = Next + 1}),
    case discards(F1#fuzz.bridge) > discards(B) of
        true -> F1#fuzz{host = Host};
        false -> F1
    end.

taken({flush, Old}, Host, Next) ->
    case Host of
        #{Old := {request, _}} -> {flush, Old, Next};
        #{Old := {flush, Target, _}} -> {flush, Target, Next};
        #{} -> {flush, none, Next}
    end;
taken(_Request, _Host, Next) ->
    {request, Next}.

discards(B) ->
    Counts = maps:get(counts, erx_hostlink_9p:info(B)),
    lists:sum([maps:get(Why, Counts, 0) || Why <- ?DISCARDS]).

step(Event, #fuzz{bridge = B} = F) ->
    {B1, Effects} = erx_hostlink_9p:step(Event, B),
    F1 = lists:foldl(fun effect/2, F#fuzz{bridge = B1}, Effects),
    check_bounds(erx_hostlink_9p:info(B1)),
    F1.

effect({host, Bytes}, #fuzz{host = Host, msize = Msize} = F) ->
    byte_size(Bytes) =< Msize orelse erlang:error({too_long, Bytes}),
    {ok, Tag, {reply, Operation, Reply}} = case erx_9p:decode(Bytes, Msize) of
                                               {ok, _, {reply, _, _}} = Decoded -> Decoded;
                                               Other -> erlang:error({not_a_reply, Other})
                                           end,
    case Host of
        #{Tag := {flush, Target, Seq}} ->
            [erlang:error({flush_before_its_target, Tag}) || #{Target := {request, S}} <- [Host], S < Seq],
            [erlang:error({flush_out_of_order, Tag}) || _ := {flush, T, S} <- Host, T =:= Target, S < Seq];
        #{Tag := _} ->
            ok;
        #{} ->
            erlang:error({tag_not_in_use, Tag})
    end,
    F#fuzz{host = maps:remove(Tag, Host), msize = msize(Operation, Reply, Msize)};
effect({record, Owner, Ref, Record}, #fuzz{held = Held, owners = Owners} = F) ->
    true = lists:member(Owner, Owners),
    case erx_file_grammar:decode(owner, setelement(2, Record, Ref)) of
        {ok, _} -> ok;
        {error, einval} -> ok
    end,
    F#fuzz{held = Held ++ [{Owner, Ref, Record}]};
effect({cancel, Owner, Ref}, #fuzz{held = Held} = F) ->
    F#fuzz{held = Held ++ [{Owner, make_ref(), {cancel, Ref}}]};
effect({monitor, Owner}, #fuzz{owners = Owners} = F) ->
    true = lists:member(Owner, Owners),
    F.

%% The msize the host decodes with: the one a version agreed on.
msize(version, {ok, Agreed, <<"9P2000.L">>}, _) -> Agreed;
msize(version, {ok, _, _}, _) -> ?MSIZE;
msize(_, _, Msize) -> Msize.

check_bounds(#{fids := Fids, tags := Tags, requests := Requests} = Info) ->
    case Fids =< ?POOL andalso Tags =< 128 andalso Requests =< 64 of
        true -> ok;
        false -> erlang:error({out_of_bounds, Info})
    end.

%% A request's bytes, valid or damaged.
host_bytes(F) ->
    Tag = rand:uniform(80) - 1,
    %% A field the codec refuses, such as a name of "..", has no bytes to send.
    Valid = try erx_9p:encode(Tag, request(F))
            catch error:badarg -> erx_9p:encode(Tag, {clunk, 1})
            end,
    case rand:uniform(8) of
        1 -> rand:bytes(rand:uniform(40));
        2 -> flip(Valid);
        3 -> binary:part(Valid, 0, rand:uniform(byte_size(Valid)));
        _ -> Valid
    end.

flip(Bytes) ->
    At = rand:uniform(byte_size(Bytes)) - 1,
    <<Head:At/binary, Byte, Tail/binary>> = Bytes,
    <<Head/binary, (Byte bxor rand:uniform(255)), Tail/binary>>.

request(#fuzz{host = Host}) ->
    Fid = fun() -> rand:uniform(6) - 1 end,
    Name = fun() -> pick([<<"a">>, <<"f">>, <<"..">>, <<".">>, <<"x">>]) end,
    Version = fun() -> {version, pick([4095, 4096, 8192, 65560]), pick([<<"9P2000.L">>, <<"9P2000">>])} end,
    %% Requests that make fids come three times as often, so the fid table fills.
    Attach = fun() -> {attach, Fid(), pick([?NOFID, 3]), <<"u">>, pick([<<"a">>, <<"b">>, <<"c">>]), 0} end,
    Walk = fun() -> {walk, pick([Fid(), Fid(), ?NOFID]), Fid(), [Name() || _ <- lists:seq(1, rand:uniform(4) - 1)]} end,
    Requests = [Attach, Attach, Attach, Walk, Walk, Walk,
                fun() -> {auth, Fid(), <<"u">>, <<"a">>, 0} end,
                fun() -> {lopen, Fid(), pick([0, 1, 2, 3, 8#100000])} end,
                fun() -> {read, Fid(), rand:uniform(100), pick([1, 100, 8192, 65536])} end,
                fun() -> {readdir, Fid(), 0, pick([1, 8192, 65536])} end,
                fun() -> {write, Fid(), 0, rand:bytes(rand:uniform(64))} end,
                fun() -> {clunk, Fid()} end,
                fun() -> {remove, Fid()} end,
                fun() -> {rename, Fid(), Fid(), Name()} end,
                fun() -> {flush, flushed_tag(Host)} end,
                fun() -> {flush, flushed_tag(Host)} end,
                fun() -> {renameat, Fid(), Name(), Fid(), Name()} end,
                fun() -> {xattrwalk, Fid(), Fid(), <<>>} end,
                fun() -> {getattr, Fid(), 16#3fff} end,
                fun() -> {lock, Fid(), pick([0, 1, 2, 7]), 1, 0, 10, 4, <<"c">>} end,
                fun() -> {getlock, Fid(), pick([0, 1, 9]), 0, 10, 4, <<"c">>} end,
                fun() -> {setattr, Fid(), #{valid => rand:uniform(511), mode => 8#100644, uid => 0, gid => 0,
                                            size => rand:uniform(1 bsl 62), atime_sec => 1, atime_nsec => 2,
                                            mtime_sec => 3, mtime_nsec => 4}} end,
                fun() -> {lcreate, Fid(), Name(), 2, 8#100644, 0} end],
    case rand:uniform(60) of
        1 -> Version();
        _ -> (pick(Requests))()
    end.

%% An owner's replies, well formed for some record or for none.
answers() ->
    Qid = {pick([0, 16#80, 2]), 0, rand:uniform(100)},
    Time = {1, 2},
    Attr = #{valid => [mode], mode => 8#100644, uid => 0, gid => 0, nlink => 1, rdev => 0, qid => Qid, size => 3,
             blksize => 4096, blocks => 1, atime => Time, mtime => Time, ctime => Time, btime => Time, gen => 0,
             data_version => 0},
    %% An open the owner made, the answer that fills the fid table, comes most often.
    lists:duplicate(6, {ok, rand:uniform(40), [Qid]}) ++
    [ok, {error, enoent}, {error, eintr}, {error, eagain}, {error, nonsense}, {ok, rand:uniform(40), [Qid]},
     {ok, rand:uniform(40), [Qid, Qid]}, {ok, rand:uniform(40), []}, {walked, place, 1, enoent, [Qid]},
     {walked, place, 0, link, [Qid]}, {ok, Qid}, {ok, <<"abc">>}, {ok, rand:bytes(9000)}, {ok, 3, 0},
     {ok, Attr}, {ok, [{7, 1, 4, <<"f">>}]}, {ok, wrlck, 0, 10, 1 bsl 40}, junk, {ok, not_a_qid, 4}].

pick(List) ->
    lists:nth(rand:uniform(length(List)), List).

%% The tag a flush names: half of them a tag the host has in use, so a flush
%% of a pending flush comes up; the rest any tag, in use or not.
flushed_tag(Host) ->
    case rand:uniform(2) of
        1 when map_size(Host) > 0 -> pick(maps:keys(Host));
        _ -> rand:uniform(80) - 1
    end.
