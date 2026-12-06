%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_fs).
-moduledoc """
The `erx_fs` behaviour and the owner process that serves a tree's grants
(docs/design-files.md#serving-the-erx_fs-behaviour; docs/design-file-requests.md,
"Trees").

A file server is a callback module of this behaviour, which calls back for its
tree; `erx_fs` owns the protocol, the fids and the checks. One process, the
tree's owner, serves every grant of the tree, each a row of its state, not a
process: a grant number, drawn from the runtime's one counter
(`erlang:unique_integer([positive, monotonic])`), the client domain, and that
grant's `erx_fs_grant` state, which holds its root, its rights and its fids.
The owner decides nothing itself: a frame goes to its row's `erx_fs_grant`, a
`DOWN` to `down/3` of the row whose monitor it is, a keeper's answer to
`answered/3`, and the owner performs the effects the core returns, in order:
replies, monitors and demonitors, and the requests and flushes it sends to
keepers.

A client sends `{GrantNo, Frame}` to the owner, where `Frame` is
`{erx_9p, Alias, Owner, Request}`; a client of another domain's message arrives
in the envelope `{erx_origin, D, Message}` that every message from another
domain arrives in. The owner finds the row by its number among the rows of the
domain the message came from, so a number learned by another domain reaches no
row and answers `eacces`. Replies leave as `{erx_9p, Alias, Reply}` to `Alias`,
sent without suspending the owner: a reply the client's connection refuses
waits, with every later reply to that domain, until the connection is ready
again, so a client that stops reading stops no other client.

The owner is a plain `proc_lib` process, not a `gen_server`: whoever holds its
pid, a process of another domain included, can send it any term, and a
`gen_server` would act on a `system` message (`sys:replace_state/2`,
`sys:suspend/1`) or a call from it. Its own domain changes its rows with
grant/3 and revoke/2. A row whose client has ended, or whose grant was taken
back, drains: it serves no frame, clunks every fid by rule 5 and goes once the
last clunk has run. A grant taken back answers its client's requests in flight,
and every frame it sends while the row drains, `eio`; one whose client has ended
has no one to answer. A callback that fails, `init` included, fails the one
request or grant it serves, as an answer of none of its shapes does, and ends no
other; one that exits, as a call to a tree process that has gone does, ends the
owner, whose supervisor starts it again.
A tree that wants a process for each client starts one owner for each grant
(start_link/3,4), which ends with it.

The owner runs every callback itself, one at a time, in the order the
requests arrive, and none waits for an event: a read or a write that must
wait answers `{wait, Keeper, Request}`, and the owner hands the request to
its keeper, a process of the tree, and goes on with other requests ("Waiting
requests" of docs/design-files.md). The messages between them are
erx_fs_waits.hrl's. That every request is atomic against every other is the
tree's to keep.

`init/1` answers either the tree's handle, `{ok, Fs}`, which never changes:
every callback receives it and none returns a new one, and a tree that
changes keeps its nodes behind it, in a process or on a medium, where every
grant reaches the same tree; or a tree of the grant's own, `{own, Tree}`, a
value only that grant's row holds, which every callback takes and answers anew
with its reply (`/tmp`'s, of docs/design-tmp.md). A callback's answer that is
not one of its shapes reaches the client as `eio`.
""".

-export([start_owner/3, start_link/3, start_link/4, start_mounted/4, start_mounted/5, grant/3, revoke/2, info/1,
         outcome/2, reserve_words/2]).
-export([init/2, loop/1, format_status/1]).
-export([handle_tree/1, handle_number/1, subtree/4]).
-export([open_permitted/3, search_permitted/1, setattr_changes/1, setattr_permitted/5]).

-include("erx_fs_waits.hrl").
-include("generated/erx_abi.hrl").

