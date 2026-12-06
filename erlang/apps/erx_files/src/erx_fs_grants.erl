%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_fs_grants).
-moduledoc """
The grants of one file tree that a files service hands to other domains: a
supervisor of the tree's owner, the one erx_fs process that serves every grant of
the tree as a row of its state (erx_fs:start_owner/3, erx_fs:grant/3;
docs/design-file-requests.md, "Trees"). A files service of a configured domain asks
it through its mint (erx_fs_mint), whose supervisor, start_pending/2, starts the
owner with its tree pending and hands it the tree's outcome (outcome/2;
docs/design-startup.md, "The pending root"); one the system domain serves names it
with erx_facet:serve/2, and the domain service asks it for each grantee's grant in
the grantee's ready answer (docs/design-system.md, "Facets of the system domain's
services"). A tree that serves each client its own part starts one owner for each
grant instead (start_link/1, grant/4).

The end of a grant, by its client's end, ends nothing else, while the owner's end
ends every grant of its tree.

Of a facet row's limits and parameters a grant applies five (grant_options/1):

* `rights`, the files interface's parameter (abi/services/files.txt), `ro`, `rw`
  or `rx`, and `rw` for a row that states none; an `ro` or `rx` grant refuses
  every writing operation before its callback (docs/design-files.md, F5), and the
  rights are fixed when the grant starts, so no request widens them;
* `tree`, the files interface's other parameter, a member of `files_tree`: the
  grant starts from the arguments its tree's module answers for that root
  for its grantee (erx_fs's subtree/3), and a module that roots none there refuses the grant
  with `{error, einval}`, so a grant is rooted where its row says or not started;
  a row that states none roots the grant at the tree's root. A pending grant has
  its tree's arguments only at the outcome, so there a refused subtree ends the
  grant, with the one line of a refused root (erx_fs:grant/3);
* `in_flight`, the most requests it holds at once, at most erx_fs_grant's 64;
* `max_request`, the largest message size it agrees to at version (advertised,
  not checked against each frame), at most 9P's 65,560; a row below 9P's least,
  4,096, is refused with `{error, einval}`;
* `max_heap_size`, its process's heap bound in words, shared binaries included.

`reductions` and `period_ns` bind no erx_fs grant, as they bind no facet yet
(erx_facet).
""".

-behaviour(supervisor).

-export([start_link/1, start_link/2, start_pending/2, outcome/2, grant/3, grant/4, own/1, own/2,
         grant_options/1, facet/3, ruled/3]).
%% The supervisor's callback and its children's starts.
-export([init/1, start_lone/3]).

-include("generated/erx_abi.hrl").

-define(IN_FLIGHT_MAX, 64).
-define(MSIZE_MIN, 4096).
-define(MSIZE_MAX, 65560).
%% The limits an own grant (own/1,2) starts with, from which its facet's rights follow.
-define(OWN, #{rights => rw}).

%% The grantee a tree's subtree/3 roots a grant for: the domain the grant is for, the
%% name of its principal where the grant's mint named one, and the signer where its
%% limits carry one, an app's data grant's (erx_fs_mint).
-type grantee() :: #{client := erx_fs_grant:client(), principal => binary(), signer => binary()}.
%% A tree's subtree rules (erx_storage_data): for a facet row's `tree`, the path a
%% grant for the grantee roots at, or einval.
-type rules() :: #{atom() => fun((grantee()) -> {ok, binary()} | {error, einval})}.
%% Where a client reaches its grant: the owner's pid and the grant's number.
-type address() :: {pid(), pos_integer()}.
-export_type([grantee/0, rules/0, address/0]).

-doc """
Starts the supervisor of the owner of the tree Module serves from Args, linked to
the caller; its grants are rows of that one owner.
""".
-spec start_link(module(), term()) -> {ok, pid()}.
start_link(Module, Args) when is_atom(Module) ->
    supervisor:start_link(?MODULE, {Module, {ok, Args}}).

-doc """
Starts the supervisor of the owners of the tree Module serves, linked to the
caller, where each grant names the Args its tree starts from (grant/4) and is an
owner of its own: a tree that serves each client its own part, as erx_winfs serves
each client its own directory.
""".
-spec start_link(module()) -> {ok, pid()}.
start_link(Module) when is_atom(Module) ->
    supervisor:start_link(?MODULE, Module).

-doc """
Starts the supervisor of the owner of a files mint's tree, named Tree and served by
Module, linked to the caller, the mint: each grant is a row whose root is pending
until outcome/2 brings the tree's outcome (erx_fs:start_owner/3).
""".
-spec start_pending(module(), binary()) -> {ok, pid()}.
start_pending(Module, Tree) when is_atom(Module), is_binary(Tree) ->
    supervisor:start_link(?MODULE, {Module, {pending, Tree}}).

-doc "Hands the owner under Grants, a supervisor start_pending/2 started, the tree's Outcome.".
-spec outcome(pid(), {ok, term()} | none) -> ok.
outcome(Grants, Outcome) ->
    case owner(Grants) of
        {ok, Owner} -> erx_fs:outcome(Owner, Outcome);
        {error, noproc} -> ok
    end.

-doc """
One grant under Grants, a supervisor start_link/1 started, of the tree Args
name, an owner of its own, bound as grant/3 binds one, or with `client` `own` for a
client of the server's own domain.
""".
-spec grant(pid(), term(), map(), #{client := pos_integer() | own,
                                    ends_with := port() | pid() | none,
                                    exports := module()}) -> {ok, address(), binary()} | {error, term()}.
