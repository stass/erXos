%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_svc).
-moduledoc """
An app's own tree, the SDK's tree server (docs/design-app-trees.md, "Serving:
`erx_svc`", "The tree", "Commanding: `ctl`"): the process a session that
serves `svc` starts before its ready report, which is the mint of the `svc`
service and the keeper of its tree in one, and the `erx_fs` callback module
its grants serve the tree with. The domain service installs each grant in a
session that may command apps under the app's name, so the tree appears there
at `/svc/NAME`.

The tree is one flat directory:

* `status`, the text the app last set with set_status/1, rendered by
  erx_svc_status:render/1, empty until then; read-only;
* `ctl`, present once the app has named its handler with set_ctl/1; it reads
  as empty, and a write is one command handed to the handler;
* any other name, the bytes the app last set with set_file/2; read-only.

A create, remove or rename answers `eacces`, and so does a write to any file
but `ctl`.

* **Reads never wait on the app.** What the tree shows is kept in a protected
  table this process owns and alone writes; each grant reads it in its own
  callbacks, and a read takes the file as it is then. No file is longer than
  `svc_status_max`, the most a reader reads of one. set_status/1, set_file/2
  and set_ctl/1 return once the table holds the change.
* **A ctl write** is checked here first (ctl_line/2): the bytes of one write
  at offset 0, at most `svc_ctl_max` bytes, one line whose trailing newline is
  optional; any other write answers `einval` and reaches no handler. A
  checked write waits at this process, the keeper of the grant's waiting
  requests (erx_fs_waits), which sends the handler
  `{erx_svc_ctl, From, Line}`, Line without its newline, in the order the
  writes arrive. The handler's reply/2 settles it: `ok` succeeds with the
  bytes written, `{error, Errno}` fails with Errno, and any other answer, or
  the handler's end, fails with `eio`, the file protocol's answer for an
  effect that is not known (result/3).
* **Minting.** A mint request in the system domain's envelope gets one grant
  of the tree bound to its grantee, as erx_fs_mint grants (erx_fs_mint:grant/6),
  with the rights the domain service gives it; anything else that reaches
  this process from another domain matches nothing and is dropped.

This process's end ends the tree and every grant of it, and so the session,
as a mint's end ends its domain: the start table's keeper starts the next.
""".

-behaviour(erx_fs).

-include("generated/erx_abi.hrl").
-include("erx_fs_waits.hrl").

-export([start_serving/0, start_link/0, set_status/1, set_file/2, set_ctl/1, reply/2]).
-export([ctl_line/2, result/3]).
%% The process.
-export([svc_init/1]).
%% The erx_fs callbacks.
-export([init/1, root/1, walk/3, getattr/2, open/3, read/4, write/4, make/4, unlink/4,
         rename/5, readdir/4, statfs/1, hold/2, clunk/2]).

-define(SERVICE, svc).
%% The read-only access mode, the zero of O_ACCMODE, which abi/protocols/9p.txt does not name.
-define(O_RDONLY, 0).
%% The tree's name, which root/1 answers and the mint's reply carries.
-define(TREE, <<"app">>).
-define(STATUS, <<"status">>).
-define(CTL, <<"ctl">>).
%% The qid paths of the root, status and ctl; the files set_file/2 adds take the
%% paths after them, in the order they are first set.
-define(ROOT_PATH, 1).
-define(STATUS_PATH, 2).
-define(CTL_PATH, 3).

-doc """
A ctl write's name in its handler's message: the tree's process and the tag of
the write, which reply/2 sends the answer to.
""".
-opaque from() :: {pid(), reference()}.
-export_type([from/0]).

%% The table's row of one file: its name, its qid's path and version, and its
%% bytes. A ctl row's bytes are empty.
-type file_row() :: {Name :: binary(), Path :: pos_integer(), Version :: non_neg_integer(),
                     Bytes :: binary()}.

%% ---------------------------------------------------------------------------
%% The app's calls
%% ---------------------------------------------------------------------------

