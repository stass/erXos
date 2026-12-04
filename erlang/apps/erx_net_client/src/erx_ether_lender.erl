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
process (docs/design-recovery.md, "Waiting on an absent peer is a pause"). The answer
comes from another domain and is checked once, here: a link's driver on the facet's node,
never the lender's own unless the facet is, its reference, and the credit offered; or a
refusal of the interface's set. Anything else is `{error, malformed}`.

Once a link lives, message/3 takes the driver's messages out of the domain's envelope and
reads them with erx_ether_message, the link's one decoder; link/3 and credit/3 send the
lender's own.
""".

-include("generated/erx_abi.hrl").

-export([offer/2, answer/2, abandon/1]).
-export([message/3, link/3, credit/3]).
-export_type([asked/0, answer/0, offer/0]).

-doc "The offer of a medium: its unicast address, its MTU and the credit it grants.".
-type offer() :: #{lladdr := <<_:48>>, mtu := pos_integer(), credit := 1..?ERX_ETHER_CREDIT_MAX}.
-doc "An offer sent and not yet answered: its request, the facet's node and the credit offered.".
-opaque asked() :: {asked, gen_server:request_id(), node(), pos_integer()}.
-doc "An offer's answer: the link's driver, reference and credit, or why there is none.".
-type answer() :: {ok, #{driver := pid(), ref := reference(), credit := pos_integer()}}
                | {error, busy | badarg | failed | gone | malformed}.

-doc """
Sends the offer of the medium to the network domain's facet Facet (erx_ether:offered/1 is
the facet's check). The answer arrives as a message answer/2 recognizes.
""".
-spec offer(pid(), offer()) -> asked().
offer(Facet, #{credit := Credit} = Offer) when is_pid(Facet) ->
    {asked, gen_server:send_request(Facet, {offer, Offer}), node(Facet), Credit}.

-doc """
The answer of the offer Asked if Message is it, checked: `gone` for a facet that ended
before it answered; `no_reply` for any other message.
""".
-spec answer(term(), asked()) -> answer() | no_reply.
answer(Message, {asked, Request, _Node, _Credit} = Asked) ->
    case gen_server:check_response(Message, Request) of
        no_reply -> no_reply;
        Response -> checked(Response, Asked)
    end.

-doc """
Gives up the offer Asked at the lender's deadline: its answer, checked, if it has just
arrived, otherwise `timeout`, after which no answer of it is delivered.
""".
-spec abandon(asked()) -> answer() | timeout.
abandon({asked, Request, _Node, _Credit} = Asked) ->
    case gen_server:receive_response(Request, 0) of
        timeout -> timeout;
        Response -> checked(Response, Asked)
    end.

%% The facet's response as the lender takes it: a driver of the facet's node, so the
%% network domain cannot name another domain's process, nor one of the lender's own when
%% the facet is another domain's, as it always is; a reference; the credit offered.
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

-doc "Tells the driver Driver of the link Ref the medium's state, the latest only.".
-spec link(pid(), reference(), up | down) -> ok.
link(Driver, Ref, State) when State =:= up; State =:= down ->
    erx_ether_message:send(Driver, Ref, {link, State}).

-doc "Returns N units of the credit the driver Driver of the link Ref used.".
-spec credit(pid(), reference(), 1..?ERX_ETHER_CREDIT_MAX) -> ok.
credit(Driver, Ref, N) ->
    erx_ether_message:send(Driver, Ref, {credit, N}).