grant(Grants, Args, Limits, #{client := _, ends_with := _, exports := _} = Binding) ->
    case grant_options(Limits) of
        {ok, Options} -> started(supervisor:start_child(Grants, [Args, maps:merge(Binding, Options)]));
        {error, _} = Refused -> Refused
    end.

-doc """
One grant of the owner under Grants with the options a facet row's Limits give it,
bound by Binding: `client`, the grantee's domain id, `ends_with`, what the grant
ends with (erx_fs:grant/3), and `exports`, the export table the owner exports itself
to its client through before this returns. The answer is where the client reaches
the grant with the tree its server names, `{ok, {Owner, GrantNo}, Tree}`, the reply
a mint sends for it (docs/design-system.md, "the mint's reply"). A refused export,
or Limits a row would refuse, is the answer and adds no grant.
""".
-spec grant(pid(), map(), #{client := pos_integer(), ends_with := port() | pid() | none,
                            exports := module(), principal => binary(), signer => binary()}) ->
          {ok, address(), binary()} | {error, term()}.
grant(Grants, Limits, #{client := Client, ends_with := _, exports := _} = Binding)
  when is_integer(Client), Client > 0 ->
    maybe
        {ok, Options} ?= grant_options(Limits),
        {ok, Owner} ?= owner(Grants),
        {Rights, RowOptions} = row_options(maps:merge(Binding, Options)),
        {ok, Handle} ?= erx_fs:grant(Owner, Rights, RowOptions),
        started({ok, Owner, Handle})
    end.

-doc """
One grant of the owner under Grants, a supervisor start_link/2 started, for the
server's own domain, with erx_fs's own bounds: the grant a system domain's files
service mounts in that domain's own namespace (erx_ns:mount_own/2), returned as the
handle its row answered, which carries the tree the grant's server names and the
rights it serves (docs/design-files.md, "The tree beneath an entry"). It ends with
its owner.
""".
-spec own(pid()) -> {ok, erx_fs:grant_handle()}.
own(Grants) ->
    {ok, Owner} = owner(Grants),
    {ok, _Handle} = erx_fs:grant(Owner, rw, #{}).

-doc """
As own/1, for a supervisor start_link/1 started, whose grant's tree starts
from Args, an owner of its own.
""".
-spec own(pid(), term()) -> {ok, erx_fs:grant_handle()}.
own(Grants, Args) ->
    {ok, _Owner, Handle} = supervisor:start_child(Grants, [Args, ?OWN]),
    {ok, Handle}.

%% The owner a supervisor of one tree's owner runs.
owner(Grants) ->
    case [Pid || {owner, Pid, _, _} <- supervisor:which_children(Grants), is_pid(Pid)] of
        [Owner] -> {ok, Owner};
        [] -> {error, noproc}
    end.

%% A grant made for another domain is answered by where its client reaches it and the
%% tree its handle carries, which the domain that holds it installs with the facet
%% (docs/design-files.md, "The tree beneath an entry").
started({ok, Owner, Handle}) -> {ok, {Owner, erx_fs:handle_number(Handle)}, erx_fs:handle_tree(Handle)};
started({error, _} = Refused) -> Refused.

-doc """
The facet of the grant at Address on the tree Tree as the grantee's registry holds it
(erx_facets:files/3): where the grant is with the tree its server named and the rights
of its facet row's Limits, the rights the grant serves (grant_options/1), which no reply
of the server's sets (docs/design-files.md, "Rights beneath an entry").
""".
-spec facet(address(), binary(), map()) -> erx_facets:facet().
facet(Address, Tree, Limits) ->
    erx_facets:files(Address, Tree, rights(Limits)).

%% The rights a facet row's Limits give its grant, rw where the row states none
%% (abi/services/files.txt).
rights(Limits) ->
    maps:get(rights, Limits, rw).

-doc """
The grant's rights and the erx_fs options a facet row's Limits give it, or
`{error, einval}` for a row whose `max_request` is below 9P's least message size,
whose `in_flight` is not positive, whose `max_heap_size` is below the emulator's
least heap, whose `rights` is not `ro`, `rw` or `rx`, or whose `tree` is no member of
`files_tree`. A limit the row leaves out keeps erx_fs's bound, rights it leaves out
are `rw`, and a tree it states is the options' `tree`.
""".
-spec grant_options(map()) -> {ok, map()} | {error, einval}.
grant_options(Limits) ->
    Rights = rights(Limits),
    Tree = maps:with([tree], Limits),
    InFlight = maps:get(in_flight, Limits, ?IN_FLIGHT_MAX),
    Msize = maps:get(max_request, Limits, ?MSIZE_MAX),
    Heap = maps:get(max_heap_size, Limits, none),
    {min_heap_size, LeastHeap} = erlang:system_info(min_heap_size),
    case lists:keymember(Rights, 1, ?ERX_FILES_RIGHTS_MEMBERS)
        andalso lists:all(fun(Member) -> lists:keymember(Member, 1, ?ERX_FILES_TREE_MEMBERS) end, maps:values(Tree))
        andalso is_integer(InFlight) andalso InFlight > 0
        andalso is_integer(Msize) andalso Msize >= ?MSIZE_MIN
        andalso (Heap =:= none orelse is_integer(Heap) andalso Heap >= LeastHeap) of
        true ->
            Options = Tree#{rights => Rights, in_flight => min(InFlight, ?IN_FLIGHT_MAX),
                            msize => min(Msize, ?MSIZE_MAX)},
            {ok, case Heap of
                     none -> Options;
                     _ -> Options#{max_heap_size => Heap}
                 end};
        false ->
            {error, einval}
    end.

-doc false.
init(Module) when is_atom(Module) ->
    {ok, {#{strategy => simple_one_for_one, intensity => 0, period => 1},
          [#{id => owner, start => {?MODULE, start_lone, [Module]}, restart => temporary,
             shutdown => brutal_kill, type => worker, modules => [erx_fs]}]}};
