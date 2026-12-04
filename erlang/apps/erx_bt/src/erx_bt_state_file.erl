%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bt_state_file).
-moduledoc """
The development builds' store behind the store's seam (docs/design-bluetooth.md, "Bonds
and the store"): files in the Bluetooth domain's directory on the data partition, one
per generation. The
directory is the root of the domain's `bt_state` grant, which the storage domain makes at
the data volume's `bt/` and grants to the Bluetooth domain alone, and which the domain
mounts at `/data/bt` (erx_ns:place/1); `backend/1` is the store's seam over it.

**A file per generation.** A put naming generation `N`, the one the store read or last
confirmed, writes `bonds.M.new` for `M`, one above `N`, created exclusively, synced, and
renamed to `bonds.M`, as the SSH domain keeps its host key before the vault
(docs/design-ssh.md, "Host keys"); once `bonds.M` is in place it syncs the directory,
and only then deletes every name of a lower generation. `get/1` answers the newest file,
`bonds.N` of the highest `N`, and the highest generation any name carries, `.new`
included. So at most one live put of each generation gets past its create: a second
finds the first's `.new` name and answers `stale`. A put cut off after its create leaves
a name every later listing counts, so the next put names the generation above it and
the late one lands below it, never read; since a put renames only after its `.new` name
has answered, every name a put may still rename into place is counted by every listing
made after the put's process has ended.

The generation is a reservation, not the name of a blob: the exclusive create refuses
only a put that races another for one name, never one whose create comes after that
name was renamed away, so it is no comparison with the kept blob. That a late put never
replaces a newer one rests also on the store's backend call sending at most one more
request once the store has killed it (docs/design-bluetooth.md, "Bonds and the store");
the vault's state slot rests on neither.

The answers are the seam's:

- `get/1`: `{ok, Generation, Blob}`, at most one octet past `bt_state_max` read, so an
  oversized file reaches `erx_bt_state` as a blob it refuses; `{ok, Generation, none}`
  when the directory lists and holds no `bonds.N`; `{error, unavailable}` when the
  directory cannot be listed, so a grant not mounted is never read as a store without
  bonds; `{error, unavailable, Generation}` when the newest file cannot be opened or
  read, so an I/O error is never a blob that does not decode, and `forget all` still
  learns the generation to put above;
- `put/3`: `{ok, M}` once `bonds.M` is in place and the directory synced; `{error,
  stale}` when `bonds.M.new` exists, another put's, which it leaves alone; `{error,
  unavailable}` when any other step fails, its own `.new` file then deleted, and for an
  `M` whose name `generation/1` would not read back, before anything is written or
  deleted: a planted name of the highest generation stops the store's puts, and no put
  answers ok with a file the next listing does not read.

A name that is not `bonds.N` or `bonds.N.new`, with `N` a positive decimal of at most 18
digits without a leading zero, is not the store's and is left alone (`generation/1`). A put
goes through `erx_private_file`, which narrows the directory to 0700 and the file to 0600
before any byte is written, where the file system keeps modes, and never makes the
directory: a put into one that is not there fails.
""".

-include("generated/erx_abi.hrl").

%% What a put adds to `bonds.N` for the file it writes first.
-define(NEW_SUFFIX, ".new").

-export([backend/1, get/1, put/3, generation/1]).
-export_type([generation/0]).

-doc "A put's generation; `0` is the store before its first put.".
-type generation() :: non_neg_integer().

-doc "The store's seam (erx_bt_store:backend/0) over the files in `Dir`.".
-spec backend(file:name_all()) -> erx_bt_store:backend().
backend(Dir) ->
    #{get => fun() -> ?MODULE:get(Dir) end,
      put => fun(Generation, Blob) -> ?MODULE:put(Dir, Generation, Blob) end}.

-doc "The newest blob kept in `Dir` and the highest generation named there.".
-spec get(file:name_all()) ->
          {ok, generation(), binary() | none} | {error, unavailable} | {error, unavailable, generation()}.
