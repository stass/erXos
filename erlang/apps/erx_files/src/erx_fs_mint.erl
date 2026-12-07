%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_fs_mint).
-moduledoc """
The mint of one files service of a configured domain (docs/design-system.md, "Facets a
configured domain serves"): in the storage domain, of a tree of the data volume
(docs/design-storage.md, "Read-write storage"; erx_storage_data, "The layout"), `data`, the
storage domain's `/data` for the system domain and root's session, or `packages`, the
installed app packages (docs/design-packaging.md, "Where a package lies"), or of the
`system` tree, the booted slot's system partition (docs/design-storage.md, "The `system`
tree"); in a USB domain, of its input tree (docs/design-usb.md, "HID reaches the
display"; erx_usb_places_sup); in the Bluetooth domain, of its control tree; in the media
domain, of its drives' trees. Each mint serves one tree, named as its callback module's
`root` names it, which the module serves from the arguments of the tree's outcome, so a
mint hands out grants of its own tree alone. It names itself the service's mint
(erx_facet:provide/2), acknowledges its start and takes mint requests at once
(docs/design-startup.md, "The pending root"): no mint waits on its tree.

**The outcome.** The tree's outcome reaches the mint as one message, outcome/2, from the
tree's preparer, a process of the mint's own domain that the tree's design names: `{ok,
Args}`, the arguments the module serves the tree from, or `none`, the tree having nothing
to serve on this boot, which the mint logs once. A bare message comes only from the
mint's own domain, since every message from another domain arrives in its envelope. The
mint hands the outcome to the tree's owner, which roots every grant it holds and each
later one as it adds it, so every grant comes by its root the same way, before or after
the outcome; a second outcome is the preparer's defect and ends
the mint. start_link/4 is the same mint whose preparer is one step, `Mount`, run in a
process linked to the mint, so a `Mount` that fails ends the mint and every grant. That
process stays, linked to the mint, after it has sent the outcome, so a process `Mount`
starts linked to it, as the `login_keys` tree's holder, lives and ends with the mint.

For each mint request in the system domain's envelope (mint_request/3) it adds one
grant of the service's tree to the tree's owner, a row whose root is pending until the outcome, with the
facet row's rights and rooted where its tree says (erx_fs_grants), whose client is the
grantee's domain id, so the grant takes frames only in that domain's envelope and with
that domain's names (erx_fs_owner, S9). The owner exports itself to the grantee, with
`send` alone, before the grant is answered, so no answer names a grant the grantee cannot
reach; a refused export is the mint's answer, and no grant is left. A grant for another domain than the system
domain ends with this domain's connection to the grantee (erx_connections:connection/1):
a grantee's restart is a new domain id and a new connection, so a frame of the old
incarnation reaches no grant that would take it. A grant for the system domain lives as
long as this domain, whose link to the system domain is its own.

The owner runs under erx_fs_grants, a supervisor the mint starts linked to itself, so
the end of a grant ends nothing else, while the owner's end, the mint's or the tree's,
ends every grant. erx_fs_grants applies the facet row's limits, rights
and tree.
""".

-export([start_link/3, start_link/4, start_rows/3, outcome/2, mint_request/3, grant/6]).
%% Process entry points: the mint and its one-step preparer.
-export([mint_init/2, prepare/2]).

%% The message that brings the mint its tree's outcome (outcome/2).
-define(OUTCOME(Outcome), {erx_fs_mint_outcome, Outcome}).

-type outcome() :: {ok, term()} | none.
-export_type([outcome/0]).

-doc """
Starts the mint of the files service Service, whose tree, named Tree, the erx_fs
callback module Module serves from the arguments of the tree's outcome (outcome/2),
linked to the caller, the supervisor of the tree.
""".
-spec start_link(atom(), binary(), module()) -> {ok, pid()}.
start_link(Service, Tree, Module) ->
    start_link(Service, Tree, Module, none).

-doc """
Starts the mint of start_link/3 whose preparer is Mount, one step run once, after
this returns, in a process linked to the mint, which sends the mint what Mount answers
as the tree's outcome: `{ok, Args}` or `none`.
""".
-spec start_link(atom(), binary(), module(), fun(() -> outcome()) | none) -> {ok, pid()}.
start_link(Service, Tree, Module, Mount)
  when is_atom(Service), is_binary(Tree), is_atom(Module), is_function(Mount, 0) orelse Mount =:= none ->
    proc_lib:start_link(?MODULE, mint_init, [self(), {Service, Tree, Module, Mount}]).

-doc """
Starts the mint of the files service Service, linked to the caller, whose grants are
rows it adds to Owner, an owner of a shared tree that its domain started pending and
hands the tree's outcome itself (erx_fs:start_owner/3), each starting from Args: the
data volume's mints (erx_storage_data). The mint takes no outcome.
""".
-spec start_rows(atom(), pid(), term()) -> {ok, pid()}.
start_rows(Service, Owner, Args) when is_atom(Service), is_pid(Owner) ->
    proc_lib:start_link(?MODULE, mint_init, [self(), {Service, {rows, Owner, Args}}]).

