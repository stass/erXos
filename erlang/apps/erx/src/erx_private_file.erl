%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_private_file).
-moduledoc """
The one way a private file reaches a medium: a host key, a bonding store, a copy of a
user's keys. The bytes are written whole and synced under a name of their own beside the
file, renamed over it, and the directory is synced, so a stop at any step leaves the
file as it was or the new one whole, never part of one, and a power cut after
`install/3` answers `ok` never loses the rename.

- The directory is 0700, narrowed when it was wider, and the file is 0600 before its
  first byte is written, so no byte of a private file is ever readable by another user.
  A file server that keeps no modes, and answers `enotsup` to a change of them, has none
  to narrow.
- The temporary file is created, never opened where a name is already, so a link
  planted under the name is never followed, and an `eexist` answer leaves the planted
  file as it is. A file this call created and could not install is deleted.
- A stop between the sync and the rename leaves a private file under the temporary
  name. `suffix/0` makes suffixes of one pattern and `stale_removed/2` removes the
  names of that pattern, and no others, for a caller that has no use for them.
- A file call that fails is logged with its name and the path it named, so a failed
  install says which of its steps answered.

The temporary file is named by the caller's suffix, added to the file's own path, so it is always in the
file's directory, which is the one narrowed and synced. A caller that names its own suffix
cleans up its own names.
""".

-export([install/3, made_dir/1, synced_dir/1, suffix/0, stale_removed/2]).

%% What suffix/0 starts with, before a number of its own.
-define(NEW_SUFFIX, ".new.").

-doc """
Writes `Bytes` to `Path` followed by `Suffix`, and renames it to `Path`. `Path` is a
string or a binary, as `erx_ns:place/1` answers a grant's place. The directory of `Path`,
which must exist (`made_dir/1` makes it), is narrowed to 0700 and synced after the
rename. The first failure is the answer, and a temporary file this call made is deleted.
A failure of that directory sync, after the rename, is `{error, {unsynced, Reason}}`:
the new file is in place, but whether a power cut keeps it is unknown, so a caller
that keeps the file's contents in memory takes the new ones.
""".
-spec install(file:filename_all(), string(), iodata()) -> ok | {error, term()}.
install(Path, Suffix, Bytes) ->
    Dir = filename:dirname(Path),
    Temporary = suffixed(Path, Suffix),
    maybe
        ok ?= narrowed(Dir),
        {ok, Device} ?= called(open, Temporary, file:open(Temporary, [write, exclusive, binary])),
        case written_and_renamed(Device, Temporary, Path, Bytes) of
            ok ->
                unsynced(synced_dir(Dir));
            {error, _} = Error ->
                _ = file:delete(Temporary),
                Error
        end
    end.

-doc "`Dir`, made when it is missing; `install/3` narrows it.".
-spec made_dir(file:name_all()) -> ok | {error, term()}.
made_dir(Dir) ->
    case file:make_dir(Dir) of
        {error, eexist} -> ok;
        Result -> called(make_dir, Dir, Result)
    end.

-doc """
`Dir`'s entries made durable, through an open of the directory itself, as fsync(2) of a
directory keeps its entries.
""".
-spec synced_dir(file:name_all()) -> ok | {error, term()}.
synced_dir(Dir) ->
    maybe
        {ok, Device} ?= called(open, Dir, file:open(Dir, [read, directory])),
        Synced = called(sync, Dir, file:sync(Device)),
        Closed = called(close, Dir, file:close(Device)),
        ok ?= Synced,
        Closed
    end.

-doc "A suffix for a temporary file that no other call of this function makes.".
-spec suffix() -> string().
suffix() ->
    ?NEW_SUFFIX ++ integer_to_list(erlang:unique_integer([positive])).

-doc """
Removes from `Dir` each file under a name `suffix/0` makes for `Name`, `Name`,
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

%% The temporary name, of the path's own type: a binary path is the file name's bytes,
%% to which the suffix's are added in the native name encoding, as filename:join/2 adds
%% a string to a binary.
suffixed(Path, Suffix) when is_binary(Path) ->
    <<Path/binary, (unicode:characters_to_binary(Suffix, unicode, file:native_name_encoding()))/binary>>;
suffixed(Path, Suffix) ->
    Path ++ Suffix.

unsynced(ok) -> ok;
unsynced({error, Reason}) -> {error, {unsynced, Reason}}.

narrowed(Dir) ->
    owner_only(Dir, 8#700).

%% Name changed to Mode, where the file server keeps modes.
owner_only(Name, Mode) ->
    called(change_mode, Name, kept_modes(file:change_mode(Name, Mode))).

%% The file is closed whatever happens, and the first error is the answer.
written_and_renamed(Device, Temporary, Path, Bytes) ->
    Written = maybe
                  ok ?= owner_only(Temporary, 8#600),
                  ok ?= called(write, Temporary, file:write(Device, Bytes)),
                  called(sync, Temporary, file:sync(Device))
              end,
    Closed = called(close, Temporary, file:close(Device)),
    maybe
        ok ?= Written,
        ok ?= Closed,
        called(rename, Temporary, file:rename(Temporary, Path))
    end.

%% Result, the answer of the file call Call on Name, logged when it is a failure, so
%% that a failed install names the call that answered it: every caller reduces the
%% answer to its own reason, which says nothing of the step.
called(Call, Name, {error, Reason} = Failed) ->
    logger:notice("erx_private_file: ~s of ~ts answered ~0p", [Call, Name, Reason]),
    Failed;
called(_Call, _Name, Result) ->
    Result.

%% A file server that keeps no modes may refuse a change of them with enotsup;
%% its files have no modes to narrow.
kept_modes(ok) -> ok;
kept_modes({error, enotsup}) -> ok;
kept_modes({error, _} = Error) -> Error.
