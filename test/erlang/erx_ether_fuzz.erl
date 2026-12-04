%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% fuzz_ether (tools/fuzz/erx_ether.rb): random terms of the `ether` messages' shapes and
%% beside them, through the link's one decoder, erx_ether_message:decode/4, as each side
%% reads the other's, through the lender's reader of the driver's messages in their
%% envelope, erx_ether_lender:message/3, and through erx_ether:offered/1, each answer
%% compared with a reference that reads the message with the plain list and map
%% functions, so a bound, a range, a sender's set or a reference the decoder gets wrong
%% differs from it. None of them may raise on any term.
-module(erx_ether_fuzz).

-export([run/1]).

-define(ROUNDS, 20000).
-include("generated/erx_abi.hrl").
-include("erx_net_eth.hrl").

-define(CREDIT_MAX, ?ERX_ETHER_CREDIT_MAX).
-define(MTU_MIN, ?ERX_ETHER_MTU_MIN).
-define(MTU_MAX, ?ERX_ETHER_MTU_MAX).

run([Seed]) ->
    rand:seed(exsss, {20, 26, list_to_integer(Seed)}),
    %% Each target with the least share of its rounds that must be accepted: an offer is
    %% accepted only when its three fields all are, about one round in twelve, and the
    %% lender's reader reads a message only in its envelope, about one in twenty.
    Targets = [{decode, fun decode_round/0, ?ROUNDS div 10}, {lender, fun lender_round/0, ?ROUNDS div 40},
               {answer, fun answer_round/0, ?ROUNDS div 40},
               {offer, fun offer_round/0, ?ROUNDS div 20}],
    lists:foreach(fun({Name, Round, Floor}) ->
                          Accepted = length([ok || _ <- lists:seq(1, ?ROUNDS), Round() =:= accepted]),
                          Accepted >= Floor orelse error({too_few_accepted, Name, Accepted}),
                          io:format("fuzz ~p: ~p rounds ok, ~p accepted~n", [Name, ?ROUNDS, Accepted])
                  end, Targets),
    io:format("fuzz: ~p rounds ok, ~p targets~n", [?ROUNDS * length(Targets), length(Targets)]).

%% --- erx_ether_message:decode/4 -------------------------------------------------------

decode_round() ->
    Ref = pick([make_ref(), make_ref(), make_ref(), none]),
    Mtu = mtu(),
    Sender = pick([lender, driver]),
    Message = message(Ref),
    Answer = erx_ether_message:decode(Message, Ref, Mtu, Sender),
    Expected = decode_reference(Message, Ref, Mtu, Sender),
    Answer =:= Expected orelse error({decode, Sender, Message, Answer, Expected}),
    accepted(Answer).

%% --- erx_ether_lender:message/3 -------------------------------------------------------

lender_round() ->
    Ref = pick([make_ref(), make_ref(), none]),
    Mtu = mtu(),
    Message = message(Ref),
    Received = case rand:uniform(4) of
                   1 -> Message;
                   2 -> {erx_origin, any_term(0), any_term(2)};
                   _ -> {erx_origin, pick([3, any_term(0)]), Message}
               end,
    Answer = erx_ether_lender:message(Received, Ref, Mtu),
    Expected = case Received of
                   {erx_origin, _, {erx_ether, _, _, _} = Inner} -> decode_reference(Inner, Ref, Mtu, driver);
                   _ -> other
               end,
    Answer =:= Expected orelse error({decode, lender, Received, Answer, Expected}),
    accepted(Answer).

%% --- erx_ether_lender:answer/2 -------------------------------------------------------

