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
  `security` `open` or `wpa2` (WPA-PSK, CCMP); `passphrase` only for `wpa2`; one with
  `refuses` `true` refuses the station's authentication, through the fake's `refuse`;
* `rules`, what the air does to frames: `{drop, Kind, N}` drops the station's first N
  EAPOL-Key frames of Kind (`message_2`, `message_4`) on their way to the access
  point;
* `holder`, the key holder's stand-in: `#{Ssid => Passphrase}`, the development holder
  (erx_wifi_keys_dev) over a `keys` file of those PMKs, or `unavailable`, no holder;
* `chip`, erx_fault_plan rules for the fake chip, such as a late `wsec_key` answer, the
  chip's confirmation of a key's install;
* `retransmit`, the milliseconds the authenticator waits for the station's answer
  before it sends message 1 or 3 again (100 unless given); after the fourth try it
  deauthenticates the station with reason 15, the 4-way handshake's timeout, as an
  access point does;
* `station`, the station's address, the fake's `cur_etheraddr`;
* `peer`, the access points' answers to the station's other frames (a DHCP server), a
  function as erx_bwfm_fake's `peer`.

records/1 gives the fake its BSS records and start/2 the access points' process; the
fake hands it each association and each EAPOL frame the station sends, and the process
answers through erx_bwfm_fake:data/2 and deauth/2, never from inside the fake, so the
two never wait on each other. seen/1 is what reached the air from the station.

