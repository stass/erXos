%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_air).
-moduledoc """
The scripted air (docs/design-wifi.md, "Verification", "The fake chip and its air"):
a scenario is data, and a small authenticator built from the supplicant's own cores
(erx_wpa_secret's PMK, erx_wpa_kdf's PTK and MIC, erx_wpa_key's decoder) plays each
of its access points behind the fake chip (erx_bwfm_fake), so a scenario tests the
station's behaviour, not the wire format, which the vectors, recordings and board hold
to independent implementations.

A scenario is a map:

* `aps`, the access points, each `#{ssid, bssid, signal, security, passphrase}` with
  `channel` 36 (the one channel whose chanspec the BSS records here encode) and
  `security` `open`, `wpa2` (WPA-PSK, CCMP), `wpa3` (SAE with hash-to-element, CCMP,
  PMF required, through the fake's external authentication) or `transition` (PSK and SAE
  in one RSN element, PMF capable); `passphrase` only for the protected ones; one with
  `refuses` `true` refuses the station's authentication, through the fake's `refuse`; a `wpa3` one with `silent` `confirm` answers the station's SAE
  commit but never its confirm; one with `transition_disable` `true` carries the
  Transition Disable KDE, WPA3-Personal's bit set, in every message 3;
* `rules`, what the air does to frames: `{drop, Kind, N}` drops the station's first N
  EAPOL-Key frames of Kind (`message_2`, `message_4`) on their way to the access
  point; `{deauth, Ms}` deauthenticates the station (reason 3) Ms after each 4-way
  handshake ends;
* `holder`, the key holder's stand-in: `#{Ssid => Passphrase}`, the development holder
  (erx_wifi_keys_dev) over a `keys` file of those PMKs and SAE hashed values,
  `unavailable`, no holder, or `kept`, the holder an earlier start left running;
* `store`, `refused` for a holder whose every write is refused, its file replaced by a
  directory once read, so no rename lands over it and its marks stay `pending`;
* `chip`, erx_fault_plan rules for the fake chip, such as a late `wsec_key` answer, the
  chip's confirmation of a key's install;
* `retransmit`, the milliseconds the authenticator waits for the station's answer
  before it sends message 1 or 3 again (100 unless given); after the fourth try it
  deauthenticates the station with reason 15, the 4-way handshake's timeout, as an
  access point does;
* `station`, the station's address, the fake's `cur_etheraddr`;
* `peer`, the access points' answers to the station's other frames, a function as
  erx_bwfm_fake's `peer`; unless given, the network behind them (erx_wifi_air_net), at
  the first access point's address, answers DHCP, ARP, ping and UDP echo.

records/1 gives the fake its BSS records and start/2 the access points' process; the
fake hands it each association and each EAPOL frame the station sends, and the process
answers through erx_bwfm_fake:data/2 and deauth/2, never from inside the fake, so the
two never wait on each other. seen/1 is what reached the air from the station.

The authenticator's frame builders are exported for erx_wifi_join_tests, whose model
access point builds the same messages, so the two never keep copies of the layout.
""".

-include("generated/erx_abi.hrl").

-export([records/1, plan/1, vars/1, start/2, seen/1, stop/1, holder/2]).
-export([key_frame/7, pad/1, wrap/2, group_kdes/3, transition_disable_kde/0, suite/1, rsn/2]).