-doc """
The session's start of its tree (docs/design-app-trees.md, "Serving: erx_svc"):
start_link/0 when the session's environment word serves names mf_serves's
member svc (the domain service's plan writes the member's name from its
template or its app's record), and `ignore` otherwise. kernel_safe_sup calls it
in every domain, so the tree's process runs, and is named the mint of `svc`,
before the domain's ready report and before the app's own applications start. A restart after the report finds the mint
reported and fails, so the supervisor gives up and the session ends, as a mint's
end ends its domain.
""".
-spec start_serving() -> {ok, pid()} | ignore | {error, term()}.
start_serving() ->
    Word = os:getenv(binary_to_list(?ERX_SERVES_KEY_BYTES)),
    case [Serves || {Name, Serves} <- ?ERX_MF_SERVES_MEMBERS, atom_to_list(Name) =:= Word] of
        [?ERX_MF_SERVES_SVC] -> start_link();
        _ -> ignore
    end.

-doc """
Starts the tree's process, linked to the caller, and names it the mint of the
`svc` service (erx_facet:provide/2), so the session's ready report provides it.
""".
-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    proc_lib:start_link(?MODULE, svc_init, [self()]).

-doc """
Sets `status` to Attributes, each `{Name, Value}` an identifier and its
value's bytes, in their order (erx_svc_status:render/1); `{error, badarg}`
leaves it as it was when a name is not an identifier or is repeated, or
the text would be longer than `svc_status_max`.
""".
-spec set_status([erx_svc_status:attribute()]) -> ok | {error, badarg}.
set_status(Attributes) ->
    case erx_svc_status:render(Attributes) of
        {ok, Text} when byte_size(Text) =< ?ERX_SVC_STATUS_MAX -> call({set, ?STATUS, Text});
        {ok, _TooLong} -> {error, badarg};
        {error, badarg} = Refused -> Refused
    end.

-doc """
Sets the file Name, one name of the file protocol other than `status` and
`ctl`, to Bytes, adding it to the tree the first time; `{error, badarg}` for
any other Name, or Bytes longer than `svc_status_max`.
""".
-spec set_file(binary(), iodata()) -> ok | {error, badarg}.
set_file(Name, Bytes) when Name =/= ?STATUS, Name =/= ?CTL ->
    Content = iolist_to_binary(Bytes),
    case is_binary(Name) andalso erx_9p_grammar:is_name(Name) andalso byte_size(Content) =< ?ERX_SVC_STATUS_MAX of
        true -> call({set, Name, Content});
        false -> {error, badarg}
    end;
set_file(_Name, _Bytes) ->
    {error, badarg}.

-doc """
Names Handler, a process of this session, as the taker of the tree's
commands, and adds `ctl` to the tree: each write to it reaches Handler as
`{erx_svc_ctl, From, Line}`, to be answered with reply/2. A later call names
another handler; commands already sent are answered by the one that took
them.
""".
-spec set_ctl(pid()) -> ok.
set_ctl(Handler) when is_pid(Handler), node(Handler) =:= node() ->
    call({ctl, Handler}).

-doc """
The handler's answer to the command From: `ok`, or `{error, Errno}` with an
errno of the file protocol (docs/design-files.md, "Errors"), which the write
fails with. `{error, eio}` says that the command's outcome is not known.
""".
-spec reply(from(), ok | {error, atom()}) -> ok.
reply({Svc, Tag}, Answer) when is_pid(Svc), is_reference(Tag) ->
    Svc ! {erx_svc_reply, Tag, Answer},
    ok.

%% A call of this session's tree process, which answers at once. A session whose
%% template or package does not declare `serves svc` runs none, and the call ends its
%% caller saying so.
call(Request) ->
    Svc = case whereis(?MODULE) of
              undefined -> exit({erx_svc, not_serving});
              Pid -> Pid
          end,
    Alias = erlang:monitor(process, Svc, [{alias, reply_demonitor}]),
    Svc ! {erx_svc_call, Alias, Request},
    receive
        {Alias, Reply} -> Reply;
        {'DOWN', Alias, process, Svc, Reason} -> exit({erx_svc, Reason})
    end.

%% ---------------------------------------------------------------------------
%% The decisions
%% ---------------------------------------------------------------------------

-doc """
The command line of one write of Bytes at Offset to `ctl`: `{ok, Line}`, Line
without its trailing newline, for a write at offset 0 of at most `svc_ctl_max`
bytes that holds no newline but a last one; `{error, einval}` for any other.
""".
-spec ctl_line(non_neg_integer(), binary()) -> {ok, binary()} | {error, einval}.
%% erx-seed: wifi-ctl-line-length
ctl_line(0, Bytes) when byte_size(Bytes) =< ?ERX_SVC_CTL_MAX ->
    Line = case Bytes of
               <<Text:(byte_size(Bytes) - 1)/binary, $\n>> -> Text;
               _ -> Bytes
           end,
    case binary:match(Line, <<"\n">>) of
        nomatch -> {ok, Line};
        _ -> {error, einval}
    end;