The authenticator's frame builders are exported for erx_wifi_join_tests, whose model
access point builds the same messages, so the two never keep copies of the layout.
""".

-include("generated/erx_abi.hrl").

-export([records/1, plan/1, start/2, seen/1, stop/1, holder/2]).
-export([key_frame/7, pad/1, wrap/2, group_kdes/3, suite/1, rsn/2]).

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

record(#{ssid := Ssid, bssid := Bssid, signal := Signal, channel := 36, security := Security}) ->
    {Capability, Rsn} = case Security of
                            open -> {16#0401, <<>>};
                            wpa2 -> {16#0411, wpa2_rsn()}
                        end,
    erx_bwfm_bss_tests:record(#{bssid => Bssid, rssi => Signal, ssid => Ssid, capability => Capability,
                                chanspec => ?CHANSPEC_36_80,
                                elements => <<0, (byte_size(Ssid)), Ssid/binary, Rsn/binary>>}).

-doc """
The key holder's stand-in the scenario names, started under Dir: the development
holder over a `keys` file holding the PMK of each SSID's passphrase, as the holder's
own `set` writes it; `none` where the scenario has no holder.
""".
holder(#{holder := Secrets}, Dir) when is_map(Secrets) ->
    {ok, Empty} = erx_wpa_holder:loaded(absent),
    {_Store, Bytes} =
        maps:fold(fun(Ssid, Passphrase, {Store, _Written}) ->
                          Set = {wpa_admin, {set, #{ssid => Ssid, pmk => pmk(Passphrase, Ssid), sae => none}}},
                          {publish, Written, Pending} = erx_wpa_holder:request(Set, Store),
                          {reply, ok, Next} = erx_wpa_holder:published(ok, Pending),
                          {Next, Written}
                  end, {Empty, <<>>}, Secrets),
    Path = filename:join(Dir, "keys"),
    ok = file:write_file(Path, Bytes),
    {ok, Holder} = erx_wifi_keys_dev:start_link(Path),
    Holder;
holder(#{}, _Dir) ->
    none.

%%% The access points

-doc "Starts the access points of Scenario on Card's air; the card's `peer` is theirs from then on.".
start(Card, Scenario) ->
    #{aps := Aps} = Scenario,
    State = #{card => Card, station => maps:get(station, Scenario, <<2, 0, 0, 0, 0, 1>>),
              aps => #{Bssid => Ap#{pmk => pmk(maps:get(passphrase, Ap, none), Ssid)}
                       || #{bssid := Bssid, ssid := Ssid} = Ap <- Aps},
              rules => maps:get(rules, Scenario, []), retransmit => maps:get(retransmit, Scenario, 100),
              counter => 0, auth => none, seen => []},
    ok = erx_bwfm_fake:configure(Card, refuse, [Bssid || #{bssid := Bssid, refuses := true} <- Aps]),
    Air = spawn_link(fun() -> loop(State) end),
    Answer = maps:get(peer, Scenario, fun(_Frame) -> [] end),
    ok = erx_bwfm_fake:configure(Card, peer, fun({joined, _Bssid, _Sent} = Joined) -> Air ! Joined, [];
                                                (<<_:12/binary, ?ERX_WIFI_ETHERTYPE_EAPOL:16, _/binary>> = Frame) ->
                                                     Air ! {station, Frame}, [];
                                                (Frame) -> Answer(Frame)
                                             end),
    Air.

-doc "The station's EAPOL-Key frames that reached the air, oldest first, each `{Kind, Bssid}`, dropped ones too.".
seen(Air) ->
    Air ! {seen, self()},
    receive {seen, Air, Seen} -> Seen after 5000 -> error(no_air) end.

stop(Air) ->
    unlink(Air),
    exit(Air, kill),
    ok.

pmk(none, _Ssid) -> none;
pmk(Passphrase, Ssid) ->
    {ok, Pmk} = erx_wpa_secret:pmk(Passphrase, Ssid),
    Pmk.

loop(State) ->
    receive
        {joined, Bssid, Sent} -> loop(joined(Bssid, Sent, State));
        {station, Frame} -> loop(station(Frame, State));
        {retransmit, Timer} -> loop(retransmit(Timer, State));
        {seen, To} -> To ! {seen, self(), lists:reverse(maps:get(seen, State))}, loop(State)
    end.

%% An association: an open access point is done; a WPA2 one keeps the RSN element and
%% RSNXE of the station's request, Sent, and starts the 4-way handshake with message 1
%% under a new ANonce.
joined(Bssid, Sent, #{aps := Aps} = State) ->
    case maps:get(Bssid, Aps) of
        #{security := open} -> State#{auth := none};
        #{security := wpa2} -> send(State#{auth := #{bssid => Bssid, sent => offered(Sent), phase => sent1,
                                                     anonce => crypto:strong_rand_bytes(32), ptk => none, tries => 1,
                                                     timer => none}})
    end.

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
     #{counter := Counter, station := Sta, aps := Aps,
       auth := #{bssid := Bssid, phase := sent1, anonce := ANonce, sent := Sent} = Auth} = State) ->
    #{pmk := Pmk} = maps:get(Bssid, Aps),
    Ptk = erx_wpa_kdf:ptk(suite(psk), Pmk, Bssid, Sta, ANonce, SNonce),
    case erx_wpa_kdf:check_mic(suite(psk), maps:get(kck, Ptk), erx_wpa_key:mic_input(Key), Mic)
        andalso offered(Data) =:= Sent andalso Sent =/= malformed of
        true -> send(State#{auth := (cancel(Auth))#{phase := sent3, ptk := Ptk, tries := 1,
                                                  gtk => {1, crypto:strong_rand_bytes(16)}}});
        false -> State
    end;
take(message_4, #{replay_counter := Counter, mic := Mic} = Key,
     #{counter := Counter, auth := #{phase := sent3, ptk := #{kck := Kck}} = Auth} = State) ->
    case erx_wpa_kdf:check_mic(suite(psk), Kck, erx_wpa_key:mic_input(Key), Mic) of
        true -> State#{auth := (cancel(Auth))#{phase := done}};
        false -> State
    end;
take(_Kind, _Key, State) ->
    State.

%% The handshake's next message, under the next replay counter, with its retransmission armed.
send(#{card := Card, station := Sta, counter := Counter0, retransmit := Ms,
       auth := #{bssid := Bssid, phase := Phase, anonce := ANonce} = Auth} = State) ->
    Counter = Counter0 + 1,
    Body = case Phase of
               sent1 -> message_1(ANonce, Counter);
               sent3 -> message_3(Auth, Counter)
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

message_1(ANonce, Counter) ->
    key_frame(psk, ?ERX_WPA_KEY_INFO_PAIRWISE bor ?ERX_WPA_KEY_INFO_ACK, Counter, ANonce, 0, <<>>, none).

message_3(#{anonce := ANonce, ptk := #{kck := Kck, kek := Kek}, gtk := Gtk}, Counter) ->
    Plain = <<(wpa2_rsn())/binary, (group_kdes(Gtk, none, none))/binary>>,
    Info = ?ERX_WPA_KEY_INFO_PAIRWISE bor ?ERX_WPA_KEY_INFO_ACK bor ?ERX_WPA_KEY_INFO_MIC bor
        ?ERX_WPA_KEY_INFO_INSTALL bor ?ERX_WPA_KEY_INFO_SECURE bor ?ERX_WPA_KEY_INFO_ENCRYPTED,
    key_frame(psk, Info, Counter, ANonce, 0, wrap(Kek, pad(Plain)), Kck).

%% A WPA2 access point's RSN element, as its beacon and message 3 carry it: PSK, no
%% PMF (the fake chip offers none), sixteen PTKSA replay counters.
wpa2_rsn() -> rsn(psk, 16#0c).

%%% The frames an access point builds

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
An RSN element of CCMP, one AKM and the capabilities Caps, the element's first
capability byte: MFPR is bit 6, MFPC bit 7, the PTKSA replay counters bits 2-3.
""".
rsn(Akm, Caps) ->
    <<48, 20, 1:16/little, 0, 16#0f, 16#ac, 4, 1:16/little, 0, 16#0f, 16#ac, 4, 1:16/little,
      0, 16#0f, 16#ac, (suite(Akm)), Caps, 0>>.
