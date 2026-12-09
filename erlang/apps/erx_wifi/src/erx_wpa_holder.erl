%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wpa_holder).

-moduledoc """
The key holder's pure core (docs/design-wifi.md, "Credentials" and "Where the holder
runs"): the entries, at most wifi_networks_max, each with its SSID, PMK, SAE secret and
SAE-only mark; the order of each operation's steps; and the development build's `keys`
file, abi/formats/wpa_keys.txt, which it reads and writes. Its fuzz target is
`fuzz_wpa_holder`.

A request names the facet it came through, `wpa_key`, the station's, or `wpa_admin`,
the administrator's, and each facet takes only its own operations, so the right to
enroll a network follows from the facet. Every request is of fixed shape; one of any
other shape, or of another facet, is refused `badarg` and changes nothing, so the core
parses nothing. A holder whose file did not decode is `unavailable`, and so is each of
its answers.

A change the file must keep is a publication: request/2 answers `{publish, Bytes,
Pending}`, the process writes the bytes, and published/2 takes the write's outcome
and Pending to the answer and the next state. `set` and `forget` take effect only once
written, so the file and the memory agree; `mark` takes effect at once, `pending`, and
is `kept` once a write has carried it, its own or any later one. A write renamed into
place whose durability is unknown, `{error, {unsynced, _}}`, leaves the new file: the
change takes effect, as the file has it, and is answered `eio`, its outcome unknown,
with its marks still `pending`, so no later write puts back what it replaced.

Beside the entries the core keeps one SAE exchange ("Credentials"): `sae_commit` makes
the station's commit from the entry's PT and a draw of `rand` and `mask`, drawing again
where the arithmetic answers `retry`, up to a hundred draws; `sae_key` takes the peer's
commit to the KCK and keeps the PMK the exchange agreed, from which SAE's `ptk`
derives. The draws come from the entropy request/3 is given, so a test gives the
values a recording used.

What leaves is what the protocol gives: `sae_commit` answers the scalar and element
the commit sends on the air, `sae_key` the KCK, `ptk` the PTK's keys and `names` each
entry's SSID, which secrets it has, its identifier and its mark, never a key. Nothing
here logs, and no error term carries a request or an entry: a refusal is an atom.
""".

-include("generated/erx_abi.hrl").

-export([loaded/1, unavailable/0, request/2, request/3, published/2, encode/1]).
-export_type([state/0, pending/0, request/0, key_operation/0, admin_operation/0, answer/0, step/0, name/0,
              refusal/0]).

-type ssid() :: binary().
-type pmk() :: <<_:256>>.
-type mark() :: none | pending | kept.
%% SAE's secret: PT, SEC1's uncompressed point, and its password identifier.
-type sae() :: #{pt := binary(), identifier := none | binary()}.
-type entry() :: #{pmk := none | pmk(), sae := none | sae(), mark := mark()}.
%% The one SAE exchange ("Credentials"): an SSID's commit, its `rand`, PWE and the
%% station's own scalar, until its key; then the PMK that exchange agreed.
-type exchange() :: none
                  | {committed, ssid(), #{rand := <<_:256>>, pwe := <<_:520>>, scalar := <<_:256>>}}
                  | {agreed, ssid(), pmk()}.
-opaque state() :: unavailable | #{entries := #{ssid() => entry()}, exchange := exchange()}.
%% A publication's two outcomes: the answer and state once written, and once not.
-opaque pending() :: #{written := {answer(), state()}, unsynced := {answer(), state()},
                       refused := {answer(), state()}}.

-type akm() :: erx_abi_enums:ieee80211_akm().
%% The facets' protocol, declared here alone: the station's operations, `wpa_key`'s five,
%% and the administrator's, `wpa_admin`'s.
-type key_operation() :: names
                       | {mark, ssid()}
                       | {sae_commit, #{ssid := ssid(), spa := <<_:48>>, aa := <<_:48>>}}
                       | {sae_key, #{ssid := ssid(), scalar := <<_:256>>, element := <<_:512>>,
                                     rejected := binary()}}
                       | {ptk, #{ssid := ssid(), akm := akm(), aa := <<_:48>>, spa := <<_:48>>,
                                 anonce := <<_:256>>, snonce := <<_:256>>}}.
