%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_fs_owner).
-moduledoc """
The pure core of a tree's one owner process (docs/design-file-requests.md#trees).

One owner serves every client domain of its tree. Its state is three tables
of rows beside the tree, and no processes:

* **grants**, by grant number: the client domain, the node the grant is
  rooted at, its rights, the tree handle `init/1` answered for it, and the
  count of opens made through it. A record finds its grant by the number
  among the rows of the domain it came from, so a number another domain
  learned reaches no row (`eacces`);
* **opens**, per domain, by the number the owner gave: the grant the open
  was made through, its node and either the handle of an ordinary open with
  its access, or, for an open with no access, the entry it was walked by;
* **records**, per domain, by `{Pool, Entry}` of their tag, from arrival
  until the connection has taken the reply. An entry is below
  `file_records` (the grammar's tag), so a domain holds at most
  `file_records` rows on each pool; a record on an entry whose row is still
  held breaks the sender's count and is answered `eagain` at once, with no
  row, and counted.

`record/4` takes one record term and returns the effects to perform, in
order, and the next state. The shell performs them:

* `{send, Domain, [{From, Tag, Reply}]}`: send each reply in order with
  `[nosuspend, notify]`, stop at the first the connection refuses, and
  hand back how many it took with `sent/3`. The rows stay until taken, so
  a domain that stops reading holds its own rows and nothing else, and
  `lane_ready/2` sends the rest again, in order;
* `{send_once, From, Tag, Reply}`: a refusal that has no row; sent once,
  and `lost/1` counts it if the connection refuses it;
* `{wait, Domain, Tag, Keeper, Request}`: monitor `Keeper` with an alias,
  send it the request (erx_fs_waits.hrl) and hand the alias back with
  `waiting/4` before the next step; its answer comes through `answered/3`,
  its end through `keeper_down/2`;
* `{flush, Keeper, Alias}`: send `Keeper` the flush of the request it holds;
* `{monitor, Caller}` and `{demonitor, Caller}`: watch a caller of the
  owner's own domain while opens it made are open, and hand its end to
  `caller_down/2`.

A record from another domain comes through `record/4`, tagged with an entry
of its sender's pools; a record from the owner's own domain comes bare,
through `local_record/3`, tagged with a reference its caller made, and takes
no admission row (docs/design-file-requests.md#crossings). The shell tells the
two apart by the `erx_origin` envelope alone, and each refuses the other's tag.
An open of the owner's own domain is the domain's, as another domain's open
is that domain's: any process of the domain may use it, and the end of the
process that made it ends it.

A record passes, in order: for one from another domain, the domain of the
sender its replies go to, which must be the domain it came from, or nothing
answers it (F1); the grammar's decoder (`erx_file_grammar`), its
pool entry, the lookup of its grant or open in its domain's rows, the
grant's rights against what the record changes (`erx_file_grammar:writes/1`,
F5), and then runs. Everything before the run is decided before any
callback, through one route, `refuse/1`, caught once in `checks/3`; what
the run meets is an answer. Every reply is held to its record by
`erx_file_grammar:decode_reply/3`, so a callback's answer outside its shapes
reaches the client as `eio`.

An operation on a place walks its names, at most `file_names_max` (the
grammar's bound), one callback each, in one step. A walk that meets a link
short of its last name, or at its last name where the place's `link` is
`follow`, stops: the
reply is `{walked, Field, Count, link, Qids}`, the link being the name after
the first `Count` and `Qids` the qids of the names walked, the link's last,
and the operation does not run. The caller's resolver goes on from there. A
walk that fails at a name past its first answers
`{walked, Field, Count, Errno, Qids}`, `Count` names walked before it. A
reply that reaches or makes a node carries the qids the tree answered: an
open those of the nodes its walk reached, or its start's; a mkdir and a
symlink the made node's; a getattr its node's, with its data_version. A
mkdir with `hold` also answers an open with no access of the directory it
made, which `admit/3` refuses `emfile` before anything is made when the
grant's opens are spent, so no directory is made that its caller cannot
hold. A place whose `link` is `nofollow` hands the operation a link at its
last name itself: an open with no access opens the link, and one with an
access mode answers `emlink`, as FreeBSD's `O_NOFOLLOW` does. A place with
no names whose start is a link, an open with no access that holds one,
answers `eloop` where it follows. Every record is taken in the owner's
form (`erx_file_grammar:decode/2`), so a record of the caller's form, a
path, is refused `einval` before any callback.

A tree that offers `forget/2` holds each node its `walk/3` and `make/4`
answer for the grant, for one record: `loose` lists the nodes answered
during a step, and every step ends through `drain/3`, which forgets each of
them but the grant's root. Between steps the owner holds no node by walk; an
open's node is held by the open alone, by the handle its tree's `open/3` or
`make/4` answered or, for an open with no access, its tree's `hold/2`
(docs/design-file-requests.md#trees).

The callback modules (`-behaviour(erx_fs)`) are unchanged; locks and the
extended attributes are not served yet (`enotsup`). A read or a write whose
callback answers `{work, Keeper, Request}` is handed to Keeper on the entry
it came on, whichever pool; one that answers `{wait, Keeper, Request}` is
handed to Keeper only on a wait entry, or from the owner's own domain, which
takes no entry, and on a work entry is answered `held`, which its sender
sends again on a wait entry (docs/design-file-requests.md#admission). A
`cancel` flushes the keeper of the record it names, whose answer is the
record's reply.

**An open outlives the records a keeper holds on it.** Every end of an open,
its close, its grant's end, its opener's end and its domain's end, takes it
out of use at once (a record that names it is `eio`, its close `ok`) and flushes the
keeper of each record held on it. Each such record is answered by its keeper
alone, `eintr` if nothing of it had begun and otherwise with what it did, and
only once the last is answered is the open's handle clunked, its row ended
and a close answered (`settle_open/3`). A held record of a caller or a
domain that has ended stays a row until its keeper answers, an answer that
then goes to no one. `eio` answers a held record only at its keeper's end.

A place that names a directory is
one: a rename or a mkdir through an open is the open's directory's, as `renameat`
is. A `remove` from an open with no access checks first that the name it was
walked by still names its node (`still_named/4`), and so does a
`rename_open`, which then records the open's new name.
""".

-export([new/2, shared/2, tree_message/2, grant/5, effective_rights/2, revoke/2, domain_down/2, record/4, local_record/3, refuse_local/3,
         caller_down/2,
         waiting/4, answered/3,
         keeper_down/2, sent/3, lane_ready/2, lost/1, info/1, grant_nos/1, opens_max/0,
         grant_words/1]).

-export_type([owner/0, effect/0, domain/0]).

-include("generated/erx_abi.hrl").

