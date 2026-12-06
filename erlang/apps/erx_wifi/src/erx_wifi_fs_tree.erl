%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_fs_tree).
-moduledoc """
The WiFi domain's `wifi` tree (docs/design-wifi.md, "Control and inspection"): the `erx_fs`
callback module whose grant's argument is the file service, `erx_wifi_fs`, which keeps the
tree's waiting writes. The tree holds one file, `ctl`, which opens for writing only; an
open for reading is refused with `eacces`. A write is one command, which
`erx_wifi_fs:parse/2` reads: a refused line fails the write at once, without reaching the
station, and a command waits at the file service for the station's answer. A write at
any offset but 0 is refused, as every service tree's `ctl` refuses it (erx_svc).

Opens by create, which a client's `[write]` open sends with `O_TRUNC`, open `ctl` and ignore
`O_TRUNC`; the tree makes nothing.
""".
-behaviour(erx_fs).

-include("generated/erx_abi.hrl").

-export([tree_name/0]).
-export([init/1, root/1, walk/3, getattr/2, open/3, read/4, write/4, make/4, readdir/4,
         statfs/1, hold/2, clunk/2]).

-type node_() :: root | ctl.

-define(TREE, <<"wifi">>).

-doc "The name of the tree, which its root names, so its mint knows it before the file service starts.".
-spec tree_name() -> binary().
tree_name() -> ?TREE.

-doc false.
init(Fs) when is_pid(Fs) ->
    {ok, Fs}.

-doc false.
root(_Fs) ->
    {ok, ?TREE, root, qid(root)}.

-doc false.
walk(root, <<"ctl">>, _Fs) -> {ok, ctl, qid(ctl)};
walk(root, _Name, _Fs) -> {error, enoent};
walk(ctl, _Name, _Fs) -> {error, enotdir}.

-doc false.
getattr(root, _Fs) -> erx_fs_node:attr(qid(root), dir, 8#555);
getattr(ctl, _Fs) -> erx_fs_node:attr(qid(ctl), file, 8#200).

-doc false.
open(root, Flags, _Fs) ->
    case Flags band ?ERX_P9_O_ACCMODE of
        0 -> {ok, erx_fs_node:listing([{qid(ctl), ?ERX_P9_DT_REG, <<"ctl">>}])};
        _ -> {error, eisdir}
    end;
open(ctl, Flags, _Fs) ->
    case Flags band ?ERX_P9_O_ACCMODE of
        ?ERX_P9_O_WRONLY -> {ok, ctl};
        _ -> {error, eacces}
    end.

-doc false.
read(ctl, _Offset, _Count, _Fs) -> {error, eacces};
read({entries, _}, _Offset, _Count, _Fs) -> {error, eisdir}.

-doc false.
write(ctl, Offset, Bytes, Fs) ->
    case erx_wifi_fs:parse(Offset, Bytes) of
        {ok, Command} -> {wait, Fs, {ctl, Command, byte_size(Bytes), Offset}};
        {error, _} = Refused -> Refused
    end;
write(_Handle, _Offset, _Bytes, _Fs) ->
    {error, ebadf}.

%% A create of ctl opens it (erx_fs_node:open_by_create/4).
-doc false.
make(root, <<"ctl">>, {file, _Mode, Flags}, Fs) ->
    erx_fs_node:open_by_create(ctl, qid(ctl), Flags, fun(F) -> open(ctl, F, Fs) end);
make(_Dir, _Name, _What, _Fs) ->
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

%% A node's qid is fixed, the same in every grant; the root's path is 0, ctl's 1.
-spec qid(node_()) -> erx_fs:qid().
qid(root) -> {?ERX_P9_QTDIR, 0, 0};
qid(ctl) -> {0, 0, 1}.
