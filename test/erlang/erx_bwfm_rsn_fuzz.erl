%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The fuzz target of erx_bwfm_rsn's reader of the association request
%% (tools/fuzz/erx_bwfm_rsn.rb; docs/design-wifi.md, "Untrusted input", fuzz_bwfm_rsn):
%% the firmware's answers to `assoc_info` and `assoc_req_ies`, built well formed and
%% then mutated (the request's length rewritten, either answer cut or extended, bytes
%% flipped), through sent/2. It returns {ok, _} or {error, _} with a reason of its
%% closed set and never raises; an accepted reply's length is within
%% bwfm_assoc_info_max and the bytes answered, and each element it returns is whole,
%% of its own id, and lies within that length.
-module(erx_bwfm_rsn_fuzz).
-export([run/1]).

-include("generated/erx_abi.hrl").

-define(ROUNDS, 50000).
-define(MIN_ACCEPTED, ?ROUNDS div 20).
-define(MAX, ?ERX_BWFM_ASSOC_INFO_MAX).
-define(REASONS, [assoc_info_short, assoc_req_len, assoc_elements]).

run([Seed]) ->
    rand:seed(exsss, {48, 244, list_to_integer(Seed)}),
    Accepted = length([ok || _ <- lists:seq(1, ?ROUNDS), round_of() =:= accepted]),
    case Accepted >= ?MIN_ACCEPTED of
        true -> io:format("fuzz: ~p rounds ok, ~p accepted~n", [?ROUNDS, Accepted]);
        false -> error({too_few_accepted, Accepted})
    end.

round_of() ->
    Elements = flip(elements()),
    ReqLen = req_len(byte_size(Elements) + ?ERX_BWFM_ASSOC_REQ_FIXED),
    %% The elements' length: req_len counts the request's fixed fields too (F27 (d)).
    Len = ReqLen - ?ERX_BWFM_ASSOC_REQ_FIXED,
    AssocInfo = cut(<<ReqLen:32/little, (rand:uniform(1 bsl 32) - 1):32/little, (tail(504))/binary>>),
    ReqIes = cut(<<Elements/binary, (tail(?MAX))/binary>>),
    Input = {AssocInfo, ReqIes},
    case guarded(fun() -> erx_bwfm_rsn:sent(AssocInfo, ReqIes) end, Input) of
        {ok, #{rsn := Rsn, rsnxe := Rsnxe} = Sent} when map_size(Sent) =:= 2 ->
            check(Len >= 0 andalso Len =< ?MAX andalso Len =< byte_size(ReqIes), accepted_within_bounds, Input),
            Request = binary:part(ReqIes, 0, Len),
            check(found(48, Rsn, Request) andalso found(244, Rsnxe, Request), elements_whole_and_inside, Input),
            accepted;
        {error, Reason} ->
            check(lists:member(Reason, ?REASONS), reason_of_the_closed_set, Input),
            refused;
        Other ->
            error({unexpected_answer, Other, Input})
    end.

%% none, or a whole element of Id whose bytes occur in Request.
found(_Id, none, _Request) -> true;
found(Id, <<Id, Length, Body/binary>> = Element, Request) when Length =:= byte_size(Body) ->
    binary:match(Request, Element) =/= nomatch;
found(_Id, _Element, _Request) -> false.

guarded(Fun, Input) ->
    try Fun()
    catch Class:Reason:Stack -> error({crash, {Class, Reason, Stack}, Input})
    end.

check(true, _Property, _Input) -> ok;
check(false, Property, Input) -> error({Property, Input}).

%% A request's elements: an SSID, rates, an RSN element and an RSNXE each now and then,
%% sometimes twice, and vendor elements, at times past bwfm_assoc_info_max in all.
elements() ->
    Kinds = [{0, 32}, {1, 8}, {48, 40}, {244, 3}, {221, 60}, {221, 255}, {rand:uniform(256) - 1, 20}],
    iolist_to_binary([element(pick(Kinds)) || _ <- lists:seq(1, rand:uniform(8) - 1)]).

element({Id, Longest}) ->
    Body = rand:bytes(rand:uniform(Longest + 1) - 1),
    <<Id, (byte_size(Body)), Body/binary>>.

%% The firmware's length: right, near, any word, or past the bound.
req_len(Right) ->
    case rand:uniform(6) of
        1 -> rand:uniform(1 bsl 32) - 1;
        2 -> max(0, Right + rand:uniform(9) - 5);
        3 -> ?MAX + ?ERX_BWFM_ASSOC_REQ_FIXED + rand:uniform(64) - 32;
        _ -> Right
    end.

tail(Longest) -> rand:bytes(rand:uniform(Longest + 1) - 1).

cut(Bytes) ->
    case rand:uniform(5) of
        1 -> binary:part(Bytes, 0, rand:uniform(byte_size(Bytes) + 1) - 1);
        _ -> Bytes
    end.

flip(<<>>) -> <<>>;
flip(Bytes) ->
    case rand:uniform(4) of
        1 ->
            At = rand:uniform(byte_size(Bytes)) - 1,
            <<Before:At/binary, Byte, After/binary>> = Bytes,
            <<Before/binary, (Byte bxor rand:uniform(255)), After/binary>>;
        _ ->
            Bytes
    end.

pick(List) -> lists:nth(rand:uniform(length(List)), List).
