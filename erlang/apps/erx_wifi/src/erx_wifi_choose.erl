%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_choose).

-moduledoc """
The station's choice (docs/design-wifi.md, "Choosing a network"): a pure function
of one view, which returns a verdict for every BSS of the last scan and at most one
pick. The verdicts are what `/proc` shows, so what a front end reads and what the
station acts on are one value.

A BSS's verdict is decided in three steps, each of which may end it:

1. Its network: an SSID is known when a configuration block names it or the key
   holder's names list a secret for it, the second with the default block; `want`
   narrows the known networks. With the names `unavailable` an SSID no block names
   is `keys_unavailable`, since the station cannot tell a network without a secret
   from one whose secret it cannot reach.
2. admit/4: the protection of management frames and the AKM, from the block, the
   SSID's keys, the BSS's RSN element and RSNXE, and the chip. It reads no memory,
   so no failure changes what is admitted or with which AKM and PMF (WF13).
3. The memory: an admitted BSS that is held is postponed, never re-admitted.

Open is a statement, never an absence (WF16): an open BSS is admitted only under a
block whose `key_mgmt` is `NONE` or under `want` `{open, SSID}`, which stands for
that block whatever the configuration and the names say of the SSID.

The BSS records are the scan's, already parsed: the station's chip process reads
the elements, and this module decides from their values.
""".

-export([choose/1, admit/4, default_block/0, commanded/2]).
-export_type([view/0, block/0, bss/0, verdict/0, candidate/0, akm/0, pmf/0, keys/0, want/0, names/0]).

-type ssid() :: erx_wifi_mlme:ssid().
-type akm() :: erx_wifi_elements:akm().
-type pmf() :: erx_wifi_elements:pmf().
%% A network block of the configuration, every key filled in: open (`[none]`) or
%% protected (a non-empty list of AKMs), never both; SAE never with `ieee80211w` 0.
-type block() :: #{key_mgmt := [none] | [akm(), ...], ieee80211w := 0..2, priority := integer(),
                   _ => _}.
%% The key holder's entry for an SSID, as its `names` answer carries it.
-type entry() :: #{psk := boolean(), sae := boolean(), mark := none | pending | kept, _ => _}.
%% What admit/4 knows of an SSID's secrets: which the names list, and whether the
%% names or the station's marks make it SAE-only; `unavailable` lists none.
-type keys() :: unavailable | #{psk := boolean(), sae := boolean(), sae_only := boolean()}.
%% A scanned BSS, the scan's record, of which the choice reads the address, the SSID,
%% the signal and the security fields.
-type bss() :: erx_wifi_mlme:bss().
-type chip() :: #{sae_ext := boolean(), mfp := boolean()}.
-type want() :: any | {only, ssid()} | {open, ssid()} | none.
%% The key holder's last answer: which SSIDs it has which secrets for, or `unavailable`.
-type names() :: unavailable | {ok, #{ssid() => entry()}}.
%% `joined` is the join in progress or open as it was requested: its BSS, AKM and PMF.
-type view() :: #{blocks := #{ssid() => block()}, names := names(),
                  marks := [ssid()], bsss := [bss()], memory := erx_wifi_memory:memory(), want := want(),
                  chip := chip(), joined := candidate() | none, now := integer()}.
-type reason() :: not_wanted | no_secret | keys_unavailable | sae_only | no_sae_ext | no_h2e | pmf_required
                | pmf_unavailable | akm_unsupported | cipher_unsupported | not_open.
-type verdict() :: joined | {candidate, akm() | none, pmf()} | {held, bss | secret_failed, integer()}
                 | unknown | {refused, reason()}.
-type candidate() :: #{bss := bss(), akm := akm() | none, pmf := pmf()}.

