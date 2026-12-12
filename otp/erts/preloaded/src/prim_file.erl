%% Modified by erXos: a path on the release reaches the NIF as its names, a path on an
%% EROFS image the EROFS reader, a path on a file server's grant erx_file_remote, and a
%% path on the session's /tmp the runtime's file core, through erx_core_file.
%%
%% %CopyrightBegin%
%%
%% SPDX-License-Identifier: Apache-2.0
%%
%% Copyright Ericsson AB 2000-2025. All Rights Reserved.
%%
%% Licensed under the Apache License, Version 2.0 (the "License");
%% you may not use this file except in compliance with the License.
%% You may obtain a copy of the License at
%%
%%     http://www.apache.org/licenses/LICENSE-2.0
%%
%% Unless required by applicable law or agreed to in writing, software
%% distributed under the License is distributed on an "AS IS" BASIS,
%% WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
%% See the License for the specific language governing permissions and
%% limitations under the License.
%%
%% %CopyrightEnd%
%%
-module(prim_file).
-moduledoc false.

-export([on_load/0]).

-export([open/2, close/1,
         sync/1, datasync/1, truncate/1, advise/4, allocate/3,
         read_line/1, read/2, write/2, position/2,
         pread/2, pread/3, pwrite/2, pwrite/3]).

%% OTP internal.

-export([file_desc_to_ref/2]).

-export([ipread_s32bu_p32bu/3, sendfile/8, internal_get_nif_resource/1,
         altname/1, get_handle/1]).

-export([read_file/1, write_file/2]).

%% erXos: the namespace's table, for erx_ns, the entries of a release or image directory an open holds, for a
%% program's listing, and the walk of each provider, erx_path's walk callback, and the
%% attributes of the file a walk found, for the resolve of a program's image
%% (erx_prog_handler_core:resolve_image/3).
-export([erx_table/0, erx_mounts/0, erx_tmp_limit/0, erx_open_at/5, erx_open_at/6, erx_dirents/1, erx_call_at/3, erx_core_call_at/3,
         erx_open_call/2, erx_walk/2, erx_walked_info/2]).

-export([read_link/1, read_link_all/1,
         read_link_info/1, read_link_info/2,
         read_file_info/1, read_file_info/2,
         read_handle_info/1, read_handle_info/2,
         write_file_info/2, write_file_info/3]).

-export([list_dir/1, list_dir_all/1]).

-export([get_cwd/0, get_cwd/1, set_cwd/1,
         delete/1, rename/2,
         make_dir/1, del_dir/1,
         make_link/2, make_symlink/2]).