%% A tree's one owner: its fault ends this supervisor, and with it what its parent
%% links, so the tree is started again as its parent's supervisor starts it; its end at
%% an outcome of none ends nothing.
init({Module, Base}) ->
    {ok, {#{strategy => one_for_one, intensity => 0, period => 1},
          [#{id => owner, start => {erx_fs, start_owner, [Module, Base, #{}]}, restart => transient,
             shutdown => brutal_kill, type => worker, modules => [erx_fs]}]}}.

-doc false.
-spec start_lone(module(), term(), map()) -> {ok, pid(), erx_fs:grant_handle()} | {error, term()}.
start_lone(Module, Args, Options) ->
    {Rights, RowOptions} = row_options(Options),
    erx_fs:start_link(Module, Args, Rights, RowOptions).

%% A grant's options split into its rights and the options erx_fs:grant/3 takes: a
%% facet row's tree becomes the subtree it roots at for its grantee, and no principal
%% or signer is passed on.
row_options(Options) ->
    {Rights, Rest} = maps:take(rights, maps:without([principal, signer], Options)),
    Grantee = maps:with([client, principal, signer], Options),
    case maps:take(tree, Rest) of
        error -> {Rights, Rest};
        {Subtree, RowOptions} -> {Rights, RowOptions#{subtree => {Subtree, Grantee}}}
    end.

-doc """
subtree/3 of a tree whose grant arguments are its volume, the path of its root and its
subtree rules ({Volume, Root, Rules}): the arguments of a grant rooted at the path the
rule for Tree answers for Grantee, which carry no rules, so nothing roots within that
grant; `{error, einval}` for a tree the rules do not name.
""".
-spec ruled({term(), binary() | none, rules()}, atom(), grantee()) ->
          {ok, {term(), binary(), #{}}} | {error, einval}.
ruled({Volume, _Root, Rules}, Tree, Grantee) ->
    case Rules of
        #{Tree := Rule} ->
            case Rule(Grantee) of
                {ok, Root} -> {ok, {Volume, Root, #{}}};
                {error, einval} = Refused -> Refused
            end;
        #{} ->
            {error, einval}
    end.