-define(CHANSPEC_36_80, 16#e02a).
-define(TRIES, 4).
%% IEEE 802.11 reason code 15, the 4-way handshake's timeout.
-define(TIMEOUT_REASON, 15).

%%% The scenario

-doc "The BSS records the fake chip's scans play, one per access point.".
records(#{aps := Aps}) ->
    [record(Ap) || Ap <- Aps].

-doc "The fake chip's fault plan rules.".
plan(Scenario) ->
    maps:get(chip, Scenario, []).

-doc """
The fake chip's variables: where an access point runs SAE (a WPA3 or a transition
one), a chip with PMF, whose firmware answers `mfp` (the station's test of it), and a
`cap` that names `sae_ext`, the firmware's external authentication.
""".
vars(#{aps := Aps}) ->
    case [sae || #{security := Security} <- Aps, lists:member(Security, [wpa3, transition])] of
        [] -> #{};
        _Sae -> #{<<"mfp">> => <<?ERX_BWFM_MFP_NONE:32/little>>,
                  <<"cap">> => <<"ap sta wme 802.11d 802.11h mfp sae_ext">>}
    end.

record(#{ssid := Ssid, bssid := Bssid, signal := Signal, channel := 36, security := Security}) ->
    {Capability, Rsn} = case Security of
                            open -> {16#0401, <<>>};
                            _Protected -> {16#0411, elements(Security)}
                        end,
    erx_bwfm_fake_bytes:bss(#{bssid => Bssid, rssi => Signal, ssid => Ssid, capability => Capability,
                                chanspec => ?CHANSPEC_36_80,
                                elements => <<0, (byte_size(Ssid)), Ssid/binary, Rsn/binary>>}).

-doc """
The key holder's stand-in the scenario names, started under Dir: the development
holder over a `keys` file holding the PMK of each SSID's passphrase, as the holder's
own `set` writes it; `none` where the scenario has no holder.
""".
holder(#{holder := Secrets} = Scenario, Dir) when is_map(Secrets) ->
    {ok, Empty} = erx_wpa_holder:loaded(absent),
    {_Store, Bytes} =
        maps:fold(fun(Ssid, Passphrase, {Store, _Written}) ->
                          {ok, {U1, U2}} = erx_wpa_secret:sae(Passphrase, Ssid, none),
                          Sae = #{u1 => U1, u2 => U2, identifier => none},
                          Set = {wpa_admin, {set, #{ssid => Ssid, pmk => pmk(Passphrase, Ssid), sae => Sae}}},
                          {publish, Written, Pending} = erx_wpa_holder:request(Set, Store),
                          {reply, ok, Next} = erx_wpa_holder:published(ok, Pending),
                          {Next, Written}
                  end, {Empty, <<>>}, Secrets),
    Path = filename:join(Dir, "keys"),
    ok = file:write_file(Path, Bytes),
    {ok, Holder} = erx_wifi_keys_dev:start_link(Path),
    case Scenario of
        #{store := refused} ->
            %% A call is answered only after the holder's load, so the file was read.
            {ok, _} = erx_wifi_keys_dev:request(names),
            ok = file:delete(Path),
            ok = file:make_dir(Path);
        #{} -> ok
    end,
    Holder;
holder(#{holder := kept}, _Dir) ->
    whereis(erx_wifi_keys_dev);
holder(#{}, _Dir) ->
    none.

%%% The access points

-doc "Starts the access points of Scenario on Card's air; the card's `peer` is theirs from then on.".
start(Card, Scenario) ->
    #{aps := Aps} = Scenario,
    State = #{card => Card, station => maps:get(station, Scenario, <<2, 0, 0, 0, 0, 1>>),
              aps => #{Bssid => secret(Ap) || #{bssid := Bssid} = Ap <- Aps},
              rules => maps:get(rules, Scenario, []), retransmit => maps:get(retransmit, Scenario, 100),
              counter => 0, auth => none, saes => #{}, seen => []},
    ok = erx_bwfm_fake:configure(Card, refuse, [Bssid || #{bssid := Bssid, refuses := true} <- Aps]),
    Air = spawn_link(fun() -> loop(State) end),
    Answer = case Scenario of
                 #{peer := Peer} -> Peer;
                 #{} -> [#{bssid := Host} | _] = Aps,
                        Net = erx_wifi_air_net:new(Host),
                        fun(Frame) -> erx_wifi_air_net:answer(Frame, Net) end
             end,
    ok = erx_bwfm_fake:configure(Card, peer, fun({joined, _Bssid, _Sent} = Joined) -> Air ! Joined, [];
                                                ({auth_frame, _Bssid, _Body} = Auth) -> Air ! Auth, [];
                                                (<<_:12/binary, ?ERX_WIFI_ETHERTYPE_EAPOL:16, _/binary>> = Frame) ->
                                                     Air ! {station, Frame}, [];
                                                (Frame) -> Answer(Frame)
                                             end),
    Air.

-doc """
The station's SAE frames (`commit`, `confirm`) and EAPOL-Key frames that reached the
air, oldest first, each `{Kind, Bssid}`, dropped ones too.
""".
seen(Air) ->
    Air ! {seen, self()},
    receive {seen, Air, Seen} -> Seen after 5000 -> error(no_air) end.

stop(Air) ->
    unlink(Air),
    exit(Air, kill),
    ok.

%% An access point with what its passphrase gives: a WPA2 one's PMK, a WPA3 one's PT
%% for SAE with hash-to-element, a transition one both.
secret(#{security := wpa2, ssid := Ssid, passphrase := Passphrase} = Ap) ->
    Ap#{pmk => pmk(Passphrase, Ssid)};
secret(#{security := wpa3, ssid := Ssid, passphrase := Passphrase} = Ap) ->
    Ap#{pt => pt(Passphrase, Ssid)};
secret(#{security := transition, ssid := Ssid, passphrase := Passphrase} = Ap) ->
    Ap#{pmk => pmk(Passphrase, Ssid), pt => pt(Passphrase, Ssid)};
secret(#{security := open} = Ap) ->
    Ap.

pt(Passphrase, Ssid) ->
    {U1, U2} = erx_sae_peer:hashed_values(Ssid, Passphrase, <<>>),
    erx_sae_peer:pt(U1, U2).

pmk(Passphrase, Ssid) ->
    {ok, Pmk} = erx_wpa_secret:pmk(Passphrase, Ssid),
    Pmk.

loop(State) ->
    receive
        {joined, Bssid, Sent} -> loop(joined(Bssid, Sent, State));
        {auth_frame, Bssid, Body} -> loop(sae(Bssid, Body, State));
        {station, Frame} -> loop(station(Frame, State));
        {retransmit, Timer} -> loop(retransmit(Timer, State));
        {deauth, Auth} -> loop(deauth(Auth, State));
        {seen, To} -> To ! {seen, self(), lists:reverse(maps:get(seen, State))}, loop(State)
    end.

%% An association: an open access point is done; a WPA2 one keeps the RSN element and
%% RSNXE of the station's request, Sent, and starts the 4-way handshake with message 1
%% under a new ANonce, under its passphrase's PMK; a WPA3 one under the PMK of the SAE
%% exchange that ended last, with PMF; a transition one under the AKM the request's RSN
%% element names, SAE's PMK or its passphrase's, with PMF where the station offers MFPC;
%% SAE without MFPC, which a transition access point refuses, ends the air.
joined(Bssid, Sent, #{aps := Aps, saes := Saes} = State) ->
    {Akm, Pmk, Pmf} = case maps:get(Bssid, Aps) of
                          #{security := open} -> {none, none, none};
                          #{security := wpa2, pmk := Psk} -> {psk, Psk, none};
                          #{security := wpa3} -> {sae, erx_sae_peer:ap_pmk(maps:get(Bssid, Saes)), required};
                          #{security := transition, pmk := Psk} ->
                              {ok, #{rsn := #{akms := [Chosen], mfpc := Mfpc}}} = erx_wifi_elements:read(Sent),
                              case {Chosen, Mfpc} of
                                  {sae, true} -> {sae, erx_sae_peer:ap_pmk(maps:get(Bssid, Saes)), capable};
                                  {psk, true} -> {psk, Psk, capable};
                                  {psk, false} -> {psk, Psk, none}
                              end
                      end,
    case Akm of
        none -> State#{auth := none};
        _ -> send(State#{auth := #{bssid => Bssid, akm => Akm, pmk => Pmk, pmf => Pmf, sent => offered(Sent),
                                   phase => sent1, anonce => crypto:strong_rand_bytes(32), ptk => none, tries => 1,
                                   timer => none}})
    end.

%% An SAE frame of the station's, Body, to the access point at Bssid: a commit starts a
%% new exchange of the access point's (erx_sae_peer's), whose frames answer it through
%% the fake chip; a confirm goes to the exchange it confirms. Each is seen as `commit` or
%% `confirm`. An access point that is `silent` after the station's confirm answers none.
sae(Bssid, <<_Algorithm:16, Transaction:16/little, _/binary>> = Body,
    #{card := Card, station := Sta, aps := Aps, saes := Saes, seen := Seen} = State) ->
    #{pt := Pt} = Ap = maps:get(Bssid, Aps),
    Kind = case Transaction of 1 -> commit; 2 -> confirm end,
    Exchange = case Kind of
                   commit -> erx_sae_peer:ap_new(#{pt => Pt, aa => Bssid, spa => Sta, rand => scalar(), mask => scalar()});
                   confirm -> maps:get(Bssid, Saes)
               end,
    {Frames, Next} = erx_sae_peer:ap_take(Body, Exchange),
    Sent = case {Kind, maps:get(silent, Ap, none)} of
               {confirm, confirm} -> [];
               _Answered -> Frames
           end,
    _ = [ok = erx_bwfm_fake:auth_frame(Card, Frame) || Frame <- Sent],
    State#{saes := Saes#{Bssid => Next}, seen := [{Kind, Bssid} | Seen]}.

%% A random scalar for an SAE commit, 2 to r - 1 but for a chance near 2^-32.
scalar() ->
    crypto:strong_rand_bytes(32).

%% The access point deauthenticates the station (reason 3, leaving) where the handshake
%% Auth ended is still the air's last.
deauth(Auth, #{card := Card, auth := Auth} = State) ->
    ok = erx_bwfm_fake:deauth(Card, 3),
    State#{auth := none};
deauth(_Stale, State) ->
    State.

%% A frame the station sent: seen, dropped where a rule says so, else taken.
station(<<_Dst:6/binary, _Src:6/binary, _Type:16, Body/binary>>, #{rules := Rules, seen := Seen, auth := Auth} = State) ->
    case erx_wpa_key:decode(Body) of
        {ok, Key} ->
            Kind = kind(Key),
            Bssid = case Auth of #{bssid := B} -> B; none -> none end,
            Next = State#{seen := [{Kind, Bssid} | Seen]},
            case dropped(Kind, Rules) of
                {true, Left} -> Next#{rules := Left};
                false -> take(Kind, Key, Next)
            end;
        {error, _} ->
            State
    end.

kind(#{pairwise := true, secure := false}) -> message_2;
kind(#{pairwise := true, secure := true}) -> message_4;
kind(#{pairwise := false}) -> group_2.

dropped(Kind, [{drop, Kind, N} | Rest]) when N > 1 -> {true, [{drop, Kind, N - 1} | Rest]};
dropped(Kind, [{drop, Kind, 1} | Rest]) -> {true, Rest};
dropped(Kind, [Rule | Rest]) ->
    case dropped(Kind, Rest) of
        {true, Left} -> {true, [Rule | Left]};
        false -> false
    end;
dropped(_Kind, []) -> false.

%% Message 2 under the PMK of the access point's passphrase and the counter of the last
%% message 1, carrying the RSN element and RSNXE of the association request, sets the
%% PTK and answers message 3; message 4 under that PTK ends the handshake. Anything
%% else, a MIC under another passphrase or elements the request did not carry among
%% them, is ignored, as the access point waits for its retransmission's answer
%% (design-wifi.md, "The 4-way handshake": the access point compares message 2's
%% elements with the association request's).
take(message_2, #{replay_counter := Counter, nonce := SNonce, mic := Mic, data := Data} = Key,
     #{counter := Counter, station := Sta,
       auth := #{bssid := Bssid, akm := Akm, pmk := Pmk, phase := sent1, anonce := ANonce, sent := Sent} = Auth} = State) ->
    Ptk = erx_wpa_kdf:ptk(suite(Akm), Pmk, Bssid, Sta, ANonce, SNonce),
    case erx_wpa_kdf:check_mic(suite(Akm), maps:get(kck, Ptk), erx_wpa_key:mic_input(Key), Mic)
        andalso offered(Data) =:= Sent andalso Sent =/= malformed of
        true -> send(State#{auth := (cancel(Auth))#{phase := sent3, ptk := Ptk, tries := 1,
                                                  gtk => {1, crypto:strong_rand_bytes(16)},
                                                  igtk => {4, crypto:strong_rand_bytes(16)}}});
        false -> State
    end;
take(message_4, #{replay_counter := Counter, mic := Mic} = Key,
     #{counter := Counter, rules := Rules, auth := #{akm := Akm, phase := sent3, ptk := #{kck := Kck}} = Auth} = State) ->
    case erx_wpa_kdf:check_mic(suite(Akm), Kck, erx_wpa_key:mic_input(Key), Mic) of
        true ->
            Done = (cancel(Auth))#{phase := done},
            _ = [erlang:send_after(Ms, self(), {deauth, Done}) || {deauth, Ms} <- Rules],
            State#{auth := Done};
        false -> State
    end;
take(_Kind, _Key, State) ->
    State.

%% The handshake's next message, under the next replay counter, with its retransmission armed.
send(#{card := Card, station := Sta, counter := Counter0, retransmit := Ms, aps := Aps,
       auth := #{bssid := Bssid, akm := Akm, phase := Phase, anonce := ANonce} = Auth} = State) ->
    Counter = Counter0 + 1,
    Body = case Phase of
               sent1 -> message_1(Akm, ANonce, Counter);
               sent3 -> message_3(maps:get(Bssid, Aps), Auth, Counter)
           end,
    ok = erx_bwfm_fake:data(Card, <<Sta/binary, Bssid/binary, ?ERX_WIFI_ETHERTYPE_EAPOL:16, Body/binary>>),
    Timer = make_ref(),
    erlang:send_after(Ms, self(), {retransmit, Timer}),
    State#{counter := Counter, auth := Auth#{timer := Timer}}.

cancel(Auth) -> Auth#{timer := none}.

%% The RSN element and RSNXE of Elements, an association request's or a message 2's key
%% data; `malformed` where they do not parse, which no well-formed request matches.
offered(Elements) ->
    case erx_wpa_key:key_data(Elements) of
        {ok, #{rsn := Rsn, rsnxe := Rsnxe}} -> {Rsn, Rsnxe};
        {error, _} -> malformed
    end.

%% No answer in time: the message again, until the fourth try, then the deauthentication.
retransmit(Timer, #{card := Card, auth := #{timer := Timer, tries := Tries} = Auth} = State) ->
    case Tries < ?TRIES of
        true -> send(State#{auth := Auth#{tries := Tries + 1}});
        false -> ok = erx_bwfm_fake:deauth(Card, ?TIMEOUT_REASON), State#{auth := none}
    end;
retransmit(_Stale, State) ->
    State.

message_1(Akm, ANonce, Counter) ->
    key_frame(Akm, ?ERX_WPA_KEY_INFO_PAIRWISE bor ?ERX_WPA_KEY_INFO_ACK, Counter, ANonce, 0, <<>>, none).

%% Message 3 carries the elements of the access point's beacon and its group keys,
%% the IGTK too under PMF, and the Transition Disable KDE where the access point sends it.
message_3(#{security := Security} = Ap, #{akm := Akm, pmf := Pmf, anonce := ANonce, ptk := #{kck := Kck, kek := Kek},
                                           gtk := Gtk, igtk := Igtk}, Counter) ->
    Disable = case maps:get(transition_disable, Ap, false) of true -> transition_disable_kde(); false -> <<>> end,
    Plain = <<(elements(Security))/binary, (group_kdes(Gtk, Igtk, Pmf))/binary, Disable/binary>>,
    Info = ?ERX_WPA_KEY_INFO_PAIRWISE bor ?ERX_WPA_KEY_INFO_ACK bor ?ERX_WPA_KEY_INFO_MIC bor
        ?ERX_WPA_KEY_INFO_INSTALL bor ?ERX_WPA_KEY_INFO_SECURE bor ?ERX_WPA_KEY_INFO_ENCRYPTED,
    key_frame(Akm, Info, Counter, ANonce, 0, wrap(Kek, pad(Plain)), Kck).

%% A protected access point's elements, as its beacon and message 3 carry them, each
%% with sixteen PTKSA replay counters: WPA2's RSN element of PSK without PMF; WPA3's
%% of SAE with PMF required (MFPR and MFPC, 0xc0), and an RSNXE of hash-to-element; a
%% transition one's of PSK and SAE with PMF capable (MFPC alone, 0x80), and that RSNXE.
elements(wpa2) -> rsn([psk], 16#0c);
elements(wpa3) -> <<(rsn([sae], 16#cc))/binary, (rsnxe())/binary>>;
elements(transition) -> <<(rsn([psk, sae], 16#8c))/binary, (rsnxe())/binary>>.

rsnxe() -> <<?ERX_IEEE80211_EID_RSNXE, 1, ?ERX_IEEE80211_RSNXE_H2E>>.

%%% The frames an access point builds

-doc "The Transition Disable KDE with WPA3-Personal's bit, bit 0, set.".
transition_disable_kde() ->
    <<16#dd, 5, ?ERX_WFA_OUI:24, ?ERX_WPA_KDE_TYPE_TRANSITION_DISABLE, ?ERX_WPA_TRANSITION_DISABLE_WPA3_PERSONAL>>.

-doc "The GTK KDE of `{Id, Gtk}`, followed under PMF by the IGTK KDE of `{Id, Igtk}`.".
group_kdes({GtkId, Gtk}, Igtk, Pmf) ->
    GtkKde = <<16#dd, 22, ?ERX_IEEE80211_OUI:24, ?ERX_WPA_KDE_TYPE_GTK, (GtkId bor ?ERX_WPA_GTK_KDE_TX), 0, Gtk/binary>>,
    case {Pmf, Igtk} of
        {none, _} -> GtkKde;
        {_, {IgtkId, IgtkKey}} ->
            <<GtkKde/binary, 16#dd, 28, ?ERX_IEEE80211_OUI:24, ?ERX_WPA_KDE_TYPE_IGTK, IgtkId:16/little, 3:48/little,
              IgtkKey/binary>>
    end.

-doc """
An EAPOL-Key frame of Akm with the key information Bits, the descriptor version the
AKM takes added, and its MIC under Kck, or a zero MIC where Kck is `none`.
""".
key_frame(Akm, Bits, Counter, Nonce, Rsc, Data, Kck) ->
    Info = Bits bor erx_abi_translations:wpa_akm_key_version(suite(Akm)),
    Encode = fun(Mic) ->
                     Fixed = erx_abi_packed:encode(
                               erx_eapol_key,
                               #{version => ?ERX_EAPOL_VERSION, type => ?ERX_EAPOL_TYPE_KEY,
                                 body_length => ?ERX_EAPOL_KEY_SIZE - ?ERX_EAPOL_KEY_OFF_DESCRIPTOR + byte_size(Data),
                                 descriptor => ?ERX_EAPOL_KEY_DESCRIPTOR_RSN, key_info => Info, key_length => 16,
                                 replay_counter => Counter, nonce => Nonce, iv => <<0:128>>, rsc => <<Rsc:64/little>>,
                                 reserved => <<0:64>>, mic => Mic, data_length => byte_size(Data)}),
                     <<Fixed/binary, Data/binary>>
             end,
    Unsigned = Encode(<<0:128>>),
    case Kck of
        none -> Unsigned;
        _ -> Encode(erx_wpa_kdf:mic(suite(Akm), Kck, Unsigned))
    end.

-doc """
Encrypted key data padded with 0xdd and zeros to a multiple of 8 bytes, at least 16,
for AES key wrap.
""".
pad(Plain) ->
    Size = max(16, (byte_size(Plain) + 1 + 7) div 8 * 8),
    case byte_size(Plain) rem 8 =:= 0 andalso byte_size(Plain) >= 16 of
        true -> Plain;
        false -> <<Plain/binary, 16#dd, 0:((Size - byte_size(Plain) - 1) * 8)>>
    end.

-doc "AES key wrap (RFC 3394, section 2.2.1) of Plain under a 16-byte Kek, the inverse of erx_wpa_kdf:unwrap/2.".
wrap(Kek, Plain) ->
    R0 = [Block || <<Block:8/binary>> <= Plain],
    N = length(R0),
    {A, R} = lists:foldl(
               fun(J, {A0, Rs}) ->
                       {A1, Reversed} = lists:foldl(
                                          fun({I, Block}, {Ai, Acc}) ->
                                                  <<Msb:64, Lsb:8/binary>> =
                                                      crypto:crypto_one_time(aes_128_ecb, Kek, <<Ai:64, Block/binary>>, true),
                                                  {Msb bxor (N * J + I), [Lsb | Acc]}
                                          end, {A0, []}, lists:zip(lists:seq(1, N), Rs)),
                       {A1, lists:reverse(Reversed)}
               end, {?ERX_AES_WRAP_IV, R0}, lists:seq(0, 5)),
    iolist_to_binary([<<A:64>> | R]).

-doc "The AKM's suite number (`none`, an open join, is PSK's for a frame's version).".
suite(none) -> suite(psk);
suite(Akm) ->
    {Akm, Suite} = lists:keyfind(Akm, 1, ?ERX_IEEE80211_AKM_MEMBERS),
    Suite.

-doc """
An RSN element of CCMP, the AKMs Akms and the capabilities Caps, the element's first
capability byte: MFPR is bit 6, MFPC bit 7, the PTKSA replay counters bits 2-3.
""".
rsn(Akms, Caps) ->
    Suites = << <<0, 16#0f, 16#ac, (suite(Akm))>> || Akm <- Akms >>,
    Body = <<1:16/little, 0, 16#0f, 16#ac, 4, 1:16/little, 0, 16#0f, 16#ac, 4, (length(Akms)):16/little,
             Suites/binary, Caps, 0>>,
    <<48, (byte_size(Body)), Body/binary>>.