-define(OWNER_READ, 8#400).
-define(OWNER_WRITE, 8#200).
-define(OWNER_SEARCH, 8#100).
-define(NS, 1000000000).

-export_type([qid/0, attr/0, statfs/0, dirent/0, what/0, changes/0, time_change/0, wait/0, grant_handle/0]).

-type qid() :: {Type :: 0..255, Version :: 0..16#ffffffff,
                Path :: 0..16#ffffffffffffffff}.
-type attr() :: #{atom() => term()}.
%% What a setattr changes, as the grant decodes 9P's attributes once
%% (setattr_changes/1): only the fields valid names, mode, uid, gid and size as
%% given, atime and mtime in nanoseconds since the epoch or now.
-type changes() :: #{mode => non_neg_integer(), uid => non_neg_integer(), gid => non_neg_integer(),
                     size => non_neg_integer(), atime => time_change(), mtime => time_change()}.
-type time_change() :: now | non_neg_integer().
-type statfs() :: #{atom() => non_neg_integer()}.
-type dirent() :: {qid(), Offset :: non_neg_integer(), Type :: 0..255, Name :: binary()}.
-type what() :: {file, Mode :: 0..8#7777, Flags :: non_neg_integer()}
              | {directory, Mode :: 0..8#7777, Owner :: pid()}
              | {symlink, Target :: binary()} | {link, Node :: term()}
              | {node, Mode :: non_neg_integer(), Major :: non_neg_integer(),
                 Minor :: non_neg_integer()}.
-type wait() :: {wait, Keeper :: pid(), Request :: term()}.
%% A grant as the starter of its row received it from grant/3 or start_link/3,4: the
%% owner's pid, the grant's number, the tree its callback module's root names and the
%% rights the grant serves (docs/design-files.md, "A grant handle is built by its
%% starter"), the source erx_ns:mount/3 mounts, whose entry takes the tree from it.
-opaque grant_handle() :: {pid(), GrantNo :: pos_integer(), Tree :: binary(), erx_fs_grant:rights()}.

%% The grant's tree: {ok, Fs}, a handle to a tree kept elsewhere, the same for the
%% grant's life; or {own, Tree}, a tree value init made, which only this grant holds.
%% For an own tree every callback below takes the current Tree in Fs's place and
%% answers {Answer, Tree1}, forget {ok, Tree1}, and the grant keeps Tree1.
-type answer(Answer) :: Answer | {Answer, Tree1 :: term()}.
-callback init(Args :: term()) -> {ok, Fs :: term()} | {own, Tree :: term()}.
%% A tree whose grants a facet row's `tree` may root within it (abi/services/files.txt)
%% adds subtree: the init Args of a grant of the tree Args name, rooted at the root Tree
%% names for Grantee, the domain the grant is for and the principal its mint named
%% (erx_fs_grants:grantee/0), or {error, einval}. subtree/4 asks it before such a
%% grant starts, or a pending one admits its root; a tree without it starts no grant
%% whose row states a tree.
-callback subtree(Args :: term(), Tree :: atom(), Grantee :: erx_fs_grants:grantee()) ->
              {ok, Args1 :: term()} | {error, einval}.
%% The tree the grant roots in: its name, which attach's Aname must match, and its root.
%% An error fails the grant's start, as an answer that fails the root's check does.
-callback root(Fs :: term()) ->
              answer({ok, Tree :: binary(), Node :: term(), qid()} | {error, file:posix()}).
-callback walk(Node :: term(), Name :: binary(), Fs :: term()) ->
              answer({ok, Node1 :: term(), qid()} | {error, file:posix()}).
%% A tree that adds forget keeps each node its walk, make or lcreate's make
%% answers alive for the calling grant until the grant forgets it or ends; the
%% grant forgets a node once none of its fids names it, and at once one whose
%% answer it refused. The one callback without a reply.
-callback forget(Node :: term(), Fs :: term()) -> term().
-callback getattr(Node :: term(), Fs :: term()) ->
              answer({ok, attr()} | {error, file:posix()}).
-callback open(Node :: term(), Flags :: non_neg_integer(), Fs :: term()) ->
              answer({ok, Handle :: term()} | {error, file:posix()}).
%% A read or a write that waits for an event answers {wait, Keeper, Request}:
%% the tree's Keeper answers it later, through erx_fs_waits ("Waiting requests").
-callback read(Handle :: term(), Offset :: non_neg_integer(),
               Count :: 1..65536, Fs :: term()) ->
              answer({ok, binary()} | {error, file:posix()} | wait()).
-callback readdir(Handle :: term(), Offset :: non_neg_integer(),
                  Max :: 1..?ERX_P9_DIRENTS_MAX, Fs :: term()) ->
              answer({ok, [dirent()]} | {error, file:posix()}).
-callback readlink(Node :: term(), Fs :: term()) ->
              answer({ok, binary()} | {error, file:posix()}).
-callback statfs(Fs :: term()) -> answer({ok, statfs()}).
%% ok, or the errno of what the close could not complete; the fid ends
%% either way.
-callback clunk(Handle :: term(), Fs :: term()) -> answer(ok | {error, file:posix()}).
%% A tree that writes adds these; one without them is read-only (F5). write's At is
%% the offset the bytes were written at: the request's, or the file's end for an
%% append fid (design-files.md, "Open files and offsets").
-callback write(Handle :: term(), Offset :: non_neg_integer(), binary(),
                Fs :: term()) ->
              answer({ok, Count :: non_neg_integer(), At :: non_neg_integer()}
                    | {error, file:posix()} | wait()).
%% A {file, ...} make answers with the open Handle; every other kind without.
-callback make(Dir :: term(), Name :: binary(), What :: what(), Fs :: term()) ->
              answer({ok, Node :: term(), qid(), Handle :: term()}
                    | {ok, Node :: term(), qid()} | {error, file:posix()}).
%% Changes is what the grant decoded from 9P's attributes (setattr_changes/1);
%% no tree reads 9P's valid bits itself.
-callback setattr(Target :: {open, Handle :: term()} | {node, Node :: term()},
                  Changes :: changes(), Fs :: term()) ->
              answer(ok | {error, file:posix()}).
-callback unlink(Dir :: term(), Name :: binary(),
                 Kind :: file | directory | {node, Node :: term()},
                 Fs :: term()) ->
              answer(ok | {error, file:posix()}).
-callback rename(Dir :: term(), Name :: binary(), NewDir :: term(),
                 NewName :: binary(), Fs :: term()) ->
              answer(ok | {error, file:posix()}).
-callback fsync(Handle :: term(), Fs :: term()) ->
              answer(ok | {error, file:posix()}).
-callback xattr(Node :: term(), Op :: term(), Fs :: term()) ->
              answer({ok, term()} | {error, file:posix()}).
%% A tree whose node or handle terms can be larger than a few words adds
%% largest_node: the largest node or handle any of its grants answers, a term
%% the grant's heap reserve counts each fid's copies of (reserve_words/2).
-callback largest_node() -> term().
-optional_callbacks([subtree/3, forget/2, readlink/2, write/4, make/4, setattr/3,
                     unlink/4, rename/5, fsync/2, xattr/3, largest_node/0]).

%% The reserve's parts (reserve_words/2), in words. A grant's own state with no
%% fid, and each of its pool's fids at its largest, whatever its depth, as
%% erx_fs_grant:fid_words/2 measures it, with the tree's largest node, or a node
%% of a few words for a tree without largest_node/0. A collection meets the
%% bound with more than the live words: a full sweep with the young and old heaps
%% and the heap it copies into, a minor one with more (erl_gc.c,
%% minor_collection and major_collection). The reserve counts its heap words
%% three times, a factor /tmp's deep-fid case measures enough for a grant at its
%% bounds, not one ERTS guarantees (docs/todo-storage.md); binaries off the heap
%% count once. A request in flight counts its frame twice: the message and the
%% payload a callback may copy from it, both binaries off the heap.
-define(BASE_WORDS, 65536).
-define(SMALL_NODE, {node, 16#ffffffffffffffff}).
-define(COLLECTION_COPIES, 3).
-define(FRAME_COPIES, 2).
-define(DEFAULT_POOL, 4096).
-define(DEFAULT_IN_FLIGHT, 64).
-define(DEFAULT_MSIZE, 65560).

%% A grant's row: the domain it serves, its erx_fs_grant state, the subtree a facet
%% row roots it at (kept until a pending tree's outcome roots it), what its client's
%% end is watched by (a connection's port, a process, or none), its heap bound, the
%% export table it was exported to its client through, and whether it serves or
%% drains, its client having ended or the grant taken back.
-record(row, {client :: erx_fs_grant:client(), grant :: erx_fs_grant:grant(),
              subtree :: {atom(), erx_fs_grants:grantee()} | none,
              ends :: port() | pid() | none, heap :: pos_integer(), exports :: module(),
              state = serving :: serving | draining}).

%% The owner: its tree's module and the arguments every grant's tree starts from, or
%% the name of a tree whose arguments are pending, or none once its outcome said there
%% is no tree; the rows by grant number; the grant each monitor or keeper alias a row
%% made belongs to; one watch for each client's end, by what it watches and by its
%% monitor; for each client domain whose connection refused a reply, that domain's
%% node and its refused replies, in order; whether it serves one grant and ends with
%% it; and the frames past a client's bound it answered eagain (overrun/3), and of
%% those answers the ones the connection refused.
-record(owner, {module :: module(), base :: {ok, term()} | {pending, binary()},
                rows = #{} :: #{pos_integer() => #row{}},
                refs = #{} :: #{reference() => pos_integer()},
                watches = #{} :: #{port() | pid() => reference()},
                watched = #{} :: #{reference() => port() | pid()},
                refused = #{} :: #{erx_fs_grant:client() => {node(), queue:queue({reference(), term()})}},
                lone :: boolean(), overrun = 0 :: non_neg_integer(), lost = 0 :: non_neg_integer()}).

%% The bare messages of the owner's own domain: a change of its rows, answered to Ref,
%% and its tree's outcome. Every message of another domain arrives in its envelope.
-define(CONTROL(Ref, Request), {erx_fs_control, Ref, Request}).
-define(OUTCOME(Outcome), {erx_fs_outcome, Outcome}).

-doc """
Starts the owner of `Module`'s tree, linked to the caller, serving no grant until
grant/3 adds one. `Base` is `{ok, Args}`, the arguments every grant's tree starts
from, or `{pending, Tree}`, a files mint's tree named `Tree`, whose arguments
outcome/2 brings (docs/design-files.md, "A mint's grant runs nothing until its root
is admitted"). `Options` are `sensitive`, `true` for an owner whose state holds a
tree of files.
""".
-spec start_owner(module(), {ok, term()} | {pending, binary()}, map()) -> {ok, pid()}.
start_owner(Module, Base, Options) ->
    proc_lib:start_link(?MODULE, init, [self(), {Module, Base, Options, none}], infinity,
                        spawn_options(Module)).

-doc """
Starts an owner of `Module`'s tree from `Args` with one grant, as start_link/4 does
with no options.
""".
-spec start_link(module(), term(), erx_fs_grant:rights()) ->
          {ok, pid(), grant_handle()} | {error, term()}.
start_link(Module, Args, Rights) ->
    start_link(Module, Args, Rights, #{}).

-doc """
Starts an owner of `Module`'s tree from `Args` that serves one grant, added as
grant/3 adds one with `Options`, and ends with it: a tree that wants a process for
each client starts one so for each grant (docs/design-file-requests.md, "Trees"),
and a tree of the domain's own with one entry needs no more. `Options` also take
start_owner/3's. A grant refused ends the owner and is the answer.
""".
-spec start_link(module(), term(), erx_fs_grant:rights(), map()) ->
          {ok, pid(), grant_handle()} | {error, term()}.
start_link(Module, Args, Rights, Options) ->
    proc_lib:start_link(?MODULE, init, [self(), {Module, {ok, Args}, Options, {Rights, Options}}], infinity,
                        spawn_options(Module)).

-doc """
Serves one grant of `Module`'s tree to the server's own domain, as start_link/3
does, and mounts it at `Point` with the tree and the rights its handle carries
(erx_ns:mount/3), after removing any entry an earlier instance left there. A
mount that fails ends the owner and answers its `{error, Reason}`.
""".
-spec start_mounted(module(), term(), erx_fs_grant:rights(), binary()) ->
          {ok, pid()} | {error, term()}.
start_mounted(Module, Args, Requested, Point) ->
    start_mounted(Module, Args, Requested, Point, #{}).

-doc "Serves and mounts one grant, as start_mounted/4 does, with start_link/4's `Options`.".
-spec start_mounted(module(), term(), erx_fs_grant:rights(), binary(), map()) ->
          {ok, pid()} | {error, term()}.
start_mounted(Module, Args, Requested, Point, Options) ->
    case start_link(Module, Args, Requested, Options) of
        {ok, Owner, {Owner, _No, _Tree, Rights} = Handle} ->
            _ = erx_ns:unmount(Point),
            mounted(Owner, erx_ns:mount(Handle, Point, [Rights]));
        {error, _} = Refused ->
            Refused
    end.

mounted(Owner, ok) ->
    {ok, Owner};
mounted(Owner, {error, _} = Error) ->
    unlink(Owner),
    exit(Owner, kill),
    Error.

-doc """
Adds a grant of the owner's tree, a row with a new grant number, and answers its
handle, `{Owner, GrantNo, Tree, Rights}`: the tree its module's `root` names and the
rights it serves, `ro` for `rw` on a tree that writes nothing. `Options`:

* `client`, the domain the grant is for, `own` (the default) or another domain's
  id; the owner exports itself to that domain, with `send` alone, before this
  answers, and a refused export is the answer and adds no row;
* `exports`, the export table that exports the owner to the client and takes the
  export back with the client's last row: erx_dist (the default), or a host test's
  stand-in;
* `ends_with`, what the client's end is watched by: the port of this domain's
  connection to the client, or in the system domain, which holds no port of a
  connection, the client's domain pid; or `none`. A grant for another domain must
  name it. At its end the grant drains, answering nothing, and its row goes;
* `subtree`, `{Tree, Grantee}` for a grant a facet row roots at the tree's subtree
  `Tree` (subtree/4); `{error, einval}` where the module roots none there;
* `pool`, `in_flight` and `msize`, its bounds (erx_fs_grant:new/1), and
  `max_heap_size`, the words it adds to the owner's heap bound (by default the
  reserve of reserve_words/2).

On a tree in hand the root is asked once and checked before the grant takes any
request, and a root that fails is `{error, root}`. On a pending tree the grant
holds every request its funnel admits until the outcome roots it.
""".
-spec grant(pid(), erx_fs_grant:rights(), map()) -> {ok, grant_handle()} | {error, term()}.
grant(Owner, Rights, Options) ->
    call(Owner, {grant, Rights, Options}).

-doc """
Takes back the grant `GrantNo` of `Owner`: its requests in flight are answered `eio`,
it drains as at its client's end, its row goes once its fids have ended, and its
number reaches no row from then on.
""".
-spec revoke(pid(), pos_integer()) -> ok.
revoke(Owner, GrantNo) ->
    call(Owner, {revoke, GrantNo}).

-doc """
What the owner holds, for inspection and tests: its rows, the replies each client
domain's connection refused and the owner holds for it, the frames past a client's
bound it answered `eagain`, and of those answers the ones the connection refused.
""".
-spec info(pid()) -> #{rows := non_neg_integer(), refused := #{erx_fs_grant:client() => pos_integer()},
                       overrun := non_neg_integer(), lost := non_neg_integer()}.
info(Owner) ->
    call(Owner, info).

call(Owner, Request) ->
    Ref = erlang:monitor(process, Owner, [{alias, reply_demonitor}]),
    Owner ! ?CONTROL(Ref, Request),
    receive
        {Ref, Reply} -> Reply;
        {'DOWN', Ref, process, _, Reason} -> {error, Reason}
    end.

-doc """
Hands the owner started on a pending tree its outcome: `{ok, Args}`, the arguments
its grants' trees start from, or `none`, the tree having nothing to serve, at which
the owner ends. Only a process of the owner's own domain sends it, bare.
""".
-spec outcome(pid(), {ok, term()} | none) -> ok.
outcome(Owner, Outcome) when Outcome =:= none; tuple_size(Outcome) =:= 2, element(1, Outcome) =:= ok ->
    Owner ! ?OUTCOME(Outcome),
    ok.

-doc """
What any grant of `Module`'s tree and these bounds may hold beside the tree's own
state, in words: its root and state, its pool of fids each at its largest, with
its place, its per-node counts and its owner's monitor, and its requests in
flight with a full frame each (docs/design-tmp.md, "The grant's heap bound"). The
same for every grant of the same tree and bounds, and never zero.
""".
-spec reserve_words(module(), #{pool => pos_integer(), in_flight => pos_integer(),
                                msize => pos_integer(), atom() => term()}) -> pos_integer().
reserve_words(Module, Options) ->
    Pool = maps:get(pool, Options, ?DEFAULT_POOL),
    InFlight = maps:get(in_flight, Options, ?DEFAULT_IN_FLIGHT),
    Msize = maps:get(msize, Options, ?DEFAULT_MSIZE),
    {FidHeap, FidOffHeap} = erx_fs_grant:fid_words(Pool, largest_node(Module)),
    ?COLLECTION_COPIES * (?BASE_WORDS + Pool * FidHeap) + Pool * FidOffHeap
        + InFlight * ceil(?FRAME_COPIES * Msize / erlang:system_info(wordsize)).

largest_node(Module) ->
    {module, Module} = code:ensure_loaded(Module),
    case erlang:function_exported(Module, largest_node, 0) of
        true -> Module:largest_node();
        false -> ?SMALL_NODE
    end.

%% The owner's spawn options. It never suspends on a busy connection (transmit/2),
%% and its mailbox is kept off its heap, so frames that come faster than it takes
%% them wait outside the heap bound, which counts only what its rows hold
%% (reserve_words/2), and a flood of them ends no owner and no other client's grant.
%% What bounds the queue itself is each client domain's sender, which keeps at most
%% file_records records in flight at a domain (docs/design-file-requests.md,
%% "Admission"); until it does, a flood grows the owner's domain's memory (TODO.md).
spawn_options(Module) ->
    [{async_dist, false}, {message_queue_data, off_heap}, {max_heap_size, heap(reserve_words(Module, #{}))}].

heap(Words) ->
    #{size => Words, kill => true, include_shared_binaries => true}.

-doc false.
-spec init(pid(), {module(), {ok, term()} | {pending, binary()}, map(),
                   none | {erx_fs_grant:rights(), map()}}) -> no_return().
init(Parent, {Module, Base, Options, First}) ->
    _ = process_flag(sensitive, maps:get(sensitive, Options, false)),
    {module, Module} = code:ensure_loaded(Module),
    Owner = #owner{module = Module, base = Base, lone = First =/= none},
    case First of
        none ->
            proc_lib:init_ack(Parent, {ok, self()}),
            ?MODULE:loop(Owner);
        {Rights, RowOptions} ->
            case add(Rights, RowOptions, Owner) of
                {{ok, Handle}, Owner1} ->
                    proc_lib:init_ack(Parent, {ok, self(), Handle}),
                    ?MODULE:loop(Owner1);
                {Refused, _} ->
                    proc_lib:init_ack(Parent, Refused)
            end
    end.

%% A callback module's tree from its arguments, {ok, Fs}: Fs is init's answer, a handle
%% to the tree or the tree itself. An init that fails or answers neither refuses the
%% one grant it would start, as a refused root does, and ends no other grant of the
%% owner; one that exits ends the owner, as a callback's exit does (erx_fs_grant).
start_tree(Module, Args) ->
    try Module:init(Args) of
        {ok, _} = Fs -> {ok, Fs};
        {own, _} = Fs -> {ok, Fs};
        _ -> {error, init}
    catch
        Class:_ when Class =/= exit -> {error, init}
    end.

%% A new row: its grant made on the owner's tree, the owner exported to its client,
%% its client's end watched, under a number of the runtime's one counter, which no
%% other grant of any owner of this runtime has had or will have.
add(Rights, Options, #owner{module = Module, base = Base, rows = Rows} = Owner) ->
    Client = maps:get(client, Options, own),
    Exports = maps:get(exports, Options, erx_dist),
    Subtree = maps:get(subtree, Options, none),
    Bounds = (maps:with([pool, in_flight, msize], Options))#{module => Module, rights => Rights, client => Client},
    maybe
        {ok, Ends} ?= ends(Client, Options),
        {ok, Grant} ?= new_grant(Base, Subtree, Bounds, Module),
        ok ?= export(Client, [send], Exports),
        No = erlang:unique_integer([positive, monotonic]),
        Row = #row{client = Client, grant = Grant, subtree = Subtree, ends = Ends, exports = Exports,
                   heap = maps:get(max_heap_size, Options, reserve_words(Module, Options))},
        Owner1 = bounded(watch(Ends, Owner#owner{rows = Rows#{No => Row}})),
        {{ok, {self(), No, erx_fs_grant:tree(Grant), erx_fs_grant:rights(Grant)}}, Owner1}
    else
        {error, _} = Refused -> {Refused, Owner}
    end.

%% What a client's end is watched by: a grant for another domain names it.
ends(_Client, #{ends_with := Ends}) when is_port(Ends); is_pid(Ends); Ends =:= none -> {ok, Ends};
ends(own, #{}) -> {ok, none};
ends(_Client, #{}) -> {error, einval}.

new_grant({pending, Tree}, _Subtree, Bounds, _Module) ->
    erx_fs_grant:new(Bounds#{tree => Tree});
new_grant({ok, Args}, Subtree, Bounds, Module) ->
    maybe
        {ok, Rooted} ?= rooted(Module, Args, Subtree),
        {ok, Fs} ?= start_tree(Module, Rooted),
        erx_fs_grant:new(Bounds#{fs => Fs})
    end.

rooted(_Module, Args, none) -> {ok, Args};
rooted(Module, Args, {Subtree, Grantee}) -> subtree(Module, Args, Subtree, Grantee).

-doc """
The arguments of a grant for `Grantee` rooted at `Tree` within the tree `Args`
name, from the tree's module, which roots none there unless it has subtree/3 and
that answers it: `{ok, Args1}` or `{error, einval}`, as a subtree/3 that fails is.
""".
-spec subtree(module(), term(), atom(), erx_fs_grants:grantee()) -> {ok, term()} | {error, einval}.
subtree(Module, Args, Tree, Grantee) ->
    _ = code:ensure_loaded(Module),
    case erlang:function_exported(Module, subtree, 3) of
        true ->
            try Module:subtree(Args, Tree, Grantee) of
                {ok, _} = Rooted -> Rooted;
                _ -> {error, einval}
            catch
                Class:_ when Class =/= exit -> {error, einval}
            end;
        false ->
            {error, einval}
    end.

%% The owner is exported to each client domain it has a row for, with send alone,
%% and to none it has none for; its own domain needs no export.
export(own, _Rights, _Dist) -> ok;
export(Client, Rights, Exports) -> Exports:export(self(), Rights, Client).

%% One watch for each port or process a row's client ends with, whatever the number of
%% rows it ends.
watch(none, Owner) ->
    Owner;
watch(Ends, #owner{watches = Watches} = Owner) when is_map_key(Ends, Watches) ->
    Owner;
watch(Ends, #owner{watches = Watches, watched = Watched} = Owner) ->
    Ref = case is_port(Ends) of
              true -> erlang:monitor(port, Ends);
              false -> erlang:monitor(process, Ends)
          end,
    Owner#owner{watches = Watches#{Ends => Ref}, watched = Watched#{Ref => Ends}}.

%% The owner's heap bound: each row's, or one grant's reserve while it has none.
bounded(#owner{module = Module, rows = Rows} = Owner) ->
    Words = case maps:values(Rows) of
                [] -> reserve_words(Module, #{});
                Each -> lists:sum([Heap || #row{heap = Heap} <- Each])
            end,
    _ = process_flag(max_heap_size, heap(Words)),
    Owner.

%% The tree's outcome: every pending row rooted from its arguments, its held requests
%% then run; a row whose root is refused answers them eio and goes. At none there is
%% no tree, and the owner ends, which its clients see as its end.
outcome_came({ok, Args}, #owner{base = {pending, _}, rows = Rows} = Owner) ->
    lists:foldl(fun(No, O) -> admit(No, Args, O) end, Owner#owner{base = {ok, Args}}, lists:sort(maps:keys(Rows)));
outcome_came(none, #owner{base = {pending, _}}) ->
    exit({shutdown, no_tree}).

admit(No, Args, #owner{module = Module, rows = Rows} = Owner) ->
    #{No := #row{grant = Grant, subtree = Subtree, client = Client}} = Rows,
    Admitted = maybe
                   {ok, Rooted} ?= rooted(Module, Args, Subtree),
                   {ok, Fs} ?= start_tree(Module, Rooted),
                   erx_fs_grant:admit_root(Fs, Grant)
               end,
    case Admitted of
        {ok, Grant1} ->
            run_held(No, Owner#owner{rows = Rows#{No := (map_get(No, Rows))#row{grant = Grant1}}});
        {error, Reason} ->
            logger:notice("files: a grant of ~ts for domain ~0p ended: its root was refused (~0p)",
                          [erx_fs_grant:tree(Grant), Client, Reason]),
            remove(No, send_all(erx_fs_grant:root_refused(Grant), Client, Owner))
    end.

%% Every request a row held while its root was pending runs, oldest first, each as
%% one step whose effects are performed before the next.
run_held(No, #owner{rows = Rows} = Owner) ->
    case erx_fs_grant:next_held((map_get(No, Rows))#row.grant) of
        none -> Owner;
        Step -> run_held(No, perform(No, Step, Owner))
    end.

%% The owner's loop. A message of another domain is taken only in its envelope, as
%% {GrantNo, Frame}, and reaches the row of that number only when the row is that
%% domain's: so a number learned by another domain reaches no row. Its own domain's
%% frames come bare. Each message is handled whole, and the next is awaited through a
%% remote call, so the owner moves to newly loaded code between messages; it takes no
%% `sys` message, since whoever holds its pid, a process of another domain included,
%% can send it any term.
-doc false.
-spec loop(#owner{}) -> no_return().
loop(Owner) ->
    receive
        {erx_origin, Domain, {No, Frame}} when is_integer(Domain), is_integer(No) ->
            ?MODULE:loop(frame(Domain, No, {erx_origin, Domain, Frame}, Frame, Owner));
        {erx_origin, _, _} ->
            ?MODULE:loop(Owner);
        ?CONTROL(Ref, Request) when is_reference(Ref) ->
            {Reply, Owner1} = control(Request, Owner),
            Ref ! {Ref, Reply},
            ?MODULE:loop(Owner1);
        ?OUTCOME(Outcome) ->
            ?MODULE:loop(outcome_came(Outcome, Owner));
        {'DOWN', Ref, _, Pid, _} when is_reference(Ref) ->
            ?MODULE:loop(down(Ref, Pid, Owner));
        ?ERX_FS_ANSWER(Ref, Result) when is_reference(Ref) ->
            ?MODULE:loop(answered(Ref, Result, Owner));
        {erx_lane_ready, Node} when is_atom(Node) ->
            ?MODULE:loop(resend(Node, Owner));
        {No, Frame} when is_integer(No) ->
            ?MODULE:loop(frame(own, No, Frame, Frame, Owner));
        _ ->
            ?MODULE:loop(Owner)
    end.

%% A frame for grant No from Domain: its row's when the row is Domain's and serves, eio
%% for a row that drains, whose grant was taken back from a client that goes on, and
%% eacces to any other, through the funnel's reading of its alias; eagain at once from a
%% domain past its bound (overrun/3).
frame(Domain, No, Message, Frame, Owner) ->
    case stopped(Domain, Owner) of
        true -> overrun(Domain, Frame, Owner);
        false -> served(Domain, No, Message, Frame, Owner)
    end.

served(Domain, No, Message, Frame, #owner{rows = Rows} = Owner) ->
    case Rows of
        #{No := #row{client = Domain, state = serving, grant = Grant}} ->
            perform(No, erx_fs_grant:handle_frame(Message, Grant), Owner);
        #{No := #row{client = Domain, state = draining}} ->
            send_all(erx_fs_grant:refused(Frame, Domain, eio), Domain, Owner);
        #{} ->
            send_all(erx_fs_grant:refused(Frame, Domain), Domain, Owner)
    end.

control({grant, Rights, Options}, Owner) when is_map(Options) ->
    add(Rights, Options, Owner);
control({revoke, No}, #owner{rows = Rows} = Owner)
  when is_map_key(No, Rows), (map_get(No, Rows))#row.state =:= serving ->
    {ok, ended([No], fun erx_fs_grant:revoked/1, Owner)};
control({revoke, _No}, Owner) ->
    {ok, Owner};
control(info, #owner{rows = Rows, refused = Refused, overrun = Overrun, lost = Lost} = Owner) ->
    {#{rows => map_size(Rows), refused => #{Domain => queue:len(Queue) || Domain := {_Node, Queue} <- Refused},
       overrun => Overrun, lost => Lost}, Owner}.

%% A DOWN: a watch's, which ends every row whose client it watches, and the replies
%% refused to each client domain left with no row that serves, which no one will take;
%% or of a monitor a row made, of a fid's owner or of a keeper, which goes to that row.
down(Ref, _Ends, #owner{watched = Watched, watches = Watches, rows = Rows, refused = Refused} = Owner)
  when is_map_key(Ref, Watched) ->
    #{Ref := Ends} = Watched,
    Ended = [No || No := #row{ends = E, state = serving} <- Rows, E =:= Ends],
    Serving = [Client || #row{client = Client, ends = E, state = serving} <- maps:values(Rows), E =/= Ends],
    Gone = [Client || #row{client = Client, ends = E} <- maps:values(Rows), E =:= Ends,
                      not lists:member(Client, Serving)],
    ended(Ended, fun erx_fs_grant:client_ended/1,
          Owner#owner{watched = maps:remove(Ref, Watched), watches = maps:remove(Ends, Watches),
                      refused = maps:without(Gone, Refused)});
down(Ref, Pid, #owner{refs = Refs} = Owner) when is_map_key(Ref, Refs), is_pid(Pid) ->
    No = map_get(Ref, Refs),
    perform(No, erx_fs_grant:down(Ref, Pid, grant_of(No, Owner)), Owner#owner{refs = maps:remove(Ref, Refs)});
down(_Ref, _Pid, Owner) ->
    Owner.

%% A keeper's one answer, through the alias its monitor made, to the row that waits on it.
answered(Ref, Result, #owner{refs = Refs} = Owner) when is_map_key(Ref, Refs) ->
    No = map_get(Ref, Refs),
    perform(No, erx_fs_grant:answered(Ref, Result, grant_of(No, Owner)), Owner#owner{refs = maps:remove(Ref, Refs)});
answered(_Ref, _Result, Owner) ->
    Owner.

grant_of(No, #owner{rows = Rows}) ->
    (map_get(No, Rows))#row.grant.

%% Rows whose client has ended (erx_fs_grant:client_ended/1) or whose grant was taken
%% back (erx_fs_grant:revoked/1, which first answers the client's requests in flight eio)
%% drain (docs/design-files.md, "What waiting holds"): each takes no frame, clunks every
%% fid by rule 5, answers nothing more, and goes once the last clunk has run.
ended(Nos, Drain, Owner) ->
    lists:foldl(fun(No, #owner{rows = Rows} = O) ->
                        #{No := Row} = Rows,
                        perform(No, Drain(Row#row.grant),
                                O#owner{rows = Rows#{No := Row#row{state = draining}}})
                end, Owner, Nos).

%% One step of row No's core performed, its effects in order: replies, monitors and
%% demonitors, and the requests and flushes it sends to keepers. A row that drains
%% goes once it has drained.
perform(No, {Effects, Grant}, Owner) ->
    {Grant1, Owner1} = lists:foldl(fun(Effect, {G, O}) -> effect(Effect, No, G, O) end, {Grant, Owner}, Effects),
    #owner{rows = Rows} = Owner1,
    #{No := Row} = Rows,
    case Row#row.state =:= draining andalso erx_fs_grant:drained(Grant1) of
        true -> remove(No, Owner1);
        false -> Owner1#owner{rows = Rows#{No := Row#row{grant = Grant1}}}
    end.

effect({reply, Alias, Reply}, No, Grant, #owner{rows = Rows} = Owner) ->
    {Grant, send((map_get(No, Rows))#row.client, Alias, {erx_9p, Alias, Reply}, Owner)};
effect({monitor, Pid}, No, Grant, #owner{refs = Refs} = Owner) ->
    Ref = erlang:monitor(process, Pid),
    {erx_fs_grant:monitored(Pid, Ref, Grant), Owner#owner{refs = Refs#{Ref => No}}};
effect({demonitor, Ref}, _No, Grant, #owner{refs = Refs} = Owner) ->
    erlang:demonitor(Ref, [flush]),
    {Grant, Owner#owner{refs = maps:remove(Ref, Refs)}};
effect({wait, Alias, Keeper, Request}, No, Grant, #owner{refs = Refs} = Owner) ->
    Ref = erlang:monitor(process, Keeper, [{alias, reply_demonitor}]),
    erlang:send(Keeper, ?ERX_FS_WAIT({self(), Ref}, Request)),
    {erx_fs_grant:waiting(Alias, Ref, Grant), Owner#owner{refs = Refs#{Ref => No}}};
effect({flush, Keeper, Ref}, _No, Grant, Owner) ->
    erlang:send(Keeper, ?ERX_FS_FLUSH({self(), Ref})),
    {Grant, Owner}.

%% A row goes: its monitors end, its client's export ends with the client's last row,
%% its watch with the last row it watches for, and an owner of one grant ends with it.
remove(No, #owner{rows = Rows, refs = Refs, lone = Lone} = Owner) ->
    #{No := #row{client = Client, ends = Ends, exports = Exports}} = Rows,
    Rest = maps:remove(No, Rows),
    _ = [erlang:demonitor(Ref, [flush]) || Ref := N <- Refs, N =:= No],
    _ = [export(Client, [], Exports) || not lists:any(fun(#row{client = C}) -> C =:= Client end, maps:values(Rest))],
    Owner1 = unwatch(Ends, Owner#owner{rows = Rest, refs = #{Ref => N || Ref := N <- Refs, N =/= No}}),
    case Lone andalso map_size(Rest) =:= 0 of
        true -> exit({shutdown, connection_ended});
        false -> bounded(Owner1)
    end.

unwatch(Ends, #owner{rows = Rows, watches = Watches, watched = Watched} = Owner) ->
    case [No || No := #row{ends = E} <- Rows, E =:= Ends] of
        [] when is_map_key(Ends, Watches) ->
            #{Ends := Ref} = Watches,
            erlang:demonitor(Ref, [flush]),
            Owner#owner{watches = maps:remove(Ends, Watches), watched = maps:remove(Ref, Watched)};
        _ ->
            Owner
    end.

%% The replies of a frame that reached no row, to the domain that sent it.
send_all(Effects, Domain, Owner) ->
    lists:foldl(fun({reply, Alias, Reply}, O) -> send(Domain, Alias, {erx_9p, Alias, Reply}, O) end, Owner, Effects).

%% An owner never waits for a client (docs/design-file-requests.md, "Trees"): each
%% reply goes out without suspending the owner (transmit/2), and one the connection
%% refuses waits, with every later reply to that domain behind it, until the
%% connection's ready notice, {erx_lane_ready, Node}, at which they go again in order.
%% So a domain that stops reading holds its own replies here, and every other domain is
%% served. A domain holds at most ?REFUSED_MAX replies so, file_records, the pool of
%% work entries its sender keeps at this domain (docs/design-file-requests.md,
%% "Admission"): a compliant client has no more records in flight here than that, so a
%% frame from a domain that holds as many refused replies breaks the protocol, and is
%% answered eagain at once and counted (overrun/3).
-define(REFUSED_MAX, 16).

send(Domain, Alias, Message, #owner{refused = Refused} = Owner) ->
    case Refused of
        #{Domain := {Node, Queue}} ->
            Owner#owner{refused = Refused#{Domain := {Node, queue:in({Alias, Message}, Queue)}}};
        #{} ->
            case transmit(Alias, Message) of
                ok -> Owner;
                nosuspend -> Owner#owner{refused = Refused#{Domain => {node(Alias), queue:from_list([{Alias, Message}])}}}
            end
    end.

%% The owner's one send of a reply: erx_dist:send_notify/2, erlang:send/3 with
%% nosuspend and notify, which answers nosuspend for a connection that would suspend
%% the owner and then sends it {erx_lane_ready, Node} once.
transmit(Alias, Message) ->
    erx_dist:send_notify(Alias, Message).

%% Whether Domain holds as many refused replies as a compliant client can have.
stopped(Domain, #owner{refused = Refused}) ->
    case Refused of
        #{Domain := {_Node, Queue}} -> queue:len(Queue) >= ?REFUSED_MAX;
        #{} -> false
    end.

%% A frame from a domain past its bound: answered eagain at once, taking no row and
%% joining no queue, and counted; its answer is sent once, and if the connection
%% refuses it that loss is counted too (docs/design-file-requests.md, "Trees").
overrun(Domain, Frame, #owner{overrun = Overrun} = Owner) ->
    lists:foldl(fun({reply, Alias, Reply}, #owner{lost = Lost} = O) ->
                        case transmit(Alias, {erx_9p, Alias, Reply}) of
                            ok -> O;
                            nosuspend -> O#owner{lost = Lost + 1}
                        end
                end, Owner#owner{overrun = Overrun + 1}, erx_fs_grant:refused(Frame, Domain, eagain)).

resend(Node, #owner{refused = Refused} = Owner) ->
    maps:fold(fun(Domain, {N, Queue}, O) when N =:= Node ->
                      resend_queue(Domain, Queue, O#owner{refused = maps:remove(Domain, O#owner.refused)});
                 (_Domain, _Held, O) ->
                      O
              end, Owner, Refused).

resend_queue(Domain, Queue, #owner{refused = Refused} = Owner) ->
    case queue:out(Queue) of
        {empty, _} ->
            Owner;
        {{value, {Alias, Message}}, Rest} ->
            case transmit(Alias, Message) of
                ok -> resend_queue(Domain, Rest, Owner);
                nosuspend -> Owner#owner{refused = Refused#{Domain => {node(Alias), queue:in_r({Alias, Message}, Rest)}}}
            end
    end.

-doc """
The tree a grant's handle carries, the one its callback module's `root` names: what
a grant made for another domain answers its mint with beside its address
(erx_fs_grants:grant/3,4; docs/design-system.md, "the mint's reply").
""".
-spec handle_tree(grant_handle()) -> binary().
handle_tree({_Owner, _No, Tree, _Rights}) ->
    Tree.

-doc "The number of the grant a handle names among its owner's rows.".
-spec handle_number(grant_handle()) -> pos_integer().
handle_number({_Owner, No, _Tree, _Rights}) ->
    No.

-doc """
Whether a node of Mode opens for Access, and for a truncation when
Truncate: the permission rule erx_ramfs_core's and erx_f2fs's opens share. An
open needs the owner's bits for its access, `r` to read, `w` to write,
both for both, and `w` for a truncation, whoever opens it; the domain is
one user who is no superuser (docs/design-tmp.md, "Permissions").
""".
-spec open_permitted(Mode :: non_neg_integer(), read | write | read_write, Truncate :: boolean()) ->
          ok | {error, eacces}.
open_permitted(Mode, Access, Truncate) ->
    Bits = case Access of
               read -> ?OWNER_READ;
               write -> ?OWNER_WRITE;
               read_write -> ?OWNER_READ bor ?OWNER_WRITE
           end,
    Needed = case Truncate of
                 true -> Bits bor ?OWNER_WRITE;
                 false -> Bits
             end,
    case Mode band Needed of
        Needed -> ok;
        _ -> {error, eacces}
    end.

-doc """
Whether a directory of Mode may be searched, by a walk or any other lookup of
a name in it: the rule erx_ramfs_core's and erx_f2fs's walks share. A
search needs the owner's `x` bit, whoever searches; the domain is one user
who is no superuser (docs/design-tmp.md, "Permissions").
""".
-spec search_permitted(Mode :: non_neg_integer()) -> ok | {error, eacces}.
search_permitted(Mode) ->
    case Mode band ?OWNER_SEARCH of
        0 -> {error, eacces};
        _ -> ok
    end.

-doc """
The changes a tree's setattr/3 takes, which the grant decodes once from the
attributes of 9P's setattr: each field its valid bit names, mode, uid, gid
and size as given, and a time in nanoseconds since the epoch, or now when
its _SET bit is clear: the time the change is made. The frame carries every
field whatever valid says, a size of 0 among them, so only valid decides.
""".
-spec setattr_changes(Attr :: #{atom() => non_neg_integer()}) -> changes().
setattr_changes(#{valid := Valid, mode := Mode, uid := Uid, gid := Gid, size := Size,
                  atime_sec := Asec, atime_nsec := Ansec, mtime_sec := Msec, mtime_nsec := Mnsec}) ->
    Fields = [{?ERX_P9_SETATTR_VALID_MODE, mode, Mode},
              {?ERX_P9_SETATTR_VALID_UID, uid, Uid},
              {?ERX_P9_SETATTR_VALID_GID, gid, Gid},
              {?ERX_P9_SETATTR_VALID_SIZE, size, Size},
              {?ERX_P9_SETATTR_VALID_ATIME, atime,
               set_time(Valid band ?ERX_P9_SETATTR_VALID_ATIME_SET, Asec, Ansec)},
              {?ERX_P9_SETATTR_VALID_MTIME, mtime,
               set_time(Valid band ?ERX_P9_SETATTR_VALID_MTIME_SET, Msec, Mnsec)}],
    maps:from_list([{Key, Value} || {Bit, Key, Value} <- Fields, Valid band Bit =/= 0]).

set_time(0, _Sec, _Nsec) -> now;
set_time(_Set, Sec, Nsec) -> Sec * ?NS + Nsec.

-doc """
Whether a setattr of Changes applies to a node of Kind and Mode, reached
through Via, a handle's access or the node alone, in a tree whose largest
file holds MaxSize bytes: the rule erx_ramfs_core's and erx_f2fs's
setattrs share, in Linux's order. Changes holds only mode, uid, gid, size,
atime and mtime, each an integer, a time also now (einval); an owner or
group but 0, the domain's one user, answers eperm. A size is refused
when negative (einval), for a directory (eisdir) or any node but a
regular file (einval), through a handle opened only to read (einval), as
ftruncate does, through the node alone without the owner's w bit
(eacces), as truncate does, and past MaxSize (efbig).
""".
-spec setattr_permitted(Changes :: term(), file | directory | other, Mode :: non_neg_integer(),
                        {open, read | write | read_write} | node, MaxSize :: non_neg_integer()) ->
          ok | {error, einval | eperm | eisdir | eacces | efbig}.
setattr_permitted(Changes, Kind, Mode, Via, MaxSize) ->
    maybe
        ok ?= valid_changes(Changes),
        ok ?= own_owner(Changes),
        size_settable(Changes, Kind, Mode, Via, MaxSize)
    end.

valid_changes(Changes) when is_map(Changes) ->
    Valid = fun(Key, V) when Key =:= mode; Key =:= uid; Key =:= gid; Key =:= size -> is_integer(V);
               (Key, V) when Key =:= atime; Key =:= mtime -> V =:= now orelse is_integer(V);
               (_Key, _V) -> false
            end,
    case maps:fold(fun(K, V, Ok) -> Ok andalso Valid(K, V) end, true, Changes) of
        true -> ok;
        false -> {error, einval}
    end;
valid_changes(_Changes) ->
    {error, einval}.

own_owner(Changes) ->
    case maps:get(uid, Changes, 0) =:= 0 andalso maps:get(gid, Changes, 0) =:= 0 of
        true -> ok;
        false -> {error, eperm}
    end.

size_settable(#{size := Size}, Kind, Mode, Via, MaxSize) ->
    if
        Size < 0 -> {error, einval};
        Kind =:= directory -> {error, eisdir};
        Kind =/= file -> {error, einval};
        Via =:= {open, read} -> {error, einval};
        Via =:= node, Mode band ?OWNER_WRITE =:= 0 -> {error, eacces};
        Size > MaxSize -> {error, efbig};
        true -> ok
    end;
size_settable(#{}, _Kind, _Mode, _Via, _MaxSize) ->
    ok.

-doc """
What proc_lib's crash report shows of an owner that crashes: its reason's name alone. The
owner holds its clients' frames, a Bluetooth line's writes among them, in its state, its
mailbox and its frames' arguments, and exporting this is what makes the report hide all
three (erx_report:status/2). The owner takes no `sys` message, so no status is asked of it
otherwise.
""".
-spec format_status(#{atom() => term()}) -> #{atom() => term()}.
format_status(Status) ->
    erx_report:status(Status, #{}).