%% A facet's reply of a random shape to an offer made to this process, as the lender
%% checks it: a link only of a driver on the facet's node, a reference and the credit
%% offered, a refusal of the set as it is, anything else malformed.
answer_round() ->
    {ok, Asked} = erx_ether_lender:offer(self(), #{lladdr => <<2, 0, 0, 0, 0, 1>>, mtu => 1500, credit => 2}),
    {Tag, Request} = receive {'$gen_call', From, {offer, _}} -> From end,
    Reply = pick([{ok, #{driver => pick([self(), far_pid(), any_term(0)]), ref => pick([make_ref(), any_term(0)]),
                         credit => pick([2, 1, any_term(0)])}},
                  {ok, maps:put(pick([extra, driver]), self(), #{ref => make_ref(), credit => 2})},
                  {error, pick([busy, badarg, failed, gone, other])}, any_term(2)]),
    Tag ! {Request, Reply},
    Answer = receive Message -> erx_ether_lender:answer(Message, Asked) after 1000 -> no_answer end,
    Expected = case Reply of
                   {ok, #{driver := D, ref := R, credit := 2} = Link}
                     when map_size(Link) =:= 3, is_pid(D), node(D) =:= node(), is_reference(R) -> Reply;
                   {error, Why} when Why =:= busy; Why =:= badarg; Why =:= failed -> Reply;
                   _ -> {error, malformed}
               end,
    Answer =:= Expected orelse error({answer, Reply, Answer, Expected}),
    case Answer of {ok, _} -> accepted; _ -> refused end.

far_pid() -> binary_to_term(<<131, 88, 118, 3:16, "a@b", 1:32, 0:32, 1:32>>).

accepted({drop, _}) -> refused;
accepted(other) -> refused;
accepted(_Read) -> accepted.

mtu() -> pick([?MTU_MIN, ?MTU_MAX, ?MTU_MIN + rand:uniform(?MTU_MAX - ?MTU_MIN)]).

message(Ref) ->
    case rand:uniform(8) of
        1 -> any_term(3);
        _ ->
            What = pick([frames, frames, credit, link, any_term(1)]),
            {pick([erx_ether, erx_ether, erx_ether, other]), pick([Ref, Ref, Ref, make_ref(), any_term(1)]), What,
             case rand:uniform(4) of 1 -> value(); _ -> value(What) end}
    end.

value(frames) -> frames_list();
value(credit) -> pick([1, rand:uniform(?CREDIT_MAX), ?CREDIT_MAX, 0, ?CREDIT_MAX + 1]);
value(link) -> pick([up, down]);
value(_What) -> value().

value() ->
    case rand:uniform(6) of
        1 -> pick([up, down, sideways]);
        2 -> pick([0, 1, ?CREDIT_MAX, ?CREDIT_MAX + 1, -1, rand:uniform(300)]);
        3 -> improper(frames_list());
        _ -> frames_list()
    end.

frames_list() ->
    N = pick([0, 1, rand:uniform(8), ?CREDIT_MAX - 1, ?CREDIT_MAX, ?CREDIT_MAX + 1, rand:uniform(300)]),
    [frame() || _ <- lists:seq(1, N)].

frame() ->
    case rand:uniform(10) of
        1 -> any_term(1);
        2 -> binary:copy(<<0>>, pick([?MTU_MIN + ?ETHER_HDR_LEN - 1, ?MTU_MIN + ?ETHER_HDR_LEN, ?MTU_MIN + ?ETHER_HDR_LEN + 1,
                                           ?MTU_MAX + ?ETHER_HDR_LEN, ?MTU_MAX + ?ETHER_HDR_LEN + 1]));
        _ -> rand:bytes(rand:uniform(64))
    end.

improper([]) -> <<>>;
improper(List) -> lists:droplast(List) ++ lists:last(List).

%% A message of the link Sender sends under the link's reference is read; one it sends under
%% another reference is stale; anything else is malformed.
decode_reference({erx_ether, Got, What, Value}, Ref, Mtu, Sender) ->
    Sent = lists:member(What, sends(Sender)),
    if
        Sent, is_reference(Ref), Got =:= Ref -> message_reference(What, Value, Mtu);
        Sent, is_reference(Got), Got =/= Ref -> {drop, stale};
        true -> {drop, malformed}
    end;
decode_reference(_Message, _Ref, _Mtu, _Sender) ->
    {drop, malformed}.

sends(lender) -> [frames, credit, link];
sends(driver) -> [frames, credit].

message_reference(frames, Frames, Mtu) ->
    case is_list(Frames) andalso proper(Frames) andalso length(Frames) =< ?CREDIT_MAX of
        true ->
            Kept = [F || F <- Frames, is_binary(F), byte_size(F) =< Mtu + ?ETHER_HDR_LEN],
            Dropped = [reason(F, Mtu) || F <- Frames, not (is_binary(F) andalso byte_size(F) =< Mtu + ?ETHER_HDR_LEN)],
            {frames, Kept, Dropped};
        false ->
            {drop, malformed}
    end;
message_reference(credit, N, _Mtu) ->
    case is_integer(N) andalso N >= 1 andalso N =< ?CREDIT_MAX of
        true -> {credit, N};
        false -> {drop, malformed}
    end;
message_reference(link, State, _Mtu) ->
    case lists:member(State, [up, down]) of
        true -> {link, State};
        false -> {drop, malformed}
    end;
message_reference(_What, _Value, _Mtu) ->
    {drop, malformed}.

reason(Frame, _Mtu) when is_binary(Frame) -> too_long;
reason(_Frame, _Mtu) -> malformed.

proper(List) ->
    try length(List) of _ -> true catch error:badarg -> false end.

%% --- offer/1 -----------------------------------------------------------------------

offer_round() ->
    Offer = offer(),
    Answer = erx_ether:offered(Offer),
    Expected = offer_reference(Offer),
    Answer =:= Expected orelse error({offer, Offer, Answer, Expected}),
    case Answer of
        error -> refused;
        _ -> accepted
    end.

offer() ->
    Base = #{lladdr => pick([<<(rand:uniform(256) - 1), (rand:bytes(5))/binary>>, <<2, 0, 0, 0, 0, 1>>, <<0:48>>, <<((rand:uniform(128) - 1) * 2), (rand:bytes(5))/binary>>,
                             <<16#02, (rand:bytes(5))/binary>>, rand:bytes(rand:uniform(8)), any_term(1)]),
             mtu => pick([?MTU_MIN - 1, ?MTU_MIN, ?MTU_MAX, ?MTU_MAX + 1, 1400, ?MTU_MIN + rand:uniform(?MTU_MAX - ?MTU_MIN), 1400.0, any_term(1)]),
             credit => pick([0, 1, 64, rand:uniform(?CREDIT_MAX), ?CREDIT_MAX, ?CREDIT_MAX + 1, any_term(1)])},
    case rand:uniform(6) of
        1 -> maps:remove(pick([lladdr, mtu, credit]), Base);
        2 -> Base#{pick([extra, 1, <<>>]) => any_term(1)};
        3 -> any_term(2);
        _ -> Base
    end.

offer_reference(Offer) when is_map(Offer) ->
    Keys = lists:sort(maps:keys(Offer)) =:= [credit, lladdr, mtu],
    case Keys andalso {maps:get(lladdr, Offer), maps:get(mtu, Offer), maps:get(credit, Offer)} of
        {<<First, _:5/binary>> = Lladdr, Mtu, Credit}
          when First rem 2 =:= 0, Lladdr =/= <<0, 0, 0, 0, 0, 0>>, is_integer(Mtu), is_integer(Credit) ->
            case lists:member(Mtu, lists:seq(?MTU_MIN, ?MTU_MAX))
                 andalso lists:member(Credit, lists:seq(1, ?CREDIT_MAX)) of
                true -> {ok, Offer};
                false -> error
            end;
        _ ->
            error
    end;
offer_reference(_Offer) ->
    error.

%% --- Terms -------------------------------------------------------------------------

any_term(0) ->
    pick([ok, 0, -1, 1.5, <<>>, rand:bytes(3), make_ref(), self(), []]);
any_term(Depth) ->
    case rand:uniform(4) of
        1 -> list_to_tuple([any_term(Depth - 1) || _ <- lists:seq(1, rand:uniform(4))]);
        2 -> [any_term(Depth - 1) || _ <- lists:seq(1, rand:uniform(3))];
        3 -> #{any_term(0) => any_term(Depth - 1)};
        _ -> any_term(0)
    end.

pick(Choices) -> lists:nth(rand:uniform(length(Choices)), Choices).
