%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_wlankey).
-moduledoc """
`wlankey set [-s [-i id]] ssid` and `wlankey forget ssid`: give a WiFi network its
secret, or take it away (docs/design-wifi.md, "Giving a secret"). FreeBSD keeps a
network's passphrase in /etc/wpa_supplicant.conf, which only root edits; erXos keeps no
passphrase anywhere, so this command, not a file, is how a secret is given.

* `set` asks for a passphrase of 8 to 63 printable ASCII characters, which serves WPA2
  and WPA3, or 64 hexadecimal digits, a raw PSK, which serves WPA2 alone. With `-s` it
  then asks for an SAE password, with `-i` its identifier, which WPA3 uses in place of
  the passphrase; an empty passphrase then gives the network the SAE password alone.
* `forget` removes the network's entry, its SAE-only mark included.

An SSID is text, or `0x` and its bytes in hexadecimal digits. Each answer is read as one
line of standard input, with echo off while that input is the session's terminal and
put back however the read ends, as readpassphrase(3) does; a prompt goes to standard
error. The command derives, here in the session, the PMK and SAE's two hashed values
(erx_wpa_secret:set/3), sends them to the key holder through the session's `wpa_admin`
facet, and drops what was typed: no passphrase or password leaves the session, whatever
answers. Once the holder has answered `ok`, it writes `names` to the WiFi tree's `ctl`,
so the station reads the entries at once; without that the change takes effect at the
station's next choice, which a refused or lost write says.

Errors print as the command's own, with status 1: the holder's `full` and `unavailable`,
`badarg`, and a secret of the wrong form. An answer lost past the wait says the change
may or may not have been made. Nothing is sent twice.

Authority. The command needs the `wpa_admin` facet, which the development manifest
grants root's session template alone, so any other session refuses it with the shell's
`no_facet` before it starts. It declares the `wifi` tree, which it tells to read the
names again, with `-erx_needs_some`: without the tree it keeps the key and says so.

parse/1 decides; run/2 reads, derives and sends.
""".
-behaviour(erx_cmd).

-erx_command(wlankey).
-erx_usage("wlankey set [-s [-i id]] ssid | wlankey forget ssid").
-erx_needs([wpa_admin]).
-erx_needs_some([wifi]).

-export([run/2]).
-export([parse/1]).

-include("generated/erx_abi.hrl").

%% How long `set` waits for the holder, whose answer follows a write, sync and rename
%% of its file on the data volume.
-define(HOLDER_WAIT_MS, 30000).