-define(MIN_READLINE_SIZE, 256).
%% erXos: FreeBSD's FOLLOW and WILLBEDIR for erx_path (design-files.md, Resolving a path).
-define(ERX_FOLLOW, #{follow => true, willbedir => false}).
-define(ERX_NOFOLLOW, #{follow => false, willbedir => false}).
-define(LARGEFILESIZE, (1 bsl 63)).
%% access(2)'s mode bits, the same on FreeBSD and in musl: R_OK, W_OK and X_OK.
-define(ERX_R_OK, 4).
-define(ERX_W_OK, 2).
-define(ERX_X_OK, 1).

%% erXos: open/2 answers for a file of a server (erx_file_remote) or of a mounted
%% image (erx_erofs_file) with a descriptor naming that module. Each operation on an
%% open file forwards such a descriptor to its module, as file does, so prim_file
%% takes every descriptor its own open returns.
-define(ERX_FILE(Module), (Module =:= erx_file_remote orelse Module =:= erx_erofs_file orelse Module =:= erx_core_file)).

-export([copy/3, start/0]).

-include("file_int.hrl").
-include("generated/erx_abi.hrl").

-type prim_file_ref() :: term().

%%% BIFs

-export([internal_name2native/1,
         internal_native2name/1,
         internal_normalize_utf8/1,
         is_translatable/1]).

-nifs([open_nif/2, close_nif/1, read_nif/2, write_nif/2, pread_nif/3,
       pwrite_nif/3, seek_nif/3, sync_nif/2, truncate_nif/1, allocate_nif/3,
       advise_nif/4, read_handle_info_nif/1,
       make_hard_link_nif/2, make_soft_link_nif/2, rename_nif/2,
       read_info_nif/2, set_permissions_nif/2, set_owner_nif/3, set_time_nif/4,
       read_link_nif/1, list_dir_nif/1, make_dir_nif/1, del_file_nif/1,
       del_dir_nif/1, get_device_cwd_nif/1, get_cwd_nif/0,
       ipread_s32bu_p32bu_nif/3, read_file_nif/1,
       get_handle_nif/1, delayed_close_nif/1, altname_nif/1,
       file_desc_to_ref_nif/1,
       release_walk_nif/1, erx_tmp_limit_nif/0, erx_set_cwd_nif/1]).

-type prim_file_name() :: string() | unicode:unicode_binary().
-type prim_file_name_error() :: 'error' | 'ignore' | 'warning'.

-spec internal_name2native(prim_file_name()) -> binary().

internal_name2native(_) ->
    erlang:nif_error(undefined).

-spec internal_native2name(binary()) ->
        prim_file_name() | {'error',prim_file_name_error()}.

internal_native2name(_) ->
    erlang:nif_error(undefined).

-spec internal_normalize_utf8(unicode:unicode_binary()) -> string().

internal_normalize_utf8(_) ->
    erlang:nif_error(undefined).

-spec is_translatable(prim_file_name()) -> boolean().

is_translatable(_) ->
    erlang:nif_error(undefined).

%% This is a janitor process used to close files whose controlling process has
%% died. The emulator will be torn down if this is killed.
start() ->
    helper_loop().

helper_loop() ->
    receive
        {close, FRef} when is_reference(FRef) -> delayed_close_nif(FRef);
        _ -> ok
    end,
    helper_loop().

on_load() ->
    %% This is spawned as a system process to prevent init:restart/0 from
    %% killing it.
    Pid = erts_internal:spawn_system_process(?MODULE, start, []),
    ok = erlang:load_nif(atom_to_list(?MODULE), Pid).

%% Returns {error, Reason} | {ok, BytesCopied}
copy(#file_descriptor{module = ?MODULE} = Source,
     #file_descriptor{module = ?MODULE} = Dest,
     Length)
  when is_integer(Length), Length >= 0;
       is_atom(Length) ->
    %% XXX Should be moved down to the driver for optimization.
    file:copy_opened(Source, Dest, Length).

open(Name, Modes) ->
    %% The try/catch pattern seen here is used throughout the file to adhere to
    %% the public file interface, which has leaked through for ages because of
    %% "raw files."
    try
        Encoded = encode_path(Name),
        Ops = #{release => fun(Names) -> opened(open_nif(Names, Modes), Modes) end,
                remote => fun(Grant, Where) -> erx_file_remote:open(Grant, Where, Modes) end,
                core => fun(Where) -> erx_core_file:open(Where, Modes) end,
                image => fun(Fs, Names) -> erx_erofs_file:open(Fs, Names, Modes) end,
                image_exists => erx_open_exists(Modes),
                top => erx_open_top(Modes)},
        case {erx_has(write, Modes) orelse erx_has(append, Modes), erx_has(exclusive, Modes)} of
            {_, true} -> erx_do(Encoded, create, ?ERX_NOFOLLOW, Ops);
            {true, false} -> erx_do(Encoded, create, ?ERX_FOLLOW, Ops);
            {false, false} -> erx_do(Encoded, lookup, ?ERX_FOLLOW, Ops)
        end
    catch
        error:badarg -> {error, badarg}
    end.

opened({ok, Ref}, Modes) -> {ok, make_fd(Modes, Ref)};
opened({error, Reason}, _Modes) -> {error, Reason}.

%% erXos: an open that creates, at a top, an existing directory (design-files.md, Errors,
%% step 3): einval for [directory], which is never opened to write, else eexist when
%% exclusive and eisdir otherwise, as vn_open_cred answers.
erx_open_top(Modes) ->
    case {erx_has(directory, Modes), erx_has(exclusive, Modes)} of
        {true, _} -> {error, einval};
        {false, true} -> {error, eexist};
        {false, false} -> {error, eisdir}
    end.

%% Whether the mode list holds Mode, reading only its proper part, as the NIF reads it.
erx_has(Mode, [Mode | _]) -> true;
erx_has(Mode, [_ | Modes]) -> erx_has(Mode, Modes);
erx_has(_, _) -> false.

file_desc_to_ref(FileDescriptorId, Modes) ->
    try file_desc_to_ref_nif(FileDescriptorId) of
        {ok, Ref} -> {ok, make_fd(Modes, Ref)};
        {error, Reason} -> {error, Reason}
    catch
        error:badarg -> {error, badarg}
    end.

make_fd(Modes, FRef) ->
    #file_descriptor{module = ?MODULE, data = build_fd_data(Modes, FRef) }.

close(#file_descriptor{module = Module} = Fd) when ?ERX_FILE(Module) ->
    Module:close(Fd);
close(Fd) ->
    try
        #{ handle := FRef } = get_fd_data(Fd),
        close_nif(FRef)
    catch
        error:badarg -> {error, badarg}
    end.

read(#file_descriptor{module = Module} = Fd, Size) when ?ERX_FILE(Module) ->
    Module:read(Fd, Size);
read(Fd, Size) ->
    try
        #{ handle := FRef,
           r_ahead_size := RASz,
           r_buffer := RBuf } = get_fd_data_for_read(Fd),
        read_1(FRef, RBuf, prim_buffer:size(RBuf), RASz, Size)
    catch
        throw:Err -> Err;
        error:badarg -> {error, badarg}
    end.

-spec read_1(FRef, RBuf, RBufSz, RASz, RSz) -> Result when
      FRef :: prim_file_ref(),
      RBuf :: term(),
      RBufSz :: non_neg_integer(),
      RASz :: non_neg_integer(),
      RSz :: non_neg_integer(),
      Result :: eof | {ok, binary()} | {error, Reason :: atom()}.
read_1(_FRef, RBuf, RBufSz, _RASz, RSz) when RBufSz >= RSz ->
    {ok, prim_buffer:read(RBuf, RSz)};
read_1(FRef, RBuf, RBufSz, RASz, RSz) when RBufSz > 0 ->
    Buffered = prim_buffer:read(RBuf, RBufSz),
    case read_1(FRef, RBuf, 0, RASz, RSz - RBufSz) of
        {ok, Data} ->
            {ok, <<Buffered/binary, Data/binary>>};
        eof ->
            {ok, Buffered};
        {error, Reason} ->
            {error, Reason}
    end;
read_1(FRef, RBuf, RBufSz, RASz, RSz) when RBufSz =:= 0 ->
    case read_nif(FRef, RASz + RSz) of
        {ok, Data} when byte_size(Data) > RSz ->
            {First, Rest} = split_binary(Data, RSz),
            prim_buffer:write(RBuf, [Rest]),
            {ok, First};
        {ok, Data} when byte_size(Data) =< RSz ->
            {ok, Data};
        eof ->
            eof;
        {error, Reason} ->
            {error, Reason}
    end.

read_line(#file_descriptor{module = Module} = Fd) when ?ERX_FILE(Module) ->
    Module:read_line(Fd);
read_line(Fd) ->
    try
        #{ handle := FRef,
           r_ahead_size := RASz,
           r_buffer := RBuf } = get_fd_data_for_read(Fd),
        SearchResult = prim_buffer:find_byte_index(RBuf, $\n),
        LineSize = max(?MIN_READLINE_SIZE, RASz),
        read_line_1(FRef, RBuf, SearchResult, LineSize)
    catch
        throw:Err -> Err;
        error:badarg -> {error, badarg}
    end.

-spec read_line_1(FRef, RBuf, SearchResult, LineSize) -> Result when
      FRef :: prim_file_ref(),
      RBuf :: term(),
      SearchResult :: not_found | {ok, non_neg_integer()},
      LineSize :: non_neg_integer(),
      Result :: eof | {ok, binary()} | {error, Reason :: atom()}.
read_line_1(FRef, RBuf, not_found, LineSize) ->
    case read_nif(FRef, LineSize) of
        {ok, Data} ->
            prim_buffer:write(RBuf, [Data]),
            SearchResult = prim_buffer:find_byte_index(RBuf, $\n),
            read_line_1(FRef, RBuf, SearchResult, LineSize);
        eof ->
            case prim_buffer:size(RBuf) of
                Size when Size > 0 -> {ok, prim_buffer:read(RBuf, Size)};
                Size when Size =:= 0 -> eof
            end;
        {error, Reason} ->
            {error, Reason}
    end;
read_line_1(_FRef, RBuf, {ok, LFIndex}, _LineSize) ->
    %% Translate CRLF into just LF, completely ignoring which encoding is used.
    CRIndex = (LFIndex - 1),
    case prim_buffer:read(RBuf, LFIndex + 1) of
        <<Line:CRIndex/binary, "\r\n">> -> {ok, <<Line/binary, "\n">>};
        Line -> {ok, Line}
    end.

write(#file_descriptor{module = Module} = Fd, IOData) when ?ERX_FILE(Module) ->
    Module:write(Fd, IOData);
write(Fd, IOData) ->
    try
        #{ handle := FRef } = get_fd_data(Fd),
        reset_write_position(Fd),
        write_1(FRef, erlang:iolist_to_iovec(IOData))
    catch
        error:badarg -> {error, badarg}
    end.
write_1(FRef, IOVec) ->
    case write_nif(FRef, IOVec) of
        {continue, Remainder} ->
            write_1(FRef, Remainder);
        ok ->
            ok;
        {error, Reason} ->
            {error, Reason}
    end.

truncate(#file_descriptor{module = Module} = Fd) when ?ERX_FILE(Module) ->
    Module:truncate(Fd);
truncate(Fd) ->
    try
        #{ handle := FRef } = get_fd_data(Fd),
        reset_write_position(Fd),
        truncate_nif(FRef)
    catch
        error:badarg -> {error, badarg}
    end.

advise(#file_descriptor{module = Module} = Fd, Offset, Length, Advise) when ?ERX_FILE(Module) ->
    Module:advise(Fd, Offset, Length, Advise);
advise(Fd, Offset, Length, Advise) ->
    try
        #{ handle := FRef } = get_fd_data(Fd),
        advise_nif(FRef, Offset, Length, Advise)
    catch
        error:badarg -> {error, badarg}
    end.

allocate(#file_descriptor{module = Module} = Fd, Offset, Length) when ?ERX_FILE(Module) ->
    Module:allocate(Fd, Offset, Length);
allocate(Fd, Offset, Length) ->
    try
        #{ handle := FRef } = get_fd_data(Fd),
        allocate_nif(FRef, Offset, Length)
    catch
        error:badarg -> {error, badarg}
    end.

sync(#file_descriptor{module = Module} = Fd) when ?ERX_FILE(Module) ->
    Module:sync(Fd);
sync(Fd) ->
    try
        #{ handle := FRef } = get_fd_data(Fd),
        sync_nif(FRef, 0)
    catch
        error:badarg -> {error, badarg}
    end.

datasync(#file_descriptor{module = Module} = Fd) when ?ERX_FILE(Module) ->
    Module:datasync(Fd);
datasync(Fd) ->
    try
        #{ handle := FRef } = get_fd_data(Fd),
        sync_nif(FRef, 1)
    catch
        error:badarg -> {error, badarg}
    end.

position(#file_descriptor{module = Module} = Fd, At) when ?ERX_FILE(Module) ->
    Module:position(Fd, At);
position(Fd, {cur, Offset}) ->
    try
        %% Adjust our current position according to how much we've read ahead.
        case get_fd_data(Fd) of
            #{ r_buffer := RBuf } -> position_1(Fd, cur, Offset - prim_buffer:size(RBuf));
            #{} -> position_1(Fd, cur, Offset)
        end
    catch
        error:badarg -> {error, badarg}
    end;
position(Fd, {Mark, Offset}) ->
    try
        position_1(Fd, Mark, Offset)
    catch
        error:badarg -> {error, badarg}
    end;
position(Fd, cur) -> position(Fd, {cur, 0});
position(Fd, bof) -> position(Fd, {bof, 0});
position(Fd, eof) -> position(Fd, {eof, 0});
position(Fd, Offset) -> position(Fd, {bof, Offset}).

position_1(Fd, Mark, Offset) ->
    case get_fd_data(Fd) of
        #{ handle := FRef, r_buffer := RBuf } ->
            prim_buffer:wipe(RBuf),
            seek_nif(FRef, Mark, Offset);
        #{ handle := FRef } ->
            seek_nif(FRef, Mark, Offset)
    end.

pread(#file_descriptor{module = Module} = Fd, Offset, Size) when ?ERX_FILE(Module) ->
    Module:pread(Fd, Offset, Size);
pread(Fd, Offset, Size) ->
    try
        #{ handle := FRef } = get_fd_data(Fd),
        pread_nif(FRef, Offset, Size)
    catch
        error:badarg -> {error, badarg}
    end.

pread(#file_descriptor{module = Module} = Fd, LocNums) when ?ERX_FILE(Module) ->
    Module:pread(Fd, LocNums);
pread(Fd, LocNums) ->
    try
        #{ handle := FRef } = get_fd_data(Fd),
        pread_list(FRef, LocNums, [])
    catch
        error:badarg -> {error, badarg}
    end.

-spec pread_list(FRef, LocNums, ResultList) -> Result when
      FRef :: prim_file_ref(),
      LocNums :: list({Offset :: non_neg_integer(),
                       Size :: non_neg_integer()}),
      ResultList :: list(eof | binary()),
      Result :: {ok, ResultList} | {error, Reason :: atom()}.
pread_list(_FRef, [], ResultList) ->
    {ok, reverse_list(ResultList)};
pread_list(FRef, [{Offset, Size} | Rest], ResultList) ->
    case pread_nif(FRef, Offset, Size) of
        {ok, Data} ->
            pread_list(FRef, Rest, [Data | ResultList]);
        eof ->
            pread_list(FRef, Rest, [eof | ResultList]);
        {error, Reason} ->
            {error, Reason}
    end.

pwrite(#file_descriptor{module = Module} = Fd, Offset, IOData) when ?ERX_FILE(Module) ->
    Module:pwrite(Fd, Offset, IOData);
pwrite(Fd, Offset, IOData) ->
    try
        IOVec = erlang:iolist_to_iovec(IOData),
        case get_fd_data(Fd) of
            #{ handle := FRef, r_buffer := RBuf } ->
                prim_buffer:wipe(RBuf),
                pwrite_plain(FRef, Offset, IOVec);
            #{ handle := FRef } ->
                pwrite_plain(FRef, Offset, IOVec)
        end
    catch
        error:badarg -> {error, badarg}
    end.
pwrite_plain(FRef, Offset, IOVec) ->
    case pwrite_nif(FRef, Offset, IOVec) of
        {continue, BytesWritten, Remainder} ->
            pwrite_plain(FRef, Offset + BytesWritten, Remainder);
        ok ->
            ok;
        {error, Reason} ->
            {error, Reason}
    end.

pwrite(#file_descriptor{module = Module} = Fd, LocBytes) when ?ERX_FILE(Module) ->
    Module:pwrite(Fd, LocBytes);
pwrite(Fd, LocBytes) ->
    try
        case get_fd_data(Fd) of
            #{ handle := FRef, r_buffer := RBuf } ->
                prim_buffer:wipe(RBuf),
                pwrite_list(FRef, LocBytes, 0);
            #{ handle := FRef } ->
                pwrite_list(FRef, LocBytes, 0)
        end
    catch
        error:badarg -> {error, badarg}
    end.

-spec pwrite_list(FRef, LocBytes, Successes) -> Result when
      FRef :: prim_file_ref(),
      LocBytes :: list({Offset :: non_neg_integer(),
                        IOData :: iodata()}),
      Successes :: non_neg_integer(),
      Result :: ok | {error, {Successes, Reason :: atom()}}.
pwrite_list(_FRef, [], _Successes) ->
    ok;
pwrite_list(FRef, [{Offset, IOData} | Rest], Successes) ->
    case pwrite_plain(FRef, Offset, erlang:iolist_to_iovec(IOData)) of
        {error, Reason} -> {error, {Successes, Reason}};
        ok -> pwrite_list(FRef, Rest, Successes + 1)
    end.

sendfile(#file_descriptor{module = Module} = Fd, Socket, Offset, Bytes, ChunkSize, Headers, Trailers, Flags) when ?ERX_FILE(Module) ->
    Module:sendfile(Fd, Socket, Offset, Bytes, ChunkSize, Headers, Trailers, Flags);
sendfile(Fd, Socket, Offset, Bytes, _ChunkSize, [], [], _Flags) ->
    %% There's a very nasty race in here; if we die just prior to duplicating
    %% the handle down in the sendfile call, it might get reused by something
    %% entirely different and we'll leak unknown data to the socket until it
    %% dies soon after.
    %%
    %% This bug was inherited from the old driver, except it was vulnerable to
    %% the bug at any point and not just during setup.
    %%
    %% We'll have to live with this until we have a way to unambiguously
    %% transfer things between drivers or NIFs. Current ideas all fall afoul
    %% of the Two Generals problem.
    try
        advise(Fd, Offset, Bytes, sequential),
        prim_inet:sendfile(Socket, get_handle(Fd), Offset, Bytes)
    catch
        error:badarg -> {error, badarg}
    end;
sendfile(_Fd, _Socket, _Offset, _Bytes, _ChunkSize, _Headers, _Trailers, _Flags) ->
    {error, enotsup}.

internal_get_nif_resource(Fd) ->
    #{ handle := FRef } = get_fd_data(Fd),
    FRef.

%% Undocumented internal function that reads a data block with indirection.
%%
%% This is only used once in DETS and can easily be emulated with pread/2, but
%% it's pretty performance-sensitive so we've implemented it down in the NIF to
%% avoid excessive rescheduling.
-spec ipread_s32bu_p32bu(Fd, Offset, MaxSize) -> Result when
      Fd :: #file_descriptor{},
      Offset :: non_neg_integer(),
      MaxSize :: non_neg_integer() | infinity,
      Result :: {ok, Size :: non_neg_integer(),
                     Pointer :: non_neg_integer(),
                     Data :: iodata() | eof} |
                eof |
                {error, Reason :: atom()}.
ipread_s32bu_p32bu(#file_descriptor{module = Module} = Fd, Offset, MaxSize) when ?ERX_FILE(Module) ->
    Module:ipread_s32bu_p32bu(Fd, Offset, MaxSize);
ipread_s32bu_p32bu(Fd, Offset, Infinity) when is_atom(Infinity) ->
    ipread_s32bu_p32bu(Fd, Offset, (1 bsl 31) - 1);
ipread_s32bu_p32bu(Fd, Offset, MaxSize)
        when is_integer(Offset), is_integer(MaxSize) ->
    try
        #{ handle := FRef } = get_fd_data(Fd),
        ipread_s32bu_p32bu_nif(FRef, Offset, MaxSize)
    catch
        error:badarg -> {error, badarg}
    end;
ipread_s32bu_p32bu(_Fd, _Offset, _MaxSize) ->
    {error, badarg}.
ipread_s32bu_p32bu_nif(_FRef, _Offset, _MaxSize) ->
    erlang:nif_error(undef).

%% Returns the binary representation of the underlying handle, for use in
%% tricky operations like sendfile/8.
-spec get_handle(Fd) -> Result when
      Fd :: #file_descriptor{},
      Result :: binary() | {error, Reason :: atom()}.
get_handle(Fd) ->
    try
        #{ handle := FRef } = get_fd_data(Fd),
        get_handle_nif(FRef)
    catch
        error:badarg -> {error, badarg}
    end.

%% Resets the write head to the position the user believes we're at, which may
%% not be the same as the real one when read caching is in effect.
reset_write_position(Fd) ->
    case Fd#file_descriptor.data of
        #{ r_buffer := RBuf } ->
            case prim_buffer:size(RBuf) of
                Size when Size > 0 -> position(Fd, cur);
                Size when Size =:= 0 -> ok
            end;
        _ -> ok
    end.

get_fd_data(#file_descriptor{ data = Data }) ->
    #{ owner := Owner } = Data,
    case self() of
        Owner -> Data;
        _ -> error(not_on_controlling_process)
    end.

get_fd_data_for_read(Fd) ->
    case get_fd_data(Fd) of
        #{ r_buffer := _ } = Data -> Data;
        _ -> throw({error, ebadf})
    end.

build_fd_data(Modes, FRef) -> build_fd_data(Modes, FRef, self(), 0, default).

build_fd_data([], FRef, Owner, _RASz, write) ->
    #{ handle => FRef, owner => Owner };
build_fd_data([], FRef, Owner, RASz, Mode) when Mode =:= read; Mode =:= default ->
    #{ handle => FRef, owner => Owner, r_ahead_size => RASz, r_buffer => prim_buffer:new() };
build_fd_data([read_ahead | Modes], FRef, Owner, _, Mode) ->
    build_fd_data(Modes, FRef, Owner, 64 bsl 10, Mode);
build_fd_data([{read_ahead, RASz} | Modes], FRef, Owner, _, Mode) ->
    build_fd_data(Modes, FRef, Owner, RASz, Mode);
build_fd_data([write | Modes], FRef, Owner, RASz, default) ->
    build_fd_data(Modes, FRef, Owner, RASz, write);
build_fd_data([read | Modes], FRef, Owner, RASz, _Mode) ->
    build_fd_data(Modes, FRef, Owner, RASz, read);
build_fd_data([_Ignored | Modes], FRef, Owner, RASz, Mode) ->
    build_fd_data(Modes, FRef, Owner, RASz, Mode).

open_nif(_Name, _Modes) ->
    erlang:nif_error(undef).
file_desc_to_ref_nif(_FD) ->
    erlang:nif_error(undef).
close_nif(_FileRef) ->
    erlang:nif_error(undef).
read_nif(_FileRef, _Size) ->
    erlang:nif_error(undef).
write_nif(_FileRef, _IOVec) ->
    erlang:nif_error(undef).
pread_nif(_FileRef, _Offset, _Size) ->
    erlang:nif_error(undef).
pwrite_nif(_FileRef, _Offset, _IOVec) ->
    erlang:nif_error(undef).
seek_nif(_FileRef, _Mark, _Offset) ->
    erlang:nif_error(undef).
sync_nif(_FileRef, _DataOnly) ->
    erlang:nif_error(undef).
advise_nif(_FileRef, _Offset, _Length, _Advise) ->
    erlang:nif_error(undef).
allocate_nif(_FileRef, _Offset, _Length) ->
    erlang:nif_error(undef).
truncate_nif(_FileRef) ->
    erlang:nif_error(undef).
get_handle_nif(_FileRef) ->
    erlang:nif_error(undef).
delayed_close_nif(_FileRef) ->
    erlang:nif_error(undef).
read_handle_info_nif(_FileRef) ->
    erlang:nif_error(undef).

%%
%% Quality-of-life helpers
%%

read_file(Filename) ->
    %% We're doing this operation in the NIF to avoid excessive rescheduling.
    try
        Encoded = encode_path(Filename),
        erx_do(Encoded, lookup, ?ERX_FOLLOW,
               #{release => fun read_file_nif/1, remote => fun erx_file_remote:read_file/2,
                 core => fun erx_core_file:read_file/1, image => fun erx_erofs:read_file/2})
    catch
        error:badarg -> {error, badarg}
    end.
read_file_nif(_Filename) ->
    erlang:nif_error(undef).

%% erXos: every path resolves through erx_path (design-files.md, Erlang clients), over the
%% namespace's table and the working directory, with the operation's nameiop and FreeBSD's
%% flags, and the operation runs where the resolver's last action lies: on the release,
%% its NIF's call on the action's names, the last name's included; on a file server's
%% grant, through erx_file_remote, whose {resume, Which, Reply} hands a walk's reply back
%% to that path's resumption; on an EROFS image, the reader's call (erx_image/4); on a
%% grant whose server ended, eio. Ops holds the operation's release and remote calls, its
%% image call if it only reads, its image_exists answer if it creates, and, for one that
%% names its last name, its answer at a top; any other answers eio, as no lookup ends at
%% one. Like erx_path this calls only BIFs and preloaded modules: read_file/1 reads the
%% boot script before stdlib is loaded.
erx_do(Encoded, Op, Flags, Ops) ->
    element(2, erx_do_at(Encoded, Op, Flags, erx_table(), Ops)).

%% erx_do/4 over Table, answering the action the operation ran at as well.
erx_do_at(Encoded, Op, Flags, Table, Ops) ->
    erx_run_at(erx_resolve(Encoded, Op, Flags, Table), erx_mode(Flags), Ops).

%% How a target's last name is walked, as the operation's flags follow it.
erx_mode(#{follow := true}) -> follow;
erx_mode(#{}) -> nofollow.

erx_resolve(Encoded, Op, Flags, Table) ->
    Text = binary:part(Encoded, 0, byte_size(Encoded) - 1),
    {ok, Cwd} = get_cwd_nif(),
    case erx_path:cwd(Cwd) of
        {ok, Place} -> erx_resolve_from(Text, Op, Flags, Table, Place);
        error -> {error, eio}
    end.

%% A resolution of Text from the working directory Place.
erx_resolve_from(Text, Op, Flags, Table, Place) ->
    erx_path:resolve(Text, Op, Flags, Table, Place,
                     #{walk => fun erx_walk/2, read_link => fun erx_link_text/2}).

%% erXos: a native program's open (design-programs.md, Descriptors and files), resolved
%% over the program's narrowed Table from its working directory Cwd, a place, never over
%% the runtime's own. Flags are 9P2000.L's open flags as the handler's core admitted them,
%% an lcreate with O_DIRECTORY already made an lopen. Mode none opens an existing file
%% (lopen); a file mode creates the file or opens the one there (lcreate). A last link is
%% followed, except under O_NOFOLLOW and by an exclusive lcreate, as FreeBSD's
%% vn_open_cred walks them; an open that reaches a link it did not follow answers emlink,
%% and one with O_DIRECTORY of anything but a directory enotdir, as vn_open_vnode refuses
%% them. On a grant the flags and mode go to the server as given
%% (erx_file_remote:open_flags/4). The release and an EROFS image are read-only: an open
%% there that writes answers erofs, an lcreate at an existing name on an image what an
%% image answers, and an open that reads opens the file to read, and a directory to
%% read with or without O_DIRECTORY, as FreeBSD's vn_open_vnode refuses a directory
%% only to an open that writes. A directory of the empty root (erx_path:resolve/6) has
%% no provider: an open that only reads it opens `empty_root`, and one that writes or
%% creates answers as an open of any existing directory does. The open file's process
%% is the caller. The answer names, beside the file, what the open reached, `file` or
%% `{dir, Place}`, a directory with its place, the grant's last qid or the directory a
%% local open met telling them apart, and the mount points of Table its listing shows
%% after the provider's entries (erx_path:listing/3), with the directory's place. An
%% open of the release keeps its names, which its listing reads (erx_dirents/1).
erx_open_at(Path, Flags, Mode, Table, Cwd) ->
    erx_open_at(Path, Flags, Mode, Table, Cwd, own).

%% erXos: an open as erx_open_at/5 makes it, with Core saying who opens what lands on a
%% `core` entry: `own`, the caller, as the session Erlang's open; or `handed`, a program's
%% handler, which hands every open but a directory's to the core as the program's own
%% (docs/design-file-requests.md, The handler's places), and answers it
%% `{handed, Point, Below}`, the entry's mount point and the names below its root,
%% having opened nothing. A directory stays the caller's open.
erx_open_at(Path, Flags, Mode, Table, Cwd, Core) ->
    Exclusive = Flags band ?ERX_P9_O_EXCL =/= 0,
    Directory = Flags band ?ERX_P9_O_DIRECTORY =/= 0,
    Writes = Mode =/= none orelse Flags band (?ERX_P9_O_ACCMODE bor ?ERX_P9_O_TRUNC) =/= 0,
    Read = [read, binary],
    %% A local open: a read, and a directory, which a plain read refuses eisdir as
    %% stock's open does, opened as one; each answer with what it reached.
    Local = fun(_Open) when Writes -> {error, erofs};
               (Open) when Directory -> erx_reached(Open([directory | Read]), directory);
               (Open) ->
                    case Open(Read) of
                        {error, eisdir} -> erx_reached(Open([directory | Read]), directory);
                        Opened -> erx_reached(Opened, regular)
                    end
            end,
    Ops = #{release => fun(Names) -> Local(fun(Modes) -> erx_named(opened(open_nif(Names, Modes), Modes), Names) end) end,
            remote => fun(Grant, Where) -> erx_remote_reached(erx_file_remote:open_flags(Grant, Where, Flags, Mode)) end,
            core => fun(Where) -> erx_core_reached(erx_core_file:open_flags(Where, Flags, Mode)) end,
            core_at => erx_core_at(Core),
            image => fun(Fs, Names) -> Local(fun(Modes) -> erx_erofs_file:open(Fs, Names, Modes) end) end,
            image_exists => erx_open_exists([exclusive || Exclusive]),
            top => erx_open_top([exclusive || Exclusive]),
            empty_root => case Writes of
                              true -> erx_open_top([exclusive || Exclusive]);
                              false -> {ok, empty_root, directory}
                          end},
    Op = case Mode of
             none -> lookup;
             _ -> create
         end,
    Follow = case Flags band ?ERX_P9_O_NOFOLLOW =/= 0 orelse (Op =:= create andalso Exclusive) of
                 true -> ?ERX_NOFOLLOW;
                 false -> ?ERX_FOLLOW
             end,
    case erx_run_at((erx_resolver(Table, Cwd))(Path, Op, Follow), erx_mode(Follow), Ops) of
        {{parent, _, _, _, _}, {ok, File, directory}} ->
            %% A create met an existing directory, which its server opened: open(2)
            %% with O_CREAT answers eisdir, as FreeBSD's vn_open_cred does.
            _ = close(File),
            {error, eisdir};
        {_Action, {handed, _, _} = Handed} ->
            Handed;
        {Action, {ok, File, Type}} ->
            {Place, _} = Below = erx_below(Action, Table),
            {ok, File, erx_kind(Type, Place), Below};
        {_, Error} -> Error
    end.

%% What an open reached: a file, or a directory at its place.
erx_kind(directory, Place) -> {dir, Place};
erx_kind(_Type, _Place) -> file.

erx_reached({ok, File}, Type) -> {ok, File, Type};
erx_reached(Error, _Type) -> Error.

%% A grant's open, with what its last qid names; a resumption or an error as it is.
erx_remote_reached({ok, Fd}) -> {ok, Fd, erx_file_remote:opened_type(Fd)};
erx_remote_reached(Answer) -> Answer.

erx_core_reached({ok, Fd}) -> {ok, Fd, erx_core_file:opened_type(Fd)};
erx_core_reached(Answer) -> Answer.

%% The place of the directory an open reached and the mount points its listing shows
%% after its provider's entries. A create's parent action opens no directory (an open
%% at one answers eisdir, above), so its file has no place; a top never opens.
erx_below({target, _, _, _} = Action, Table) -> {erx_path:target_place(Action), erx_path:listing(Action, [], Table)};
erx_below({empty_root, Place} = Action, Table) -> {Place, erx_path:listing(Action, [], Table)};
erx_below({parent, _, _, _, _}, _Table) -> {[], []}.

erx_named({ok, #file_descriptor{data = Data} = Fd}, Names) -> {ok, Fd#file_descriptor{data = Data#{names => Names}}};
erx_named(Error, _Names) -> Error.

%% erXos: the entries of a directory a native program's open holds on the release or
%% on an EROFS image (design-programs.md, Listing a directory), the whole directory in
%% its provider's order, without . and .., each its qid, its dirent type and its name:
%% an image's as erx_erofs:dirents/2 answers them, the release's from its listing and
%% each name's entry, a file or a directory, with the inode a stat on the release
%% answers as its qid path (design-runtime.md, the release file system).
erx_dirents(#file_descriptor{module = erx_erofs_file} = Fd) ->
    erx_erofs_file:dirents(Fd);
erx_dirents(#file_descriptor{module = erx_core_file} = Fd) ->
    erx_core_file:dirents(Fd);
erx_dirents(#file_descriptor{module = ?MODULE} = Fd) ->
    #{names := Names} = get_fd_data(Fd),
    case list_dir_nif(Names) of
        {ok, Listed} -> {ok, [erx_release_dirent(Names, Name) || Name <- Listed]};
        {error, _} = Error -> Error
    end.

erx_release_dirent(Names, Name) ->
    case read_info_nif(Names ++ [Name], 0) of
        #file_info{type = directory, inode = Inode} -> {{?ERX_P9_QTDIR, 0, Inode}, ?ERX_P9_DT_DIR, Name};
        #file_info{type = regular, inode = Inode} -> {{0, 0, Inode}, ?ERX_P9_DT_REG, Name};
        _ -> {{0, 0, 0}, ?ERX_P9_DT_UNKNOWN, Name}
    end.

%% erXos: a native program's path call (design-programs.md, Descriptors and files),
%% resolved over the program's narrowed Table from its working directory Cwd as
%% erx_open_at/5 resolves an open, each with the operations make_dir/1, delete/1,
%% del_dir/1, rename/2 and read_link_info/1 run, but answered as FreeBSD's system calls
%% answer rather than through the file module's error steps. mkdir makes the directory
%% with the program's Mode masked to ACCESSPERMS, as kern_mkdirat masks it. unlinkat
%% without AT_REMOVEDIR answers as kern_funlinkat: eperm for a directory, which a
%% server answers as eisdir, and for the lookup's einval, a last "."; the degenerate
%% name's eisdir, "/", stays. rmdir's and renameat's enotempty stays, and stat answers a
%% #file_info{} with posix times, its last link followed or not. access answers from
%% the file's entry and its mode (erx_access/3); chmod, its mode already within
%% ALLPERMS (liberx masks it as setfmode does, and the grammar bounds it), truncate and
%% utimens set an attribute (erx_set_at/5); a utimens that omits both times sets
%% nothing but still looks the file up, as kern_utimensat runs namei first. chdir resolves as set_cwd/1 does and answers
%% {cwd, Text}, the place it reached, as erx_cwd/1 gives it. readlink answers a link's
%% text, its last link not followed, and einval for anything else, as
%% kern_readlinkat does. renameat resolves its destination from its own place, ToCwd.
%%
%% erx_core_call_at/3 runs the same call only where it lands wholly on the core: every
%% entry it stands on, each path's, each link's and each `..`'s, has the provider
%% `core`, so it waits on no server and the handler may run it in its own process
%% (design-file-requests.md, "The handler's places"). Its first step onto any other
%% entry answers `elsewhere` before that entry's provider is asked anything, and it has
%% then changed nothing, since an operation runs only once each of its paths has reached
%% its place. The table's root and its empty root have no provider and answer as
%% erx_call_at/3 answers them. Two rules keep it so: each dispatch on an entry's provider
%% (erx_on/2, erx_walk/2, and erx_link_text/2, whose clause is a guard, since a walk there
%% throws first) throws on `elsewhere`, and each operation of erx_call_at/3 places every
%% path it names (erx_where/1) before it runs anything.
erx_core_call_at(Call, Table, Cwd) ->
    try erx_call_at(Call, [erx_core_only(Entry) || Entry <- Table], Cwd)
    catch throw:erx_elsewhere -> elsewhere
    end.

erx_core_only(#{provider := core} = Entry) -> Entry;
erx_core_only(Entry) -> Entry#{provider := elsewhere}.

erx_call_at({mkdir, Path, Mode}, Table, Cwd) ->
    erx_at(Path, create, #{follow => false, willbedir => true},
           #{release => fun make_dir_nif/1,
             remote => fun(Grant, Where) -> erx_file_remote:make_dir(Grant, Where, Mode band 8#777) end,
             core => fun(Where) -> erx_core_file:make_dir(Where, Mode band 8#777) end,
             image_exists => fun erx_eexist/1, top => {error, eexist}}, Table, Cwd);
erx_call_at({unlinkat, Path, 0}, Table, Cwd) ->
    case erx_at(Path, delete, ?ERX_NOFOLLOW,
                #{release => fun(Names) -> erx_unlinked(del_file_nif(Names)) end,
                  remote => fun(Grant, Where) -> erx_unlinked(erx_file_remote:delete(Grant, Where)) end,
                  core => fun(Where) -> erx_unlinked(erx_core_file:delete(Where)) end,
                  top => {error, eperm}}, Table, Cwd) of
        {error, einval} -> {error, eperm};
        Answer -> Answer
    end;
erx_call_at({unlinkat, Path, ?ERX_P9_AT_REMOVEDIR}, Table, Cwd) ->
    erx_at(Path, delete, ?ERX_NOFOLLOW,
           #{release => fun del_dir_nif/1, remote => fun erx_file_remote:del_dir/2,
             core => fun erx_core_file:del_dir/1, top => {error, ebusy}}, Table, Cwd);
erx_call_at({renameat, From, ToCwd, To}, Table, Cwd) ->
    erx_rename(erx_resolver(Table, Cwd), From, erx_resolver(Table, ToCwd), To);
erx_call_at({readlink, Path}, Table, Cwd) ->
    erx_at(Path, lookup, ?ERX_NOFOLLOW,
           #{release => fun read_link_nif/1, remote => fun erx_file_remote:read_link/2,
             core => fun erx_core_file:read_link/1, image => fun erx_erofs:read_link/2, empty_root => {error, einval}}, Table, Cwd);
erx_call_at({access, Path, Amode, Link}, Table, Cwd) ->
    Flags = erx_info_flags(erx_follow_links(Link)),
    case erx_run_at((erx_resolver(Table, Cwd))(Path, lookup, Flags), erx_mode(Flags),
                    erx_info_ops(erx_follow_links(Link))) of
        {Action, #file_info{} = Info} -> erx_access(Amode, erx_rights(Action), Info);
        {_, {error, _} = Error} -> Error
    end;
erx_call_at({utimens, Path, omit, omit, Link}, Table, Cwd) ->
    case erx_call_at({stat, Path, Link}, Table, Cwd) of
        {ok, _} -> ok;
        {error, _} = Error -> Error
    end;
erx_call_at({utimens, Path, Atime, Mtime, Link}, Table, Cwd) ->
    erx_set_at(Path, Link, {times, Atime, Mtime}, Table, Cwd);
erx_call_at({chmod, Path, Mode, Link}, Table, Cwd) ->
    erx_set_at(Path, Link, {mode, Mode}, Table, Cwd);
erx_call_at({chdir, Path}, Table, Cwd) ->
    erx_cwd((erx_resolver(Table, Cwd))(Path, lookup, ?ERX_FOLLOW));
erx_call_at({truncate, Path, Size}, Table, Cwd) ->
    erx_set_at(Path, follow, {size, Size}, Table, Cwd);
erx_call_at({stat, Path, Link}, Table, Cwd) ->
    FollowLinks = erx_follow_links(Link),
    case erx_at(Path, lookup, erx_info_flags(FollowLinks), erx_info_ops(FollowLinks), Table, Cwd) of
        #file_info{} = Info -> {ok, Info};
        {error, _} = Error -> Error
    end.

erx_follow_links(follow) -> 1;
erx_follow_links(nofollow) -> 0.

%% access(2)'s answer for a file found through an entry with Rights, as FreeBSD's
%% kern_accessat gives it for the file's owner, the one identity that owns every file:
%% W_OK through an entry that takes no write is erofs, as ufs_access answers on a
%% read-only mount, before any bit is read; then R_OK, W_OK and a directory's X_OK need
%% the owner's read, write and search bits, eacces otherwise, as the trees' own opens
%% and walks check them (erx_fs:open_permitted/3, search_permitted/1); X_OK of anything
%% else needs an entry that allows execution and an execute bit
%% (erx_file_remote:runs/2), the image check's rule for a start
%% (design-app-model.md, The execute bit), though a start also refuses a link that
%% access follows. A mode the server does not give gates no read, write or search, as
%% its tree cannot check one, and allows no execution.
erx_access(Amode, Rights, #file_info{type = Type, mode = Mode}) ->
    Writes = Amode band ?ERX_W_OK =/= 0,
    Runs = Amode band ?ERX_X_OK =/= 0 andalso Type =/= directory,
    Executable = erx_file_remote:runs(Rights, Mode),
    %% The owner's bits, 8#700, are access(2)'s three shifted up.
    Asked = case Type of
                directory -> Amode;
                _ -> Amode band (?ERX_R_OK bor ?ERX_W_OK)
            end,
    Owner = Asked bsl 6,
    if
        Writes, Rights =/= rw -> {error, erofs};
        Runs, not Executable -> {error, eacces};
        is_integer(Mode), Mode band Owner =/= Owner -> {error, eacces};
        true -> ok
    end.

%% The rights of the entry an action lies on; the top of the namespace takes no write.
erx_rights({target, #{rights := Rights}, _, _}) -> Rights;
erx_rights(_Action) -> ro.

%% A chmod's, a truncate's or a utimens's Change, {mode, Mode}, {size, Size} or
%% {times, Atime, Mtime}, at Path: on a grant a
%% setattr (erx_file_remote:set_attr/4). The release and an EROFS image take no write,
%% so there, once the file is found, a size on a directory is eisdir, as kern_truncate
%% answers before it asks for write access, and anything else erofs.
erx_set_at(Path, Link, Change, Table, Cwd) ->
    Flags = erx_info_flags(erx_follow_links(Link)),
    #{release := Info, image := ImageInfo} = erx_info_ops(erx_follow_links(Link)),
    erx_at(Path, lookup, Flags,
           #{release => fun(Names) -> erx_unwritten(Info(Names), Change) end,
             remote => fun(Grant, Where) -> erx_file_remote:set_attr(Grant, Where, erx_mode(Flags), Change) end,
             core => fun(Where) -> erx_core_file:set_attr(Where, Change) end,
             image => fun(Fs, Names) -> erx_unwritten(ImageInfo(Fs, Names), Change) end},
           Table, Cwd).

erx_unwritten(#file_info{type = directory}, {size, _}) -> {error, eisdir};
erx_unwritten(#file_info{}, _Change) -> {error, erofs};
erx_unwritten({error, _} = Error, _Change) -> Error.

%% erXos: a native program's call on its open (design-programs.md, Descriptors and
%% files): fsync, ftruncate to a size, fchmod to a mode or futimens to times. Only a
%% grant's file is ever
%% open to write; the release's and an image's are opened to read, so there a size is
%% einval, as kern_ftruncate answers an open that does not write, a mode or times erofs, as on a
%% read-only mount, and an fsync has nothing to write.
erx_open_call(#file_descriptor{module = erx_file_remote} = Fd, fsync) ->
    erx_file_remote:sync(Fd);
erx_open_call(#file_descriptor{module = erx_file_remote} = Fd, {ftruncate, Size}) ->
    erx_file_remote:set_open(Fd, {size, Size});
erx_open_call(#file_descriptor{module = erx_file_remote} = Fd, {fchmod, Mode}) ->
    erx_file_remote:set_open(Fd, {mode, Mode});
erx_open_call(#file_descriptor{module = erx_file_remote} = Fd, {futimens, Atime, Mtime}) ->
    erx_file_remote:set_open(Fd, {times, Atime, Mtime});
erx_open_call(#file_descriptor{module = erx_core_file} = Fd, fsync) ->
    erx_core_file:sync(Fd);
erx_open_call(#file_descriptor{module = erx_core_file} = Fd, {ftruncate, Size}) ->
    erx_core_file:set_open(Fd, {size, Size});
erx_open_call(#file_descriptor{module = erx_core_file} = Fd, {fchmod, Mode}) ->
    erx_core_file:set_open(Fd, {mode, Mode});
erx_open_call(#file_descriptor{module = erx_core_file} = Fd, {futimens, Atime, Mtime}) ->
    erx_core_file:set_open(Fd, {times, Atime, Mtime});
erx_open_call(#file_descriptor{}, fsync) -> ok;
erx_open_call(#file_descriptor{}, {ftruncate, _}) -> {error, einval};
erx_open_call(#file_descriptor{}, {fchmod, _}) -> {error, erofs};
erx_open_call(#file_descriptor{}, {futimens, _, _}) -> {error, erofs}.

%% An operation's answer at Path, resolved over Table from Cwd with Flags.
erx_at(Path, Op, Flags, Ops, Table, Cwd) ->
    element(2, erx_run_at((erx_resolver(Table, Cwd))(Path, Op, Flags), erx_mode(Flags), Ops)).

%% The one resolver of a program's paths: over its Table from its working directory
%% Cwd, never over the runtime's own table.
erx_resolver(Table, Cwd) ->
    fun(Text, Op, Flags) -> erx_resolve_from(Text, Op, Flags, Table, Cwd) end.

%% A server's or the release's answer to an unlink: a directory is eperm.
erx_unlinked({error, eisdir}) -> {error, eperm};
erx_unlinked(Answer) -> Answer.

%% The action an operation ran at, each walk that stopped handed to its resumption, and
%% the operation's answer there.
erx_run_at({empty_root, _} = Action, _Mode, #{empty_root := Answer}) ->
    {Action, Answer};
erx_run_at({error, _} = Error, _Mode, _Ops) ->
    {Error, Error};
erx_run_at(Action, Mode, #{release := Local, remote := Remote} = Ops) ->
    case erx_where(Action) of
        top -> {Action, erx_top(Ops)};
        {release, Names} -> {Action, Local(Names)};
        {grant, Grant, Where} -> erx_ran(Action, Remote(Grant, Where), Mode, Ops);
        {core, Entry, Where} -> erx_ran(Action, erx_core(Entry, Where, Mode, Ops), Mode, Ops);
        {image, Entry, Where} -> erx_ran(Action, erx_image(Entry, Where, Mode, Ops), Mode, Ops);
        ended -> {Action, {error, eio}}
    end.

erx_ran(Action, {resume, 1, Reply}, Mode, Ops) -> erx_run_at(erx_resume(Action, Reply), Mode, Ops);
erx_ran(Action, Answer, _Mode, _Ops) -> {Action, Answer}.

%% An operation on an EROFS image (design-storage.md, Reading EROFS images), run in the
%% calling process as a grant's runs at its server.
%%
%% The action's names are walked first. A walk that did not pass as the operation asks,
%% having stopped short or ended on a link it follows, goes back as {resume, 1, Reply},
%% as erx_file_remote's does, for the action's resumption.
%%
%% A target then runs the operation's image call on its names; an operation that
%% writes has none and answers erofs.
%%
%% A parent comes from an operation that creates, deletes or renames. One that creates
%% names in its image_exists call what it answers for a last name that exists: the last
%% name is walked with the directory, a link followed as the operation's flags say, and
%% a missing one answers erofs, as FreeBSD's lookup answers CREATE on a read-only mount.
%% Delete and rename have no such call and answer erofs once the directory is walked,
%% as FreeBSD refuses their last name before it looks it up.
erx_image(#{provider := {erofs, Fs}} = Entry, {target, Names}, Mode, Ops) ->
    case {erx_walked(Entry, Names, Mode), Ops} of
        {{stopped, Reply}, _} -> {resume, 1, Reply};
        {{passed, _}, #{image := Image}} -> Image(Fs, Names);
        {{passed, _}, #{}} -> {error, erofs}
    end;
erx_image(Entry, {parent, Names, Last}, Mode, #{image_exists := Exists}) ->
    Directories = length(Names),
    case erx_walked(Entry, Names ++ [Last], Mode) of
        {passed, Kind} -> Exists(Kind);
        {stopped, {Kinds, {error, enoent}}} when length(Kinds) =:= Directories -> {error, erofs};
        {stopped, Reply} -> {resume, 1, Reply}
    end;
erx_image(Entry, {parent, Names, _Last}, _Mode, _Ops) ->
    case erx_walked(Entry, Names, directory) of
        {stopped, Reply} -> {resume, 1, Reply};
        {passed, _} -> {error, erofs}
    end.

%% erXos: an operation on /tmp in the runtime's file core (erx_core_file), walked first
%% as an image's is: a walk that did not pass as the operation asks goes back as
%% {resume, 1, Reply}, and a parent's last name, walked with its directory, may be missing.
%% An operation the core does not offer answers enotsup.
erx_core(Entry, {target, Names} = Where, Mode, Ops) ->
    case erx_walked(Entry, Names, Mode) of
        {stopped, Reply} -> {resume, 1, Reply};
        {passed, Kind} -> erx_core_ran(Ops, Entry, Where, Kind)
    end;
erx_core(Entry, {parent, Names, Last} = Where, Mode, Ops) ->
    Directories = length(Names),
    case erx_walked(Entry, Names ++ [Last], Mode) of
        {passed, Kind} -> erx_core_ran(Ops, Entry, Where, Kind);
        {stopped, {Kinds, {error, enoent}}} when length(Kinds) =:= Directories -> erx_core_ran(Ops, Entry, Where, none);
        {stopped, Reply} -> {resume, 1, Reply}
    end.

%% The core's action at Where on Entry, which a walk found of Kind (none for a name to
%% create): an open handed to the core when the operation hands it (erx_core_at/1),
%% else the operation's own.
erx_core_ran(#{core_at := At} = Ops, Entry, Where, Kind) ->
    case At(Entry, Where, Kind) of
        own -> (erx_core_op(Ops))(erx_core_where(Entry, Where));
        {handed, _, _} = Handed -> Handed
    end;
erx_core_ran(Ops, Entry, Where, _Kind) ->
    (erx_core_op(Ops))(erx_core_where(Entry, Where)).

erx_core_op(#{core := Core}) -> Core;
erx_core_op(#{}) -> fun(_Where) -> {error, enotsup} end.

%% Whether an open on a `core` entry is the caller's own or handed to the core as a
%% program's (erx_open_at/6): a directory is always the caller's.
erx_core_at(own) ->
    fun(_Entry, _Where, _Kind) -> own end;
erx_core_at(handed) ->
    fun(_Entry, _Where, directory) -> own;
       (#{point := Point, root := Root}, {target, Names}, _Kind) -> {handed, Point, erx_below_root(Root, Names)};
       (#{point := Point, root := Root}, {parent, Names, Last}, _Kind) -> {handed, Point, erx_below_root(Root, Names ++ [Last])}
    end.

%% Names less the root they start with: every walk retraces its entry's root first.
erx_below_root([], Names) -> Names;
erx_below_root([Name | Root], [Name | Names]) -> erx_below_root(Root, Names).

%% The names with the rights of the entry they lie on, which the core holds each write to.
erx_core_where(#{rights := Rights}, {target, Names}) -> {target, Names, Rights};
erx_core_where(#{rights := Rights}, {parent, Names, Last}) -> {parent, Names, Last, Rights}.

%% What an open that writes answers at an existing name on an EROFS image, in the order
%% of open(2) with O_CREAT, as the release's NIF answers: eexist when exclusive, emlink
%% for a link, which reaches here only under a program's O_NOFOLLOW, as vn_open_vnode
%% refuses one, eisdir for a directory, and erofs for anything else.
erx_open_exists(Modes) ->
    Exclusive = erx_has(exclusive, Modes),
    fun(_) when Exclusive -> {error, eexist};
       (link) -> {error, emlink};
       (directory) -> {error, eisdir};
       (_) -> {error, erofs}
    end.

%% What make_dir, make_symlink and make_link answer at an existing name on an image.
erx_eexist(_Kind) ->
    {error, eexist}.

%% A rename's or a hard link's two last actions, from one table, the first settled. On
%% one grant, one tree and one set of rights Remote's one request takes both, and a walk
%% that stopped goes to its own path's resumption before the two are compared again; on
%% the release both, its NIF's call on their names. A second path on an EROFS image
%% answers as Ops's image_exists call says once it is walked (erx_image/4); only
%% make_link reaches it, since a rename onto an image is refused before (erx_read_only/1).
%% Any other
%% pair is exdev, as between two UNIX file systems, once the second's walk has passed,
%% and no server is asked to act. A failure comes first, the first path's before the
%% second's, then a top's Top.
erx_two({error, _} = Error, _, _) ->
    Error;
erx_two(_, {error, _} = Error, _) ->
    Error;
erx_two(First, Second, #{release := Local, remote := Remote} = Ops) ->
    case {erx_where(First), erx_where(Second)} of
        {top, _} ->
            erx_top(Ops);
        {_, top} ->
            erx_top(Ops);
        {{release, Names}, {release, OtherNames}} ->
            Local(Names, OtherNames);
        {{core, Entry, Where}, {core, OtherEntry, OtherWhere}} ->
            %% Both names walked as erx_settle/2 walks them, each link on the way followed.
            case {erx_settle(First, nofollow), erx_settle(Second, directory)} of
                {{First, _}, {Second, _}} ->
                    Core = maps:get(core, Ops, fun(_, _) -> {error, enotsup} end),
                    Core(erx_core_where(Entry, Where), erx_core_where(OtherEntry, OtherWhere));
                {{First, _}, {Moved, _}} -> erx_two(First, Moved, Ops);
                {{Moved, _}, _} -> erx_two(Moved, Second, Ops)
            end;
        {{grant, Grant, Where}, {grant, Grant, OtherWhere}} ->
            case Remote(Grant, Where, OtherWhere) of
                {resume, 1, Reply} -> erx_two(erx_resume(First, Reply), Second, Ops);
                {resume, 2, Reply} -> erx_two(First, erx_resume(Second, Reply), Ops);
                Answer -> Answer
            end;
        {ended, _} ->
            {error, eio};
        {_, ended} ->
            {error, eio};
        {_, {image, Entry, Where}} ->
            case erx_image(Entry, Where, nofollow, Ops) of
                {resume, 1, Reply} -> erx_two(First, erx_resume(Second, Reply), Ops);
                Answer -> Answer
            end;
        _ ->
            case erx_settle(Second, directory) of
                {Second, _} -> {error, exdev};
                {Moved, _} -> erx_two(First, Moved, Ops)
            end
    end.

%% Where an action lies. prim_file's table always holds /, which erx_ns never unmounts,
%% so no action lies in the empty root; one would answer eio.
erx_where({target, Entry, Names, _}) -> erx_on(Entry, {target, Names});
erx_where({parent, Entry, Names, Last, _}) -> erx_on(Entry, {parent, Names, Last});
erx_where({top, _}) -> top;
erx_where({empty_root, _}) -> ended.

erx_top(#{top := Top}) -> Top;
erx_top(_Ops) -> {error, eio}.

erx_on(#{provider := release}, {target, Names}) -> {release, Names};
erx_on(#{provider := release}, {parent, Names, Last}) -> {release, Names ++ [Last]};
erx_on(#{provider := {grant, _, _}} = Entry, Where) -> {grant, erx_grant(Entry), Where};
erx_on(#{provider := core} = Entry, Where) -> {core, Entry, Where};
erx_on(#{provider := {erofs, _}} = Entry, Where) -> {image, Entry, Where};
erx_on(#{provider := ended}, _) -> ended;
erx_on(#{provider := elsewhere}, _) -> throw(erx_elsewhere).

%% The record grant of a grant's entry, as erx_file_remote takes it: the owner, the
%% grant's number among its rows and the entry's rights.
erx_grant(#{provider := {grant, {Owner, No}, _Tree}, rights := Rights}) -> {Owner, No, Rights}.

erx_resume({target, _, _, Resume}, Reply) -> Resume(Reply);
erx_resume({parent, _, _, _, Resume}, Reply) -> Resume(Reply).

%% Walks an action's names until they pass as Mode asks (erx_file_remote:passed/2), each
%% reply that does not going to the action's resumption, and answers the action reached
%% and the kind of the last name walked. A parent is walked as its directory, or under
%% nofollow with its last name too, as a rename's source must exist: so kern_renameat
%% and kern_linkat look up the first path whole before the second, and the second before
%% they compare the two.
erx_settle(Action, Mode) ->
    case erx_walk_action(Action, Mode) of
        {passed, Kind} -> {Action, Kind};
        {stopped, Reply} -> erx_settle(erx_resume(Action, Reply), Mode);
        none -> {Action, none}
    end.

erx_walk_action({target, Entry, Names, _}, Mode) -> erx_walked(Entry, Names, Mode);
erx_walk_action({parent, Entry, Names, Last, _}, nofollow) -> erx_walked(Entry, Names ++ [Last], nofollow);
erx_walk_action({parent, Entry, Names, _, _}, Mode) -> erx_walked(Entry, Names, Mode);
erx_walk_action(_, _) -> none.

erx_walked(_Entry, [], _Mode) ->
    {passed, directory};
erx_walked(Entry, Names, Mode) ->
    case erx_walk(Entry, Names) of
        {Kinds, ok} = Reply when length(Kinds) =:= length(Names) ->
            case erx_file_remote:passed(Kinds, Mode) of
                true -> {passed, erx_last(Kinds)};
                false -> {stopped, Reply}
            end;
        Reply ->
            {stopped, Reply}
    end.

erx_last([Kind]) -> Kind;
erx_last([_ | Kinds]) -> erx_last(Kinds).

%% erx_path's callbacks, by the entry's provider. The release holds no links, so its walk
%% never reports one to read; an EROFS image's are read by the reader.
erx_walk(#{provider := release}, Names) -> release_walk_nif(Names);
erx_walk(#{provider := {grant, _, _}} = Entry, Names) -> erx_file_remote:walk(erx_grant(Entry), Names);
erx_walk(#{provider := {erofs, Fs}}, Names) -> erx_erofs:walk(Fs, Names);
erx_walk(#{provider := core}, Names) -> erx_core_file:walk(Names);
erx_walk(#{provider := ended}, _Names) -> {[], {error, eio}};
erx_walk(#{provider := elsewhere}, _Names) -> throw(erx_elsewhere).

%% The #file_info{} of the file at Names on Entry, which a walk has already passed, read
%% from the entry's provider without following a last link. A walk the provider's
%% server stops short this time, the tree having changed since, answers eio.
erx_walked_info(Entry, Names) ->
    Changed = fun(_Reply) -> {error, eio} end,
    element(2, erx_run_at({target, Entry, Names, Changed}, nofollow, erx_info_ops(0))).

erx_link_text(#{provider := {grant, _, _}} = Entry, Names) ->
    erx_file_remote:link_text(erx_grant(Entry), Names);
erx_link_text(#{provider := {erofs, Fs}}, Names) ->
    erx_erofs:read_link(Fs, Names);
erx_link_text(#{provider := core}, Names) ->
    erx_core_file:link_text(Names);
erx_link_text(#{provider := elsewhere}, _Names) ->
    throw(erx_elsewhere);
erx_link_text(_Entry, _Names) ->
    {error, eio}.

%% The working directory set_cwd/1 would store, as {cwd, Text}: the place its target
%% reached (erx_path:target_place/1), once the release's walk, the image's or
%% erx_file_remote:set_cwd/2 has found a directory there, or a directory of the empty
%% root, which holds only the names leading to mount points (design-files.md, "cd
%% /data works").
erx_cwd({target, _, Names, _} = Action) ->
    Found = case erx_where(Action) of
                {release, _} -> erx_cwd_on_release(release_walk_nif(Names));
                {grant, Grant, Where} -> erx_file_remote:set_cwd(Grant, Where);
                {core, Entry, Where} -> erx_core_cwd(Entry, Where, erx_walked(Entry, Names, follow));
                {image, Entry, _} -> erx_image_cwd(erx_walked(Entry, Names, follow));
                ended -> {error, eio}
            end,
    case Found of
        ok -> {cwd, erx_text(erx_path:target_place(Action))};
        {resume, 1, Reply} -> erx_cwd(erx_resume(Action, Reply));
        Error -> Error
    end;
erx_cwd({empty_root, Place}) ->
    {cwd, erx_text(Place)};
erx_cwd({error, _} = Error) ->
    Error;
erx_cwd(_Elsewhere) ->
    {error, eio}.

%% set_cwd's answer on an image: a directory, its last link followed, or enotdir.
erx_image_cwd({passed, directory}) -> ok;
erx_image_cwd({passed, _}) -> {error, enotdir};
erx_image_cwd({stopped, Reply}) -> {resume, 1, Reply}.

%% set_cwd's answer on /tmp: a directory the walk passed is erx_core_file's to judge,
%% since the tree keeps a mode whose search bit chdir needs.
erx_core_cwd(Entry, Where, {passed, directory}) -> erx_core_file:set_cwd(erx_core_where(Entry, Where));
erx_core_cwd(_Entry, _Where, Walked) -> erx_image_cwd(Walked).

erx_cwd_on_release({[], ok}) -> ok;
erx_cwd_on_release({[_ | _] = Kinds, ok}) ->
    case erx_last(Kinds) of
        directory -> ok;
        _ -> {error, enotdir}
    end;
erx_cwd_on_release({_Kinds, {error, Reason}}) -> {error, Reason};
erx_cwd_on_release({error, Reason}) -> {error, Reason}.

%% A place as text: / and each name.
erx_text([]) -> <<"/">>;
erx_text(Names) -> iolist_to_binary([[<<"/">>, Name] || Name <- Names]).

%% Error step 5's identity of the directory a path reaches, its last link followed, or
%% none when it lies on no grant or reaching it fails, so two failures never compare as
%% one directory.
erx_identity(Encoded) ->
    case erx_do(Encoded, lookup, ?ERX_FOLLOW, #{release => fun(_) -> none end,
                                                remote => fun erx_file_remote:identity/2,
                                                core => fun erx_core_file:identity/1,
                                                image => fun(_, _) -> none end}) of
        {Pid, Tree, QidPath} -> {Pid, Tree, QidPath};
        _ -> none
    end.

%% erXos: the cap of the domain's /tmp in bytes, the tmp field of the runtime's startup
%% limits (design-tmp.md, Starting and mounting), for erx_ns.
erx_tmp_limit() ->
    erx_tmp_limit_nif().

%% erXos: the runtime's namespace table as a resolution uses it (design-files.md,
%% Building, binding and mounting): the mounts, each of a facet on the grant the
%% domain's facet registry, erx_facets, holds for it now, or ended when it
%% holds none (erx_facets:table/1). It is read at each resolution, so a re-grant
%% serves the next lookup.
erx_table() ->
    erx_facets:table(erx_mounts()).

%% erXos: the mounts as erx_ns keeps them: the persistent term erx_ns's process alone
%% writes, or until it writes one the boot table, the domain's local entries. These are
%% the release slice at /, /tmp in the runtime's file core (erx_core_file), and each EROFS image where its release names it, of which
%% the boot information names none yet; erx_ns:mount/3 mounts the session's package
%% as {erofs, app}, which erx_ns's process opens with erx_verity:open_file/3.
erx_mounts() ->
    persistent_term:get(erx_ns, [#{point => [], provider => release, root => [], rights => ro},
                                 #{point => [<<"tmp">>], provider => core, root => [], rights => rw}]).


release_walk_nif(_Names) ->
    erlang:nif_error(undef).
erx_set_cwd_nif(_Path) ->
    erlang:nif_error(undef).
erx_tmp_limit_nif() ->
    erlang:nif_error(undef).

write_file(Filename, Bytes) ->
    write_file(Filename, Bytes, []).
%% erXos: the file may be a server's, whose descriptor names erx_file_remote.
write_file(Filename, Bytes, Modes) ->
    case open(Filename, [write, binary | Modes]) of
        {ok, #file_descriptor{module = Module} = Fd} ->
            Result = Module:write(Fd, Bytes),
            Module:close(Fd),
            Result;
        {error, Reason} ->
            {error, Reason}
    end.

%%
%% Filesystem operations
%%

read_link(Name) -> read_link_1(Name, false).
read_link_all(Name) -> read_link_1(Name, true).

read_link_1(Name, AcceptRawNames) ->
    try erx_do(encode_path(Name), lookup, ?ERX_NOFOLLOW,
               #{release => fun read_link_nif/1, remote => fun erx_file_remote:read_link/2,
                 core => fun erx_core_file:read_link/1, image => fun erx_erofs:read_link/2}) of
        {ok, RawName} -> translate_raw_name(RawName, AcceptRawNames);
        {error, Reason} -> {error, Reason}
    catch
        error:badarg -> {error, badarg}
    end.

translate_raw_name(RawName, SilentFailure) ->
    case decode_path(RawName) of
        Converted when is_list(Converted) -> {ok, Converted};
        {error, _Reason} when SilentFailure =:= false -> {error, einval};
        {error, _Reason} when SilentFailure =:= true -> {ok, RawName}
    end.

list_dir(Name) -> list_dir_1(Name, true).
list_dir_all(Name) -> list_dir_1(Name, false).

%% erXos: a directory lists its provider's names and the mount points directly below it
%% (erx_path:listing/3), from the one table the path resolved over.
list_dir_1(Name, SkipInvalid) ->
    Table = erx_table(),
    try erx_do_at(encode_path(Name), lookup, ?ERX_FOLLOW, Table,
                  #{release => fun list_dir_nif/1, remote => fun erx_file_remote:list_dir/2,
                    core => fun erx_core_file:list_dir/1,
                    image => fun erx_erofs:list_dir/2}) of
        {Action, {ok, RawNames}} ->
            list_dir_convert(erx_path:listing(Action, RawNames, Table), SkipInvalid, []);
        {_, {error, Reason}} ->
            {error, Reason}
    catch
        error:badarg -> {error, badarg}
    end.

list_dir_convert([], _SkipInvalid, Result) ->
    {ok, Result};
list_dir_convert([RawName | Rest], SkipInvalid, Result) ->
    case decode_path(RawName) of
        Converted when is_list(Converted) ->
            list_dir_convert(Rest, SkipInvalid, [Converted | Result]);
        {error, _} when SkipInvalid =:= false ->
            list_dir_convert(Rest, SkipInvalid, [RawName | Result]);

        %% If the filename cannot be converted, return error or ignore with
        %% optional error logger warning depending on +fn{u|a}{i|e|w} emulator
        %% switches.
        {error, ignore} ->
            list_dir_convert(Rest, SkipInvalid, Result);
        {error, warning} ->
            %% This is equal to calling logger:warning/3 which
            %% we don't want to do from code_server during system boot.
            %% We don't want to call logger:timestamp() either.
            catch logger ! {log,warning,"Non-unicode filename ~p ignored\n", [RawName],
                          #{pid=>self(),
                            gl=>group_leader(),
                            time=>os:system_time(microsecond),
                            error_logger=>#{tag=>warning_msg}}},
            list_dir_convert(Rest, SkipInvalid, Result);
        {error, _} ->
            {error, {no_translation, RawName}}
    end.

read_file_info(Filename) ->
    read_info_1(Filename, 1, local).
read_file_info(Filename, Opts) ->
    read_info_1(Filename, 1, proplist_get_value(time, Opts, local)).

read_link_info(Name) ->
    read_info_1(Name, 0, local).
read_link_info(Name, Opts) ->
    read_info_1(Name, 0, proplist_get_value(time, Opts, local)).

read_info_1(Name, FollowLinks, TimeType) ->
    try
        Encoded = encode_path(Name),
        case erx_info(Encoded, FollowLinks) of
            {error, Reason} -> {error, Reason};
            #file_info{type = symlink, access = undefined} = FileInfo ->
                {ok, adjust_times(FileInfo#file_info{access = erx_link_access(Encoded)}, TimeType)};
            FileInfo -> {ok, adjust_times(FileInfo, TimeType)}
        end
    catch
        error:_ -> {error, badarg}
    end.

%% erXos: a path's #file_info{}, its last link followed when FollowLinks is 1.
erx_info(Encoded, FollowLinks) ->
    erx_do(Encoded, lookup, erx_info_flags(FollowLinks), erx_info_ops(FollowLinks)).

erx_info_flags(FollowLinks) -> #{follow => FollowLinks =:= 1, willbedir => false}.

erx_info_ops(FollowLinks) ->
    #{release => fun(Names) -> read_info_nif(Names, FollowLinks) end,
      remote => fun(Grant, Where) -> erx_file_remote:read_file_info(Grant, Where, FollowLinks =:= 1) end,
      core => fun erx_core_file:read_file_info/1,
      image => fun erx_erofs:file_info/2}.

%% erXos: a link's own record takes the access of the file it leads to, as stock's
%% access(2) follows links, or none when that is a link again or is not reached.
erx_link_access(Encoded) ->
    case erx_info(Encoded, 1) of
        #file_info{type = Type, access = Access} when Type =/= symlink -> Access;
        _ -> none
    end.

read_handle_info(Fd) ->
    read_handle_info(Fd, []).
read_handle_info(#file_descriptor{module = Module} = Fd, Opts) when ?ERX_FILE(Module) ->
    Module:read_handle_info(Fd, Opts);
read_handle_info(Fd, Opts) ->
  read_handle_info_1(Fd, proplist_get_value(time, Opts, local)).

read_handle_info_1(Fd, TimeType) ->
    try
        #{ handle := FRef } = get_fd_data(Fd),
        case read_handle_info_nif(FRef) of
            {error, Reason} -> {error, Reason};
            FileInfo -> {ok, adjust_times(FileInfo, TimeType)}
        end
    catch
        error:_ -> {error, badarg}
    end.

adjust_times(FileInfo, posix) ->
    FileInfo;
adjust_times(FileInfo, TimeType) ->
    CTime = from_posix_seconds(FileInfo#file_info.ctime, TimeType),
    MTime = from_posix_seconds(FileInfo#file_info.mtime, TimeType),
    ATime = from_posix_seconds(FileInfo#file_info.atime, TimeType),
    FileInfo#file_info{ ctime = CTime,
                        mtime = MTime,
                        atime = ATime }.

write_file_info(Filename, Info) ->
    write_file_info_1(Filename, Info, local).
write_file_info(Filename, Info, Opts) ->
    write_file_info_1(Filename, Info, proplist_get_value(time, Opts, local)).

write_file_info_1(Filename, Info, TimeType) ->
    #file_info{ mode = Modes,
                uid = Uid,
                gid = Gid,
                atime = ATime0,
                mtime = MTime0,
                ctime = CTime0} = Info,
    try
        % ATime and/or MTime might be undefined
        %  - use localtime() for atime, if atime is undefined
        %  - use atime as mtime if mtime is undefined
        %  - use mtime as ctime if ctime is undefined
        ATime = file_info_convert_atime(ATime0, TimeType),
        MTime = file_info_convert_mtime(MTime0, ATime, TimeType),
        CTime = file_info_convert_ctime(CTime0, MTime, TimeType),
        EncodedName = encode_path(Filename),

        %% This is a bit ugly but we need to handle partial failures the same
        %% way the old driver did.
        %% erXos: on a grant erx_file_remote sends the steps with the times worked
        %% out here.
        Remote = fun(Grant, Where) ->
                         erx_file_remote:write_file_info(Grant, Where, Info#file_info{atime = ATime, mtime = MTime})
                 end,
        Core = fun(Where) -> erx_core_file:write_file_info(Where, Info#file_info{atime = ATime, mtime = MTime}) end,
        case erx_do(EncodedName, lookup, ?ERX_FOLLOW, #{release => fun(Names) -> {release, Names} end,
                                                         remote => Remote, core => Core}) of
            {release, Names} ->
                throw_on_error(set_owner(Names, Uid, Gid)),
                throw_on_error(set_permissions(Names, Modes)),
                throw_on_error(set_time(Names, ATime, MTime, CTime));
            Answer ->
                Answer
        end
    catch
        throw:Reason -> {error, Reason};
        error:_ -> {error, badarg}
    end.

set_owner(EncodedName, Uid, undefined) ->
    set_owner(EncodedName, Uid, -1);
set_owner(EncodedName, undefined, Gid) ->
    set_owner(EncodedName, -1, Gid);
set_owner(EncodedName, Uid, Gid) ->
    set_owner_nif(EncodedName, Uid, Gid).
set_owner_nif(_Path, _Uid, _Gid) ->
    erlang:nif_error(undef).

set_permissions(_EncodedName, undefined) ->
    ok;
set_permissions(EncodedName, Permissions) ->
    set_permissions_nif(EncodedName, Permissions).
set_permissions_nif(_Path, _Permissions) ->
    erlang:nif_error(undef).

set_time(EncodedName, ATime, MTime, CTime) ->
    set_time_nif(EncodedName, ATime, MTime, CTime).
set_time_nif(_Path, _ATime, _MTime, _CTime) ->
    erlang:nif_error(undef).

throw_on_error(ok) -> ok;
throw_on_error({error, enotsup}) -> ok;
throw_on_error({error, Reason}) -> throw(Reason).

file_info_convert_atime(ATime, TimeType) when ATime =/= undefined ->
    to_posix_seconds(ATime, TimeType);
file_info_convert_atime(undefined, local) ->
    to_posix_seconds(erlang:localtime(), local);
file_info_convert_atime(undefined, universal) ->
    to_posix_seconds(erlang:universaltime(), universal);
file_info_convert_atime(undefined, posix) ->
    erlang:universaltime_to_posixtime(erlang:universaltime()).

file_info_convert_mtime(undefined, ATime, _TimeType) ->
    ATime;
file_info_convert_mtime(MTime, _ATime, TimeType) ->
    to_posix_seconds(MTime, TimeType).

file_info_convert_ctime(undefined, MTime, _TimeType) ->
    MTime;
file_info_convert_ctime(CTime, _MTime, TimeType) ->
    to_posix_seconds(CTime, TimeType).

%% This is only relevant on Windows, so we assume that format to simplify the
%% internals.
get_cwd([Letter, $:]) when Letter >= $A, Letter =< $Z ->
    get_dcwd(Letter - $A + 1);
get_cwd([Letter, $:]) when Letter >= $a, Letter =< $z ->
    get_dcwd(Letter - $a + 1);
get_cwd([_|_]) ->
    {error, einval};
get_cwd(_) ->
    {error, badarg}.
get_dcwd(Index) ->
    try get_device_cwd_nif(Index) of
        {ok, RawPath} -> {ok, decode_path(RawPath)};
        {error, Reason} -> {error, Reason}
    catch
        error:badarg -> {error, badarg}
    end.

get_cwd() ->
    try get_cwd_nif() of
        {ok, RawPath} -> {ok, decode_path(RawPath)};
        {error, Reason} -> {error, Reason}
    catch
        error:badarg -> {error, badarg}
    end.
%% erXos: the working directory changes only here (design-files.md, Erlang clients): the
%% path resolves as chdir resolves it, its last link followed, and the place it reached,
%% once a directory is found there, is stored only when erx_path:cwd/1 reads it as a
%% place, so a relative path is always read from one.
set_cwd(Path) ->
    try
        case is_path_translatable(Path) of
            true ->
                case erx_cwd(erx_resolve(encode_path(Path), lookup, ?ERX_FOLLOW, erx_table())) of
                    {cwd, Reached} ->
                        case erx_path:cwd(Reached) of
                            {ok, _Place} -> erx_set_cwd_nif(Reached);
                            error -> {error, einval}
                        end;
                    Answer ->
                        Answer
                end;
            false -> {error, no_translation}
        end
    catch
        error:badarg -> {error, badarg}
    end.

delete(Path) ->
    try
        %% Error steps 2 to 4: a last "." or ".." (einval) and a directory (eisdir) are
        %% eperm, as kern_funlinkat and stock's efile_del_file turn them, and so is a top.
        case erx_do(encode_path(Path), delete, ?ERX_NOFOLLOW,
                    #{release => fun del_file_nif/1, remote => fun erx_file_remote:delete/2,
                      core => fun erx_core_file:delete/1,
                      top => {error, eperm}}) of
            {error, Reason} when Reason =:= einval; Reason =:= eisdir -> {error, eperm};
            Answer -> Answer
        end
    catch
        error:badarg -> {error, badarg}
    end.

rename(Source, Destination) ->
    try
        {EncodedSource, EncodedDestination} = {encode_path(Source), encode_path(Destination)},
        case EncodedSource of
            <<"/", 0>> -> {error, einval};
            _ ->
                Table = erx_table(),
                Resolve = fun(Encoded, Op, Flags) -> erx_resolve(Encoded, Op, Flags, Table) end,
                case erx_rename(Resolve, EncodedSource, Resolve, EncodedDestination) of
                    {error, enotempty} -> {error, eexist};
                    Answer -> Answer
                end
        end
    catch
        error:badarg -> {error, badarg}
    end.

%% erXos: rename's two paths on one table (design-files.md, Erlang clients). Step 1 of
%% the errors, a source written "/", answers einval above, before the source is resolved,
%% the one place a path's text as written is read. A source that is an entry's top
%% answers ebusy before the destination is resolved, as kern_renameat answers. The source
%% is settled first, its last name walked, so that the destination's missing last name
%% written with a trailing "/" may be made only for a directory (WILLBEDIR), and the
%% destination's degenerate "/" answers einval for a directory, as kern_renameat sets
%% the one and turns the other. A path on a read-only entry, the release's included, answers erofs once its
%% directory is walked, before its last name is looked up, as FreeBSD's lookup refuses
%% DELETE's and RENAME's last name on a read-only mount. Resolve and ResolveTo resolve
%% the source and the destination with an operation and its flags: the runtime's own, or
%% a native program's from each path's own place (erx_call_at/3).
%% rename/2 turns enotempty into eexist (step 4).
erx_rename(Resolve, Source0, ResolveTo, Destination) ->
    Source = Resolve(Source0, delete, ?ERX_NOFOLLOW),
    case erx_read_only(Source) orelse erx_settle(Source, nofollow) of
        true ->
            erx_refused(Source);
        {{error, _} = Error, _} ->
            Error;
        {{top, _}, _} ->
            {error, ebusy};
        {From, Kind} ->
            Directory = Kind =:= directory,
            To = case ResolveTo(Destination, rename, #{follow => false, willbedir => Directory}) of
                     {error, eisdir} when Directory -> {error, einval};
                     Resolved -> Resolved
                 end,
            case erx_read_only(To) orelse erx_two(From, To, #{release => fun rename_nif/2,
                                                              remote => fun erx_file_remote:rename/3,
                                                              core => fun erx_core_file:rename/2,
                                                              top => {error, ebusy}}) of
                true -> erx_refused(To);
                Answer -> Answer
            end
    end.

%% Whether a parent lies on an entry that takes no write.
erx_read_only({parent, #{provider := release}, _, _, _}) -> true;
erx_read_only({parent, #{rights := Rights}, _, _, _}) -> Rights =/= rw;
erx_read_only(_) -> false.

%% erofs for a read-only parent once its directory is walked, or the walk's failure.
erx_refused(Action) ->
    case erx_settle(Action, directory) of
        {{error, _} = Error, _} -> Error;
        _ -> {error, erofs}
    end.

make_dir(Path) ->
    try
        erx_do(encode_path(Path), create, #{follow => false, willbedir => true},
               #{release => fun make_dir_nif/1, remote => fun erx_file_remote:make_dir/2,
                 core => fun erx_core_file:make_dir/1,
                 image_exists => fun erx_eexist/1,
                 top => {error, eexist}})
    catch
        error:badarg -> {error, badarg}
    end.
del_dir(Path) ->
    try
        Encoded = encode_path(Path),
        case erx_do(Encoded, delete, ?ERX_NOFOLLOW,
                    #{release => fun del_dir_nif/1, remote => fun erx_file_remote:del_dir/2,
                      core => fun erx_core_file:del_dir/1, top => {error, ebusy}}) of
            {error, Full} when Full =:= enotempty; Full =:= eexist -> erx_working_directory(Encoded);
            Answer -> Answer
        end
    catch
        error:badarg -> {error, badarg}
    end.

%% erXos: error steps 4 and 5: a directory del_dir found full answers einval when it is
%% the working directory, as stock answers after it compares the stats of the path and of
%% ".", else eexist.
erx_working_directory(Encoded) ->
    {ok, Cwd} = get_cwd_nif(),
    case erx_identity(Encoded) of
        none -> {error, eexist};
        Identity ->
            case erx_identity(<<Cwd/binary, 0>>) of
                Identity -> {error, einval};
                _ -> {error, eexist}
            end
    end.
make_link(Existing, New) ->
    try
        %% erXos: the existing path, its last link followed, is settled before the new
        %% name is resolved, as kern_linkat looks it up first, so its failure answers,
        %% and a directory answers eperm before the new name is looked up, as
        %% kern_linkat_vp answers.
        {EncodedExisting, EncodedNew} = {encode_path(Existing), encode_path(New)},
        Table = erx_table(),
        case erx_settle(erx_resolve(EncodedExisting, lookup, ?ERX_FOLLOW, Table), follow) of
            {{error, _} = Error, _} ->
                Error;
            {_, directory} ->
                {error, eperm};
            {Linked, _} ->
                erx_two(Linked, erx_resolve(EncodedNew, create, ?ERX_NOFOLLOW, Table),
                        #{release => fun make_hard_link_nif/2, remote => fun erx_file_remote:make_link/3,
                          core => fun erx_core_file:make_link/2,
                          image_exists => fun erx_eexist/1,
                          top => {error, eexist}})
        end
    catch
        error:badarg -> {error, badarg}
    end.
make_symlink(Existing, New) ->
    try
        {Target, EncodedNew} = {encode_path(Existing), encode_path(New)},
        erx_do(EncodedNew, create, ?ERX_NOFOLLOW,
               #{release => fun(Names) -> make_soft_link_nif(Target, Names) end,
                 remote => fun(Grant, Where) -> erx_file_remote:make_symlink(Grant, Where, Target) end,
                 core => fun(Where) -> erx_core_file:make_symlink(Where, Target) end,
                 image_exists => fun erx_eexist/1,
                 top => {error, eexist}})
    catch
        error:badarg -> {error, badarg}
    end.

altname(Path) ->
    try altname_nif(encode_path(Path)) of
        {ok, RawPath} -> {ok, decode_path(RawPath)};
        Other -> Other
    catch
        error:badarg -> {error, badarg}
    end.

list_dir_nif(_Path) ->
    erlang:nif_error(undef).
read_link_nif(_Path) ->
    erlang:nif_error(undef).
read_info_nif(_Path, _FollowLinks) ->
    erlang:nif_error(undef).
make_hard_link_nif(_Existing, _New) ->
    erlang:nif_error(undef).
make_soft_link_nif(_Existing, _New) ->
    erlang:nif_error(undef).
rename_nif(_Source, _Destination) ->
    erlang:nif_error(undef).
make_dir_nif(_Path) ->
    erlang:nif_error(undef).
del_file_nif(_Path) ->
    erlang:nif_error(undef).
del_dir_nif(_Path) ->
    erlang:nif_error(undef).
get_device_cwd_nif(_DevicePath) ->
    erlang:nif_error(undef).
get_cwd_nif() ->
    erlang:nif_error(undef).
altname_nif(_Path) ->
    erlang:nif_error(undef).

%%
%% General helper functions.
%%

%% We know for certain that lists:reverse/2 is a BIF, so it's safe to use it
%% even though this module is preloaded.
reverse_list(List) -> lists:reverse(List, []).

proplist_get_value(_Key, [], Default) ->
    Default;
proplist_get_value(Key, [{Key, Value} | _Rest], _Default) ->
    Value;
proplist_get_value(Key, [Key | _Rest], _Default) ->
    true;
proplist_get_value(Key, [_Other | Rest], Default) ->
    proplist_get_value(Key, Rest, Default).

encode_path(Path) ->
    prim_file:internal_name2native(Path).
decode_path(NativePath) when is_binary(NativePath) ->
    prim_file:internal_native2name(NativePath).

is_path_translatable(Path) when is_list(Path) ->
    true;
is_path_translatable(Path) ->
    prim_file:is_translatable(Path).

%% We don't actually want this here
%%
%% We want to use posix time in all prim but erl_prim_loader makes that tricky
%% It is probably needed to redo the whole erl_prim_loader

from_posix_seconds(Seconds, universal) when is_integer(Seconds) ->
    erlang:posixtime_to_universaltime(Seconds);
from_posix_seconds(Seconds, local) when is_integer(Seconds) ->
    erlang:universaltime_to_localtime(erlang:posixtime_to_universaltime(Seconds)).

to_posix_seconds(Seconds, posix) when is_integer(Seconds) ->
    Seconds;
to_posix_seconds({_,_} = Datetime, universal) ->
    erlang:universaltime_to_posixtime(Datetime);
to_posix_seconds({_,_} = Datetime, local) ->
    erlang:universaltime_to_posixtime(erlang:localtime_to_universaltime(Datetime)).
