%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_air_net).
-moduledoc """
The network behind the scripted air's access points (docs/design-wifi.md,
"Verification", "The fake chip and its air": the access point answers DHCP, ping and
UDP echo itself, with no bridge to a peer). One host plays it, at the first access
point's address: a DHCP server of one lease, ARP for its own address, ICMP echo, and
the UDP echo service (RFC 862, port 7). It reads and builds each frame with the network
stack's own codecs (erx_arp_wire, erx_ip4_wire, erx_icmp4_wire, erx_udp_wire,
erx_dhcp4_wire), so the layouts have one source.

answer/2 is pure: a frame the station sent, an Ethernet II frame as the fake chip's
`peer` takes it, gives the frames the host answers, none for anything else: a fragment,
a frame that does not decode, or a ping or echo to any address but the host's.
""".

-include("erx_arp_wire.hrl").
-include("erx_dhcp4_wire.hrl").
-include("erx_icmp4_wire.hrl").
-include("erx_ip4_wire.hrl").
-include("erx_net_eth.hrl").
-include("erx_udp_wire.hrl").

-export([new/1, answer/2]).
-export_type([net/0]).

-define(BROADCAST_IP, <<255, 255, 255, 255>>).
-define(IPPROTO_ICMP, 1).
-define(IPPROTO_UDP, 17).
-define(PORT_ECHO, 7).
-define(PORT_BOOTPS, 67).
-define(PORT_BOOTPC, 68).
-define(TTL, 64).
-define(LEASE_SECONDS, 3600).

-doc "The host's MAC and IPv4 address and the one address its DHCP server leases.".
-type net() :: #{mac := <<_:48>>, ip := <<_:32>>, lease := <<_:32>>}.

-doc "The network of an access point at Mac: the host 192.168.1.1, the lease 192.168.1.50/24.".
-spec new(<<_:48>>) -> net().
new(<<_:48>> = Mac) ->
    #{mac => Mac, ip => <<192, 168, 1, 1>>, lease => <<192, 168, 1, 50>>}.

-doc "The frames the host answers Frame with: none for a frame it does not serve.".
-spec answer(binary(), net()) -> [binary()].
answer(<<_Dst:6/binary, Src:6/binary, ?ETHERTYPE_ARP:16, Body/binary>>, Net) ->
    case erx_arp_wire:decode(Body) of
        {ok, Arp, _Pad} -> arp(Src, Arp, Net);
        {error, _} -> []
    end;
