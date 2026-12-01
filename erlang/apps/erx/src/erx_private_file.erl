%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_private_file).
-moduledoc """
The one way a private file reaches a medium: a host key, a bonding store, a copy of a
user's keys. The bytes are written whole and synced under a name of their own beside the
file, renamed over it, and the directory is synced, so a stop at any step leaves the
file as it was or the new one whole, never part of one, and a power cut after
`install/4` answers `ok` never loses the rename.

- The directory is 0700, narrowed when it was wider, and the file is 0600 before its
  first byte is written, so no byte of a private file is ever readable by another user.
  A file server that keeps no modes, and answers `enotsup` to a change of them, has none
  to narrow.
- The temporary file is created, never opened where a name is already, so a link
  planted under the name is never followed, and an `eexist` answer leaves the planted
  file as it is. A file this call created and could not install is deleted.
- A stop between the sync and the rename leaves a private file under the temporary
  name. `temporary/1` makes names of one pattern and `stale_removed/2` removes the
  names of that pattern, and no others, for a caller that has no use for them.

A caller that names its own temporary files passes the name to `install/4`; its names are
its own to clean up.
""".

-export([install/4, made_dir/1, synced_dir/1, temporary/1, stale_removed/2]).

%% What temporary/1 adds to a file's name, before a number of its own.
-define(NEW_SUFFIX, ".new.").

-doc """
Writes `Bytes` to `Temporary`, a name in `Dir`, and renames it to `Path`, in `Dir`, which
is narrowed to 0700 and must exist (`made_dir/1` makes it). The directory is synced after
the rename. The first failure is the answer, and a temporary file this call made is
deleted.
""".
-spec install(file:name_all(), file:name_all(), file:name_all(), iodata()) -> ok | {error, term()}.
install(Dir, Temporary, Path, Bytes) ->
    maybe
        ok ?= narrowed(Dir),
        {ok, Device} ?= file:open(Temporary, [write, exclusive, binary]),
        case renamed(Device, Temporary, Path, Bytes) of
            ok ->
                synced_dir(Dir);
            {error, _} = Error ->
                _ = file:delete(Temporary),
                Error
        end
    end.

-doc "`Dir`, made when it is missing; `install/4` narrows it.".
-spec made_dir(file:name_all()) -> ok | {error, term()}.
made_dir(Dir) ->
    case file:make_dir(Dir) of
        {error, eexist} -> ok;
        Result -> Result
    end.

-doc """
`Dir`'s entries made durable, through an open of the directory itself, as fsync(2) of a
directory keeps its entries.
""".
-spec synced_dir(file:name_all()) -> ok | {error, term()}.
synced_dir(Dir) ->
    maybe
        {ok, Device} ?= file:open(Dir, [read, directory]),
        Synced = file:sync(Device),
        Closed = file:close(Device),
        ok ?= Synced,
        Closed
    end.

-doc "A temporary name for `Path` that no other call of this function makes.".
-spec temporary(file:name_all()) -> file:filename().
temporary(Path) ->
    unicode:characters_to_list([Path, ?NEW_SUFFIX, integer_to_list(erlang:unique_integer([positive]))]).

-doc """
Removes from `Dir` each file under a name `temporary/1` makes for `Name`, `Name`,
".new." and a number, and no other file. A `Dir` that cannot be listed, or a file that
cannot be removed, is left as it is.
""".
-spec stale_removed(file:name_all(), string()) -> ok.
stale_removed(Dir, Name) ->
    Names = case file:list_dir(Dir) of
                {ok, Listed} -> Listed;
                {error, _} -> []
            end,
    lists:foreach(fun(Stale) -> _ = file:delete(filename:join(Dir, Stale)) end,
                  [Listed || Listed <- Names, is_temporary(Name, Listed)]).

is_temporary(Name, Listed) ->
    case string:prefix(Listed, [Name, ?NEW_SUFFIX]) of
        nomatch -> false;
        Number -> Number =/= "" andalso lists:all(fun(Digit) -> Digit >= $0 andalso Digit =< $9 end, Number)
    end.

narrowed(Dir) ->
    kept_modes(file:change_mode(Dir, 8#700)).

%% The file is closed whatever happens, and the first error is the answer.
renamed(Device, Temporary, Path, Bytes) ->
    Written = maybe
                  ok ?= kept_modes(file:change_mode(Temporary, 8#600)),
                  ok ?= file:write(Device, Bytes),
                  file:sync(Device)
              end,
    Closed = file:close(Device),
    maybe
        ok ?= Written,
        ok ?= Closed,
        file:rename(Temporary, Path)
    end.

%% A file server that keeps no modes may refuse a change of them with enotsup;
%% its files have no modes to narrow.
kept_modes(ok) -> ok;
kept_modes({error, enotsup}) -> ok;
kept_modes({error, _} = Error) -> Error.