-doc "What the arguments ask for: a set, with its options, or a forget.".
-type operation() :: {set, #{ssid := binary(), sae := boolean(), identifier := none | binary()}}
                   | {forget, binary()}.

-spec run([binary()], erx_cmd:ctx()) -> ok | {error, usage | {reported, binary()}}.
run(Args, Ctx) ->
    %% What is typed, and what is derived from it, are this process's: no inspection
    %% or crash dump of the session shows them.
    process_flag(sensitive, true),
    case parse(Args) of
        {ok, Operation} ->
            {ok, Facet} = erx_cmd:facet(Ctx, wpa_admin),
            operation(Operation, Facet, Ctx);
        {error, {ssid, _Ssid}} ->
            failed(Ctx, <<"invalid SSID">>);
        {error, usage} ->
            {error, usage}
    end.

-doc """
The operation the arguments ask for: `{ok, Operation}`, `{error, usage}`, or
`{error, {ssid, Ssid}}` for an SSID that is not 1 to 32 bytes of text or of `0x` and
hexadecimal digits.
""".
-spec parse([binary()]) -> {ok, operation()} | {error, usage | {ssid, binary()}}.
parse([<<"forget">>, Ssid]) ->
    named(Ssid, fun(Bytes) -> {forget, Bytes} end);
parse([<<"set">> | Rest]) ->
    case erx_cmd:getopt(Rest, "si:") of
        {ok, Options, [Ssid]} -> set(Options, Ssid);
        _ -> {error, usage}
    end;
parse(_Args) ->
    {error, usage}.

set(Options, Ssid) ->
    Sae = lists:member($s, Options),
    case {Sae, [Id || {$i, Id} <- Options]} of
        {false, [_ | _]} -> {error, usage};
        {_, Ids} -> named(Ssid, fun(Bytes) -> {set, #{ssid => Bytes, sae => Sae, identifier => last(Ids)}} end)
    end.

last([]) -> none;
last(Ids) -> lists:last(Ids).

named(<<"0", X, Hex/binary>> = Ssid, Operation) when X =:= $x; X =:= $X ->
    try binary:decode_hex(Hex) of
        Bytes -> sized(Bytes, Ssid, Operation)
    catch
        error:badarg -> {error, {ssid, Ssid}}
    end;
named(Ssid, Operation) ->
    sized(Ssid, Ssid, Operation).

sized(Bytes, _Ssid, Operation) when byte_size(Bytes) >= 1, byte_size(Bytes) =< ?ERX_IEEE80211_SSID_MAX ->
    {ok, Operation(Bytes)};
sized(_Bytes, Ssid, _Operation) ->
    {error, {ssid, Ssid}}.

operation({forget, Ssid}, Facet, Ctx) ->
    sent(Facet, {forget, Ssid}, Ctx);
operation({set, #{ssid := Ssid, sae := Sae, identifier := Id}}, Facet, Ctx) ->
    Passphrase = secret(Ctx, <<"passphrase:">>),
    Password = case Sae of
                   true -> {secret(Ctx, <<"SAE password:">>), Id};
                   false -> none
               end,
    case erx_wpa_secret:set(Ssid, Passphrase, Password) of
        {ok, Request} -> sent(Facet, Request, Ctx);
        {error, Rule} -> failed(Ctx, refused(Rule))
    end.

%% Request sent to the holder through Facet once, and its answer reported; after an
%% `ok`, the station told to read the entries again.
sent(Facet, Request, Ctx) ->
    case call(Facet, Request) of
        ok ->
            names(Ctx);
        {error, Lost} when Lost =:= eio; Lost =:= failed ->
            _ = names(Ctx),
            failed(Ctx, <<"the holder failed; the change may or may not have been made">>);
        {error, Reason} ->
            failed(Ctx, atom_to_binary(Reason));
        lost ->
            failed(Ctx, <<"no answer; the change may or may not have been made">>)
    end.

%% A facet drops a request it refuses without an answer, and one that ends or stays
%% silent past the wait may or may not have reached the holder (erx_facet).
call(Facet, Request) ->
    try gen_server:call(Facet, Request, ?HOLDER_WAIT_MS) of
        ok -> ok;
        {error, Reason} when is_atom(Reason) -> {error, Reason};
        _Other -> {error, failed}
    catch
        exit:{noproc, _} -> {error, unavailable};
        exit:_ -> lost
    end.

names(Ctx) ->
    case erx_svc_client:command(<<"wifi">>, <<"names\n">>, ?ERX_SVC_WAIT_MAX) of
        ok ->
            ok;
        _Refused ->
            erx_cmd:diagnostic(Ctx, <<"wlankey: kept; the station reads it at its next choice">>)
    end.

%% One answer of standard input without its newline, with echo off on a terminal.
secret(Ctx, Prompt) ->
    ok = erx_cmd:diagnostic(Ctx, Prompt),
    case erx_cmd:isatty(Ctx, stdin) of
        true -> unechoed(Ctx);
        false -> line(Ctx)
    end.

unechoed(Ctx) ->
    {ok, #{lflag := Local} = Termios} = erx_cmd:tty(Ctx, tcgetattr),
    ok = erx_cmd:tty(Ctx, {tcsaflush, Termios#{lflag := Local -- [echo]}}),
    try
        line(Ctx)
    after
        ok = erx_cmd:tty(Ctx, {tcsaflush, Termios})
    end.

line(Ctx) ->
    case erx_cmd:read_line(Ctx) of
        eof -> <<>>;
        Line -> unterminated(Line)
    end.

%% A line without its end, a newline or a carriage return and a newline, as
%% readpassphrase(3) ends one.
unterminated(Line) when byte_size(Line) >= 2, binary_part(Line, byte_size(Line), -2) =:= <<"\r\n">> ->
    binary_part(Line, 0, byte_size(Line) - 2);
unterminated(Line) when byte_size(Line) >= 1, binary_part(Line, byte_size(Line), -1) =:= <<"\n">> ->
    binary_part(Line, 0, byte_size(Line) - 1);
unterminated(Line) ->
    Line.

refused(passphrase) -> <<"a passphrase is 8 to 63 printable characters, or 64 hexadecimal digits">>;
refused(password) -> <<"an SAE password is 1 to 128 bytes">>;
refused(identifier) -> <<"an SAE password identifier is 1 to 64 bytes">>;
refused(ssid) -> <<"invalid SSID">>;
refused(derivation) -> <<"the derivation failed">>.

failed(Ctx, Why) ->
    ok = erx_cmd:diagnostic(Ctx, [<<"wlankey: ">>, Why]),
    {error, {reported, <<"1">>}}.
