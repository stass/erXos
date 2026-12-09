%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_keys_dev).

-moduledoc """
The development build's key holder (docs/design-wifi.md, "Where the holder runs"): a
process of the WiFi domain over erx_wpa_holder's core, with the entries in the `keys`
file of the domain's own tree on the data volume. A stopgap: the release holder is a
purpose of the vault, and until then the PMKs and PTs sit unsealed in the file and in
this process, the residual docs/track/network-stack.dl records.

Each facet has its own entry, which names the facet itself: request/1, the station's
`wpa_key`, which erx_wifi_keys alone calls, and admin/1, `wpa_admin`, which only the
facet served to root's session calls (chokepoint `wpa-holder-through-its-facets`), so
no caller chooses its facet. The core refuses an operation of the other facet. The file is read once, at the start, at most one byte more
than the largest file the layout allows; a file that cannot be read or does not decode
is logged, with its rule and never its bytes, and every answer is then `unavailable`
until the domain starts again. A missing file is an empty holder only when its
directory, the domain's `wifi/` tree, is there: the holder starts after the tree's
mount, and one that finds no tree answers `unavailable` as for an unreadable file, so
it never takes the file for empty and replaces the real one at its next `set` (the
data-loss rule). A change is written whole, synced and renamed over the file by
erx_private_file, and answered once that has answered.

The process is `sensitive`, so a crash dump of the domain leaves out its state,
messages and stack ("What diagnostics carry"), and the report filter erx_report
rewrites what its end reports to names.
""".

-behaviour(gen_server).

-include("generated/erx_abi.hrl").

-export([start_link/1, request/1, admin/1]).
-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2]).

%% The holder call's deadline (docs/design-wifi.md, "Concurrency and ordering").
-define(CALL_MS, 2000).
%% The largest file the layout allows: the header and wifi_networks_max entries.
-define(FILE_MAX, (?ERX_WPA_KEYS_HEADER_SIZE + ?ERX_WIFI_NETWORKS_MAX * ?ERX_WPA_KEYS_ENTRY_SIZE)).

-doc """
Starts the holder over the `keys` file at Path, registered under this module's name.
""".
-spec start_link(file:filename_all()) -> {ok, pid()}.
start_link(Path) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, Path, []).

-doc """
The holder's answer to an operation of the station's facet, `wpa_key`, within the
holder call's deadline: `timeout` when it does not answer in time, and `unavailable`
when it is not running.
""".
-spec request(erx_wpa_holder:key_operation()) -> erx_wpa_holder:answer() | timeout.
request(Operation) ->
    call({wpa_key, Operation}).

-doc """
The holder's answer to an operation of the administrator's facet, `wpa_admin`, as
request/1 answers.
""".
-spec admin(erx_wpa_holder:admin_operation()) -> erx_wpa_holder:answer() | timeout.
admin(Operation) ->
    call({wpa_admin, Operation}).

%% The call's exit, whose reason carries the request, is dropped unread but for its
%% kind: the deadline's, `timeout`, or the holder's absence, `unavailable`.
call(Request) ->
    try
        gen_server:call(?MODULE, Request, ?CALL_MS)
    catch
        exit:{timeout, _} -> timeout;
        exit:_ -> {error, unavailable}
    end.

-doc false.
init(Path) ->
    process_flag(sensitive, true),
    {ok, #{path => Path, holder => erx_wpa_holder:unavailable()}, {continue, load}}.

-doc false.
handle_continue(load, #{path := Path} = State) ->
    erx_private_file:stale_removed(filename:dirname(Path), filename:basename(Path)),
    {noreply, State#{holder := loaded(Path)}}.

-doc false.
handle_call(Request, _From, #{path := Path, holder := Holder} = State) ->
    {reply, Answer, Next} = case erx_wpa_holder:request(Request, Holder) of
                                {publish, Bytes, Pending} ->
                                    erx_wpa_holder:published(written(Path, Bytes), Pending);
                                Reply ->
                                    Reply
                            end,
    {reply, Answer, State#{holder := Next}}.

-doc false.
handle_cast(_Message, State) ->
    {noreply, State}.

-doc false.
handle_info(_Message, State) ->
    {noreply, State}.

%% The holder of the file at Path: none when there is no file in the tree, and
%% unavailable, the rule no_tree, when the tree itself is not there. A holder started
%% before its tree is mounted must not take the missing file for an empty one, or its
%% next set would replace the keys file the mount then shows (the data-loss rule).
loaded(Path) ->
    Loaded = case read(Path) of
                 {ok, Bytes} -> erx_wpa_holder:loaded(Bytes);
                 {error, enoent} -> missing(filelib:is_dir(filename:dirname(Path)));
                 {error, _} = Error -> Error
             end,
    case Loaded of
        {ok, Holder} ->
            Holder;
        {error, Rule} ->
            logger:warning("wifi: the key holder's file ~ts not taken (~p); every holder answer is unavailable",
                           [Path, Rule]),
            erx_wpa_holder:unavailable()
    end.

%% The file's bytes, at most one more than the largest file, so a longer one fails
%% the decoder's length rule without being read whole.
read(Path) ->
    maybe
        {ok, File} ?= file:open(Path, [read, binary, raw]),
        try
            case file:read(File, ?FILE_MAX + 1) of
                eof -> {ok, <<>>};
                Read -> Read
            end
        after
            file:close(File)
        end
    end.

%% A missing file: an empty holder in its tree, no_tree without one.
missing(true) -> erx_wpa_holder:loaded(absent);
missing(false) -> {error, no_tree}.

written(Path, Bytes) ->
    case erx_private_file:install(Path, erx_private_file:suffix(), Bytes) of
        ok ->
            ok;
        {error, {unsynced, Reason}} = Error ->
            logger:warning("wifi: the key holder's file ~ts replaced, its directory not synced (~p)",
                           [Path, erx_report:reason_name(Reason)]),
            Error;
        {error, Reason} = Error ->
            logger:warning("wifi: the key holder's file ~ts not written (~p)",
                           [Path, erx_report:reason_name(Reason)]),
            Error
    end.
