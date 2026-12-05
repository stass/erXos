%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_ether_lender).
-moduledoc """
The lender's side of the `ether` interface (docs/design-wifi.md, "The `ether` interface and
`wlan0`"; abi/services/ether.txt), in the client application every domain boots, so a
domain that drives a medium lends it without loading the network stack, whose side,
the mint, its facets and the driver, is erx_ether's.

An offer is asynchronous: offer/2 sends it, answer/2 recognizes its answer among the
lender's messages, and abandon/1 gives it up at the lender's own deadline, so a network
domain whose facet stops answering never holds the lender, which is also the medium's
process (docs/design-recovery.md, "Waiting on an absent peer is a pause"). No message
of the lender's suspends it on a busy lane to the network domain: each is sent
`nosuspend`. The offer is gen_server's call message, sent here because
gen_server:send_request/2 cannot send without suspending; an offer the lane refuses is
`refused` at once, nothing sent, which the lender takes as an absent peer. A refused
link/3 or credit/3 answers `busy`, which the lender takes as the link's end. The answer
comes from another domain and is checked once, here: a link's driver on the facet's node,
never the lender's own unless the facet is, its reference, and the credit offered; or a
refusal of the interface's set. Anything else is `{error, malformed}`.

Once a link lives, message/3 takes the driver's messages out of the domain's envelope and
reads them with erx_ether_message, the link's one decoder; link/3 and credit/3 send the
lender's own.
""".

-include("generated/erx_abi.hrl").

-export([offer/2, answer/2, abandon/1]).
-export([message/3, link/3, credit/3, frames/3]).
-export_type([asked/0, answer/0]).

-doc "An offer sent and not yet answered: its request, the facet's node and the credit offered.".
-opaque asked() :: {asked, reference(), node(), pos_integer()}.
-doc "An offer's answer: the link's driver, reference and credit, or why there is none.".
-type answer() :: {ok, #{driver := pid(), ref := reference(), credit := pos_integer()}}
                | {error, busy | badarg | failed | gone | malformed}.

-doc """
Sends the offer of the medium to the network domain's facet Facet (erx_ether:offered/1 is
the facet's check): the offer asked, whose answer arrives as a message answer/2
recognizes, or `refused` where the lane to the facet's domain refused the send, busy
or not connected, and nothing was sent.
""".
%% gen's reply tag [alias | Request] is an improper list by its protocol.
-dialyzer({no_improper_lists, offer/2}).
-spec offer(pid(), erx_ether_message:offer()) -> {ok, asked()} | refused.
offer(Facet, #{credit := Credit} = Offer) when is_pid(Facet) ->
    %% gen's call message, as gen:send_request/3 makes it, kept here because gen sends
    %% it without `nosuspend` and the host tests run on stock OTP, whose gen has no
    %% such option; the_lenders_offer_is_gens_call_test pins its shape and its reply's to
    %% gen's. `noconnect`, as gen sends it: the message goes on the connection the
    %% monitor uses and never starts another from the medium's process. The reply comes
    %% to an alias of the monitor, which the answer's recognition or the deadline's
    %% abandon deactivates, so no answer arrives after either.
    Request = monitor(process, Facet, [{alias, demonitor}]),
    case erlang:send(Facet, {'$gen_call', {self(), [alias | Request]}, {offer, Offer}}, [nosuspend, noconnect]) of
        ok ->
            {ok, {asked, Request, node(Facet), Credit}};
        _BusyOrNotConnected ->
            demonitor(Request, [flush]),
            refused
    end.

-doc """
The answer of the offer Asked if Message is it, checked: `gone` for a facet that ended
before it answered; `no_reply` for any other message.
""".
-spec answer(term(), asked()) -> answer() | no_reply.
answer(Message, {asked, Request, _Node, _Credit} = Asked) ->
    case response(Message, Request) of
        no_reply -> no_reply;
        Response -> demonitor(Request, [flush]), checked(Response, Asked)
    end.

-doc """
Gives up the offer Asked at the lender's deadline: its answer, checked, if it has just
arrived, otherwise `timeout`, after which no answer of it is delivered.
""".
-spec abandon(asked()) -> answer() | timeout.
abandon({asked, Request, _Node, _Credit} = Asked) ->
    demonitor(Request, [flush]),
    receive
        {[alias | Request], Reply} -> checked({reply, Reply}, Asked);
        {erx_origin, _Domain, {[alias | Request], Reply}} -> checked({reply, Reply}, Asked)
    after 0 ->
        timeout
    end.

%% The facet's reply to the call Request, in the domain's envelope or not, or the facet's
%% end before it answered, as gen_server's own requests take them.
response({[alias | Request], Reply}, Request) -> {reply, Reply};
response({erx_origin, _Domain, {[alias | Request], Reply}}, Request) -> {reply, Reply};
response({'DOWN', Request, process, Facet, Why}, Request) -> {error, {Why, Facet}};
response(_Message, _Request) -> no_reply.

%% The facet's response as the lender takes it: a driver of the facet's node, so the
%% network domain cannot name another domain's process, nor one of the lender's own when
%% the facet is another domain's, as it always is: a domain is a node, and the facet
%% the registry hands the lender is the serving domain's process; a reference; the
%% credit offered.
checked({reply, {ok, #{driver := Driver, ref := Ref, credit := Credit} = Link}}, {asked, _Request, Node, Credit})
  when map_size(Link) =:= 3, is_pid(Driver), node(Driver) =:= Node, is_reference(Ref) ->
    {ok, Link};
checked({reply, {error, Refused}}, _Asked) when Refused =:= busy; Refused =:= badarg; Refused =:= failed ->
    {error, Refused};
checked({reply, _Other}, _Asked) ->
    {error, malformed};
checked({error, {_Down, _Facet}}, _Asked) ->
    {error, gone}.

-doc """
A message the lender received for the link of reference Ref and MTU Mtu, or Ref `none`
while no link lives: one in the domain's envelope holding the link's shape read by
erx_ether_message:decode/4 as the driver's, the envelope's domain left to the reference
the network domain made; `other` for anything else.
""".
-spec message(term(), reference() | none, pos_integer()) -> erx_ether_message:decoded() | other.
message({erx_origin, _Domain, {erx_ether, _Ref, _What, _Value} = Message}, Ref, Mtu) ->
    erx_ether_message:decode(Message, Ref, Mtu, driver);
message(_Message, _Ref, _Mtu) ->
    other.

-doc "Tells the driver Driver of the link Ref the medium's state, the latest only; `busy` where its lane refused the message.".
-spec link(pid(), reference(), up | down) -> ok | busy.
link(Driver, Ref, State) when State =:= up; State =:= down ->
    erx_ether_message:send_nosuspend(Driver, Ref, {link, State}).

-doc """
Sends the driver Driver of the link Ref Frames, within the credit it granted;
`busy` where its lane refused the message.
""".
-spec frames(pid(), reference(), [binary(), ...]) -> ok | busy.
frames(Driver, Ref, Frames) ->
    erx_ether_message:send_nosuspend(Driver, Ref, {frames, Frames}).

-doc "Returns N units of the credit the driver Driver of the link Ref used; `busy` where its lane refused the message.".
-spec credit(pid(), reference(), 1..?ERX_ETHER_CREDIT_MAX) -> ok | busy.
credit(Driver, Ref, N) ->
    erx_ether_message:send_nosuspend(Driver, Ref, {credit, N}).