-doc """
Brings the mint Mint, its pid or the name it is registered under on this node, its
tree's outcome: `{ok, Args}`, the arguments its module serves the tree from, or
`none`. Sent once, by the tree's preparer; to a name no process holds it reaches no
one.
""".
-spec outcome(pid() | atom(), outcome()) -> ok.
outcome(Mint, Outcome) when Outcome =:= none; tuple_size(Outcome) =:= 2, element(1, Outcome) =:= ok ->
    Dest = case Mint of
               Name when is_atom(Name) -> {Name, node()};
               Pid when is_pid(Pid) -> Pid
           end,
    Dest ! ?OUTCOME(Outcome),
    ok.

-doc false.
mint_init(Parent, {Service, {rows, _Owner, _Args} = Rows}) ->
    ok = erx_facet:provide(Service, self()),
    proc_lib:init_ack(Parent, {ok, self()}),
    mint(erx_kernel_records:system_domain(), Service, Rows, rows);
mint_init(Parent, {Service, Tree, Module, Mount}) ->
    ok = erx_facet:provide(Service, self()),
    {ok, Grants} = erx_fs_grants:start_pending(Module, Tree),
    proc_lib:init_ack(Parent, {ok, self()}),
    Mint = self(),
    _ = [proc_lib:spawn_link(?MODULE, prepare, [Mint, Mount]) || is_function(Mount)],
    mint(erx_kernel_records:system_domain(), Service, Grants, pending).

%% The one-step preparer: Mount's answer sent as the outcome, after which it waits, linked
%% to the mint, so what Mount started linked to it ends with the mint, and the mint with it.
-doc false.
-spec prepare(pid(), fun(() -> outcome())) -> no_return().
prepare(Mint, Mount) ->
    ok = outcome(Mint, Mount()),
    receive after infinity -> ok end.

%% The mint takes one message at a time: a grant started before the outcome is in its
%% supervisor's list when the outcome comes, and one started after it is handed it at
%% its start.
mint(System, Service, Grants, Outcome) ->
    receive
        ?OUTCOME(Came) when Outcome =:= pending ->
            ok = log_outcome(Service, Came),
            ok = erx_fs_grants:outcome(Grants, Came),
            mint(System, Service, Grants, Came);
        ?OUTCOME(_) ->
            exit({second_outcome, Service});
        Message ->
            ok = mint_one(mint_request(System, Service, Message), System, Grants),
            mint(System, Service, Grants, Outcome)
    end.

log_outcome(Service, none) ->
    logger:notice("files: ~0p has nothing to serve on this boot", [Service]);
log_outcome(_Service, {ok, _}) ->
    ok.

mint_one({grant, Tag, Grantee, Principal, Limits}, System, Grants) ->
    Answer = grant(Grants, System, Grantee, Principal, Limits, erx_dist),
    _ = erx_facet:minted(Tag, Answer),
    ok;
mint_one(unknown, _System, _Grants) ->
    ok.

-doc """
What the mint of the service Service, in a domain whose system domain's id is System,
does with Message: a mint request in the system domain's envelope, for this service,
with a positive tag, a domain id as its grantee, its principal's name and a map of
limits, is granted;
anything else is unknown and dropped.
""".
-spec mint_request(pos_integer(), atom(), term()) ->
          {grant, pos_integer(), pos_integer(), binary(), map()} | unknown.
mint_request(System, Service, {erx_origin, System, {erx_facet_mint, Tag, Service, Grantee, Principal, Limits}})
  when is_integer(Tag), Tag > 0, is_integer(Grantee), Grantee > 0, is_binary(Principal), is_map(Limits) ->
    {grant, Tag, Grantee, Principal, Limits};
mint_request(_System, _Service, _Message) ->
    unknown.

-doc """
The answer to one granted request, in a domain whose system domain's id is System: a
grant under Grants for Grantee, whose principal is named Principal, with the options
Limits give it, rooted for that grantee, and for the signer Limits carry for an app's
data grant (docs/design-system.md, "Parameters the domain service computes at the
mint"), where Limits state a tree, exported to Grantee
through Exports (erx_dist, or a host test's stand-in) before this returns; or the
refusal, which leaves no grant.
""".
-spec grant(pid() | {rows, pid(), term()}, pos_integer(), pos_integer(), binary(), map(), module()) ->
          {ok, erx_fs_grants:address(), binary()} | {error, term()}.
grant(Grants, System, Grantee, Principal, Limits, Exports) ->
    case connection_to(System, Grantee) of
        {ok, Connection} ->
            Binding = #{client => Grantee, principal => Principal, ends_with => Connection, exports => Exports},
            erx_fs_grants:grant(Grants, Limits, maps:merge(maps:with([signer], Limits), Binding));
        {error, _} = Refused ->
            Refused
    end.

%% The system domain's grant lives as long as this domain, and so ends with no
%% connection; any other grantee's ends with this domain's connection to it, which must
%% be up.
connection_to(System, System) -> {ok, none};
connection_to(_System, Grantee) -> erx_connections:connection(Grantee).