%% The opens one grant may hold: the successor to a grant's pool of fids
%% (docs/design-files.md, "Bounds").
-define(OPENS_MAX, 4096).
-define(NS, 1000000000).
-define(U32, 16#100000000).
%% A qid as a callback answers it: {Type, Version, Path}.
-define(IS_QID(Q), (is_tuple(Q) andalso tuple_size(Q) =:= 3 andalso is_integer(element(1, Q))
                    andalso is_integer(element(3, Q)))).

%% The domain a row is for: the owner's own, or another by its domain id.
-type domain() :: own | pos_integer().
-type grant_no() :: pos_integer().
-type open_no() :: 0..16#ffffffff.
-type tag() :: {work | wait, non_neg_integer(), non_neg_integer()} | reference().
%% A row's key: its tag's entry, its reference, or, once its domain has ended, {ended, Key}.
-type key() :: {work | wait, non_neg_integer()} | reference() | {ended, {work | wait, non_neg_integer()}}.
-type at() :: {Node :: term(), erx_fs:qid(), entry()}.
%% The entry a node was walked by, its directory and its name there, or none
%% for a grant's root or a node reached by no name of this open's walk.
-type entry() :: none | {Dir :: term(), Name :: binary()}.

-record(grant, {domain :: domain(),
                root :: at(),
                rights :: erx_abi_enums:files_rights(),
                fs :: {ok, term()} | {own, term()} | {shared, term()},
                %% Taken back: it takes no record, and its row goes with its
                %% last open, which may still wait for its keepers.
                ended = false :: boolean(),
                opens = 0 :: non_neg_integer(),
                loose = [] :: [term()]}).

%% An ordinary open holds the tree's handle and its access; an open with no
%% access holds its node, the entry it was walked by and the handle its
%% tree's hold/2 answered. An
%% open of the owner's own domain names the process that made it, whose end
%% ends it. An ending open takes no record and waits for the keepers of the
%% records held on it (settle_open/3); it names no opener.
-record(open, {grant :: grant_no(),
               ending = false :: boolean(),
               opener = none :: pid() | none,
               node :: term(),
               qid :: erx_fs:qid(),
               how :: {io, read | write | rdwr, Handle :: term()} | {path, entry(), Hold :: term()}}).

%% A read or a write its tree's keeper holds: the record, the grant it was
%% made through, and the keeper with the alias the shell monitors it by,
%% unsent until waiting/4 hands it back.
-record(kept, {record :: tuple(),
               grant :: grant_no(),
               keeper :: pid(),
               alias = unsent :: reference() | unsent}).

%% A row's from is none once its caller or its domain has ended: its answer
%% goes to no one. The close of an open that waits for its keepers is closing.
-record(row, {tag :: tag(),
              from :: pid() | none,
              state :: #kept{} | {answered, term()} | {closing, tuple()}}).

%% outbox: the keys of the answered rows not yet taken, in answer order.
%% blocked: the connection refused one of them; lane_ready/2 clears it.
%% openers: for the owner's own domain, how many open opens each process made.
%% gone: the domain has ended; its row goes once no open and no row is left.
-record(domain, {gone = false :: boolean(),
                 opens = #{} :: #{open_no() => #open{}},
                 openers = #{} :: #{pid() => pos_integer()},
                 next_open = 0 :: open_no(),
                 rows = #{} :: #{key() => #row{}},
                 outbox = [] :: [key()],
                 blocked = false :: boolean()}).

%% tree: the tree every grant of a shared tree reaches (erx_fs's init/1
%% answers {shared, Grant}), or none.
-record(owner, {module :: module(),
                shell :: pid(),
                tree = none :: term(),
                grants = #{} :: #{grant_no() => #grant{}},
                domains = #{} :: #{domain() => #domain{}},
                waits = #{} :: #{reference() => {domain(), key()}},
                refused = 0 :: non_neg_integer(),
                lost = 0 :: non_neg_integer(),
                crashed = 0 :: non_neg_integer()}).

%% One step of a record: the grant it runs through and its domain's rows,
%% written back into the owner when the step ends.
-record(step, {module :: module(),
               shell :: pid(),
               from :: pid() | none,
               opener :: pid() | none,
               grant_no :: grant_no(),
               grant :: #grant{},
               domain :: #domain{},
               tree :: term(),
               crashed = 0 :: non_neg_integer()}).

-opaque owner() :: #owner{}.
-type effect() :: {send, domain(), [{pid(), tag(), term()}]}
                | {send_once, pid(), term(), term()}
                | {wait, domain(), tag(), pid(), term()}
                | {monitor, pid()} | {demonitor, pid()}
                | {flush, pid(), reference()}.

-doc """
The core of an owner of the tree Module serves, run by the shell `Shell`, the
owner's process, on which no keeper's wait is ever answered (io/4).
""".
-spec new(module(), pid()) -> owner().
new(Module, Shell) when is_pid(Shell) ->
    #owner{module = Module, shell = Shell}.

-doc """
The core with Tree, the state every grant of a shared tree reaches: each
callback of such a grant takes `{Grant, Tree}` and answers the next Tree with
its reply, which the core keeps for the next.
""".
-spec shared(term(), owner()) -> owner().
shared(Tree, #owner{} = Owner) ->
    Owner#owner{tree = Tree}.

-doc "Message, one the shell does not take, handed to a shared tree's handle_info/2.".
-spec tree_message(term(), owner()) -> owner() | {stop, term()}.
tree_message(Message, #owner{module = Module, tree = Tree} = Owner) ->
    case Module:handle_info(Message, Tree) of
        {ok, Tree1} -> Owner#owner{tree = Tree1};
        {stop, _Reason} = Stop -> Stop
    end.

-spec opens_max() -> pos_integer().
opens_max() -> ?OPENS_MAX.

-doc """
What one grant may make its owner hold at the core's bounds, in words, for a
tree whose largest node or handle is `Node`: on the heap, its grant row and
its `OPENS_MAX` opens at their largest, each with its entry in the domain's
table and in its opener's count, and a node walked in its step; and its domain's rows,
`file_records` on each of the work and wait pools, each with its key in the
table and in the outbox. Off the heap, each row's reply of one frame,
`files_max_frame_min` bytes, the largest a reply carries. Every term is
measured as the core builds it, so a change to a row changes the figure. It
is the figure a host test holds a full grant to (erx_fs_tests), the heap bound
of an owner with one client is set from it (erx_fs:grant_heap/0), and the
sizing the serving domain's budget is to start from for a shared owner
(docs/track, the serving domain's memory).
""".
-spec grant_words(term()) -> {Heap :: pos_integer(), OffHeap :: pos_integer()}.
grant_words(Node) ->
    Name = binary:copy(<<"x">>, ?ERX_NAME_MAX),
    Qid = {255, 16#ffffffff, 16#ffffffffffffffff},
    Open = #open{grant = 16#ffffffffffffffff, opener = self(), node = Node, qid = Qid,
                 how = {io, rdwr, Node}},
    Opened = {Open, Node, 16#ffffffff},
    Grant = #grant{domain = 16#ffffffff, root = {Node, Qid, {Node, Name}}, rights = rw,
                   fs = {ok, Node}},
    Key = {work, 16#ffffffff},
    Row = #row{tag = {work, 16#ffffffff, 16#ffffffff}, from = self(), state = {answered, ok}},
    Rows = 2 * ?ERX_FILE_RECORDS,
    Entry = erts_debug:flat_size(maps:from_keys(lists:seq(1, ?OPENS_MAX), [])) / ?OPENS_MAX,
    Heap = erts_debug:flat_size(Grant)
        + ?OPENS_MAX * (erts_debug:flat_size(Opened) + 3 * Entry)
        + Rows * (erts_debug:flat_size({Key, Row, [Key]}) + 2 * Entry),
    {ceil(Heap), Rows * ceil(?ERX_FILES_MAX_FRAME_MIN / erlang:system_info(wordsize))}.

%% A grant's row: No is drawn by the shell from erlang:unique_integer/1, so
%% no number is ever made twice in the runtime. Fs is what the tree's
%% init/1 answered for the grant; its root is asked here.
-spec grant(grant_no(), domain(), {ok, term()} | {own, term()} | {shared, term()},
            erx_abi_enums:files_rights(), owner()) ->
          {{ok, Tree :: binary(), erx_abi_enums:files_rights()}, owner()} | {{error, atom()}, owner()}.
grant(No, Domain, Fs, Rights, #owner{module = Module, grants = Grants, tree = Shared} = Owner)
  when not is_map_key(No, Grants) ->
    case callback(Module, root, [], none, Fs, Shared) of
        {{ok, Tree, Node, Qid}, Fs1, Shared1} when ?IS_QID(Qid), is_binary(Tree) ->
            case is_dir(Qid) of
                true ->
                    Served = effective_rights(Module, Rights),
                    Grant = #grant{domain = Domain, root = {Node, Qid, none}, rights = Served, fs = Fs1},
                    {{ok, Tree, Served}, Owner#owner{grants = Grants#{No => Grant}, tree = Shared1}};
                false ->
                    %% A root a grant does not take is not held for it.
                    {_, _, Shared2} = callback(Module, forget, [Node], ok, Fs1, Shared1),
                    {{error, enotdir}, Owner#owner{tree = Shared2}}
            end;
        {crashed, _, Shared1} ->
            {{error, eio}, Owner#owner{crashed = Owner#owner.crashed + 1, tree = Shared1}};
        {Other, _, Shared1} ->
            {failed(Other), Owner#owner{tree = Shared1}}
    end.

%% A tree without write/4 writes nothing, so its grants are read-only (F5)
%% whatever the policy asked: the rights a grant of Module serves.
-spec effective_rights(module(), erx_abi_enums:files_rights()) -> erx_abi_enums:files_rights().
effective_rights(Module, rw) ->
    case erlang:function_exported(Module, write, 4) of
        true -> rw;
        false -> ro
    end;
effective_rights(_, Rights) ->
    Rights.

%% Takes a grant back: it takes no more records, and its opens end, each once
%% the records keepers hold on it are answered (settle_open/3). No other
%% grant's rows change.
-spec revoke(grant_no(), owner()) -> {[effect()], owner()}.
revoke(No, #owner{grants = Grants} = Owner) ->
    case Grants of
        #{No := #grant{ended = false}} -> watching(Owner, end_grant(No, Owner));
        #{} -> {[], Owner}
    end.

%% A client domain's end, which the shell learns from monitor_node/2: its
%% grants and their opens end, and no reply is sent. An answered row goes at
%% once; a row a keeper holds stays, answering no one, until its keeper
%% answers, so its open's handle is clunked only after (settle_open/3). Such
%% a row is keyed {ended, Key} from then, so the domain's next incarnation,
%% whose sender starts its entries afresh, meets none of them.
-spec domain_down(domain(), owner()) -> {[effect()], owner()}.
domain_down(Domain, #owner{grants = Grants} = Owner) ->
    {Flushes, Owner1} = each(fun end_grant/2, [No || No := #grant{domain = D, ended = false} <- Grants, D =:= Domain],
                             Owner),
    #owner{waits = Waits} = Owner1,
    #domain{rows = Rows} = D = domain(Domain, Owner1),
    Held = #{{ended, Key} => Row#row{from = none} || Key := #row{state = State} = Row <- Rows,
                                                     element(1, State) =/= answered},
    Waits1 = maps:map(fun(_, {D1, Key}) when D1 =:= Domain -> {D1, {ended, Key}}; (_, Wait) -> Wait end, Waits),
    D1 = D#domain{gone = true, rows = Held, outbox = [], blocked = false},
    {Flushes, tidy(Domain, put_domain(Domain, D1, Owner1#owner{waits = Waits1}))}.

%% One record from another domain, Domain, whose replies go to From, Domain's
%% sender. This is the one way a remote record enters the core, and it takes
%% only a From of Domain, the domain the pid claims as erx_dist:owner/1 reads
%% it: any other is answered to no one and counted, so no reply, a refusal
%% included, ever goes to a process of another domain (F1). Its tag names an
%% entry of the sender's pools; a reference, the own domain's tag, is refused.
-spec record(pos_integer(), pid(), term(), owner()) -> {[effect()], owner()}.
record(Domain, From, Term, #owner{refused = Refused} = Owner) ->
    case erx_dist:owner(From) of
        %% erx-seed: fs-owner-from-domain
        Domain -> remote_record(Domain, From, Term, Owner);
        _ -> {[], Owner#owner{refused = Refused + 1}}
    end.

remote_record(Domain, From, Term, #owner{refused = Refused} = Owner) ->
    case erx_file_grammar:decode(owner, Term) of
        {ok, Record} when is_reference(element(2, Record)) ->
            {[{send_once, From, element(2, Record), {error, einval}}], Owner#owner{refused = Refused + 1}};
        {error, einval} ->
            {[{send_once, From, tag_of(Term), {error, einval}}], Owner#owner{refused = Refused + 1}};
        {ok, {cancel, Tag}} ->
            {cancelled(Domain, Tag, Owner), Owner};
        {ok, Record} ->
            Tag = element(2, Record),
            Key = key(Tag),
            #domain{rows = Rows} = domain(Domain, Owner),
            case Rows of
                %% erx-seed: fs-owner-held-entry
                #{Key := _} ->
                    {[{send_once, From, Tag, {error, eagain}}], Owner#owner{refused = Refused + 1}};
                #{} ->
                    admitted(Domain, From, Record, Owner)
            end
    end.

%% One record from Caller, a process of the owner's own domain, which sent it
%% bare, with no sender between (docs/design-file-requests.md#crossings). Its
%% tag is a reference Caller made, and it takes no admission row: it is
%% answered at once to Caller, or held by its tree's keeper until answered.
%% The opens it makes are the domain's, and the owner watches Caller while
%% any it made is open or a keeper holds a record of it: `{monitor, Caller}`
%% when the first comes and `{demonitor, Caller}` when the last goes, an open
%% by whichever caller closes it; caller_down/2 ends them at Caller's end.
-spec local_record(pid(), term(), owner()) -> {[effect()], owner()}.
local_record(Caller, Term, Owner) ->
    watching(Owner, local_decoded(Caller, Term, Owner)).

local_decoded(Caller, Term, #owner{refused = Refused} = Owner) ->
    case erx_file_grammar:decode(owner, Term) of
        {ok, {cancel, Tag}} when is_reference(Tag) ->
            {cancelled(own, Tag, Owner), Owner};
        {ok, Record} when is_reference(element(2, Record)) ->
            Tag = element(2, Record),
            case domain(own, Owner) of
                %% A tag names one record at a time.
                #domain{rows = #{Tag := _}} -> {[{send_once, Caller, Tag, {error, eagain}}], Owner};
                _ -> local_admitted(Caller, Record, Owner)
            end;
        _ ->
            {[{send_once, Caller, tag_of(Term), {error, einval}}], Owner#owner{refused = Refused + 1}}
    end.

%% A cancel of the record of Domain tagged Tag: a record a keeper holds has the
%% keeper flushed, which answers it at once, eintr when nothing of it has begun,
%% and that answer, the record's own reply, alone frees its row. A cancel of any
%% other record, or of one whose keeper has not been sent it yet, does nothing.
cancelled(Domain, Tag, Owner) ->
    #domain{rows = Rows} = domain(Domain, Owner),
    case maps:find(key(Tag), Rows) of
        {ok, #row{tag = Tag, state = #kept{keeper = Keeper, alias = Alias}}} when is_reference(Alias) ->
            [{flush, Keeper, Alias}];
        _ ->
            []
    end.

%% A record of the owner's own domain past the most the shell holds while its
%% tree is pending: answered eagain, with no row, and counted.
-spec refuse_local(pid(), term(), owner()) -> {[effect()], owner()}.
refuse_local(Caller, Term, #owner{refused = Refused} = Owner) ->
    {[{send_once, Caller, tag_of(Term), {error, eagain}}], Owner#owner{refused = Refused + 1}}.

%% Caller's end: each open it made ends, as a close would, and the keeper of
%% each of its records is flushed; their rows answer no one, and stay until
%% their keepers answer, so an open they are held on ends only after.
-spec caller_down(pid(), owner()) -> {[effect()], owner()}.
caller_down(Caller, Owner) ->
    watching(Owner, caller_ended(Caller, Owner)).

caller_ended(Caller, Owner) ->
    {Ends, Owner1} = end_opens(own, fun(#open{opener = By}) -> By =:= Caller end, Owner),
    #domain{rows = Rows} = D = domain(own, Owner1),
    Mine = #{Key => Row || Key := #row{from = From} = Row <- Rows, From =:= Caller},
    Flushes = keeper_flushes([Kept || _ := #row{state = #kept{} = Kept} <- Mine]),
    Rows1 = maps:merge(Rows, #{Key => Row#row{from = none} || Key := Row <- Mine}),
    {lists:usort(Ends ++ Flushes), put_domain(own, D#domain{rows = Rows1}, Owner1)}.

%% The alias the shell monitors a keeper by, for the row the wait effect named.
-spec waiting(domain(), tag(), reference(), owner()) -> owner().
waiting(Domain, Tag, Alias, #owner{waits = Waits} = Owner) ->
    Key = key(Tag),
    #domain{rows = #{Key := #row{state = Kept} = Row} = Rows} = D = domain(Domain, Owner),
    put_domain(Domain, D#domain{rows = Rows#{Key := Row#row{state = Kept#kept{alias = Alias}}}},
               Owner#owner{waits = Waits#{Alias => {Domain, Key}}}).

%% A keeper's answer to the request it held under Alias; an alias no row
%% holds is stale and changes nothing.
-spec answered(reference(), term(), owner()) -> {[effect()], owner()}.
answered(Alias, Result, Owner) ->
    watching(Owner, settle(Alias, fun(#kept{record = Record}) -> checked(Record, io_reply(Record, Result)) end, Owner)).

-spec keeper_down(reference(), owner()) -> {[effect()], owner()}.
keeper_down(Alias, Owner) ->
    watching(Owner, settle(Alias, fun(_) -> {error, eio} end, Owner)).

%% The connection took the first Taken replies of the domain's last send; a
%% shorter count than was sent means it refused the next, and the domain
%% waits for lane_ready/2.
-spec sent(domain(), non_neg_integer(), owner()) -> owner().
sent(Domain, Taken, Owner) ->
    #domain{rows = Rows, outbox = Outbox} = D = domain(Domain, Owner),
    {Gone, Left} = lists:split(Taken, Outbox),
    put_domain(Domain, D#domain{rows = maps:without(Gone, Rows), outbox = Left, blocked = Left =/= []},
               Owner).

-spec lane_ready(domain(), owner()) -> {[effect()], owner()}.
lane_ready(Domain, Owner) ->
    D = domain(Domain, Owner),
    send_out(Domain, put_domain(Domain, D#domain{blocked = false}, Owner)).

%% A reply with no row that the connection refused.
-spec lost(owner()) -> owner().
lost(#owner{lost = Lost} = Owner) ->
    Owner#owner{lost = Lost + 1}.

%% The numbers of the grants the core holds, an ended grant among them until its
%% last open has ended.
-spec grant_nos(owner()) -> [grant_no()].
grant_nos(#owner{grants = Grants}) -> maps:keys(Grants).

-spec info(owner()) -> #{atom() => non_neg_integer()}.
info(#owner{grants = Grants, domains = Domains, refused = Refused, lost = Lost, crashed = Crashed}) ->
    #{grants => map_size(Grants),
      domains => map_size(Domains),
      opens => lists:sum([map_size(O) || _ := #domain{opens = O} <- Domains]),
      rows => lists:sum([map_size(R) || _ := #domain{rows = R} <- Domains]),
      refused => Refused,
      lost => Lost,
      crashed => Crashed}.

%%% A record's run.

%% An admitted record takes its row: answered; held by its tree's keeper; or,
%% for a close of an open with records held on it, closing until they are
%% answered (settle_open/3).
admitted(Domain, From, Record, Owner) ->
    Tag = element(2, Record),
    {Outcome, Owner1} = perform(Domain, From, Record, Owner),
    {Effects, Owner2} =
        case Outcome of
            {reply, Reply} ->
                Row = #row{tag = Tag, from = From, state = {answered, checked(Record, Reply)}},
                {[], answered_row(Domain, key(Tag), Row, Owner1)};
            %% erx-seed: fs-owner-work-entry-kept
            {keep, wait, _, _, _} when is_tuple(Tag), element(1, Tag) =:= work ->
                %% A wait for an event is handed to a keeper only on a wait entry,
                %% so no work entry waits for another party: the sender sends this
                %% one again on a wait entry, and the keeper is given nothing
                %% (docs/design-file-requests.md#admission).
                Row = #row{tag = Tag, from = From, state = {answered, checked(Record, held)}},
                {[], answered_row(Domain, key(Tag), Row, Owner1)};
            Kept ->
                taken(Domain, From, Record, Kept, Owner1)
        end,
    {Sends, Owner3} = send_out(Domain, Owner2),
    {Effects ++ Sends, Owner3}.

%% A local record's run: answered at once, or a row of the own domain keyed
%% by its reference until its keeper, or its open's keepers, answer.
local_admitted(Caller, Record, Owner) ->
    case perform(own, Caller, Record, Owner) of
        {{reply, Reply}, Owner1} -> {[{send_once, Caller, element(2, Record), checked(Record, Reply)}], Owner1};
        {Kept, Owner1} -> taken(own, Caller, Record, Kept, Owner1)
    end.

%% A record that waits in a row: a read or a write handed to its keeper (work
%% or wait alike), or a close behind the records held on its open, whose
%% keepers its run has flushed.
taken(Domain, From, Record, Outcome, Owner) ->
    Tag = element(2, Record),
    {Effects, State} =
        case Outcome of
            {keep, _, No, Keeper, Request} ->
                {[{wait, Domain, Tag, Keeper, Request}], #kept{record = Record, grant = No, keeper = Keeper}};
            {closing, Flushes} ->
                {Flushes, {closing, Record}}
        end,
    #domain{rows = Rows} = D = domain(Domain, Owner),
    {Effects, put_domain(Domain, D#domain{rows = Rows#{key(Tag) => #row{tag = Tag, from = From, state = State}}}, Owner)}.

%% A change's effects, after the watch effects it made: every exported call
%% that can change the own domain's opens or rows returns through here, so
%% the watched processes follow the state, whichever call changed it.
watching(Before, {Effects, After}) ->
    {watches(domain(own, Before), domain(own, After)) ++ Effects, After}.

%% The watch effects between two states of the own domain: each process that
%% came to be watched (watched/1) is monitored, each that no longer is is not.
watches(Before, After) ->
    {B, A} = {watched(Before), watched(After)},
    [{monitor, P} || P := _ <- A, not is_map_key(P, B)]
        ++ [{demonitor, P} || P := _ <- B, not is_map_key(P, A)].

%% The processes of the own domain the owner watches: each that made an open
%% still open, and each whose record waits in a row, held by a keeper or a
%% close, whose end must flush it.
watched(#domain{openers = Openers, rows = Rows}) ->
    maps:merge(#{From => 0 || _ := #row{from = From} <- Rows, From =/= none}, Openers).

%% The checks before any callback, then the run: a refusal leaves the owner
%% unchanged, and nothing the run meets is a refusal. An open the run makes
%% in the owner's own domain names From as its opener.
perform(Domain, From, Record, #owner{module = Module, shell = Shell} = Owner) ->
    case checks(Domain, Record, Owner) of
        {ok, No, Subject, D} ->
            Grant = maps:get(No, Owner#owner.grants),
            Opener = case Domain of own -> From; _ -> none end,
            Step = #step{module = Module, shell = Shell, from = From, opener = Opener, grant_no = No, grant = Grant,
                         domain = D, tree = Owner#owner.tree},
            {Outcome, Step1} = run(Record, Subject, Step),
            {Outcome, end_step(Domain, Step1, Owner)};
        {error, eio} when element(1, Record) =:= close ->
            {{reply, ok}, Owner};
        {error, _} = Error ->
            {{reply, Error}, Owner}
    end.

%% The checks, each of which refuses through refuse/1; nothing here calls the tree.
checks(Domain, Record, Owner) ->
    try
        D = domain(Domain, Owner),
        {No, Subject} = subject(Record, Domain, D, Owner),
        #grant{rights = Rights} = Grant = maps:get(No, Owner#owner.grants),
        writable(Record, Rights),
        admit(Record, Subject, Grant),
        {ok, No, Subject, D}
    catch
        throw:{refused, Posix} -> {error, Posix}
    end.

refuse(Posix) ->
    throw({refused, Posix}).

%% F5: a grant that takes no write refuses a record that changes anything.
writable(Record, Rights) ->
    case erx_file_grammar:writes(Record) of
        true when Rights =/= rw -> refuse(erofs);
        _ -> ok
    end.

%% What a record runs on: an open of its domain, or its places, each where
%% its walk starts, all through one grant (a rename or a link across grants
%% is across trees as the client sees them, exdev).
subject({rename_open, _, N, To, _}, Domain, D, Owner) ->
    %% An open, and the place its node moves to, both through its grant.
    #open{grant = No} = Open = open_of(N, D),
    case start(To, Domain, D, Owner) of
        {No, At} -> {No, {open, N, Open, {to, At, element(3, To), element(4, To)}}};
        _ -> refuse(exdev)
    end;
subject(Record, Domain, D, Owner) ->
    case places(Record) of
        none ->
            N = element(3, Record),
            %% erx-seed: fs-owner-open-domain
            #open{grant = No} = Open = open_of(N, D),
            {No, {open, N, Open}};
        Places ->
            Starts = [{Field, start(Place, Domain, D, Owner), Names, Link}
                      || {Field, {_, _, Names, Link} = Place} <- Places],
            case lists:usort([No || {_, {No, _}, _, _} <- Starts]) of
                [No] -> {No, [{Field, At, Names, Link} || {Field, {_, At}, Names, Link} <- Starts]};
                _ -> refuse(exdev)
            end
    end.

places({rename, _, Place, _, To, _}) -> [{place, Place}, {to, To}];
places({link, _, Place, To, _}) -> [{place, Place}, {to, To}];
places(Record) ->
    case element(3, Record) of
        {_, _, Names, _} = Place when is_list(Names) -> [{place, Place}];
        _ -> none
    end.

start({grant, No, _, _}, Domain, _D, Owner) ->
    #grant{root = Root} = grant_of(No, Domain, Owner),
    {No, Root};
start({open, N, _, _}, _Domain, D, _Owner) ->
    #open{grant = No, node = Node, qid = Qid, how = How} = open_of(N, D),
    {No, {Node, Qid, case How of {path, Entry, _} -> Entry; {io, _, _} -> none end}}.

%% A grant row by its number, among the rows of the sending domain only.
grant_of(No, Domain, #owner{grants = Grants}) ->
    case Grants of
        %% erx-seed: fs-owner-grant-domain
        #{No := #grant{domain = Domain, ended = false} = Grant} -> Grant;
        #{} -> refuse(eacces)
    end.

%% An open number the owner does not hold, ending, closed, ended or never
%% given, is one the server ended: every record on it answers eio and its
%% close ok (docs/design-file-requests.md, "The serving core", check 3).
open_of(N, #domain{opens = Opens}) ->
    case Opens of
        #{N := #open{ending = false} = Open} -> Open;
        #{} -> refuse(eio)
    end.

%% The access mode an open record needs, and the opens a grant may hold.
admit({open, _, _, _, _, _}, _, #grant{opens = Opens}) when Opens >= ?OPENS_MAX ->
    refuse(emfile);
admit({mkdir, _, _, _, _, true}, _, #grant{opens = Opens}) when Opens >= ?OPENS_MAX ->
    refuse(emfile);
admit({open, _, _, none, Flags, _}, _, _) ->
    case lists:member(create, Flags) orelse lists:member(trunc, Flags) of
        true -> refuse(einval);
        false -> ok
    end;
admit({read, _, _, _, _}, {open, _, Open}, _) -> access(Open, [read, rdwr]);
admit({readdir, _, _, _, _}, {open, _, #open{qid = Qid} = Open}, _) ->
    access(Open, [read, rdwr]),
    is_dir(Qid) orelse refuse(enotdir);
admit({write, _, _, _, _}, {open, _, Open}, _) -> access(Open, [write, rdwr]);
admit({fsync, _, _, _}, {open, _, Open}, _) -> access(Open, [read, write, rdwr]);
%% A lock asks of its open what FreeBSD's fcntl asks of a descriptor: read access
%% for a read lock and write access for a write lock, ebadf without. An open through
%% a read-only grant never has write access (F5), so such a grant takes no write lock.
admit({lock, _, _, rdlck, _, _, _, _}, {open, _, Open}, _) -> access(Open, [read, rdwr]);
admit({lock, _, _, wrlck, _, _, _, _}, {open, _, Open}, _) -> access(Open, [write, rdwr]);
admit({remove, _, _}, {open, _, #open{how = {path, {_, _}, _}}}, _) -> ok;
admit({remove, _, _}, {open, _, #open{how = {path, none, _}}}, _) -> refuse(ebusy);
admit({remove, _, _}, {open, _, _}, _) -> refuse(ebadf);
admit({rename_open, _, _, _, _}, {open, _, #open{how = {path, {_, _}, _}}, _}, _) -> ok;
admit({rename_open, _, _, _, _}, {open, _, #open{how = {path, none, _}}, _}, _) -> refuse(exdev);
admit({rename_open, _, _, _, _}, {open, _, _, _}, _) -> refuse(ebadf);
admit(_, _, _) -> ok.


access(#open{how = {io, Access, _}}, Allowed) ->
    lists:member(Access, Allowed) orelse refuse(ebadf);
access(#open{}, _) ->
    refuse(ebadf).

%% run(Record, Subject, Step) -> {Outcome, Step}, Outcome one of {reply, Reply},
%% {keep, work | wait, No, Keeper, Request} (io/4) or {closing, Flushes}.
run({open, _, _, Access, Flags, Mode}, [{place, Start, Names, Link}], Step) ->
    case lists:member(create, Flags) of
        true when Names =/= [] -> create(Access, Flags, Mode, Start, Names, Link, Step);
        true when Access =/= none ->
            case lists:member(excl, Flags) of
                true -> {{reply, {error, eexist}}, Step};
                false -> on_place(place, Start, Names, Link, Step, fun(At, W, S) -> open_at(Access, Flags, W, At, S) end)
            end;
        _ -> on_place(place, Start, Names, Link, Step,
                      fun(At, W, S) -> open_at(Access, Flags, W, At, S) end)
    end;
run({close, _, _}, {open, N, Open}, #step{domain = D} = Step) ->
    case held_on(N, D) of
        [] ->
            {Answer, Step1} = end_open(N, Open, Step),
            {{reply, Answer}, Step1};
        Held ->
            {{closing, keeper_flushes(Held)}, Step#step{domain = ending(N, Open, D)}}
    end;
run({read, _, _, Offset, Count}, {open, _, #open{how = {io, _, Handle}}}, Step) ->
    io(read, [Handle, Offset, Count], none, Step);
run({write, _, _, Offset, Data}, {open, _, #open{how = {io, _, Handle}}}, Step) ->
    io(write, [Handle, Offset, Data], {error, erofs}, Step);
run({readdir, _, _, Offset, Count}, {open, _, #open{how = {io, _, Handle}}}, Step) ->
    readdir(Handle, Offset, Count, Step);
run({fsync, _, _, _}, {open, _, #open{how = {io, _, Handle}}}, Step) ->
    reply(fun done/1, tree(fsync, [Handle], ok, Step));
run({remove, _, _}, {open, N, #open{node = Node, qid = Qid, how = {path, {Dir, Name}, _}} = Open}, Step) ->
    case still_named(Dir, Name, Qid, Step) of
        {ok, Step1} ->
            case tree(unlink, [Dir, Name, {node, Node}], {error, eperm}, Step1) of
                {ok, Step2} ->
                    {_, Step3} = end_open(N, Open, Step2),
                    {{reply, ok}, Step3};
                {Other, Step2} ->
                    {{reply, failed(Other)}, Step2}
            end;
        {Error, Step1} ->
            {{reply, Error}, Step1}
    end;
run({rename_open, _, _, _, ToName}, {open, N, #open{qid = Qid, how = {path, {Dir, Name}, _}} = Open, {to, ToStart, ToNames, ToLink}},
    Step) ->
    case still_named(Dir, Name, Qid, Step) of
        {ok, Step1} ->
            on_dir(to, ToStart, ToNames, ToLink, Step1,
                   fun(ToDir, _, S) ->
                           case change(rename, [Dir, Name, ToDir, ToName], S) of
                               {{reply, ok}, S1} -> {{reply, ok}, renamed(N, Open, {ToDir, ToName}, S1)};
                               Failed -> Failed
                           end
                   end);
        {Error, Step1} ->
            {{reply, Error}, Step1}
    end;
run({getattr, _, _}, [{place, Start, Names, Link}], Step) ->
    on_place(place, Start, Names, Link, Step,
             fun({Node, _, _}, _, S) -> reply(fun attr/1, tree(getattr, [Node], S)) end);
run({setattr, _, Place, Set}, [{place, Start, Names, Link}], Step) ->
    on_place(place, Start, Names, Link, Step, fun(At, _, S) -> setattr(Place, Set, At, S) end);
run({readlink, _, _}, [{place, Start, Names, Link}], Step) ->
    on_place(place, Start, Names, Link, Step,
             fun({Node, _, _}, _, S) -> reply(fun shaped/1, tree(readlink, [Node], {error, einval}, S)) end);
run({statfs, _, _}, [{place, Start, Names, Link}], Step) ->
    on_place(place, Start, Names, Link, Step, fun(_, _, S) -> reply(fun shaped/1, tree(statfs, [], S)) end);
run({mkdir, _, _, Name, Mode, false}, [{place, Start, Names, Link}], #step{from = From} = Step) ->
    on_dir(place, Start, Names, Link, Step, fun(Dir, _, S) -> make(Dir, Name, {directory, Mode, From}, S) end);
run({mkdir, _, _, Name, Mode, true}, [{place, Start, Names, Link}], #step{from = From} = Step) ->
    on_dir(place, Start, Names, Link, Step, fun(Dir, _, S) -> make_held(Dir, Name, {directory, Mode, From}, S) end);
run({symlink, _, _, Name, Target}, [{place, Start, Names, Link}], Step) ->
    on_dir(place, Start, Names, Link, Step, fun(Dir, _, S) -> make(Dir, Name, {symlink, Target}, S) end);
run({unlink, _, _, Name, Directory}, [{place, Start, Names, Link}], Step) ->
    Kind = case Directory of true -> directory; false -> file end,
    on_dir(place, Start, Names, Link, Step, fun(Dir, _, S) -> change(unlink, [Dir, Name, Kind], S) end);
run({link, _, _, _, Name}, [{place, Start, Names, Link}, {to, ToStart, ToNames, ToLink}], Step) ->
    on_place(place, Start, Names, Link, Step,
             fun({Node, _, _}, _, S) ->
                     on_dir(to, ToStart, ToNames, ToLink, S, fun(ToDir, _, S1) -> make(ToDir, Name, {link, Node}, S1) end)
             end);
run({rename, _, _, Name, _, ToName}, [{place, Start, Names, Link}, {to, ToStart, ToNames, ToLink}], Step) ->
    on_dir(place, Start, Names, Link, Step,
           fun(Dir, _, S) ->
                   on_dir(to, ToStart, ToNames, ToLink, S,
                          fun(ToDir, _, S1) -> change(rename, [Dir, Name, ToDir, ToName], S1) end)
           end);
run(_, _, Step) ->
    %% The extended attributes and the locks are not served yet.
    {{reply, {error, enotsup}}, Step}.

%%% Walks.

%% Op runs on the node a place's walk reaches, with the qids of the names
%% walked, in order; a walk that stopped answers for the record, and nothing
%% runs. A place that follows its last link stops at a link there too
%% (followed/4); one that does not hands Op the link itself, so no operation
%% has a list of those that follow (docs/design-file-requests.md#the-records-binary-form).
on_place(Field, Start, Names, Link, Step, Op) ->
    case walk(Field, Names, Start, [], Step) of
        {ok, At, Walked, Step1} when Link =:= follow ->
            case followed(Field, Names, Walked, At) of
                ok -> Op(At, Walked, Step1);
                Reply -> {{reply, Reply}, Step1}
            end;
        {ok, At, Walked, Step1} ->
            Op(At, Walked, Step1);
        {stopped, Reply, Step1} ->
            {{reply, Reply}, Step1}
    end.

%% A place that names a directory: a link it does not follow is no directory.
on_dir(Field, Start, Names, Link, Step, Op) ->
    on_place(Field, Start, Names, Link, Step, fun(At, Walked, S) -> directory(At, Walked, S, Op) end).

%% No callback is handed a node that is no directory as one.
directory({Node, Qid, _}, Walked, Step, Op) ->
    case is_dir(Qid) of
        true -> Op(Node, Walked, Step);
        false -> {{reply, {error, enotdir}}, Step}
    end.

%% A final link the place follows: the resolver reads it, so the walk stops
%% at it, answering the qids walked, the link's last; with no name walked it
%% is the start itself, an open with no access that holds a link, which no
%% walk can pass: eloop.
followed(Field, Names, Walked, {_, Qid, _}) ->
    case is_link(Qid) of
        true when Names =/= [] -> {walked, Field, length(Names) - 1, link, Walked};
        true -> {error, eloop};
        false -> ok
    end.

%% The qids a reply that reaches a node answers: those of the names walked,
%% or the start's alone when none was (docs/design-file-requests.md#the-file-record).
reached([], {_, Qid, _}) -> [Qid];
reached(Walked, _) -> Walked.

%% Walks Names from At, one callback per name, keeping each name's qid,
%% latest first. Only a directory is walked from, and a link met before the
%% last name stops the walk at it, so the tree is never asked to follow a
%% link (F2). The grammar admits no "..", so a walk only descends from its
%% grant's root.
walk(_, [], At, Walked, Step) ->
    {ok, At, lists:reverse(Walked), Step};
walk(Field, [Name | Names], {Dir, Qid, _}, Walked, Step) ->
    case is_dir(Qid) of
        false ->
            {stopped, short(Field, Walked, {error, enotdir}), Step};
        true ->
            Kept = binary:copy(Name),
            case tree(walk, [Dir, Kept], Step) of
                {{ok, Node, Qid1}, Step1} when ?IS_QID(Qid1) ->
                    Step2 = loose(Node, Step1),
                    case is_link(Qid1) andalso Names =/= [] of
                        true -> {stopped, {walked, Field, length(Walked), link, lists:reverse(Walked, [Qid1])}, Step2};
                        false -> walk(Field, Names, {Node, Qid1, {Dir, Kept}}, [Qid1 | Walked], Step2)
                    end;
                {{ok, Node, _}, Step1} ->
                    {stopped, short(Field, Walked, {error, eio}), loose(Node, Step1)};
                {Other, Step1} ->
                    {stopped, short(Field, Walked, failed(Other)), Step1}
            end
    end.

%% A walk that stops at an errno past its first name says how many names it walked,
%% with their qids (docs/design-file-requests.md#the-file-record), so the caller's
%% resolver tells a missing last name from an earlier stop; at the first name the
%% errno is the answer.
short(_Field, [], Error) -> Error;
short(Field, Walked, {error, Errno}) -> {walked, Field, length(Walked), Errno, lists:reverse(Walked)}.

%% Whether the name an open with no access was walked by still names its
%% node, which a remove or a rename from the open checks first.
still_named(Dir, Name, {_, _, Path}, Step) ->
    case tree(walk, [Dir, Name], Step) of
        {{ok, Node, {_, _, Path}}, Step1} -> {ok, loose(Node, Step1)};
        {{ok, Node, _}, Step1} -> {{error, enoent}, loose(Node, Step1)};
        {Other, Step1} -> {failed(Other), Step1}
    end.

%%% Opens.

%% Walked: the qids of the names walked to At, which is a link only where the
%% place does not follow it. An open with no access of a link opens the link
%% itself, and one with an access mode answers emlink, as FreeBSD's open with
%% O_NOFOLLOW does (vfs_vnops.c of FreeBSD 15.1.0, vn_open_vnode, lines
%% 444-449, whose link check comes before O_DIRECTORY's), so nothing opens a
%% link's node to read or write.
open_at(Access, Flags, Walked, {Node, Qid, Entry} = At, Step) ->
    case {Access, is_link(Qid), lists:member(directory, Flags) andalso not is_dir(Qid)} of
        {Io, true, _} when Io =/= none -> {{reply, {error, emlink}}, Step};
        {_, _, true} -> {{reply, {error, enotdir}}, Step};
        {none, _, false} -> hold_open(Node, Qid, Entry, reached(Walked, At), Step);
        {_, false, false} -> open_node(Access, Flags, Node, Qid, reached(Walked, At), Step)
    end.

%% An open with no access holds its node by the tree's hold/2, whose handle
%% only its end clunks, so no other open's end and no step's forget lets
%% its node go (docs/design-file-requests.md#trees).
hold_open(Node, Qid, Entry, Qids, Step) ->
    case tree(hold, [Node], Step) of
        {{ok, Hold}, Step1} -> add_open(Node, Qid, {path, Entry, Hold}, Qids, Step1);
        {Other, Step1} -> {{reply, failed(Other)}, Step1}
    end.

open_node(Access, Flags, Node, Qid, Qids, Step) ->
    case tree(open, [Node, p9_flags(Access, Flags)], Step) of
        {{ok, Handle}, Step1} -> add_open(Node, Qid, {io, Access, Handle}, Qids, Step1);
        {Other, Step1} -> {{reply, failed(Other)}, Step1}
    end.

%% An open that creates walks to the directory, then finds the last name:
%% a file there is opened as any other (eexist with excl), and a name that
%% names nothing is made, opened, by the tree's make. The directory's place
%% follows its last link; the last name is a link the place's Link decides.
create(Access, Flags, Mode, Start, Names, Link, Step) ->
    {Path, [Last]} = lists:split(length(Names) - 1, Names),
    on_dir(place, Start, Path, follow, Step,
           fun(Dir, Walked, S) ->
                   case tree(walk, [Dir, Last], S) of
                       {{ok, Node, Qid}, S1} when ?IS_QID(Qid) ->
                           S2 = loose(Node, S1),
                           Reached = Walked ++ [Qid],
                           case {lists:member(excl, Flags), Link =:= follow andalso is_link(Qid)} of
                               {true, _} -> {{reply, {error, eexist}}, S2};
                               {false, true} -> {{reply, {walked, place, length(Path), link, Reached}}, S2};
                               {false, false} -> open_at(Access, Flags, Reached, {Node, Qid, {Dir, Last}}, S2)
                           end;
                       {{error, enoent}, S1} ->
                           make_open(Access, Flags, Mode, Dir, binary:copy(Last), Walked, S1);
                       {Other, S1} ->
                           {{reply, failed(Other)}, S1}
                   end
           end).

make_open(Access, Flags, Mode, Dir, Name, Walked, Step) ->
    case tree(make, [Dir, Name, {file, Mode, p9_flags(Access, Flags)}], {error, eperm}, Step) of
        {{ok, Node, Qid, Handle}, Step1} when ?IS_QID(Qid) ->
            add_open(Node, Qid, {io, Access, Handle}, Walked ++ [Qid], loose(Node, Step1));
        {Other, Step1} ->
            {{reply, failed(Other)}, Step1}
    end.

%% The one place an open is made: its number is the domain's next free one,
%% and its reply carries the qids of the nodes its walk reached, or a held
%% mkdir's the made directory's qid.
add_open(Node, Qid, How, Qids, #step{grant_no = No, grant = #grant{opens = Count} = Grant, opener = Opener,
                                     domain = #domain{opens = Opens, next_open = Next} = D} = Step) ->
    N = free_open(Next, Opens),
    Open = #open{grant = No, opener = Opener, node = Node, qid = Qid, how = How},
    Grant1 = Grant#grant{opens = Count + 1},
    D1 = D#domain{opens = Opens#{N => Open}, next_open = (N + 1) rem ?U32,
                  openers = opened(Opener, 1, D#domain.openers)},
    {{reply, {ok, N, Qids}}, Step#step{grant = Grant1, domain = D1}}.

free_open(N, Opens) when is_map_key(N, Opens) -> free_open((N + 1) rem ?U32, Opens);
free_open(N, _) -> N.

%% The one place an open ends: its row goes and its handle or its hold is
%% clunked, which lets its node go; a hold of `none`, a tree's hold of a node
%% that stays valid with no hold, has nothing to let go.
end_open(N, #open{how = How, opener = Opener},
         #step{grant = Grant, domain = #domain{opens = Opens, openers = Openers} = D} = Step) ->
    Grant1 = Grant#grant{opens = Grant#grant.opens - 1},
    D1 = D#domain{opens = maps:remove(N, Opens), openers = opened(Opener, -1, Openers)},
    Step1 = Step#step{grant = Grant1, domain = D1},
    case How of
        {io, _, Handle} -> reply_value(fun done/1, tree(clunk, [Handle], Step1));
        {path, _, none} -> {ok, Step1};
        {path, _, Hold} -> reply_value(fun done/1, tree(clunk, [Hold], Step1))
    end.

%% An open with no access whose node moved to Entry records it, so its next
%% remove or rename acts on the new name.
renamed(N, #open{how = {path, _, Hold}} = Open, Entry, #step{domain = #domain{opens = Opens} = D} = Step) ->
    Step#step{domain = D#domain{opens = Opens#{N := Open#open{how = {path, Entry, Hold}}}}}.

%% The count of open opens each process of the own domain made; another
%% domain's opens name no opener.
opened(none, _, Openers) -> Openers;
opened(Opener, Delta, Openers) ->
    case maps:get(Opener, Openers, 0) + Delta of
        0 -> maps:remove(Opener, Openers);
        Count -> Openers#{Opener => Count}
    end.

%%% Callbacks.

%% A read or a write its tree hands to a keeper, as its own work on a medium
%% (work) or until an event (wait), is kept there, unless the keeper is the
%% shell itself, which answers no request of its own: that one fails eio at once.
io(Callback, Arguments, Absent, #step{shell = Shell, grant_no = No} = Step) ->
    case tree(Callback, Arguments, Absent, Step) of
        {{Kind, Keeper, Request}, Step1} when (Kind =:= work orelse Kind =:= wait), is_pid(Keeper), Keeper =/= Shell ->
            {{keep, Kind, No, Keeper, Request}, Step1};
        {{Kind, Shell, _}, Step1} when Kind =:= work; Kind =:= wait -> {{reply, {error, eio}}, Step1};
        {Answer, Step1} -> {{reply, io_answer(Callback, Answer)}, Step1}
    end.

io_reply({read, _, _, _, _}, Answer) -> io_answer(read, Answer);
io_reply({write, _, _, _, _}, Answer) -> io_answer(write, Answer).

io_answer(read, {ok, Data}) when is_binary(Data) -> {ok, Data};
io_answer(write, {ok, Count, At}) -> {ok, Count, At};
io_answer(_, Other) -> failed(Other).

%% A readdir asks for the most entries Count holds, a name being a byte at
%% least, and keeps those that fit Count as the entries are packed; a first
%% entry that does not fit is einval, as getdents answers.
readdir(Handle, Offset, Count, Step) ->
    case min(Count div (?ERX_P9_DIRENT_FIXED + 1), ?ERX_P9_DIRENTS_MAX) of
        0 -> {{reply, {error, einval}}, Step};
        Max -> reply(fun(A) -> fit(A, Count) end, tree(readdir, [Handle, Offset, Max], Step))
    end.

fit({ok, Entries}, Count) ->
    case dirents(Entries, Count, []) of
        malformed -> {error, eio};
        [] when Entries =/= [] -> {error, einval};
        Kept -> {ok, Kept}
    end;
fit(Other, _) ->
    failed(Other).

dirents([{Qid, Offset, Type, Name} | Entries], Room, Kept) when is_binary(Name) ->
    case Room - (?ERX_P9_DIRENT_FIXED + byte_size(Name)) of
        Left when Left >= 0 -> dirents(Entries, Left, [{Qid, Offset, Type, Name} | Kept]);
        _ -> lists:reverse(Kept)
    end;
dirents([], _, Kept) ->
    lists:reverse(Kept);
dirents(_, _, _) ->
    malformed.

%% A setattr through an ordinary open with no names is the open's, so its
%% size change is decided by the open's access (ftruncate); any other is the
%% node's.
setattr({open, N, [], _}, Set, {Node, _, _}, #step{domain = D} = Step) ->
    Changes = changes(Set),
    case maps:get(N, D#domain.opens) of
        #open{how = {io, read, _}} when is_map_key(size, Changes) ->
            {{reply, {error, einval}}, Step};
        #open{how = {io, _, Handle}} ->
            change(setattr, [{open, Handle}, Changes], Step);
        #open{} ->
            change(setattr, [{node, Node}, Changes], Step)
    end;
setattr(_, Set, {Node, _, _}, Step) ->
    change(setattr, [{node, Node}, changes(Set)], Step).

changes(Set) ->
    maps:map(fun(Key, {Sec, Nsec}) when Key =:= atime; Key =:= mtime -> Sec * ?NS + Nsec;
                (_, Value) -> Value
             end, Set).

%% A made directory or symbolic link answers its qid; a hard link, which makes no
%% node, ok.
make(Dir, Name, What, Step) ->
    case tree(make, [Dir, binary:copy(Name), What], {error, eperm}, Step) of
        {{ok, Node, _}, Step1} when element(1, What) =:= link -> {{reply, ok}, loose(Node, Step1)};
        {{ok, Node, Qid}, Step1} -> {{reply, {ok, Qid}}, loose(Node, Step1)};
        {Other, Step1} -> {{reply, failed(Other)}, Step1}
    end.

%% A mkdir with hold answers the made directory's open with no access, held as an
%% open's walk holds its node (hold_open/5), so no caller walks its name again and
%% no node is made that no open holds: admit/3 refused it emfile before anything was
%% made, and a node whose hold fails is unlinked again before the failure is answered.
make_held(Dir, Name0, What, Step) ->
    Name = binary:copy(Name0),
    case tree(make, [Dir, Name, What], {error, eperm}, Step) of
        {{ok, Node, Qid}, Step1} when ?IS_QID(Qid) ->
            case hold_open(Node, Qid, {Dir, Name}, Qid, loose(Node, Step1)) of
                {{reply, {error, _}}, Step2} = Refused ->
                    {_, Step3} = tree(unlink, [Dir, Name, {node, Node}], {error, eperm}, Step2),
                    setelement(2, Refused, Step3);
                Held ->
                    Held
            end;
        {Other, Step1} -> {{reply, failed(Other)}, Step1}
    end.

change(Callback, Arguments, Step) ->
    reply(fun done/1, tree(Callback, Arguments, {error, eperm}, Step)).

reply(Shape, {Answer, Step}) -> {{reply, Shape(Answer)}, Step}.
reply_value(Shape, {Answer, Step}) -> {Shape(Answer), Step}.

done(ok) -> ok;
done(Other) -> failed(Other).

shaped({ok, Value}) -> {ok, Value};
shaped(Other) -> failed(Other).

%% A tree's attributes as the record's reply holds them: its qid, whose path is the
%% inode number, its data_version, 0 with its bit clear where the tree gives none, and
%% its mask as the names of p9_getattr_mask's bits.
attr({ok, #{valid := Valid0, qid := Qid, mode := Mode, uid := Uid, gid := Gid,
            nlink := Nlink, rdev := Rdev, size := Size, blksize := Blksize, blocks := Blocks,
            atime_sec := As, atime_nsec := An, mtime_sec := Ms, mtime_nsec := Mn,
            ctime_sec := Cs, ctime_nsec := Cn, btime_sec := Bs, btime_nsec := Bn, gen := Gen} = Attr})
  when is_integer(Valid0) ->
    {Valid, Version} = case Attr of
                           #{data_version := V} -> {Valid0, V};
                           #{} -> {Valid0 band bnot ?ERX_P9_GETATTR_MASK_DATA_VERSION, 0}
                       end,
    {ok, #{valid => erx_file_grammar:flag_names(p9_getattr_mask, Valid), mode => Mode, uid => Uid, gid => Gid, nlink => Nlink, rdev => Rdev,
           qid => Qid, data_version => Version, size => Size, blksize => Blksize, blocks => Blocks,
           atime => {As, An}, mtime => {Ms, Mn}, ctime => {Cs, Cn}, btime => {Bs, Bn}, gen => Gen}};
attr(Other) ->
    failed(Other).

%% A callback's error, or eio for an answer that is none of its shapes.
failed({error, Posix}) when is_atom(Posix) -> {error, Posix};
failed(_) -> {error, eio}.

%% Every reply is held to its record by the grammar: a shape it refuses
%% reaches the client as eio.
checked(Record, Reply) ->
    %% erx-seed: fs-owner-reply-unchecked
    case erx_file_grammar:decode_reply(owner, Record, Reply) of
        {ok, Checked} -> Checked;
        {error, eio} -> {error, eio}
    end.

%% The one way to the tree's callbacks: Callback with Arguments and the
%% grant's handle, or its own tree, which the answer replaces. A tree
%% without an optional callback answers Absent.
tree(Callback, Arguments, Step) ->
    tree(Callback, Arguments, none, Step).

tree(Callback, Arguments, Absent,
     #step{module = Module, grant = #grant{fs = Fs} = Grant, tree = Shared, crashed = Crashed} = Step) ->
    case callback(Module, Callback, Arguments, Absent, Fs, Shared) of
        {crashed, Fs1, Shared1} ->
            {{error, eio}, Step#step{grant = Grant#grant{fs = Fs1}, tree = Shared1, crashed = Crashed + 1}};
        {Answer, Fs1, Shared1} ->
            {Answer, Step#step{grant = Grant#grant{fs = Fs1}, tree = Shared1}}
    end.

%% A callback that raises an error or throws answers `crashed`, which fails the
%% record it serves eio and is counted (info/1), with the tree the grant held
%% before the call: an own tree's state from before it, while what a tree did
%% through its handle stays done. No reason reaches a client. An exit ends the
%% owner, as a tree that ends its owner means it to, and so does any failure
%% of a shared tree's callback: its state may already have done effects that
%% the state before the call does not know of, a volume's writes among them.

callback(Module, Callback, Arguments, Absent, Fs, Shared) ->
    case erlang:function_exported(Module, Callback, length(Arguments) + 1) of
        false when Absent =/= none ->
            {Absent, Fs, Shared};
        _ when element(1, Fs) =:= shared ->
            applied(Module, Callback, Arguments, Fs, Shared);
        _ ->
            try applied(Module, Callback, Arguments, Fs, Shared)
            catch
                Class:_ when Class =/= exit -> {crashed, Fs, Shared}
            end
    end.

%% A callback's answer with the trees that follow it: an own tree's next state,
%% a shared tree's next state, or the handle unchanged.
applied(Module, Callback, Arguments, {ok, Handle} = Fs, Shared) ->
    {apply(Module, Callback, Arguments ++ [Handle]), Fs, Shared};
applied(Module, Callback, Arguments, {own, Tree}, Shared) ->
    {Answer, Tree1} = apply(Module, Callback, Arguments ++ [Tree]),
    {Answer, {own, Tree1}, Shared};
applied(Module, Callback, Arguments, {shared, Grant} = Fs, Shared) ->
    {Answer, Shared1} = apply(Module, Callback, Arguments ++ [{Grant, Shared}]),
    {Answer, Fs, Shared1}.

loose(Node, #step{grant = #grant{loose = Loose} = Grant} = Step) ->
    Step#step{grant = Grant#grant{loose = [Node | Loose]}}.

%% Every step ends here: the tree forgets each node the step walked or made,
%% and the step's grant and domain go back into the owner.
end_step(Domain, #step{grant_no = No, grant = Grant, domain = D, tree = Shared, crashed = Crashed}, Owner) ->
    Owner1 = put_domain(Domain, D, Owner),
    {Drained, Shared1} = drain(Owner#owner.module, Grant, Shared),
    Owner1#owner{grants = (Owner1#owner.grants)#{No := Drained}, tree = Shared1,
                 crashed = Owner#owner.crashed + Crashed}.

drain(Module, #grant{loose = Loose, root = {Root, _, _}} = Grant, Shared) ->
    lists:foldl(fun(Node, {#grant{fs = Fs} = G, T}) ->
                        {_, Fs1, T1} = callback(Module, forget, [Node], ok, Fs, T),
                        {G#grant{fs = Fs1}, T1}
                end, {Grant#grant{loose = []}, Shared},
                [Node || Node <- lists:usort(Loose), Node =/= Root]).

%%% Ending rows.

%% A grant's end: it takes no more records and each of its opens ends; its
%% row goes with its last open (gone_grant/2).
end_grant(No, #owner{grants = Grants} = Owner) ->
    #{No := #grant{domain = Domain} = Grant} = Grants,
    {Flushes, Owner1} = end_opens(Domain, fun(#open{grant = G}) -> G =:= No end,
                                  Owner#owner{grants = Grants#{No := Grant#grant{ended = true}}}),
    {Flushes, gone_grant(No, Owner1)}.

%% The opens of Domain that Which selects and that are not ending already, each
%% ended as a close ends it: at once when no keeper holds a record on it, and
%% otherwise once the keepers flushed here have answered (settle_open/3).
end_opens(Domain, Which, Owner) ->
    #domain{opens = Opens} = domain(Domain, Owner),
    each(fun({N, Open}, O) ->
                 #domain{} = D = domain(Domain, O),
                 case held_on(N, D) of
                     [] -> end_open_now(Domain, N, Open, O);
                     Held -> {keeper_flushes(Held), put_domain(Domain, ending(N, Open, D), O)}
                 end
         end, [{N, Open} || N := #open{ending = false} = Open <- Opens, Which(Open)], Owner).

%% Open N taken out of use while the records held on it are answered: no
%% record reaches it, and the process that made it is no longer watched for it.
ending(N, #open{opener = Opener} = Open, #domain{opens = Opens, openers = Openers} = D) ->
    D#domain{opens = Opens#{N := Open#open{ending = true, opener = none}}, openers = opened(Opener, -1, Openers)}.

%% The rows of the records a keeper holds on open N.
held_on(N, #domain{rows = Rows}) ->
    [Kept || _ := #row{state = #kept{record = Record} = Kept} <- Rows, element(3, Record) =:= N].

keeper_flushes(Kept) ->
    [{flush, Keeper, Alias} || #kept{keeper = Keeper, alias = Alias} <- Kept, Alias =/= unsent].

%% The open's end in a step of its own: its handle clunked and its row ended
%% (end_open/3), then the close that waited for it, if any, answered.
end_open_now(Domain, N, #open{grant = No} = Open, #owner{module = Module, shell = Shell, grants = Grants} = Owner) ->
    Step = #step{module = Module, shell = Shell, from = none, opener = none, grant_no = No,
                 grant = maps:get(No, Grants), domain = domain(Domain, Owner), tree = Owner#owner.tree},
    {Answer, Step1} = end_open(N, Open, Step),
    Owner1 = gone_grant(No, end_step(Domain, Step1, Owner)),
    #domain{rows = Rows} = domain(Domain, Owner1),
    each(fun({Key, Close}, O) -> settled(Domain, Key, checked(Close, Answer), O) end,
         [{Key, Close} || Key := #row{state = {closing, Close}} <- Rows, element(3, Close) =:= N], Owner1).

%% An ended grant's row goes with its last open.
gone_grant(No, #owner{grants = Grants} = Owner) ->
    case Grants of
        #{No := #grant{ended = true, opens = 0} = Grant} -> root_gone(Grant, Owner#owner{grants = maps:remove(No, Grants)});
        #{} -> Owner
    end.

%% A grant of a shared tree holds its root for its life, by its own walk
%% hold, which its end releases. A tree reached through a handle keeps its
%% grants' holds by what calls it, and an own tree goes with its grant.
root_gone(#grant{fs = {shared, _} = Fs, root = {Root, _, _}}, #owner{module = Module, tree = Shared} = Owner) ->
    {_, _, Shared1} = callback(Module, forget, [Root], ok, Fs, Shared),
    Owner#owner{tree = Shared1};
root_gone(#grant{}, Owner) ->
    Owner.

%% The rows of a domain that has ended go with its last open and row.
tidy(Domain, #owner{domains = Domains} = Owner) ->
    case Domains of
        #{Domain := #domain{gone = true, opens = Opens, rows = Rows}} when map_size(Opens) + map_size(Rows) =:= 0 ->
            Owner#owner{domains = maps:remove(Domain, Domains)};
        #{} ->
            Owner
    end.

%% Fun over Items, threading the owner, with the effects of each in order.
each(Fun, Items, Owner) ->
    lists:foldl(fun(Item, {Effects, O}) ->
                        {More, O1} = Fun(Item, O),
                        {Effects ++ More, O1}
                end, {[], Owner}, Items).

%% A kept row answered with Reply(Kept); then its open, if it is ending and
%% that was the last record held on it, ends (settle_open/3).
settle(Alias, Reply, #owner{waits = Waits} = Owner) ->
    case Waits of
        #{Alias := {Domain, Key}} ->
            #domain{rows = #{Key := #row{state = #kept{record = Record} = Kept}}} = domain(Domain, Owner),
            Owner1 = Owner#owner{waits = maps:remove(Alias, Waits)},
            {Sent, Owner2} = settled(Domain, Key, Reply(Kept), Owner1),
            {Ended, Owner3} = settle_open(Domain, element(3, Record), Owner2),
            {Sends, Owner4} = send_out(Domain, Owner3),
            {Sent ++ Ended ++ Sends, tidy(Domain, Owner4)};
        #{} ->
            {[], Owner}
    end.

%% An ending open whose keepers have all answered ends now.
settle_open(Domain, N, Owner) ->
    case domain(Domain, Owner) of
        #domain{opens = #{N := #open{ending = true} = Open}} = D ->
            case held_on(N, D) of
                [] -> end_open_now(Domain, N, Open, Owner);
                _ -> {[], Owner}
            end;
        #domain{} ->
            {[], Owner}
    end.

%% A waiting row answered: one whose caller or domain has ended goes with no
%% reply; a local caller's reply goes at once and its row with it; another
%% domain's waits in the row behind the domain's earlier replies, for its
%% caller's one send_out/2.
settled(Domain, Key, Reply, Owner) ->
    #domain{rows = #{Key := Row} = Rows} = D = domain(Domain, Owner),
    Gone = put_domain(Domain, D#domain{rows = maps:remove(Key, Rows)}, Owner),
    case Row of
        #row{from = none} -> {[], Gone};
        #row{tag = Tag, from = From} when Domain =:= own -> {[{send_once, From, Tag, Reply}], Gone};
        #row{} -> {[], answer(Domain, Key, Reply, Owner)}
    end.

%% A row answered: its reply waits in the row, behind the domain's earlier
%% replies, until the connection takes it.
answer(Domain, Key, Reply, Owner) ->
    #domain{rows = #{Key := Row}} = domain(Domain, Owner),
    answered_row(Domain, Key, Row#row{state = {answered, Reply}}, Owner).

answered_row(Domain, Key, Row, Owner) ->
    #domain{rows = Rows, outbox = Outbox} = D = domain(Domain, Owner),
    put_domain(Domain, D#domain{rows = Rows#{Key => Row}, outbox = Outbox ++ [Key]}, Owner).

send_out(Domain, Owner) ->
    case domain(Domain, Owner) of
        #domain{blocked = false, outbox = [_ | _] = Outbox, rows = Rows} ->
            Replies = [{From, Tag, Reply} || Key <- Outbox,
                                             #row{tag = Tag, from = From, state = {answered, Reply}}
                                                 <- [maps:get(Key, Rows)]],
            {[{send, Domain, Replies}], Owner};
        #domain{} ->
            {[], Owner}
    end.

%%% Small helpers.

domain(Domain, #owner{domains = Domains}) ->
    maps:get(Domain, Domains, #domain{}).

put_domain(Domain, D, #owner{domains = Domains} = Owner) ->
    Owner#owner{domains = Domains#{Domain => D}}.

key({Pool, Entry, _}) -> {Pool, Entry};
key(Ref) when is_reference(Ref) -> Ref.

%% The tag a malformed record carried, for its refusal; the sender drops a
%% reply whose tag names none of its entries.
tag_of(Term) when is_tuple(Term), tuple_size(Term) >= 2 -> element(2, Term);
tag_of(_) -> none.

is_dir({Type, _, _}) -> Type band ?ERX_P9_QTDIR =/= 0.
is_link({Type, _, _}) -> Type band ?ERX_P9_QTSYMLINK =/= 0.

%% The 9P2000.L open flags a tree's open and make take.
p9_flags(Access, Flags) ->
    lists:foldl(fun(Flag, Acc) -> Acc bor p9_flag(Flag) end, p9_access(Access), Flags).

p9_access(read) -> 0;
p9_access(write) -> ?ERX_P9_O_WRONLY;
p9_access(rdwr) -> ?ERX_P9_O_RDWR.

p9_flag(create) -> 0;
p9_flag(excl) -> ?ERX_P9_O_EXCL;
p9_flag(trunc) -> ?ERX_P9_O_TRUNC;
p9_flag(append) -> ?ERX_P9_O_APPEND;
p9_flag(directory) -> ?ERX_P9_O_DIRECTORY;
p9_flag(nofollow) -> ?ERX_P9_O_NOFOLLOW;
p9_flag(sync) -> ?ERX_P9_O_SYNC.