%% `set`'s SAE secret: the password's two hashed values, of which the holder makes PT,
%% and its identifier.
-type sae_secret() :: none | #{u1 := <<_:384>>, u2 := <<_:384>>, identifier := none | binary()}.
-type admin_operation() :: {set, #{ssid := ssid(), pmk := none | pmk(), sae := sae_secret()}} | {forget, ssid()}.
-type request() :: {wpa_key, key_operation()} | {wpa_admin, admin_operation()}.
%% An entry as `names` shows it: never a key.
-type name() :: #{ssid := ssid(), psk := boolean(), sae := boolean(), identifier := none | binary(),
                  mark := mark()}.
%% Every operation may answer `unavailable`. `sae_commit` answers the station's scalar
%% and element, `sae_key` the exchange's KCK and `ptk` the PTK's three keys, each else
%% why there is none ("Credentials").
-type answer() :: ok | {ok, [name()]} | {ok, erx_wpa_kdf:ptk()} | {ok, <<_:256>>, <<_:512>>} | {ok, <<_:256>>}
                | {error, unavailable | full | no_entry | no_secret | sae_only | no_pmk | no_commit
                          | bad_element | badarg | eio}.
-type step() :: {reply, answer(), state()} | {publish, binary(), pending()}.
%% Why a `keys` file did not decode: the rule it broke.
-type refusal() :: short | magic | too_many | length | ssid | identifier | no_secret | duplicate
                 | form.

-define(ADDRESS, 6).
%% PT's size: SEC1's uncompressed point, its tag byte and two coordinates.
-define(PT_SIZE, ?ERX_SAE_PT_SIZE).
%% The draws of `rand` and `mask` one commit makes before it gives up, as
%% dragonfly_generate_scalar does (dragonfly.c, lines 185-218): only a broken
%% generator reaches the last.
-define(DRAWS_MAX, 100).
-define(DRAW_SIZE, (2 * ?ERX_SAE_SCALAR_SIZE)).
-define(SSID(S), (is_binary(S) andalso byte_size(S) >= 1 andalso byte_size(S) =< ?ERX_IEEE80211_SSID_MAX)).
%% A field of fixed size: a binary of exactly N bytes, never a bitstring of N bytes and
%% some bits, which byte_size/1 alone would admit.
-define(BYTES(B, N), (is_binary(B) andalso byte_size(B) =:= N)).
-define(SCALAR(B), ?BYTES(B, ?ERX_SAE_SCALAR_SIZE)).

%%% The file

