%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_ssh_wire).
-moduledoc """
The system domain's one reader of what SSH hands it (docs/design-ssh.md,
"Logging in", S3): the fixed-format Ed25519 key and signature blobs and the
five length-prefixed strings that begin a key exchange's hash input, each
bounded. The layouts and constants are abi/formats/ssh.txt's.

* key_blob/1 is erx_boot_keys:key_blob/1, the matcher every reader of root's
  login keys shares: the string `ssh-ed25519` and a 32-byte key (RFC 8709,
  section 4), compared whole.
* signature/1 takes the signature blob, the same name and a 64-byte signature
  (RFC 8709, section 6), compared whole.
* exchange/1 takes an exchange's hash input, at most ssh_exchange_input_max
  bytes, and reads its first five strings (RFC 4253, section 8): the client's
  and the server's version lines, the client's and the server's
  SSH_MSG_KEXINIT payloads and the host key. Each string's length is checked
  against the bytes that remain before the string is taken; what follows the
  host key is not read. The server's payload must begin with the message
  number and a cookie (RFC 4253, section 7.1), which it answers.
* key_login/3 reads a key login's three parts with the three readers above
  and answers each value it derives beside what it was read from: the
  exchange's input with its server cookie, the key blob with its key, and the
  signature. It is the one reader of a login, so no cookie is paired with an
  input it was not read from, nor a key with another blob.

Every reader answers `{error, badarg}` for what does not fit and never raises.
A key's 32 bytes are read only as bytes; the verifier, erx_bytes:ed25519_verify/3,
decodes them as a point.
""".

-export([key_blob/1, signature/1, exchange/1, key_login/3]).
-export_type([exchange/0, key_login/0]).

-include("generated/erx_abi.hrl").

-define(NAME, ?ERX_SSH_ED25519_NAME_BYTES).
-define(NAME_SIZE, ?ERX_SSH_ED25519_NAME_SIZE).
-define(SIGNATURE_SIZE, ?ERX_SSH_ED25519_SIGNATURE_SIZE).
-define(COOKIE_SIZE, ?ERX_SSH_KEXINIT_COOKIE_SIZE).

-doc """
The five strings that begin an exchange's hash input, and the cookie of the
server's SSH_MSG_KEXINIT.
""".
-type exchange() :: #{client_version := binary(), server_version := binary(),
                      client_kexinit := binary(), server_kexinit := binary(),
                      host_key := binary(), server_cookie := <<_:(?COOKIE_SIZE * 8)>>}.

-doc """
A key login's parts: the exchange's hash input with the cookie of its server's
SSH_MSG_KEXINIT, the key blob with its 32 key bytes, and the 64 signature bytes.
""".
-type key_login() :: #{exchange := {Input :: binary(), Cookie :: <<_:(?COOKIE_SIZE * 8)>>},
                       key := {KeyBlob :: binary(), Key :: <<_:256>>},
                       signature := <<_:512>>}.

-doc "The 32 key bytes of an `ssh-ed25519` key blob.".
-spec key_blob(term()) -> {ok, <<_:256>>} | {error, badarg}.
key_blob(Blob) -> erx_boot_keys:key_blob(Blob).

-doc "The 64 signature bytes of an `ssh-ed25519` signature blob.".
-spec signature(term()) -> {ok, <<_:512>>} | {error, badarg}.
signature(<<?NAME_SIZE:32, Name:?NAME_SIZE/binary, ?SIGNATURE_SIZE:32, Signature:?SIGNATURE_SIZE/binary>>)
  when Name =:= ?NAME ->
    {ok, Signature};
signature(_Blob) ->
    {error, badarg}.

-doc "The first five strings of an exchange's hash input and the server's cookie.".
-spec exchange(term()) -> {ok, exchange()} | {error, badarg}.
exchange(Input) when is_binary(Input), byte_size(Input) =< ?ERX_SSH_EXCHANGE_INPUT_MAX ->
    case strings(5, Input, []) of
        [ClientVersion, ServerVersion, ClientKexinit,
         <<?ERX_SSH_MSG_KEXINIT, Cookie:?COOKIE_SIZE/binary, _/binary>> = ServerKexinit, HostKey] ->
            {ok, #{client_version => ClientVersion, server_version => ServerVersion,
                   client_kexinit => ClientKexinit, server_kexinit => ServerKexinit,
                   host_key => HostKey, server_cookie => Cookie}};
        _NotAnExchange ->
            {error, badarg}
    end;
exchange(_Input) ->
    {error, badarg}.

-doc "An exchange's hash input, a key blob and a signature blob, read as one login.".
-spec key_login(term(), term(), term()) -> {ok, key_login()} | {error, badarg}.
key_login(Input, KeyBlob, SignatureBlob) ->
    case {exchange(Input), key_blob(KeyBlob), signature(SignatureBlob)} of
        {{ok, #{server_cookie := Cookie}}, {ok, Key}, {ok, Signature}} ->
            {ok, #{exchange => {Input, Cookie}, key => {KeyBlob, Key}, signature => Signature}};
        _NotOfTheLayouts ->
            {error, badarg}
    end.

%% N strings from the front of Rest, each taken only after its length is checked
%% against what remains; badarg when one does not fit.
strings(0, _Rest, Taken) ->
    lists:reverse(Taken);
%% erx-seed: ssh-wire-length-bound
strings(N, <<Length:32, Rest/binary>>, Taken) when Length =< byte_size(Rest) ->
    <<String:Length/binary, After/binary>> = Rest,
    strings(N - 1, After, [String | Taken]);
%% erx-seed: ssh-wire-length-unchecked
strings(_N, _Rest, _Taken) ->
    badarg.