get(Dir) ->
    case file:list_dir(Dir) of
        {ok, Names} ->
            Named = [Generation || Name <- Names, {_, _} = Generation <- [generation(Name)]],
            Highest = lists:max([0 | [N || {_, N} <- Named]]),
            case [N || {state, N} <- Named] of
                [] -> {ok, Highest, none};
                Kept -> newest(filename:join(Dir, name(lists:max(Kept))), Highest)
            end;
        {error, _} ->
            {error, unavailable}
    end.

%% The newest file's bytes, an empty file's included, which the store decodes: only
%% bytes are a blob it may refuse as corrupt and leave for `forget all`. A file that
%% cannot be opened or read is unavailable, since an I/O error says nothing of what the
%% medium holds, and the store reads again; the answer still carries the generation the
%% listing names, so `forget all` can put above a file that never reads.
newest(Path, Highest) ->
    maybe
        {ok, Device} ?= file:open(Path, [read, binary]),
        Read = file:read(Device, ?ERX_BT_STATE_MAX + 1),
        _ = file:close(Device),
        {ok, Blob} ?= case Read of
                          eof -> {ok, <<>>};
                          _ -> Read
                      end,
        {ok, Highest, Blob}
    else
        {error, _} -> {error, unavailable, Highest}
    end.

-doc """
Keeps `Blob` in `Dir` as the generation one above `Generation`, the one the store built
it from, above every lower one, and answers that generation.
""".
-spec put(file:name_all(), generation(), binary()) -> {ok, pos_integer()} | {error, stale | unavailable}.
put(Dir, Generation, Blob) ->
    Next = Generation + 1,
    case generation(name(Next)) of
        {state, Next} -> put_named(Dir, Next, Blob);
        _Unread -> {error, unavailable}
    end.

%% The exclusive create of the `.new` name is the one step that answers `eexist`, so the
%% one that answers `stale`; erx_private_file deletes only a `.new` file its own create
%% made, so another put's name is never touched.
put_named(Dir, Next, Blob) ->
    maybe
        ok ?= erx_private_file:install(filename:join(Dir, name(Next)), ?NEW_SUFFIX, Blob),
        delete_below(Dir, Next),
        {ok, Next}
    else
        {error, eexist} -> {error, stale};
        {error, _} -> {error, unavailable}
    end.

%% Only once a higher `bonds.N` is in place and synced; a name that will not go stays, harmless, as
%% it is below the newest.
delete_below(Dir, Generation) ->
    Names = case file:list_dir(Dir) of
                {ok, Listed} -> Listed;
                {error, _} -> []
            end,
    Lower = [Name || Name <- Names, {_, N} <- [generation(Name)], N < Generation],
    lists:foreach(fun(Name) -> file:delete(filename:join(Dir, Name)) end, Lower).

-doc """
The generation a directory entry's name carries, `{state, N}` for `bonds.N` and `{new,
N}` for `bonds.N.new`, or `other`. The name is untrusted, as anything read from a
medium is: only a positive decimal of at most 18 digits without a leading zero is a
generation, so each generation has one name, and `put/3` refuses a generation past the
highest a name carries instead of writing a name this reads as `other`.
""".
-spec generation(term()) -> {state | new, pos_integer()} | other.
generation("bonds." ++ Rest) ->
    case lists:splitwith(fun(C) -> is_integer(C) andalso C >= $0 andalso C =< $9 end, Rest) of
        %% erx-seed: bt-state-a-file-name-with-a-leading-zero-read-as-a
        {[First | _] = Digits, Suffix} when First =/= $0, length(Digits) =< 18 -> suffix(Suffix, list_to_integer(Digits));
        _ -> other
    end;
generation(_Name) ->
    other.

suffix("", N) -> {state, N};
suffix(?NEW_SUFFIX, N) -> {new, N};
suffix(_Suffix, _N) -> other.

name(N) -> "bonds." ++ integer_to_list(N).