%% The block that `want` `{open, SSID}` states.
-define(OPEN_BLOCK, #{key_mgmt => [none], ieee80211w => 0, priority => 0, scan_ssid => false}).
%% The supported AKMs in the order the station prefers them, wpa_supplicant's
%% (wpa_supplicant.c:2140-2169).
-define(PREFERRED, [sae, psk_sha256, psk]).

-doc """
The block of a network known only by its secret, and every value a block leaves
out: the strongest AKM the secret serves, and management frames protected wherever
the access point can.
""".
-spec default_block() -> block().
default_block() ->
    #{key_mgmt => [psk, psk_sha256, sae], ieee80211w => 1, priority => 0, scan_ssid => false}.

-doc """
The network an `ssid` command names when the command's own block stands for it, or
`none`: `{open, SSID}`'s always, since its block stands whatever the configuration
says, and `{only, SSID}`'s when no block of the configuration names the SSID. A scan
probes for it once a pass misses it (docs/design-wifi.md, "Scanning and the
lifecycle"). A block of the configuration keeps its `scan_ssid` as written, and `any`
and `none` name no network.
""".
-spec commanded(want(), #{ssid() => block()}) -> ssid() | none.
commanded({open, Ssid}, _Blocks) -> Ssid;
commanded({only, Ssid}, Blocks) when not is_map_key(Ssid, Blocks) -> Ssid;
commanded(_Want, _Blocks) -> none.

-doc """
Every BSS of the view's table with its verdict, in the table's order, and the pick:
the candidate of the highest priority, then the strongest signal, then the lowest
address; none when there is no candidate.
""".
-spec choose(view()) -> #{verdicts := [{bss(), verdict()}], pick := candidate() | none}.
choose(#{bsss := Bsss} = View) ->
    Assessed = [assess(Bss, View) || Bss <- Bsss],
    #{verdicts => [{Bss, Verdict} || {Bss, Verdict, _} <- Assessed], pick => pick(Assessed)}.

pick(Assessed) ->
    Ranked = lists:sort([{-Priority, -Signal, Bssid, #{bss => Bss, akm => Akm, pmf => Pmf}}
                         || {#{bssid := Bssid, signal := Signal} = Bss, {candidate, Akm, Pmf}, Priority} <- Assessed]),
    case Ranked of
        [{_, _, _, Candidate} | _] -> Candidate;
        [] -> none
    end.

%% A BSS's verdict and its network's priority.
assess(#{bssid := Bssid, ssid := Ssid} = Bss, #{chip := Chip} = View) ->
    case network(Ssid, standing(Bssid, View)) of
        {wanted, #{priority := Priority} = Block, Keys} ->
            case admit(Block, Keys, Bss, Chip) of
                {ok, Akm, Pmf} -> {Bss, postponed({Akm, Pmf}, Bssid, Ssid, View), Priority};
                {refused, Reason} -> {Bss, {refused, Reason}, Priority}
            end;
        {verdict, Verdict} ->
            {Bss, Verdict, 0}
    end.

%% An admitted BSS's verdict: the joined BSS is `joined` while it is admitted with the
%% join's AKM and PMF, whatever the memory says of it; any other is held while the
%% memory holds it.
postponed(Admission, Bssid, _Ssid, #{joined := #{bss := #{bssid := Bssid}, akm := Akm, pmf := Pmf}})
  when Admission =:= {Akm, Pmf} ->
    joined;
postponed({Akm, Pmf}, Bssid, Ssid, #{memory := Memory, now := Now}) ->
    case erx_wifi_memory:held(Memory, {Bssid, Ssid}, Now) of
        none -> {candidate, Akm, Pmf};
        {Kind, Until} -> {held, Kind, Until}
    end.

%% The network of an SSID: wanted with its block and keys, or the verdict that ends
%% the BSS before admission.
network(Ssid, #{want := {open, Ssid}, names := Names, marks := Marks}) ->
    {wanted, ?OPEN_BLOCK, keys(Ssid, Names, Marks)};
network(Ssid, #{blocks := Blocks, names := Names, marks := Marks, want := Want}) ->
    case {block(Ssid, Blocks, Names), Names} of
        {none, unavailable} -> {verdict, {refused, keys_unavailable}};
        {none, {ok, _}} -> {verdict, unknown};
        {Block, _} ->
            case wanted(Want, Ssid) of
                true -> {wanted, Block, keys(Ssid, Names, Marks)};
                false -> {verdict, {refused, not_wanted}}
            end
    end.

block(Ssid, Blocks, Names) ->
    case {Blocks, Names} of
        {#{Ssid := Block}, _} -> Block;
        {#{}, {ok, #{Ssid := #{psk := Psk, sae := Sae}}}} when Psk; Sae -> default_block();
        {#{}, _} -> none
    end.

wanted(any, _Ssid) -> true;
wanted({only, Ssid}, Ssid) -> true;
wanted(_Want, _Ssid) -> false.

keys(_Ssid, unavailable, _Marks) ->
    unavailable;
keys(Ssid, {ok, Entries}, Marks) ->
    Marked = lists:member(Ssid, Marks),
    case Entries of
        #{Ssid := #{psk := Psk, sae := Sae, mark := Mark}} ->
            #{psk => Psk, sae => Sae, sae_only => Marked orelse Mark =/= none};
        #{} ->
            #{psk => false, sae => false, sae_only => Marked}
    end.

-doc """
Whether a BSS may be joined under Block, and with which AKM and PMF; `none` and
`none` for an open network. An open block takes an open BSS alone and every other
block a protected BSS alone. A protected BSS is refused, in this order, when the
names are unavailable, by the design's PMF table, and when it does not offer
CCMP-128 as its pairwise and group cipher. Then the AKM: the station takes SAE,
then PSK-SHA256, then PSK, of those that pass every rule below; when none passes,
the refusal is that of the rule that removed the last one, but where SAE's own
secret is listed and SAE fell to `no_sae_ext`, `no_h2e` or the PMF rule, that
rule's: a passphrase would not bring SAE, even where the BSS also offers PSK. The
rules run in this order, so `no_secret`, for which a front end offers a passphrase,
is reported only where a secret would make the BSS joinable:

1. `akm_unsupported`: the block allows the AKM and the BSS offers it;
2. `sae_only`: not PSK or PSK-SHA256 for an SSID that is SAE-only;
3. `no_sae_ext`, `no_h2e`: SAE only with `sae_ext` and hash-to-element;
4. `pmf_required` or, where the firmware does not answer `mfp`,
   `pmf_unavailable`: SAE only with PMF;
5. `no_secret`: the AKM's own secret is listed.
""".
-spec admit(block(), keys(), bss(), chip()) -> {ok, akm() | none, pmf()} | {refused, reason()}.
admit(Block, Keys, Bss, Chip) ->
    try
        admitted(Block, Keys, Bss, Chip)
    catch
        throw:{refused, Reason} -> {refused, Reason}
    end.

admitted(#{key_mgmt := [none]}, _Keys, #{security := open}, _Chip) ->
    {ok, none, none};
admitted(#{key_mgmt := [none]}, _Keys, _Bss, _Chip) ->
    refuse(akm_unsupported);
admitted(_Block, _Keys, #{security := open}, _Chip) ->
    refuse(not_open);
admitted(_Block, unavailable, _Bss, _Chip) ->
    refuse(keys_unavailable);
admitted(_Block, _Keys, #{security := legacy}, _Chip) ->
    refuse(akm_unsupported);
admitted(#{key_mgmt := Allowed, ieee80211w := W}, Keys, #{security := {rsn, Rsn}, h2e := H2e}, Chip) ->
    Pmf = pmf(W, Rsn, Chip),
    #{akms := Offered, pairwise := Pairwise, group := Group} = Rsn,
    case lists:member(ccmp, Pairwise) andalso Group =:= ccmp of
        true -> ok;
        false -> refuse(cipher_unsupported)
    end,
    #{sae_only := SaeOnly} = Keys,
    #{sae_ext := SaeExt, mfp := Mfp} = Chip,
    NoPmf = case Mfp of
                true -> pmf_required;
                false -> pmf_unavailable
            end,
    Rules = [{akm_unsupported, fun(Akm) -> lists:member(Akm, Offered) end},
             {sae_only, fun(Akm) -> Akm =:= sae orelse not SaeOnly end},
             {no_sae_ext, fun(Akm) -> Akm =/= sae orelse SaeExt end},
             {no_h2e, fun(Akm) -> Akm =/= sae orelse H2e end},
             {NoPmf, fun(Akm) -> Akm =/= sae orelse Pmf =/= none end},
             {no_secret, fun(Akm) -> own_secret(Akm, Keys) end}],
    Candidates = [Akm || Akm <- ?PREFERRED, lists:member(Akm, Allowed)],
    case lists:foldl(fun keep/2, {Candidates, []}, Rules) of
        {[Akm | _], _Removed} -> {ok, Akm, Pmf};
        {[], Removed} -> refuse(refusal(Removed, Keys))
    end.

%% The AKMs that pass one rule, and each one removed with the rule that removed it,
%% last first; once none is left the rules remove nothing more.
keep({_Reason, _Passes}, {[], Removed}) ->
    {[], Removed};
keep({Reason, Passes}, {Akms, Removed}) ->
    {Kept, Dropped} = lists:partition(Passes, Akms),
    {Kept, lists:reverse([{Akm, Reason} || Akm <- Dropped], Removed)}.

%% The refusal once no AKM is left: the last rule's, but `no_secret` gives way to what
%% SAE lacks where SAE's own secret is listed.
refusal([{_Akm, no_secret} | _] = Removed, Keys) ->
    case [Reason || {sae, Reason} <- Removed, sae_lacks(Reason), own_secret(sae, Keys)] of
        [Lacks] -> Lacks;
        [] -> no_secret
    end;
refusal([{_Akm, Reason} | _], _Keys) ->
    Reason.

sae_lacks(Reason) -> lists:member(Reason, [no_sae_ext, no_h2e, pmf_required, pmf_unavailable]).

own_secret(sae, #{sae := Sae}) -> Sae;
own_secret(_Psk, #{psk := Psk}) -> Psk.

%% The view for one BSS. While the names are `unavailable`, the joined BSS's own secret,
%% the one its join's AKM uses (own_secret/2's pairing), stands for its SSID's entry, so a
%% holder that is briefly unavailable never refuses the join it already made ("Failure
%% handling": a port already open stays until its next rekey asks the holder for a PTK);
%% every other rule of the view still decides it, and every other BSS is refused
%% `keys_unavailable`.
standing(Bssid, #{names := unavailable,
                  joined := #{bss := #{bssid := Bssid, ssid := Ssid}, akm := Akm}} = View) when Akm =/= none ->
    View#{names := {ok, #{Ssid => #{psk => Akm =/= sae, sae => Akm =:= sae, mark => none}}}};
standing(_Bssid, View) ->
    View.

%% PMF from the block's `ieee80211w`, the BSS's MFPC and MFPR, and whether the
%% firmware answers `mfp`: the design's table, row by row. A refusal by the BSS's
%% capabilities is `pmf_required`, one by the firmware `pmf_unavailable`.
pmf(2, #{mfpc := true}, #{mfp := true}) -> required;
pmf(2, #{mfpc := true}, #{mfp := false}) -> refuse(pmf_unavailable);
pmf(2, #{mfpc := false}, _Chip) -> refuse(pmf_required);
pmf(1, #{mfpr := true}, #{mfp := true}) -> required;
pmf(1, #{mfpr := true}, #{mfp := false}) -> refuse(pmf_unavailable);
pmf(1, #{mfpc := true}, #{mfp := true}) -> capable;
pmf(1, _Rsn, _Chip) -> none;
pmf(0, #{mfpr := true}, _Chip) -> refuse(pmf_required);
pmf(0, #{mfpr := false}, _Chip) -> none.

refuse(Reason) -> throw({refused, Reason}).
