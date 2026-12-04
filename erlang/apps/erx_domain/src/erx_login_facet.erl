%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_login_facet).
-moduledoc """
The login facet's callback (docs/design-login.md, "The service and its facet";
abi/services/login.txt): the one reader of what a front end sends the login
service, and the facet of each front end's `login` grant, which the domain
service mints in front of erx_login.

decode/1 holds each request to its operation's shape and bounds before
the service sees it (docs/design-login.md, "Operations"):

* `root_line`, a bare atom with no argument;
* `cookie`, a bare atom with no argument;
* `{key_ok, User, KeyBlob}`;
* `{login_key, User, Exchange, Alg, KeyBlob, Sig, Peer}`, decoded as
  `{login_key, User, KeyLogin, Peer}`, its three SSH parts read as one login by
  erx_ssh_wire:key_login/3 (docs/design-ssh.md, "Logging in", S3).

User is a principal's name, a system identifier, which erx_ident:new/1 alone
checks (docs/design-system.md, "Identifiers"); Alg exactly `ssh-ed25519`;
KeyBlob, Sig and Exchange a key blob, a signature blob and an exchange's hash
input as erx_ssh_wire reads them; Peer at most login_peer_max bytes, the
client's address as the front end claims it, kept only for the log. Anything else is `{error, badarg}`. decode/1 creates no
atom and never raises, and operation/1 reads a request through it, so the
facet's check of the grant's operations and admit/3 cannot read one request
two ways. abi/services/login.txt declares only root_line, so no grant lists
the key operations and the facet refuses them before admit/3 sees them.

admit/3 is total (docs/design-login.md, "Secrets"): every request it does not
take answers `badarg`, so no request ends the facet for the front end's other
connections.
It forwards `{login, Request, Caller, Grant}` to the erx_login it was minted
in front of, Grant holding the row's line and logins and the facet's own pid
and grantee, none of which the front end supplies (G4), and Caller the process
the facet checked is the grantee's, which keys the row (G1).

init/1 marks the facet's process sensitive before the behaviour exports the
facet toward its grantee, so no request reaches it before its heap, stack and
queue are kept out of a crash dump.
""".
-behaviour(erx_facet).

-export([decode/1]).
-export([init/1, admit/3, operation/1]).

-include("generated/erx_abi.hrl").

-type request() :: root_line
                 | cookie
                 | {key_ok, binary(), binary()}
                 | {login_key, binary(), erx_ssh_wire:key_login(), binary()}.
-export_type([request/0]).

-doc "Request when the interface takes it, or `{error, badarg}`.".
-spec decode(term()) -> {ok, request()} | {error, badarg}.
%% erx-seed: login-facet-root-line-argument
decode(root_line) ->
    {ok, root_line};
decode(cookie) ->
    {ok, cookie};
decode({key_ok, User, KeyBlob} = Request) ->
    case erx_ssh_wire:key_blob(KeyBlob) of
        {ok, _Key} -> user(User, Request);
        {error, badarg} -> {error, badarg}
    end;
decode({login_key, User, Exchange, ?ERX_SSH_ED25519_NAME_BYTES, KeyBlob, Sig, Peer})
  %% erx-seed: login-facet-peer-bound
  when is_binary(Peer), byte_size(Peer) =< ?ERX_LOGIN_PEER_MAX ->
    case erx_ssh_wire:key_login(Exchange, KeyBlob, Sig) of
        %% erx-seed: login-facet-user-unchecked
        {ok, KeyLogin} -> user(User, {login_key, User, KeyLogin, Peer});
        {error, badarg} -> {error, badarg}
    end;
%% erx-seed: login-facet-short-raises
decode(_Request) ->
    {error, badarg}.

%% Request when User is a system identifier.
user(User, Request) ->
    case erx_ident:new(User) of
        {error, bad_identifier} -> {error, badarg};
        _Ident -> {ok, Request}
    end.

-doc "The operation of a request decode/1 admits; error for any other term.".
-spec operation(term()) -> {ok, root_line | cookie | key_ok | login_key} | error.
operation(Request) ->
    case decode(Request) of
        {ok, Operation} when is_atom(Operation) -> {ok, Operation};
        {ok, Decoded} -> {ok, element(1, Decoded)};
        {error, badarg} -> error
    end.

-spec init(erx_facet:grant()) -> {ok, map()}.
init(#{grantee := Grantee, behind := Service, line := Text, logins := Logins}) ->
    process_flag(sensitive, true),
    Line = line(Text),
    {ok, #{service => Service,
           grant => #{facet => self(), grantee => Grantee, line => Line, logins => Logins}}}.

%% The session line a grant's row names, as the manifest gives it, its text
%% (erx_domain_lib:configured/0): the name of ?ERX_LINES whose text it is, read with no
%% atom made. Any other text starts no facet; the manifest check admits only its
%% holder's line (docs/design-login.md, "Who holds it"), so this refuses only a manifest
%% that check did not pass.
line(Text) ->
    case [Line || Line := _Quantities <- ?ERX_LINES, atom_to_binary(Line) =:= Text] of
        [Line] -> Line;
        [] -> exit(unknown_line)
    end.

-spec admit(term(), pid(), map()) -> {forward, pid(), tuple(), map()} | {refuse, badarg, map()}.
admit(Request, Caller, #{service := Service, grant := Grant} = State) ->
    case decode(Request) of
        {ok, Decoded} -> {forward, Service, {login, Decoded, Caller, Grant}, State};
        {error, badarg} -> {refuse, badarg, State}
    end.
