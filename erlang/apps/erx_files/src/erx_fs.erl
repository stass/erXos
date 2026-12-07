%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_fs).
-moduledoc """
The `erx_fs` behaviour and the owner process that serves a tree's grants
(docs/design-files.md#serving-the-erx_fs-behaviour; docs/design-file-requests.md,
"Trees").

A file server is a callback module of this behaviour, which calls back for its
tree; `erx_fs` owns the protocol and the checks. One process, the tree's
owner, serves every grant of the tree, each a row of its state, not a
process: a grant number, drawn from the runtime's one counter
(`erlang:unique_integer([positive, monotonic])`), the client domain, and in
the core, `erx_fs_owner`, the grant's root, its rights and its opens. The
owner decides nothing itself: a file record goes to the core, a `DOWN` and a
keeper's answer too, and the owner performs the effects the core returns, in
order: replies, monitors and demonitors, and the requests and flushes it
sends to keepers.

A client of another domain's sender sends `?ERX_FILE_MSG_RECORD(Sender,
Record)` (abi/protocols/file.txt), which arrives in the envelope
`{erx_origin, D, Message}` that every message from another domain arrives
in; a caller of the owner's own domain sends it bare, tagged with a
reference. The core finds a record's grant by its number among the rows of
the domain the record came from, so a number learned by another domain
reaches no grant and answers `eacces`. Replies leave as
`?ERX_FILE_MSG_REPLY(Tag, Reply)`, sent without suspending the owner: a reply
the client's connection refuses waits, with every later reply to that
domain, until the connection is ready again, so a client that stops reading
stops no other client.

The owner is a plain `proc_lib` process, not a `gen_server`: whoever holds its
pid, a process of another domain included, can send it any term, and a
`gen_server` would act on a `system` message (`sys:replace_state/2`,
`sys:suspend/1`) or a call from it. Its own domain changes its rows with
grant/3 and revoke/2. A grant whose client has ended, or that was taken back,
ends with its opens at once; one taken back answers its client's records a
keeper holds `eio`, and its number reaches no grant from then on; one whose
client has ended has no one to answer. A callback that fails, `init` included, fails the one
request or grant it serves, as an answer of none of its shapes does, and ends no
other; one that exits, as a call to a tree process that has gone does, ends the
owner, whose supervisor starts it again.
A tree that wants a process for each client starts one owner for each grant
(start_link/3,4), which ends with it.

The owner runs every callback itself, one at a time, in the order the
requests arrive, and none waits for an event: a read or a write that must
wait for an event answers `{wait, Keeper, Request}`, one a process of the
tree answers from its own work on a medium, every wait of which has a
deadline, answers `{work, Keeper, Request}`, and the owner hands the request to
its keeper, a process of the tree, and goes on with other requests ("Waiting
requests" of docs/design-files.md). The messages between them are
erx_fs_waits.hrl's. That every request is atomic against every other is the
tree's to keep.

`init/1` answers either the tree's handle, `{ok, Fs}`, which never changes:
every callback receives it and none returns a new one, and a tree that
changes keeps its nodes behind it, in a process or on a medium, where every
grant reaches the same tree; or a tree of the grant's own, `{own, Tree}`, a
value only that grant's row holds, which every callback takes and answers anew
with its reply (`/tmp`'s, of docs/design-tmp.md); or, on an owner started
`shared`, `{shared, Grant}`, a value of the grant's own beside the one tree
every grant reaches, which the owner keeps: every callback takes
`{Grant, Tree}` and answers `{Answer, Tree1}`, and the next callback of any
grant takes `Tree1` (F2FS's volume, docs/design-f2fs.md, "One process owns a
volume"). A callback's answer that is not one of its shapes reaches the client
as `eio`.

A shared tree is the owner's own state, so the owner is the tree's process:
its pending tree's outcome is `{ok, Tree}`, handed to the module's `adopt/1`
in the owner, which answers the tree it serves; every message the owner does
not take as a file record, a control, a watch or a keeper's answer goes to
the module's `handle_info/2`, which answers `{ok, Tree1}` or `{stop, Reason}`,
the owner's end; each grant's row names the arguments its tree's `init/1`
starts from (grant/3's `args`); and a failure of any of its callbacks ends
the owner, since the tree may have done what its state before the call does
not record. Its heap bound is its rows' reserves, as any owner's, and its
tree's own: the tree's live words at their largest, which start_owner/3's
`shared` gives, counted once however many grants reach the tree and as a
collection counts them (reserve_words/2).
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
-type wait() :: {wait | work, Keeper :: pid(), Request :: term()}.
%% A grant as the starter of its row received it from grant/3 or start_link/3,4: the
%% owner's pid, the grant's number, the tree its callback module's root names and the
%% rights the grant serves (docs/design-files.md, "A grant handle is built by its
%% starter"), the source erx_ns:mount/3 mounts, whose entry takes the tree from it.
-opaque grant_handle() :: {pid(), GrantNo :: pos_integer(), Tree :: binary(), erx_abi_enums:files_rights()}.

%% The grant's tree: {ok, Fs}, a handle to a tree kept elsewhere, the same for the
%% grant's life; or {own, Tree}, a tree value init made, which only this grant holds.
%% For an own tree every callback below takes the current Tree in Fs's place and
%% answers {Answer, Tree1}, forget {ok, Tree1}, and the grant keeps Tree1. On an owner
%% started shared, init answers {shared, Grant}: the grant's own value beside the
%% owner's one tree (moduledoc).
-type answer(Answer) :: Answer | {Answer, Tree1 :: term()}.
-callback init(Args :: term()) -> {ok, Fs :: term()} | {own, Tree :: term()} | {shared, Grant :: term()}.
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
%% A Handle that only holds Node, for an open with no access: no permission
%% check and none of open's effects, and it serves no read, write or readdir.
%% Only clunk of that Handle releases the hold. Every tree serves it, so every
%% open holds its node by a handle of its own: a tree whose nodes are values
%% that stay valid with no hold answers {ok, none}, which holds nothing and
%% which the owner never clunks.
-callback hold(Node :: term(), Fs :: term()) ->
              answer({ok, Handle :: term()} | {error, file:posix()}).
-callback getattr(Node :: term(), Fs :: term()) ->
              answer({ok, attr()} | {error, file:posix()}).
-callback open(Node :: term(), Flags :: non_neg_integer(), Fs :: term()) ->
              answer({ok, Handle :: term()} | {error, file:posix()}).
%% A read or a write that waits for an event answers {wait, Keeper, Request}, one
%% its keeper answers from its own work on a medium {work, Keeper, Request}:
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
%% the grant's heap reserve counts each open's copies of (reserve_words/2).
-callback largest_node() -> term().
%% A shared tree's (init/1 answers {shared, Grant}): the tree the owner serves from
%% its pending tree's outcome {ok, Tree}, adopted in the owner's process; and each
%% message the owner does not take, with the tree.
-callback adopt(Tree :: term()) -> Tree1 :: term().
-callback handle_info(Message :: term(), Tree :: term()) -> {ok, Tree1 :: term()} | {stop, Reason :: term()}.
-optional_callbacks([subtree/3, forget/2, readlink/2, write/4, make/4, setattr/3,
                     unlink/4, rename/5, fsync/2, xattr/3, largest_node/0, adopt/1, handle_info/2]).

%% The reserve's parts (reserve_words/2), in words. The owner's own state with no
%% grant, and what one grant may make the core hold at its bounds
%% (erx_fs_owner:grant_words/1), with the tree's largest node, or a node of a few
%% words for a tree without largest_node/0. A collection meets the bound with more
%% than the live words: a full sweep with the young and old heaps and the heap it
%% copies into, a minor one with more (erl_gc.c, minor_collection and
%% major_collection). The reserve counts its heap words, a tree's own state among
%% them, three times, a factor /tmp's deep-fid case passes with, whose collection
%% checked 3.4 times its live words at about 0.7 of the bound's, not one ERTS
%% guarantees (docs/todo-storage.md); the replies off the heap count once.
-define(BASE_WORDS, 65536).
-define(SMALL_NODE, {node, 16#ffffffffffffffff}).
-define(COLLECTION_COPIES, 3).

%% A grant's row in the shell: the domain it serves, the subtree a facet row roots it at
%% (kept until a pending tree's outcome roots it), the rights it was asked, what its
%% client's end is watched by (a connection's port, a process, or none), its heap bound
%% and the export table it was exported to its client through. What the grant holds, its
%% root, its served rights and its opens, is the core's (erx_fs_owner).
-record(row, {client :: erx_fs_owner:domain(),
              subtree :: {atom(), erx_fs_grants:grantee()} | none,
              rights :: erx_abi_enums:files_rights(),
              ends :: port() | pid() | none, heap :: pos_integer(), exports :: module(),
              args = none :: term()}).

%% The owner: its tree's module and the arguments every grant's tree starts from, or
%% the name of a tree whose arguments are pending; its core; the rows by grant number;
%% the alias of each request a keeper holds; the monitor of each caller of its own
%% domain that made opens still open; one watch for each client's end, by what it
%% watches and by its monitor; the node of each client domain whose connection refused
%% a reply, until its ready notice; the records that came while the tree was pending,
%% newest first, and how many of them are its own domain's; whether it serves one
%% grant and ends with it; and, for an owner of a shared tree, that tree's live words
%% at their largest (start_owner/3), or none.
-record(owner, {module :: module(), base :: {ok, term()} | {pending, binary()},
                core :: erx_fs_owner:owner(),
                rows = #{} :: #{pos_integer() => #row{}},
                %% The heap reserve of each grant taken back whose opens the core still
                %% ends, behind its keepers' answers (erx_fs_owner, "An open outlives").
                ending = #{} :: #{pos_integer() => pos_integer()},
                keepers = #{} :: #{reference() => true},
                callers = #{} :: #{pid() => reference()},
                watches = #{} :: #{port() | pid() => reference()},
                watched = #{} :: #{reference() => port() | pid()},
                blocked = #{} :: #{erx_fs_owner:domain() => node()},
                held = [] :: [term()],
                held_own = 0 :: non_neg_integer(),
                lone :: boolean(),
                shared = none :: none | non_neg_integer()}).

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
tree of files, and `shared`, for an owner of a shared tree (moduledoc), which
starts pending and whose outcome brings the tree itself: the live words of that
tree's state at its largest, which its heap bound counts beside its rows'.
""".
-spec start_owner(module(), {ok, term()} | {pending, binary()}, map()) -> {ok, pid()}.
start_owner(Module, Base, Options) ->
    proc_lib:start_link(?MODULE, init, [self(), {Module, Base, Options, none}], infinity,
                        spawn_options(Module, Options)).