-doc """
The holder of a `keys` file's bytes, `absent` when there is none, which holds no
entries; `{error, Rule}` when the bytes do not decode, for the process to log and
become `unavailable`.
""".
-spec loaded(binary() | absent) -> {ok, state()} | {error, refusal()}.
loaded(absent) ->
    {ok, #{entries => #{}, exchange => none}};
loaded(Bytes) ->
    try decode(Bytes) of
        Entries -> {ok, #{entries => Entries, exchange => none}}
    catch
        throw:{keys_file, Rule} -> {error, Rule}
    end.

-doc """
The holder that answers every request `unavailable`: a holder whose file could not be
read or did not decode.
""".
-spec unavailable() -> state().
unavailable() -> unavailable.

%% A file's entries; throws {keys_file, Rule} at the first rule the bytes break. The
%% layout's own sizes bound every read, the header's count bounds the entries, and the
%% file must be exactly the header and those entries. An entry's lengths are checked
%% before its bytes are taken; then the entries must be the ones keys_file/1 writes back
%% to the same bytes, so a flag, a padding byte or an absent secret has one form.
decode(<<Header:?ERX_WPA_KEYS_HEADER_SIZE/binary, Body/binary>> = Bytes) ->
    #{magic := Magic, count := Count} = erx_abi_packed:decode(wpa_keys_header, Header),
    require(Magic =:= ?ERX_WPA_KEYS_MAGIC, magic),
    require(Count =< ?ERX_WIFI_NETWORKS_MAX, too_many),
    require(byte_size(Body) =:= Count * ?ERX_WPA_KEYS_ENTRY_SIZE, length),
    Pairs = [entry(erx_abi_packed:decode(wpa_keys_entry, Record))
             || <<Record:?ERX_WPA_KEYS_ENTRY_SIZE/binary>> <= Body],
    Entries = maps:from_list(Pairs),
    require(map_size(Entries) =:= Count, duplicate),
    require(keys_file(Entries) =:= Bytes, form),
    Entries;
decode(_Bytes) ->
    throw({keys_file, short}).

entry(#{ssid_length := SsidLength, ssid := Ssid, marked := Marked, has_pmk := HasPmk, has_pt := HasPt,
        pmk := Pmk, pt := Pt, identifier_length := IdLength, identifier := Id}) ->
    %% erx-seed: wpa-holder-ssid-length-trusted
    require(SsidLength >= 1 andalso SsidLength =< ?ERX_IEEE80211_SSID_MAX, ssid),
    require(IdLength =< ?ERX_SAE_PASSWORD_IDENTIFIER_MAX, identifier),
    require(HasPmk =:= ?ERX_WPA_KEYS_PRESENT orelse HasPt =:= ?ERX_WPA_KEYS_PRESENT, no_secret),
    {binary:part(Ssid, 0, SsidLength),
     #{pmk => present(HasPmk, Pmk),
       sae => present(HasPt, #{pt => Pt, identifier => identifier(binary:part(Id, 0, IdLength))}),
       mark => case Marked of
                   ?ERX_WPA_KEYS_ABSENT -> none;
                   _ -> kept
               end}}.

present(?ERX_WPA_KEYS_PRESENT, Value) -> Value;
present(_Flag, _Value) -> none.

identifier(<<>>) -> none;
identifier(Id) -> Id.

require(true, _Rule) -> ok;
require(false, Rule) -> throw({keys_file, Rule}).

-doc """
The `keys` file of a holder's entries, in SSID order. A mark is written whatever its
state, `pending` ones included, since writing it is what keeps it.
""".
-spec encode(state()) -> binary().
encode(#{entries := Entries}) -> keys_file(Entries).

%% The file's bytes depend on the entries alone; the SAE exchange (rand, PWE, a PMK in
%% flight) is never written. decode/1 also uses this to check that a file is in its one
%% canonical form.
-spec keys_file(#{ssid() => entry()}) -> binary().
keys_file(Entries) ->
    Header = erx_abi_packed:encode(wpa_keys_header, #{magic => ?ERX_WPA_KEYS_MAGIC, count => map_size(Entries)}),
    iolist_to_binary([Header | [record(Ssid, Entry) || {Ssid, Entry} <- lists:sort(maps:to_list(Entries))]]).

record(Ssid, #{pmk := Pmk, sae := Sae, mark := Mark}) ->
    {HasPt, Pt, Id} = case Sae of
                          none -> {?ERX_WPA_KEYS_ABSENT, <<>>, <<>>};
                          #{pt := P, identifier := none} -> {?ERX_WPA_KEYS_PRESENT, P, <<>>};
                          #{pt := P, identifier := I} -> {?ERX_WPA_KEYS_PRESENT, P, I}
                      end,
    {HasPmk, PmkBytes} = case Pmk of
                             none -> {?ERX_WPA_KEYS_ABSENT, <<>>};
                             _ -> {?ERX_WPA_KEYS_PRESENT, Pmk}
                         end,
    erx_abi_packed:encode(wpa_keys_entry,
                          #{ssid_length => byte_size(Ssid), ssid => padded(Ssid, ?ERX_IEEE80211_SSID_MAX),
                            marked => case Mark of
                                          none -> ?ERX_WPA_KEYS_ABSENT;
                                          _ -> ?ERX_WPA_KEYS_PRESENT
                                      end,
                            has_pmk => HasPmk, has_pt => HasPt,
                            pmk => padded(PmkBytes, ?ERX_WPA_PMK_SIZE),
                            pt => padded(Pt, ?PT_SIZE),
                            identifier_length => byte_size(Id),
                            identifier => padded(Id, ?ERX_SAE_PASSWORD_IDENTIFIER_MAX)}).

padded(Bytes, Size) -> <<Bytes/binary, 0:((Size - byte_size(Bytes)) * 8)>>.

%%% The operations

-doc """
The step a request takes: an answer and the next state, or a publication of the file
whose outcome published/2 takes.
""".
-spec request(term(), state()) -> step().
request(Request, State) ->
    request(Request, fun crypto:strong_rand_bytes/1, State).

-doc """
The step a request takes, as request/2's, with each SAE commit's draws of `rand` and
`mask` taken from Entropy, which answers the number of random bytes asked for: the
seam through which a test gives the core the values a recording used.
""".
-spec request(term(), fun((pos_integer()) -> binary()), state()) -> step().
request(_Request, _Entropy, unavailable) ->
    {reply, {error, unavailable}, unavailable};
request({wpa_key, names}, _Entropy, State) ->
    {reply, {ok, names(State)}, State};
request({wpa_key, {mark, Ssid}}, _Entropy, #{entries := Entries} = State) when ?SSID(Ssid) ->
    case Entries of
        #{Ssid := Entry} ->
            publish_if_pending(State#{entries := Entries#{Ssid := marked(Entry)}});
        #{} ->
            {reply, {error, no_entry}, State}
    end;
request({wpa_key, {sae_commit, #{ssid := Ssid, spa := Spa, aa := Aa} = Request}}, Entropy, State)
  when map_size(Request) =:= 3, ?SSID(Ssid), ?BYTES(Spa, ?ADDRESS), ?BYTES(Aa, ?ADDRESS) ->
    sae_commit(Ssid, Spa, Aa, Entropy, State);
request({wpa_key, {sae_key, #{ssid := Ssid, scalar := Scalar, element := Element, rejected := Rejected} = Request}},
        _Entropy, State)
  when map_size(Request) =:= 4, ?SSID(Ssid), ?SCALAR(Scalar), ?BYTES(Element, 2 * ?ERX_SAE_SCALAR_SIZE),
       is_binary(Rejected), byte_size(Rejected) rem 2 =:= 0, byte_size(Rejected) =< ?ERX_SAE_REJECTED_GROUPS_MAX ->
    sae_key(Ssid, Scalar, Element, Rejected, State);
request({wpa_key, {ptk, #{ssid := Ssid, akm := Akm, aa := Aa, spa := Spa, anonce := ANonce, snonce := SNonce}
                          = Request}},
        _Entropy, State)
  when map_size(Request) =:= 6, ?SSID(Ssid), (Akm =:= psk orelse Akm =:= psk_sha256 orelse Akm =:= sae),
       ?BYTES(Aa, ?ADDRESS), ?BYTES(Spa, ?ADDRESS),
       ?BYTES(ANonce, ?ERX_WPA_NONCE_SIZE), ?BYTES(SNonce, ?ERX_WPA_NONCE_SIZE) ->
    {reply, ptk(Ssid, Akm, Aa, Spa, ANonce, SNonce, State), State};
request({wpa_admin, {set, #{ssid := Ssid, pmk := Pmk, sae := Sae} = Request}}, _Entropy, State)
  when map_size(Request) =:= 3, ?SSID(Ssid), (Pmk =:= none orelse ?BYTES(Pmk, ?ERX_WPA_PMK_SIZE)),
       (Pmk =/= none orelse Sae =/= none) ->
    case sae_secret(Sae) of
        {ok, Secret} -> set(Ssid, Pmk, Secret, State);
        badarg -> {reply, {error, badarg}, State}
    end;
request({wpa_admin, {forget, Ssid}}, _Entropy, #{entries := Entries, exchange := Exchange} = State) when ?SSID(Ssid) ->
    case Entries of
        #{Ssid := _} ->
            Forgotten = State#{entries := maps:remove(Ssid, Entries), exchange := without(Ssid, Exchange)},
            publish(Forgotten, ok, {error, eio}, {{error, unavailable}, State});
        #{} ->
            {reply, ok, State}
    end;
request(_Request, _Entropy, State) ->
    {reply, {error, badarg}, State}.

-doc """
A publication's answer and next state from the write's outcome: on `ok` every mark
the file now carries is `kept`; on `{unsynced, _}` the state is the one written, its
marks as they were; on another error the state is the one the request leaves
unwritten, which for `mark` still holds the mark, `pending`.
""".
-spec published(ok | {error, term()}, pending()) -> {reply, answer(), state()}.
published(ok, #{written := {Answer, State}}) -> {reply, Answer, State};
published({error, {unsynced, _Reason}}, #{unsynced := {Answer, State}}) -> {reply, Answer, State};
published({error, _Reason}, #{refused := {Answer, State}}) -> {reply, Answer, State}.

%% The mark is in memory before anything is written, and a write follows while any
%% mark is pending, this one or an earlier one, so a pending mark is written again at
%% every later `mark`.
publish_if_pending(#{entries := Entries} = Marked) ->
    case lists:any(fun(#{mark := Mark}) -> Mark =:= pending end, maps:values(Entries)) of
        true -> publish(Marked, {ok, names(kept(Marked))}, {ok, names(Marked)}, {{ok, names(Marked)}, Marked});
        false -> {reply, {ok, names(Marked)}, Marked}
    end.

marked(#{mark := none} = Entry) -> Entry#{mark := pending};
marked(Entry) -> Entry.

%% `set`'s SAE secret as the entry keeps it: PT of the two hashed values, with the
%% identifier; `badarg` for a value of the wrong shape, or two whose images cancel.
sae_secret(none) ->
    {ok, none};
sae_secret(#{u1 := U1, u2 := U2, identifier := Id} = Sae)
  when map_size(Sae) =:= 3, ?BYTES(U1, ?ERX_SAE_HASHED_VALUE_SIZE), ?BYTES(U2, ?ERX_SAE_HASHED_VALUE_SIZE),
       (Id =:= none orelse (is_binary(Id) andalso byte_size(Id) >= 1
                            andalso byte_size(Id) =< ?ERX_SAE_PASSWORD_IDENTIFIER_MAX)) ->
    case erx_wpa_arith:pt(U1, U2) of
        {ok, Pt} -> {ok, #{pt => Pt, identifier => Id}};
        badarg -> badarg
    end;
sae_secret(_Sae) ->
    badarg.

%% The entry of Ssid with the given secrets, which replace both of an existing entry's;
%% its mark is kept, since a `set` never clears a mark.
set(Ssid, Pmk, Sae, #{entries := Entries} = State) ->
    case Entries of
        #{Ssid := Entry} ->
            stored(Ssid, Entry#{pmk := Pmk, sae := Sae}, State);
        #{} when map_size(Entries) >= ?ERX_WIFI_NETWORKS_MAX ->
            {reply, {error, full}, State};
        #{} ->
            stored(Ssid, #{pmk => Pmk, sae => Sae, mark => none}, State)
    end.

stored(Ssid, Entry, #{entries := Entries, exchange := Exchange} = State) ->
    Set = State#{entries := Entries#{Ssid => Entry}, exchange := without(Ssid, Exchange)},
    publish(Set, ok, {error, eio}, {{error, unavailable}, State}).

%% The file of State, to be answered Answer with the marks kept once written, Unsynced
%% with State itself once in place but not known to last, and as Refused says when not.
publish(State, Answer, Unsynced, Refused) ->
    {publish, encode(State), #{written => {Answer, kept(State)}, unsynced => {Unsynced, State},
                               refused => Refused}}.

%% Every mark a written file carries is kept.
kept(#{entries := Entries} = State) ->
    State#{entries := maps:map(fun(_Ssid, #{mark := none} = Entry) -> Entry;
                                  (_Ssid, Entry) -> Entry#{mark := kept}
                               end, Entries)}.

%% The exchange without what it holds for Ssid: a network whose secrets are replaced
%% or forgotten keeps no exchange made from the old ones.
without(Ssid, {_Step, Ssid, _Values}) -> none;
without(_Ssid, Exchange) -> Exchange.

%%% SAE's secret half

%% The station's commit for Ssid, from the entry's PT and the first draw of `rand` and
%% `mask` the arithmetic takes; it replaces the exchange, and answers the scalar and
%% the element. `unavailable` at the last draw, changing nothing.
sae_commit(Ssid, Spa, Aa, Entropy, #{entries := Entries} = State) ->
    case Entries of
        #{Ssid := #{sae := #{pt := Pt}}} -> draw_commit(Ssid, Pt, Spa, Aa, Entropy, ?DRAWS_MAX, State);
        #{} -> {reply, {error, no_secret}, State}
    end.

draw_commit(_Ssid, _Pt, _Spa, _Aa, _Entropy, 0, State) ->
    {reply, {error, unavailable}, State};
draw_commit(Ssid, Pt, Spa, Aa, Entropy, Draws, State) ->
    case drawn(Entropy) of
        {Rand, Mask} ->
            case erx_wpa_arith:commit(Pt, Spa, Aa, Rand, Mask) of
                {Pwe, Scalar, Element} ->
                    Exchange = {committed, Ssid, #{rand => Rand, pwe => Pwe, scalar => Scalar}},
                    {reply, {ok, Scalar, Element}, State#{exchange := Exchange}};
                retry ->
                    draw_commit(Ssid, Pt, Spa, Aa, Entropy, Draws - 1, State);
                badarg ->
                    {reply, {error, unavailable}, State}
            end;
        short ->
            {reply, {error, unavailable}, State}
    end.

%% One draw of `rand` and `mask` from Entropy, or `short` when it answers otherwise.
drawn(Entropy) ->
    case Entropy(?DRAW_SIZE) of
        <<Rand:?ERX_SAE_SCALAR_SIZE/binary, Mask:?ERX_SAE_SCALAR_SIZE/binary>> -> {Rand, Mask};
        _ -> short
    end.

%% The KCK of the exchange over the peer's commit: the exchange then keeps the PMK it
%% agreed in place of its values. `bad_element` changes nothing, and `no_commit` answers
%% a key for an SSID whose commit is not the one in progress.
sae_key(Ssid, PeerScalar, PeerElement, Rejected,
        #{exchange := {committed, Ssid, #{rand := Rand, pwe := Pwe, scalar := Own}}} = State) ->
    case erx_wpa_arith:keys(Pwe, Rand, Own, PeerScalar, PeerElement, Rejected) of
        {ok, Kck, Pmk} -> {reply, {ok, Kck}, State#{exchange := {agreed, Ssid, Pmk}}};
        bad_element -> {reply, {error, bad_element}, State}
    end;
sae_key(_Ssid, _PeerScalar, _PeerElement, _Rejected, State) ->
    {reply, {error, no_commit}, State}.

%% SAE's PTK is from the PMK its exchange agreed; without one there is none. PSK's is
%% from the entry's PMK, refused on a marked entry.
ptk(Ssid, sae, Aa, Spa, ANonce, SNonce, #{exchange := Exchange}) ->
    case Exchange of
        {agreed, Ssid, Pmk} -> {ok, erx_wpa_arith:ptk(sae, Pmk, Aa, Spa, ANonce, SNonce)};
        _ -> {error, no_pmk}
    end;
ptk(Ssid, Akm, Aa, Spa, ANonce, SNonce, #{entries := Entries}) ->
    case Entries of
        #{Ssid := #{mark := Mark}} when Mark =/= none -> {error, sae_only};
        #{Ssid := #{pmk := Pmk}} when Pmk =/= none -> {ok, erx_wpa_arith:ptk(Akm, Pmk, Aa, Spa, ANonce, SNonce)};
        #{} -> {error, no_secret}
    end.

names(#{entries := Entries}) ->
    %% erx-seed: wpa-holder-names-carry-pmk
    [#{ssid => Ssid, psk => Pmk =/= none, sae => Sae =/= none,
       identifier => case Sae of
                         #{identifier := Id} -> Id;
                         none -> none
                     end,
       mark => Mark}
     || {Ssid, #{pmk := Pmk, sae := Sae, mark := Mark}} <- lists:sort(maps:to_list(Entries))].