ctl_line(_Offset, _Bytes) ->
    {error, einval}.

-doc """
The answer of a ctl write of Count bytes at Offset that its handler answered
Answer: `ok` writes the bytes, an errno fails the write with it, and any other
answer fails it `eio`, its effect not known.
""".
-spec result(term(), non_neg_integer(), non_neg_integer()) ->
          {ok, non_neg_integer(), non_neg_integer()} | {error, atom()}.
result(ok, Count, Offset) -> {ok, Count, Offset};
result({error, Errno}, _Count, _Offset) when is_atom(Errno) -> {error, Errno};
result(_Answer, _Count, _Offset) -> {error, eio}.

%% ---------------------------------------------------------------------------
%% The process
%% ---------------------------------------------------------------------------

%% table: the tree's files. grants: the supervisor of its grants. next_path: the qid
%% path the next new file takes. handler: the ctl handler and its monitor, or none.
%% waits: the ctl writes held. sent: each command sent to a handler, by its tag.
-record(svc, {system :: pos_integer(),
              table :: atom(),
              grants :: pid(),
              next_path :: pos_integer(),
              handler = none :: none | {pid(), reference()},
              waits :: erx_fs_waits:waits(),
              sent = #{} :: #{reference() => sent()}}).
%% A command sent: its write's wait, count and offset, and the monitor of the handler
%% it went to, whose end fails it.
-record(sent, {wait :: erx_fs_waits:wait(),
               count :: non_neg_integer(),
               offset :: non_neg_integer(),
               monitor :: reference()}).
-type sent() :: #sent{}.

-doc false.
svc_init(Parent) ->
    Table = ets:new(?MODULE, [set, protected, named_table, {read_concurrency, true}]),
    true = ets:insert(Table, {?STATUS, ?STATUS_PATH, 0, <<>>}),
    {ok, Grants} = erx_fs_grants:start_link(?MODULE, #{table => Table, keeper => self()}),
    true = register(?MODULE, self()),
    ok = erx_facet:provide(?SERVICE, self()),
    proc_lib:init_ack(Parent, {ok, self()}),
    loop(#svc{system = erx_kernel_records:system_domain(), table = Table, grants = Grants,
              next_path = ?CTL_PATH + 1, waits = erx_fs_waits:new()}).

loop(Svc) ->
    receive
        Message -> loop(handle(Message, Svc))
    end.

handle({erx_svc_call, Alias, Request}, Svc) ->
    {Reply, Svc1} = apply_call(Request, Svc),
    Alias ! {Alias, Reply},
    Svc1;
handle(?ERX_FS_WAIT(_Wait, {ctl, _Line, _Count, _Offset}) = Held, #svc{waits = Waits} = Svc) ->
    command(Held, Svc#svc{waits = erx_fs_waits:hold(Held, Waits)});
handle({erx_svc_reply, Tag, Answer}, #svc{sent = Sent} = Svc) ->
    case maps:take(Tag, Sent) of
        {#sent{wait = Wait, count = Count, offset = Offset}, Sent1} ->
            answer(Wait, result(Answer, Count, Offset), Svc#svc{sent = Sent1});
        error ->
            Svc
    end;
handle({'DOWN', Monitor, process, _Pid, _Reason} = Down, #svc{handler = Handler, sent = Sent} = Svc) ->
    Lost = maps:filter(fun(_Tag, #sent{monitor = M}) -> M =:= Monitor end, Sent),
    Kept = maps:without(maps:keys(Lost), Sent),
    case is_map_key(Monitor, monitors(Svc)) of
        true ->
            Ended = Svc#svc{handler = ended(Handler, Monitor), sent = Kept},
            maps:fold(fun(_Tag, #sent{wait = Wait}, Acc) -> answer(Wait, {error, eio}, Acc) end, Ended, Lost);
        false ->
            waits_then_mint(Down, Svc)
    end;
handle(Message, Svc) ->
    waits_then_mint(Message, Svc).

%% The monitors of handlers: the current one's, and those of earlier ones that still
%% hold a command.
monitors(#svc{handler = Handler, sent = Sent}) ->
    maps:from_list([{Monitor, []} || {_, Monitor} <- [Handler]]
                   ++ [{Monitor, []} || #sent{monitor = Monitor} <- maps:values(Sent)]).

%% The handler after the end of the process Monitor watched.
ended({_Pid, Monitor}, Monitor) -> none;
ended(Handler, _Monitor) -> Handler.

%% A message of the waits set, or else a mint request, or else nothing. A grant's end
%% drops its writes, and with them the commands sent for them.
waits_then_mint(Message, #svc{waits = Waits, sent = Sent} = Svc) ->
    case erx_fs_waits:info(Message, Waits) of
        {flushed, Waits1} -> Svc#svc{waits = Waits1};
        %% The handler has the line: its answer settles the write.
        {begun, _Wait, _Request, Waits1} -> Svc#svc{waits = Waits1};
        {dropped, Waits1} ->
            {'DOWN', _, process, Grant, _} = Message,
            Svc#svc{waits = Waits1, sent = maps:filter(fun(_, #sent{wait = {G, _}}) -> G =/= Grant end, Sent)};
        unknown -> mint(Message, Svc)
    end.

apply_call({set, Name, Bytes}, #svc{table = Table, next_path = Next} = Svc) ->
    case ets:lookup(Table, Name) of
        [{Name, Path, Version, _}] ->
            true = ets:insert(Table, {Name, Path, (Version + 1) band 16#ffffffff, Bytes}),
            {ok, Svc};
        [] ->
            true = ets:insert(Table, {Name, Next, 0, Bytes}),
            {ok, Svc#svc{next_path = Next + 1}}
    end;
%% Naming the current handler again keeps it. An earlier handler keeps its monitor while
%% a command sent to it waits, so the command fails eio if it ends without answering;
%% one that holds none is released.
apply_call({ctl, Handler}, #svc{handler = {Handler, _}} = Svc) ->
    {ok, Svc};
apply_call({ctl, Handler}, #svc{table = Table, handler = Old} = Svc) ->
    _ = ets:insert_new(Table, {?CTL, ?CTL_PATH, 0, <<>>}),
    New = Svc#svc{handler = {Handler, erlang:monitor(process, Handler)}},
    _ = [erlang:demonitor(Monitor, [flush]) || {_, Monitor} <- [Old], not is_map_key(Monitor, monitors(New))],
    {ok, New}.

%% A held ctl write: sent to the handler, or eio when there is none.
command(?ERX_FS_WAIT(Wait, {ctl, Line, Count, Offset}), #svc{handler = {Handler, Monitor}, waits = Waits,
                                                             sent = Sent} = Svc) ->
    Tag = make_ref(),
    Handler ! {erx_svc_ctl, {self(), Tag}, Line},
    Command = #sent{wait = Wait, count = Count, offset = Offset, monitor = Monitor},
    Svc#svc{waits = erx_fs_waits:began(Wait, Waits), sent = Sent#{Tag => Command}};
command(?ERX_FS_WAIT(Wait, _), #svc{handler = none} = Svc) ->
    answer(Wait, {error, eio}, Svc).

answer(Wait, Result, #svc{waits = Waits} = Svc) ->
    Svc#svc{waits = erx_fs_waits:answer(Wait, Result, Waits)}.

mint(Message, #svc{system = System, grants = Grants} = Svc) ->
    case erx_fs_mint:mint_request(System, ?SERVICE, Message) of
        {grant, Tag, Grantee, Principal, Limits} ->
            _ = erx_facet:minted(Tag, erx_fs_mint:grant(Grants, System, Grantee, Principal, Limits, erx_dist)),
            Svc;
        unknown ->
            Svc
    end.

%% ---------------------------------------------------------------------------
%% The erx_fs callbacks, run in each grant
%% ---------------------------------------------------------------------------

-doc false.
init(#{table := _, keeper := _} = Fs) ->
    {ok, Fs}.

-doc false.
root(_Fs) ->
    {ok, ?TREE, root, {?ERX_P9_QTDIR, 0, ?ROOT_PATH}}.

-doc false.
walk(root, Name, #{table := Table}) ->
    case ets:lookup(Table, Name) of
        [Row] -> {ok, {file, Name}, qid(Row)};
        [] -> {error, enoent}
    end;
walk({file, _}, _Name, _Fs) ->
    {error, enotdir}.

-doc false.
getattr(root, _Fs) ->
    erx_fs_node:attr({?ERX_P9_QTDIR, 0, ?ROOT_PATH}, dir, 8#555);
getattr({file, Name}, Fs) ->
    {Name, _, _, Bytes} = Row = row(Name, Fs),
    {ok, Attr} = erx_fs_node:attr(qid(Row), file, mode(Name)),
    {ok, Attr#{size => byte_size(Bytes)}}.

mode(?CTL) -> 8#644;
mode(_Name) -> 8#444.

%% ctl opens for writing or reading, reading as empty; every other file for reading
%% only; the root, whose listing the open takes, for
%% reading only.
-doc false.
open(root, Flags, #{table := Table}) ->
    case Flags band ?ERX_P9_O_ACCMODE of
        ?O_RDONLY ->
            Rows = lists:keysort(1, ets:tab2list(Table)),
            {ok, erx_fs_node:listing([{qid(Row), ?ERX_P9_DT_REG, Name} || {Name, _, _, _} = Row <- Rows])};
        _ ->
            {error, eisdir}
    end;
open({file, ?CTL}, _Flags, _Fs) ->
    {ok, ctl};
open({file, Name}, Flags, _Fs) ->
    case Flags band ?ERX_P9_O_ACCMODE of
        ?O_RDONLY -> {ok, {file, Name}};
        _ -> {error, eacces}
    end.

%% A read takes the file as it is then. A handle holds the file's name alone, so a
%% grant's fids hold none of the bytes, which its heap reserve does not count
%% (erx_fs, largest_node/0); a read holds at most svc_status_max bytes at once.
-doc false.
read({file, Name}, Offset, Count, Fs) ->
    {Name, _, _, Bytes} = row(Name, Fs),
    Start = min(Offset, byte_size(Bytes)),
    {ok, binary:part(Bytes, Start, min(Count, byte_size(Bytes) - Start))};
read(ctl, _Offset, _Count, _Fs) ->
    {ok, <<>>};
read({entries, _}, _Offset, _Count, _Fs) ->
    {error, eisdir}.

%% A ctl write waits at the tree's process for its handler's answer.
-doc false.
write(ctl, Offset, Bytes, #{keeper := Keeper}) ->
    case ctl_line(Offset, Bytes) of
        {ok, Line} -> {wait, Keeper, {ctl, Line, byte_size(Bytes), Offset}};
        {error, einval} = Refused -> Refused
    end;
write(_Handle, _Offset, _Bytes, _Fs) ->
    {error, ebadf}.

%% A create of a file the tree holds opens it (erx_fs_node:open_by_create/4), so a
%% shell's `>` reaches ctl; the tree makes nothing.
-doc false.
make(root, Name, {file, _Mode, Flags}, #{table := Table} = Fs) ->
    case ets:lookup(Table, Name) of
        [Row] -> erx_fs_node:open_by_create({file, Name}, qid(Row), Flags,
                                            fun(F) -> open({file, Name}, F, Fs) end);
        [] -> {error, eacces}
    end;
make(_Dir, _Name, _What, _Fs) ->
    {error, eacces}.

-doc false.
unlink(_Dir, _Name, _Kind, _Fs) ->
    {error, eacces}.

-doc false.
rename(_Dir, _Name, _NewDir, _NewName, _Fs) ->
    {error, eacces}.

-doc false.
readdir(Handle, Offset, Max, _Fs) ->
    erx_fs_node:readdir(Handle, Offset, Max).

-doc false.
statfs(_Fs) ->
    erx_fs_node:statfs(?ERX_P9_MAGIC_RAMFS).

%% A node of this tree is a value that stays valid with no hold, so an open with no
%% access holds nothing (erx_fs's hold/2).
-doc false.
hold(_Node, _Fs) -> {ok, held}.

-doc false.
clunk(_Handle, _Fs) ->
    ok.

%% A file the tree holds: a walked node's row, which no change removes.
-spec row(binary(), map()) -> file_row().
row(Name, #{table := Table}) ->
    [Row] = ets:lookup(Table, Name),
    Row.

qid({_Name, Path, Version, _Bytes}) ->
    {0, Version, Path}.