-doc """
Starts an owner of `Module`'s tree from `Args` with one grant, as start_link/4 does
with no options.
""".
-spec start_link(module(), term(), erx_abi_enums:files_rights()) ->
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
-spec start_link(module(), term(), erx_abi_enums:files_rights(), map()) ->
          {ok, pid(), grant_handle()} | {error, term()}.
start_link(Module, Args, Rights, Options) ->
    proc_lib:start_link(?MODULE, init, [self(), {Module, {ok, Args}, Options, {Rights, Options}}], infinity,
                        spawn_options(Module, #{})).

-doc """
Serves one grant of `Module`'s tree to the server's own domain, as start_link/3
does, and mounts it at `Point` with the tree and the rights its handle carries
(erx_ns:mount/3), after removing any entry an earlier instance left there. A
mount that fails ends the owner and answers its `{error, Reason}`.
""".
-spec start_mounted(module(), term(), erx_abi_enums:files_rights(), binary()) ->
          {ok, pid()} | {error, term()}.
start_mounted(Module, Args, Requested, Point) ->
    start_mounted(Module, Args, Requested, Point, #{}).

-doc "Serves and mounts one grant, as start_mounted/4 does, with start_link/4's `Options`.".
-spec start_mounted(module(), term(), erx_abi_enums:files_rights(), binary(), map()) ->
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
* `max_heap_size`, the words it adds to the owner's heap bound, for a tree
  that keeps its state in the owner (by default the reserve of
  reserve_words/2 with no tree);
* `args`, on an owner of a shared tree, the arguments the grant's `init/1`
  starts from, which the owner's other rows need not share.

On a tree in hand the root is asked once and checked before the grant takes any
request, and a root that fails is `{error, root}`. On a pending tree the grant
holds every request its funnel admits until the outcome roots it.
""".
-spec grant(pid(), erx_abi_enums:files_rights(), map()) -> {ok, grant_handle()} | {error, term()}.
grant(Owner, Rights, Options) ->
    call(Owner, {grant, Rights, Options}).

-doc """
Takes back the grant `GrantNo` of `Owner`: its records a keeper holds are answered
`eio`, its opens end, its row goes, and its number reaches no grant from then on.
""".
-spec revoke(pid(), pos_integer()) -> ok.
revoke(Owner, GrantNo) ->
    call(Owner, {revoke, GrantNo}).

-doc """
What the owner holds, for inspection and tests: its rows (grants), and its core's
counts (erx_fs_owner:info/1), the core's record rows as `records`.
""".
-spec info(pid()) -> #{rows := non_neg_integer(), atom() => non_neg_integer()}.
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
What any grant of `Module`'s tree may make its owner hold, in words, as a
collection counts it: the owner's own state, the grant's opens at their bound,
each holding the tree's largest node, its domain's records with a full reply
each (docs/design-file-requests.md, "Trees"), and `TreeWords`, the live words
of a tree that keeps its state in the owner at its largest, or 0. The same for
every grant of the same tree, and never zero.
""".
-spec reserve_words(module(), non_neg_integer()) -> pos_integer().
reserve_words(Module, TreeWords) ->
    {Heap, OffHeap} = erx_fs_owner:grant_words(largest_node(Module)),
    ?COLLECTION_COPIES * (?BASE_WORDS + Heap + TreeWords) + OffHeap.

largest_node(Module) ->
    {module, Module} = code:ensure_loaded(Module),
    case erlang:function_exported(Module, largest_node, 0) of
        true -> Module:largest_node();
        false -> ?SMALL_NODE
    end.

%% The owner's spawn options. It never suspends on a busy connection (transmit/2),
%% and its mailbox is kept off its heap, so frames that come faster than it takes
%% them wait outside the heap bound, which counts only what its rows and a shared
%% tree hold (reserve_words/2), and a flood of them ends no owner and no other
%% client's grant.
%% What bounds the queue itself is each client domain's sender, which keeps at most
%% file_records records in flight at a domain (docs/design-file-requests.md,
%% "Admission"); until it does, a flood grows the owner's domain's memory (TODO.md).
spawn_options(Module, Options) ->
    Tree = maps:get(shared, Options, 0),
    [{async_dist, false}, {message_queue_data, off_heap}, {max_heap_size, heap(reserve_words(Module, Tree))}].

heap(Words) ->
    #{size => Words, kill => true, include_shared_binaries => true}.

-doc false.
-spec init(pid(), {module(), {ok, term()} | {pending, binary()}, map(),
                   none | {erx_abi_enums:files_rights(), map()}}) -> no_return().
init(Parent, {Module, Base, Options, First}) ->
    _ = process_flag(sensitive, maps:get(sensitive, Options, false)),
    {module, Module} = code:ensure_loaded(Module),
    Owner = #owner{module = Module, base = Base, core = erx_fs_owner:new(Module, self()), lone = First =/= none,
                   shared = maps:get(shared, Options, none)},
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
%% to the tree or the tree itself, or on an owner of a shared tree the grant's own
%% value beside it, the one shape that owner takes. An init that fails or answers none
%% of its owner's shapes refuses the one grant it would start, as a refused root does,
%% and ends no other grant of the owner; one that exits ends the owner, as a
%% callback's exit does.
start_tree(Module, Args, Shared) ->
    try {Module:init(Args), Shared} of
        {{ok, _} = Fs, false} -> {ok, Fs};
        {{own, _} = Fs, false} -> {ok, Fs};
        {{shared, _} = Fs, true} -> {ok, Fs};
        _ -> {error, init}
    catch
        Class:_ when Class =/= exit -> {error, init}
    end.

%% A new row: its grant made in the core on the owner's tree, the owner exported to its
%% client, its client's end watched, under a number of the runtime's one counter, which
%% no other grant of any owner of this runtime has had or will have. On a pending tree
%% the core makes the grant when the outcome roots it.
add(Rights, Options, #owner{rows = Rows} = Owner) ->
    Client = maps:get(client, Options, own),
    Exports = maps:get(exports, Options, erx_dist),
    Subtree = maps:get(subtree, Options, none),
    No = erlang:unique_integer([positive, monotonic]),
    maybe
        {ok, Ends} ?= ends(Client, Options),
        {ok, Tree, Served, Owner1} ?= new_grant(No, Client, {Subtree, maps:get(args, Options, none)}, Rights, Owner),
        ok ?= exported(No, export(Client, [send], Exports), Owner1),
        Row = #row{client = Client, subtree = Subtree, rights = Rights, ends = Ends, exports = Exports,
                   args = maps:get(args, Options, none),
                   heap = maps:get(max_heap_size, Options, reserve_words(Owner#owner.module, 0))},
        {{ok, {self(), No, Tree, Served}}, bounded(watch(Ends, Owner1#owner{rows = Rows#{No => Row}}))}
    else
        %% A root the tree refused may have changed a shared tree, which is kept.
        {error, Reason, Owner2} -> {{error, Reason}, Owner2};
        {error, _} = Refused -> {Refused, Owner}
    end.

%% An export refused after the grant was made in the core: the grant ends there, its
%% root hold released, and the owner after its root is kept, since that root may have
%% changed a shared tree that no refusal takes back.
exported(_No, ok, _Owner) -> ok;
exported(No, {error, Reason}, #owner{core = Core} = Owner) -> {error, Reason, perform(erx_fs_owner:revoke(No, Core), Owner)}.

%% What a client's end is watched by: a grant for another domain names it.
ends(_Client, #{ends_with := Ends}) when is_port(Ends); is_pid(Ends); Ends =:= none -> {ok, Ends};
ends(own, #{}) -> {ok, none};
ends(_Client, #{}) -> {error, einval}.

new_grant(_No, _Client, _Subtree, Rights, #owner{module = Module, base = {pending, Tree}} = Owner) ->
    {ok, Tree, erx_fs_owner:effective_rights(Module, Rights), Owner};
new_grant(No, Client, {Subtree, RowArgs}, Rights, #owner{module = Module, base = {ok, Base}, core = Core} = Owner) ->
    Args = case Owner#owner.shared of
               none -> Base;
               _Words -> RowArgs
           end,
    maybe
        {ok, Rooted} ?= rooted(Module, Args, Subtree),
        {ok, Fs} ?= start_tree(Module, Rooted, Owner#owner.shared =/= none),
        {{ok, Tree, Served}, Core1} ?= erx_fs_owner:grant(No, Client, Fs, Rights, Core),
        {ok, Tree, Served, Owner#owner{core = Core1}}
    else
        {{error, _}, Core2} -> {error, root, Owner#owner{core = Core2}};
        {error, _} = Refused -> Refused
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

%% The owner's heap bound: each row's and each ending grant's, or one grant's
%% reserve while it has none, and a shared tree's own words as a collection counts
%% them.
bounded(#owner{module = Module, rows = Rows, ending = Ending, shared = Shared} = Owner) ->
    Words = case [Heap || _ := #row{heap = Heap} <- Rows] ++ maps:values(Ending) of
                [] -> reserve_words(Module, 0);
                Each -> lists:sum(Each)
            end,
    _ = process_flag(max_heap_size, heap(Words + ?COLLECTION_COPIES * tree_words(Shared))),
    Owner.

tree_words(none) -> 0;
tree_words(Words) -> Words.

%% The tree's outcome: every pending row's grant made in the core from its arguments,
%% and the records held meanwhile then run, oldest first; a row whose root is refused
%% goes, and its records are answered as any record for no grant is. At none there is
%% no tree, and the owner ends, which its clients see as its end.
outcome_came({ok, Args}, #owner{base = {pending, Tree}, rows = Rows, held = Held} = Owner) ->
    Admitted = lists:foldl(fun(No, O) -> admit(Tree, No, O) end,
                           adopted(Args, Owner#owner{base = {ok, Args}, held = [], held_own = 0}),
                           lists:sort(maps:keys(Rows))),
    lists:foldl(fun received/2, Admitted, lists:reverse(Held));
outcome_came(none, #owner{base = {pending, _}}) ->
    exit({shutdown, no_tree}).

%% A shared tree's outcome is the tree, which its module adopts in the owner.
adopted(Tree, #owner{shared = Words, module = Module, core = Core} = Owner) when is_integer(Words) ->
    Owner#owner{core = erx_fs_owner:shared(Module:adopt(Tree), Core), base = {ok, shared}};
adopted(_Args, Owner) ->
    Owner.

admit(Pending, No, #owner{rows = Rows} = Owner) ->
    #{No := #row{client = Client, subtree = Subtree, rights = Rights, args = Args}} = Rows,
    case named(Pending, Subtree, new_grant(No, Client, {Subtree, Args}, Rights, Owner)) of
        {ok, _Tree, _Served, Owner1} ->
            Owner1;
        {error, Reason, Owner1} ->
            logger:notice("files: a grant for domain ~0p ended: its root was refused (~0p)", [Client, Reason]),
            remove(No, Owner1);
        {error, Reason} ->
            logger:notice("files: a grant for domain ~0p ended: its root was refused (~0p)", [Client, Reason]),
            remove(No, Owner)
    end.

%% A pending row with no subtree was answered the pending tree's name at its start, so
%% a root the outcome names otherwise is refused, and the grant made on it dropped
%% with the core it was made in.
named(Pending, none, {ok, Tree, _Served, _Owner}) when Tree =/= Pending -> {error, {tree, Tree}};
named(_Pending, _Subtree, Made) -> Made.

%% The owner's loop. A record of another domain is taken only in its envelope, and
%% reaches only that domain's rows in the core, so a grant number learned by another
%% domain reaches no grant; its own domain's records come bare, tagged with references.
%% Each message is handled whole, and the next is awaited through a remote call, so the
%% owner moves to newly loaded code between messages; it takes no `sys` message, since
%% whoever holds its pid, a process of another domain included, can send it any term.
-doc false.
-spec loop(#owner{}) -> no_return().
loop(Owner) ->
    receive
        Message -> next(received(Message, Owner))
    end.

received({erx_origin, Domain, ?ERX_FILE_MSG_RECORD(From, _)} = Message, Owner) when is_integer(Domain), is_pid(From) ->
    handle(Message, Owner);
received({erx_origin, _, _}, Owner) ->
    Owner;
received(?CONTROL(Ref, Request), Owner) when is_reference(Ref) ->
    {Reply, Owner1} = control(Request, Owner),
    Ref ! {Ref, Reply},
    Owner1;
received(?OUTCOME(Outcome), Owner) ->
    outcome_came(Outcome, Owner);
received({'DOWN', Ref, _, Pid, _} = Message, Owner) when is_reference(Ref) ->
    down(Ref, Pid, Message, Owner);
received(?ERX_FS_ANSWER(Ref, Result), Owner) when is_reference(Ref) ->
    answered(Ref, Result, Owner);
received({erx_lane_ready, Node}, Owner) when is_atom(Node) ->
    lane_ready(Node, Owner);
received(?ERX_FILE_MSG_RECORD(From, _) = Message, Owner) when is_pid(From) ->
    handle(Message, Owner);
received(Message, Owner) ->
    tree_message(Message, Owner).

%% A bare message of the owner's own domain that is none of the owner's: a shared
%% tree's, handed to it, or held with the records while it is pending; any other
%% owner's tree takes none.
tree_message(_Message, #owner{shared = none} = Owner) ->
    Owner;
tree_message(Message, #owner{base = {pending, _}, held = Held} = Owner) ->
    Owner#owner{held = [Message | Held]};
tree_message(Message, #owner{core = Core} = Owner) ->
    case erx_fs_owner:tree_message(Message, Core) of
        {stop, Reason} -> exit(Reason);
        Core1 -> Owner#owner{core = Core1}
    end.

%% An owner of one grant ends with it, once the core has ended its opens.
next(#owner{lone = true, rows = Rows, ending = Ending}) when map_size(Rows) + map_size(Ending) =:= 0 ->
    exit({shutdown, connection_ended});
next(Owner) ->
    ?MODULE:loop(Owner).

%% One record, to the core: held while the tree is pending, which its grants' clients
%% cannot tell from a slow answer. Another domain's sender keeps at most file_records
%% of its records in flight; the owner's own domain has no sender between, so the
%% owner holds at most as many of its records, and answers one past them eagain.
handle(?ERX_FILE_MSG_RECORD(Caller, Record), #owner{base = {pending, _}, held_own = Own, core = Core} = Owner)
  when Own >= ?ERX_FILE_RECORDS ->
    perform(erx_fs_owner:refuse_local(Caller, Record, Core), Owner);
handle(?ERX_FILE_MSG_RECORD(_, _) = Message, #owner{base = {pending, _}, held = Held, held_own = Own} = Owner) ->
    Owner#owner{held = [Message | Held], held_own = Own + 1};
handle(Message, #owner{base = {pending, _}, held = Held} = Owner) ->
    Owner#owner{held = [Message | Held]};
handle({erx_origin, Domain, ?ERX_FILE_MSG_RECORD(From, Record)}, #owner{core = Core} = Owner) ->
    perform(erx_fs_owner:record(Domain, From, Record, Core), Owner);
handle(?ERX_FILE_MSG_RECORD(Caller, Record), #owner{core = Core} = Owner) ->
    perform(erx_fs_owner:local_record(Caller, Record, Core), Owner).

control({grant, Rights, Options}, Owner) when is_map(Options) ->
    add(Rights, Options, Owner);
control({revoke, No}, #owner{rows = Rows, core = Core} = Owner) when is_map_key(No, Rows) ->
    {ok, remove(No, perform(erx_fs_owner:revoke(No, Core), Owner))};
control({revoke, _No}, Owner) ->
    {ok, Owner};
control(info, #owner{rows = Rows, core = Core} = Owner) ->
    #{rows := Records} = Info = erx_fs_owner:info(Core),
    {Info#{rows := map_size(Rows), records => Records}, Owner}.

%% A DOWN: a watch's, which ends each client domain whose end it watches, with all its
%% grants, opens and records, and no reply; a keeper's, whose request the core answers
%% eio; or a caller's of the owner's own domain, whose opens the core ends.
down(Ref, _Ends, _Message, #owner{watched = Watched, watches = Watches, rows = Rows} = Owner)
  when is_map_key(Ref, Watched) ->
    #{Ref := Ends} = Watched,
    Ended = [No || No := #row{ends = E} <- Rows, E =:= Ends],
    Clients = lists:usort([Client || #row{client = Client, ends = E} <- maps:values(Rows), E =:= Ends]),
    Owner1 = Owner#owner{watched = maps:remove(Ref, Watched), watches = maps:remove(Ends, Watches)},
    Owner2 = lists:foldl(fun(Client, #owner{core = Core, blocked = Blocked} = O) ->
                                 perform(erx_fs_owner:domain_down(Client, Core),
                                         O#owner{blocked = maps:remove(Client, Blocked)})
                         end, Owner1, Clients),
    lists:foldl(fun remove/2, Owner2, Ended);
down(Ref, _Pid, _Message, #owner{keepers = Keepers, core = Core} = Owner) when is_map_key(Ref, Keepers) ->
    perform(erx_fs_owner:keeper_down(Ref, Core), Owner#owner{keepers = maps:remove(Ref, Keepers)});
down(Ref, Pid, _Message, #owner{callers = Callers, core = Core} = Owner) when map_get(Pid, Callers) =:= Ref ->
    perform(erx_fs_owner:caller_down(Pid, Core), Owner#owner{callers = maps:remove(Pid, Callers)});
down(_Ref, _Pid, Message, Owner) ->
    tree_message(Message, Owner).

%% A keeper's one answer, through the alias its monitor made; the alias ends with it.
answered(Ref, Result, #owner{keepers = Keepers, core = Core} = Owner) when is_map_key(Ref, Keepers) ->
    perform(erx_fs_owner:answered(Ref, Result, Core), Owner#owner{keepers = maps:remove(Ref, Keepers)});
answered(_Ref, _Result, Owner) ->
    Owner.

%% A connection's ready notice: every domain it refused a reply to sends again.
lane_ready(Node, #owner{blocked = Blocked} = Owner) ->
    Ready = [Domain || Domain := N <- Blocked, N =:= Node],
    lists:foldl(fun(Domain, #owner{core = Core} = O) -> perform(erx_fs_owner:lane_ready(Domain, Core), O) end,
                Owner#owner{blocked = maps:without(Ready, Blocked)}, Ready).

%% One step of the core performed, its effects in order (erx_fs_owner's moduledoc).
perform({Effects, Core}, #owner{ending = Ending} = Owner) ->
    Owner1 = lists:foldl(fun effect/2, Owner#owner{core = Core}, Effects),
    %% A grant taken back keeps its reserve until the core has dropped it.
    case maps:with(erx_fs_owner:grant_nos(Core), Ending) of
        Ending -> Owner1;
        Left -> bounded(Owner1#owner{ending = Left})
    end.

effect({send, Domain, Replies}, #owner{core = Core, blocked = Blocked} = Owner) ->
    case send_replies(Replies, 0) of
        {all, Taken} ->
            Owner#owner{core = erx_fs_owner:sent(Domain, Taken, Core)};
        {refused, Taken, Node} ->
            Owner#owner{core = erx_fs_owner:sent(Domain, Taken, Core), blocked = Blocked#{Domain => Node}}
    end;
effect({send_once, From, Tag, Reply}, #owner{core = Core} = Owner) ->
    case transmit(From, ?ERX_FILE_MSG_REPLY(Tag, Reply)) of
        ok -> Owner;
        nosuspend -> Owner#owner{core = erx_fs_owner:lost(Core)}
    end;
effect({wait, Domain, Tag, Keeper, Request}, #owner{core = Core, keepers = Keepers} = Owner) ->
    Alias = erlang:monitor(process, Keeper, [{alias, reply_demonitor}]),
    erlang:send(Keeper, ?ERX_FS_WAIT({self(), Alias}, Request)),
    Owner#owner{core = erx_fs_owner:waiting(Domain, Tag, Alias, Core), keepers = Keepers#{Alias => true}};
effect({flush, Keeper, Alias}, Owner) ->
    erlang:send(Keeper, ?ERX_FS_FLUSH({self(), Alias})),
    Owner;
effect({monitor, Caller}, #owner{callers = Callers} = Owner) when is_map_key(Caller, Callers) ->
    Owner;
effect({monitor, Caller}, #owner{callers = Callers} = Owner) ->
    Owner#owner{callers = Callers#{Caller => erlang:monitor(process, Caller)}};
effect({demonitor, Caller}, #owner{callers = Callers} = Owner) ->
    _ = [erlang:demonitor(Ref, [flush]) || Ref <- [maps:get(Caller, Callers, none)], is_reference(Ref)],
    Owner#owner{callers = maps:remove(Caller, Callers)}.

%% An owner never waits for a client (docs/design-file-requests.md, "Trees"): each
%% reply goes out without suspending the owner (transmit/2), in order, and at the first
%% the connection refuses the rest stay the core's rows until the connection's ready
%% notice, {erx_lane_ready, Node}, at which they go again in order. So a domain that
%% stops reading holds its own rows, at most file_records on each of its sender's
%% pools, and every other domain is served.
send_replies([], Taken) ->
    {all, Taken};
send_replies([{From, Tag, Reply} | Replies], Taken) ->
    case transmit(From, ?ERX_FILE_MSG_REPLY(Tag, Reply)) of
        ok -> send_replies(Replies, Taken + 1);
        nosuspend -> {refused, Taken, node(From)}
    end.

%% The owner's one send of a reply: erx_dist:send_notify/2, erlang:send/3 with
%% nosuspend and notify, which answers nosuspend for a connection that would suspend
%% the owner and then sends it {erx_lane_ready, Node} once.
transmit(To, Message) ->
    erx_dist:send_notify(To, Message).

%% A row goes: its client's export ends with the client's last row, and its watch with
%% the last row it watches for. The core's grant has already ended; while its opens
%% still wait for their keepers, its heap reserve stays (ending).
remove(No, #owner{rows = Rows, core = Core, ending = Ending} = Owner) ->
    #{No := #row{client = Client, ends = Ends, exports = Exports, heap = Heap}} = Rows,
    Ending1 = case lists:member(No, erx_fs_owner:grant_nos(Core)) of
                  true -> Ending#{No => Heap};
                  false -> Ending
              end,
    Rest = maps:remove(No, Rows),
    _ = [export(Client, [], Exports) || not lists:any(fun(#row{client = C}) -> C =:= Client end, maps:values(Rest))],
    bounded(unwatch(Ends, Owner#owner{rows = Rest, ending = Ending1})).


unwatch(Ends, #owner{rows = Rows, watches = Watches, watched = Watched} = Owner) ->
    case [No || No := #row{ends = E} <- Rows, E =:= Ends] of
        [] when is_map_key(Ends, Watches) ->
            #{Ends := Ref} = Watches,
            erlang:demonitor(Ref, [flush]),
            Owner#owner{watches = maps:remove(Ends, Watches), watched = maps:remove(Ref, Watched)};
        _ ->
            Owner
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