answer(<<_Dst:6/binary, Src:6/binary, ?ETHERTYPE_IP:16, Body/binary>>, Net) ->
    case erx_ip4_wire:decode(Body) of
        {ok, #ip4{mf = 0, off = 0} = Ip, Payload} -> ip(Src, Ip, Payload, Net);
        _ -> []
    end;
answer(_Frame, _Net) ->
    [].

%% An ARP request for the host's address, answered from the host's MAC.
arp(Src, #arp{op = ?ARPOP_REQUEST, sha = Sha, spa = Spa, tpa = Ip}, #{mac := Mac, ip := Ip}) ->
    Reply = #arp{hrd = ?ARPHRD_ETHER, op = ?ARPOP_REPLY, sha = Mac, spa = Ip, tha = Sha, tpa = Spa},
    [<<Src/binary, Mac/binary, ?ETHERTYPE_ARP:16, (erx_arp_wire:encode(Reply))/binary>>];
arp(_Src, _Arp, _Net) ->
    [].

ip(Src, #ip4{p = ?IPPROTO_ICMP, src = From, dst = Ip}, Payload, #{ip := Ip} = Net) ->
    case erx_icmp4_wire:decode(Payload) of
        {ok, #icmp4{type = ?ICMP_ECHO, msg = {echo, Id, Seq}}, Data} ->
            Reply = erx_icmp4_wire:encode(#icmp4{type = ?ICMP_ECHOREPLY, code = 0, msg = {echo, Id, Seq}}, Data),
            [packet(Src, From, ?IPPROTO_ICMP, Reply, Net)];
        _ ->
            []
    end;
ip(Src, #ip4{p = ?IPPROTO_UDP, src = From, dst = To}, Payload, Net) ->
    Sum = erx_ip4_wire:pseudo_sum(From, To, byte_size(Payload), ?IPPROTO_UDP),
    case erx_udp_wire:decode(inet, Sum, Payload) of
        {ok, Udp, Data} -> udp(Src, From, To, Udp, Data, Net);
        {error, _} -> []
    end;
ip(_Src, _Ip, _Payload, _Net) ->
    [].

%% The echo service at the host's address, and the DHCP server on any address the
%% client may send from or to.
udp(Src, From, Ip, #udp{sport = Port, dport = ?PORT_ECHO}, Data, #{ip := Ip} = Net)
  when Port =/= 0, Port =/= ?PORT_ECHO ->  % no answer to no port, nor echo to echo
    [datagram(Src, From, ?PORT_ECHO, Port, Data, Net)];
udp(Src, _From, _To, #udp{sport = ?PORT_BOOTPC, dport = ?PORT_BOOTPS}, Data, Net) ->
    case erx_dhcp4_wire:decode(Data) of
        {ok, #dhcp4{op = request, chaddr = Src} = Message} -> dhcp(Src, Message, Net);
        _ -> []
    end;
udp(_Src, _From, _To, _Udp, _Data, _Net) ->
    [].

%% A discover is offered the lease; a request for the lease, by the requested-address
%% option or by the client's address, is acknowledged and any other one refused, as
%% RFC 2131 section 4.3.2 has a server do; a request that chose another server is
%% not this server's to answer.
dhcp(Src, #dhcp4{options = #{message_type := discover}} = Message, Net) ->
    [reply(Src, Message, offer, Net)];
dhcp(Src, #dhcp4{ciaddr = Ciaddr, options = #{message_type := request} = Options} = Message,
     #{ip := Ip, lease := Lease} = Net) ->
    case {maps:get(server_id, Options, Ip), maps:get(requested_ip, Options, Ciaddr)} of
        {Ip, Lease} -> [reply(Src, Message, ack, Net)];
        {Ip, _Other} -> [reply(Src, Message, nak, Net)];
        {_Another, _} -> []
    end;
dhcp(_Src, _Message, _Net) ->
    [].

%% The server's answer of Type, broadcast, since the client has no address yet.
reply(Src, #dhcp4{xid = Xid}, Type, #{ip := Ip, lease := Lease} = Net) ->
    {Yiaddr, Options} =
        case Type of
            nak -> {<<0:32>>, #{message_type => nak, server_id => Ip}};
            _ -> {Lease, #{message_type => Type, server_id => Ip, subnet_mask => <<255, 255, 255, 0>>,
                           routers => [Ip], lease_time => ?LEASE_SECONDS}}
        end,
    Bytes = erx_dhcp4_wire:encode(#dhcp4{op = reply, xid = Xid, yiaddr = Yiaddr, siaddr = Ip, chaddr = Src,
                                         options = Options}),
    datagram(Src, ?BROADCAST_IP, ?PORT_BOOTPS, ?PORT_BOOTPC, Bytes, Net).

%% A UDP datagram from the host's Sport to To's Dport; the encoder takes the
%% pseudo-header's sum with its length zero.
datagram(Dst, To, Sport, Dport, Data, #{ip := Ip} = Net) ->
    Sum = erx_ip4_wire:pseudo_sum(Ip, To, 0, ?IPPROTO_UDP),
    packet(Dst, To, ?IPPROTO_UDP, erx_udp_wire:encode(#udp{sport = Sport, dport = Dport}, Data, Sum), Net).

%% An IPv4 packet from the host to To carrying Payload, in a frame to Dst.
packet(Dst, To, Protocol, Payload, #{mac := Mac, ip := Ip}) ->
    Bytes = iolist_to_binary(Payload),
    Header = erx_ip4_wire:encode(#ip4{len = 20 + byte_size(Bytes), ttl = ?TTL, p = Protocol, src = Ip, dst = To}),
    <<Dst/binary, Mac/binary, ?ETHERTYPE_IP:16, Header/binary, Bytes/binary>>.
