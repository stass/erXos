%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_program).
-moduledoc """
A native program of the session as a port (docs/design-runtime.md, Programs
as ports): `start/1` opens a port on the `erx_program` driver, which makes
the program's budget, group, anchor and image and maps the image from the
session's release; it then hands the driver the program's startup message,
which the driver writes into the program's channel, and starts its first
thread. The port is linked to its
caller, its owner, as every port is, and the caller stays its owner: the
driver refuses `port_connect/2`, so no other process can take the program's
frames or its end. When the program's image ends, the
owner gets `{Port, {exit_status, N}}` and the port closes; `N` is what
`erx_prog:status/1` reads. Closing the port first, with `port_close/1` or
by the owner's exit, kills the program.

The owner, the program's handler, writes later frames with `send/2` and
receives each frame the program writes as `{erx_channel, Port, Frame}`, as
many as the program's credit allows (docs/design-programs.md, Credit).
`install/2` installs a pipe hand-off into the running program, and `stop/3`
stops the program's anchor with a status of the handler's choice.

The driver makes every decision (erx_program_core.c); this module builds
the startup message with the program protocol's generated grammar
(erx_prog_grammar), writes the spec into the port's command, names what each
frame it sends gives the program's credit, and reads how each step ended.
""".

-export([start/1, send/2, install/2, stop/3, slots/1, data_read/3, data_write/3, replace_table/2,
         file_label/1, open_core/5, set_cwd/2, place/2]).

%% The driver's port_control commands (?ERX_PROGRAM_CONTROL_*), the reply slot
%% of a send that answers no request (?ERX_PROGRAM_SEND_NO_REPLY) and each
%% grant's kind (?ERX_PROGRAM_GRANT_*) are abi/erx_abi.txt's.
-include("generated/erx_abi.hrl").
-define(IS_NUMBER(N), (is_integer(N) andalso N >= 1 andalso N =< 16#ffffffff)).
%% A data copy's slot and count, each a 64-bit word of its command.
-define(IS_WORD(W), (is_integer(W) andalso W >= 0 andalso W =< 16#ffffffffffffffff)).
%% A program's budget, in pages, when the spec names none.
-define(DEFAULT_GUARANTEE, 0).
-define(DEFAULT_CAP, 4096).
%% The data area's 64 KiB slots when the spec names none (docs/design-programs.md).
-define(DEFAULT_SLOTS, 4).
%% The data area's value the check builds the message with, before the driver gives
%% the real one: the largest capability value, whose encoding is the longest any value
%% has. The frame bound counts every capability at its longest encoding
%% (docs/design-programs.md), so the verdict depends on the spec alone, and the
%% message built with the real value is never larger than the one checked.
-define(LONGEST_CAP, 16#ffffffffffffffff).
%% What the startup message takes from the spec as it is.
-define(MESSAGE_KEYS, [ppid, pgid, argv, env, cwd, spawn, sigmask, sigignore, umask, uid]).
%% The most terms holes/1 walks in one hand-off's descriptor: sixteen for each copy a
%% hand-off may hold, more than any descriptor the pipe server makes (erx_pipe:step/2's
%% and erx_pipe_srv's hand_term/2) spends on each.
-define(HOLES_WALK_MAX, 16 * ?ERX_PIPE_HAND_COPIES_MAX).
%% A window's buffer: a lease's number, and its pages, which the buffer place holds
%% (docs/design-display.md, The pixel area).
-define(IS_LEASE(L), (is_integer(L) andalso L >= 1 andalso L =< 16#ffffffffffffffff)).
-define(IS_MEM_PAGES(P), (is_integer(P) andalso P >= 1 andalso P =< ?ERX_PROG_MEM_BYTES div ?ERX_PAGE_SIZE)).

-doc """
Starts the program `Spec` names and returns its port, or `{error, Reason}`.

`Spec` holds `image`, the program's path in the session's release
(`<<"bin/exit42">>`); `pid`, `ppid` and `pgid`, its process id, its
parent's and its process group's; `argv` and `env`, lists of binaries, each
`env` entry `<<"NAME=value">>`; `cwd`, its absolute working directory;
`spawn`, whether a spawn started it; `sigmask` and `sigignore`, lists of
signal names (`sigterm`); `umask`; and `uid`, the session principal's
number, 1 to 2^31-1, which every user and group id of the program
answers. It may hold `guarantee` and `cap`,
its budget in pages, `slots`, its data area's 64 KiB slots (4 by default),
and `fds`, its descriptors, `[]` by default: at most one window's buffer,
`{N, {mem, Lease, Pages}}`, a lease the caller holds of the buffer's
`Pages`, which the program finds as descriptor `N`, mapped at the buffer
place (docs/design-display.md, The pixel area), pipe ends, each
`{N, {pipe_hand, Number, Descriptor}}`, the pipe server's hand-off `Number`
to the caller, from 1 to 2^64-1, whose `Descriptor` writes each capability
value as `{hand, I}`, the `I` running from 1 to their count, each once
(docs/design-pipes.md, Hand-offs), core opens, each `{N, {core_share, Label,
Number}}`, the open `Number` of the image whose label in the session's file
core is `Label`, from 1 to 2^64-1, which the start shares as a new open of the
program's image right after the image starts, and descriptors that name no capability,
an open of the handler's table, `{N, {file, Open, Access}}` or `{N, {dir, Open}}`,
`{N, {dup, M}}` and `{N, null}`, carried as given. Its file calls start
(docs/design-file-requests.md, One resolver) with `table`, its narrowed
namespace table, `[]` by default, each entry `#{point, root, rights,
provider}` and optionally `dev`, an entry of provider `core` a tree of the
session's file core and any other an owner's; `place`, its working
directory as plain names, `[]` by default; and the domain's one user
and group, 0. The caller becomes the port's owner, so
only a lease it holds is taken; a lease the start does not take stays held,
for the caller to give back. The driver takes each hand-off and installs its
copies, and the startup message carries the descriptor with each `{hand, I}`
replaced by the value the `I`-th copy took in the program's table, and each
core share as `{core, Index, Generation, Access}`, the new open's row, its
generation and its description's access, never more than the shared open's. These make
the startup message the program receives before `main`
(docs/design-programs.md, The startup message).

`Reason` is `e2big` for a message whose strings are too large, as the
grammar of the program protocol bounds them, and `einval` for any other
value the message refuses, a pid outside 2..2^31-1 among them; otherwise it
is the kernel status, e-prefixed, of the step that refused the program:
`einval` for an image the session's release does not hold or a `guarantee`
above the `cap`, `enotsup` where the backend cannot run programs, and
`einval` for a hand-off the pipe NIF does not answer to the caller for this
program, or whose copies do not match its descriptor. A core share the file
core refuses is its own errno: `ebadf` for a number the image `Label` does
not hold, `enfile` past the programs' pool, `emfile` past the program's
opens. A spec of the wrong
shape is `badarg`, as is an image holding a 0 byte, a `guarantee`, `cap` or
`slots` that is not a natural number, or `fds` other than a list of at most
one `mem` entry, with `N` from 0 to 1023, `Lease` from 1 to 2^64-1 and
`Pages` from 1 to the pages of `prog_mem_bytes`, and of hand-offs of that
form; a lease the start cannot take, one not held by the caller or of other
pages, is `einval`; a core share of `Label` 0 or past 64 bits is `badarg`; a `slots` outside 1..16 is `einval`, as the message
refuses it.
""".
-spec start(#{image := binary(), pid := non_neg_integer(), ppid := pos_integer(),
              pgid := pos_integer(), argv := [binary()], env := [binary()], cwd := binary(),
              spawn := boolean(), sigmask := [atom()], sigignore := [atom()],
              umask := non_neg_integer(), uid := pos_integer(), guarantee => non_neg_integer(),
              cap => non_neg_integer(), slots => pos_integer(),
              table => erx_path:table(), place => [binary()],
              fds => [{non_neg_integer(), {mem, pos_integer(), pos_integer()} |
                                          {pipe_hand, pos_integer(), term()} |
                                          {core_share, pos_integer(), non_neg_integer()} |
                                          {file, non_neg_integer(), read | write | read_write} |
                                          {dir, non_neg_integer()} | {dup, non_neg_integer()} | null}]}) ->
          port() | {error, atom()}.
start(#{image := Image, pid := Pid} = Spec) when is_binary(Image), is_integer(Pid), Pid >= 0 ->
    %% The command is a C string, which a 0 byte would cut short.
    has_nul(Image) andalso erlang:error(badarg, [Spec]),
    Guarantee = maps:get(guarantee, Spec, ?DEFAULT_GUARANTEE),
    Cap = maps:get(cap, Spec, ?DEFAULT_CAP),
    Slots = maps:get(slots, Spec, ?DEFAULT_SLOTS),
    Fds = fds(maps:get(fds, Spec, [])),
    case natural(Guarantee) andalso natural(Cap) andalso natural(Slots) andalso Fds =/= badarg of
        true -> ok;
        false -> erlang:error(badarg, [Spec])
    end,
    %% The message is checked whole before anything is made, every capability value at its
    %% longest, each distinct, since the message refuses a value named twice.
    {Buffer, Hands, Shares} = Fds,
    Longest = longest(Hands, ?LONGEST_CAP - 2),
    %% A share's stand-in is the longest core open the message takes, read and write.
    Widest = [{N, 16#ffffffff, 16#ffffffff, read_write} || {N, _From, _Number} <- Shares],
    case frame(Spec, {?LONGEST_CAP, ?LONGEST_CAP - 1}, Slots, {Buffer, Longest, Widest}) of
        {ok, _} -> open(Spec, Image, Pid, Guarantee, Cap, Slots, Fds);
        {error, _} = Refused -> Refused
    end;
start(Spec) ->
    erlang:error(badarg, [Spec]).

%% The driver's command is
%% "erx_program Pid Guarantee Cap Slots Lease Pages Hands Number... Shares (From Open)...
%% Start Image", Start what the image's file calls start with (file_start/1), Lease and
%% Pages 0 with no buffer, Hands the count of the hand-offs' numbers that follow, Shares
%% the count of the core opens' pairs that follow, each its holder's label and its number, the
%% image last since it is the one field that may hold a space. A port whose start failed
%% is open with nothing made, and is closed here. A data area's value of cap_null, which
%% the grammar refuses, closes the port as a refusal of the driver's does, which kills the
%% program, and so does an answer whose copies do not match the hand-offs' descriptors.
open(Spec, Image, Pid, Guarantee, Cap, Slots, {Buffer, Hands, Shares}) ->
    {Lease, Pages} = case Buffer of
                         none -> {0, 0};
                         {_N, L, P} -> {L, P}
                     end,
    Command = iolist_to_binary([<<"erx_program ">>, integer_to_binary(Pid), $\s,
                                integer_to_binary(Guarantee), $\s, integer_to_binary(Cap), $\s,
                                integer_to_binary(Slots), $\s, integer_to_binary(Lease), $\s,
                                integer_to_binary(Pages), $\s, integer_to_binary(length(Hands)), $\s,
                                [[integer_to_binary(Number), $\s] || {_, Number, _, _} <- Hands],
                                integer_to_binary(length(Shares)), $\s,
                                [[integer_to_binary(From), $\s, integer_to_binary(Number), $\s]
                                 || {_, From, Number} <- Shares],
                                file_start(Spec), Image]),
    Port = open_port({spawn_driver, Command}, [binary]),
    case port_control(Port, ?ERX_PROGRAM_CONTROL_STARTED, []) of
        <<"ok", Data:64, Gate:64, Rest/binary>> ->
            case started(Hands, Rest) of
                {ok, Filled, Tail} ->
                    case shared(Shares, Tail) of
                        {ok, Opens} -> built(Port, frame(Spec, {Data, Gate}, Slots, {Buffer, Filled, Opens}));
                        error -> built(Port, {error, einval})
                    end;
                error -> built(Port, {error, einval})
            end;
        Refused ->
            refused(Port, Refused)
    end.

%% Writes the startup message the start's answer completed, or closes the port, which
%% kills the program, when the message refused that answer.
built(Port, {ok, Frame}) ->
    run(Port, Frame);
built(Port, {error, _} = Refused) ->
    port_close(Port),
    Refused.

%% The hand-offs with stand-ins for their copies' values, counting down from Next: below the
%% data area's, and each of the longest encoding, as any value above 2^63 is.
longest([{N, _, Count, Descriptor} | Hands], Next) ->
    [{N, Count, Descriptor, lists:seq(Next, Next - Count + 1, -1)} | longest(Hands, Next - Count)];
longest([], _) ->
    [].

%% Each hand-off of STARTED's answer after the data area's and the file gate's values, in the spec's order: the
%% count of its copies, 32 bits, and each copy's value, 64 bits. Each count must be the one
%% its descriptor names; the shares' part of the answer follows the last.
started([{N, _, Count, Descriptor} | Hands], <<Count:32, Values:(8 * Count)/binary, Rest/binary>>) ->
    case started(Hands, Rest) of
        {ok, Filled, Tail} -> {ok, [{N, Count, Descriptor, words(Values)} | Filled], Tail};
        error -> error
    end;
started([], Tail) ->
    {ok, [], Tail};
started(_, _) ->
    error.

%% Each share of STARTED's answer after the hand-offs, in the spec's order: the child's new
%% open, 64 bits, its generation in the high 32 and its row in the low, and the description's
%% access, 32 bits, as {N, Index, Generation, Access}; nothing may follow the last.
shared([{N, _From, _Number} | Shares], <<Generation:32, Index:32, Bits:32, Rest/binary>>) ->
    case {access(Bits), shared(Shares, Rest)} of
        {error, _} -> error;
        {_, error} -> error;
        {Access, {ok, Opens}} -> {ok, [{N, Index, Generation, Access} | Opens]}
    end;
shared([], <<>>) ->
    {ok, []};
shared(_, _) ->
    error.

access(?ERX_FILE_ACCESS_MODE_READ) -> read;
access(?ERX_FILE_ACCESS_MODE_WRITE) -> write;
access(?ERX_FILE_ACCESS_MODE_READ bor ?ERX_FILE_ACCESS_MODE_WRITE) -> read_write;
access(_) -> error.

%% Writes the startup message with the data area's and the file gate's values, then starts the first
%% thread. The message is the channel's first frame, so the driver is never busy
%% with an earlier one.
run(Port, Frame) ->
    case send(Port, Frame) of
        ok ->
            case port_control(Port, ?ERX_PROGRAM_CONTROL_RUN, []) of
                <<"ok">> -> Port;
                Refused -> refused(Port, Refused)
            end;
        {error, _} = Refused ->
            port_close(Port),
            Refused
    end.

-doc """
Writes `Frame`, a term of the program protocol, into the program's channel,
and never waits (docs/design-runtime.md, Programs as ports). `ok` once the
driver has taken the frame, which it writes as the program frees room; `busy`
while it still holds part of an earlier frame, when the caller keeps `Frame`
owed, writes nothing newer and sends it again at `{erx_channel_room, Port}`.
`{error, einval}` when the program has ended, the frame is larger than the
protocol's bound, a reply's slot holds no request, or the notices the frame
would make due pass their bound; `{error, enomem}` when the session has no
memory for it.

The frame's bytes and what it gives the program's credit come from the same
term (`grants/1`), so they cannot disagree. A term whose grants it cannot read,
one of no frame to the program or one carrying a descriptor or report of a
kind the protocol lacks or a pipe number outside 1..2^32-1, raises
`function_clause`: the handler builds every frame with the protocol's grammar
module and checks each value from beyond it there, so such a term is the
handler's bug. The program checks every frame's form.
""".
-spec send(port(), term()) -> ok | busy | {error, atom()}.
send(Port, Frame) ->
    {Reply, Grants} = grants(Frame),
    Payload = [Reply, <<(length(Grants)):32>>, [grant(G) || G <- Grants], encoded(Frame)],
    case port_control(Port, ?ERX_PROGRAM_CONTROL_SEND, Payload) of
        <<"ok">> -> ok;
        <<"busy">> -> busy;
        <<$e, _/binary>> = Status -> {error, binary_to_atom(Status)}
    end.

-doc """
Installs `Hand`, the pipe server's hand-off `{pipe_hand, Number, Term}` to the
caller, into the running program (docs/design-pipes.md, Hand-offs): the
driver takes it only when the caller is both the port's owner and the
hand-off's, binds the doorbell of the end it gives to the program's group,
passes its copies into the program's table, and lets it go. `{ok, Filled}`,
`Term` with each `{hand, I}` replaced by the value the `I`-th copy took,
for the caller to send in the frame that names them; `{error, einval}` for a
caller or a hand-off the driver refuses, or copies that do not match `Term`;
`{error, edead}` once the program is ending; `{error, enomem}`; or the
error of the doorbell's bind, which comes before any copy is passed. Each of
those leaves the program as it was. A pass the kernel interface refuses
comes after copies may be in the program's table, so the driver stops the
program with `256 + SIGKILL` and the pass's error is the answer: no copy
outlives the failure in a running image. A failed install names nothing to
the program. A `Number` outside 1..2^64-1, or a `Term` whose `{hand, I}` do
not run from 1 to their count, each once, is `badarg`.
""".
-spec install(port(), {pipe_hand, pos_integer(), term()}) -> {ok, term()} | {error, atom()}.
install(Port, {pipe_hand, Number, Term} = Hand) ->
    Count = case hand_count(Number, Term) of
                badarg -> erlang:error(badarg, [Port, Hand]);
                Counted -> Counted
            end,
    %% The driver refuses a hand-off of another count before any copy reaches the
    %% program, so its answer holds a value for each {hand, I}; any other length is
    %% the driver's bug, a case_clause here.
    case port_control(Port, ?ERX_PROGRAM_CONTROL_INSTALL, <<Number:64, Count:64>>) of
        <<"ok", Values/binary>> when byte_size(Values) =:= 8 * Count ->
            {ok, fill(Term, list_to_tuple(words(Values)))};
        <<$e, _/binary>> = Refused ->
            {error, binary_to_atom(Refused)}
    end;
install(Port, Hand) ->
    erlang:error(badarg, [Port, Hand]).

-doc """
Stops the program's anchor, and with it the program, with `Status`, which its
end reports as `{Port, {exit_status, Status}}` (docs/design-runtime.md,
Signals): `ok`, or `{error, einval}` when the program has already ended. The
handler stops a program whose frame its grammar refuses with `256 + SIGSYS`.
""".
-spec stop(port(), anchor, 0..16#ffffffff) -> ok | {error, atom()}.
stop(Port, anchor, Status) when is_integer(Status), Status >= 0, Status =< 16#ffffffff ->
    case port_control(Port, ?ERX_PROGRAM_CONTROL_STOP, <<Status:64>>) of
        <<"ok">> -> ok;
        <<$e, _/binary>> = Refused -> {error, binary_to_atom(Refused)}
    end.

-doc "The data area's slots a start of `Spec` makes: its `slots`, 4 by default.".
-spec slots(map()) -> term().
slots(Spec) -> maps:get(slots, Spec, ?DEFAULT_SLOTS).

-doc """
The first `Count` bytes of the program's data area slot `Slot`, for a write the
program asked (docs/design-programs.md, "Reads and writes"): `{ok, Bytes}`,
`Count` bytes, which the program may still be changing, as it may any of its
own; `{error, einval}` for a caller other than the port's owner, a slot past
the program's `slots/1` or a count past a slot's 64 KiB, which the driver
refuses before it reads a byte; `{error, edead}` once the program's end has
released its data area. A `Slot` or `Count` outside 0..2^64-1 is `badarg`.
""".
-spec data_read(port(), non_neg_integer(), non_neg_integer()) -> {ok, binary()} | {error, atom()}.
data_read(Port, Slot, Count) when is_port(Port), ?IS_WORD(Slot), ?IS_WORD(Count) ->
    %% The driver answers exactly Count bytes or refuses: any other answer is its bug, a
    %% case_clause here.
    case port_control(Port, ?ERX_PROGRAM_CONTROL_DATA_READ, <<Slot:64, Count:64>>) of
        <<"ok", Bytes/binary>> when byte_size(Bytes) =:= Count -> {ok, Bytes};
        <<$e, _/binary>> = Refused -> {error, binary_to_atom(Refused)}
    end.

-doc """
Copies `Bytes` to the start of the program's data area slot `Slot`, for a read
the program asked: `ok`, or the refusals of data_read/3, with `Bytes` longer
than a slot's 64 KiB in place of its count, and nothing copied.
""".
-spec data_write(port(), non_neg_integer(), binary()) -> ok | {error, atom()}.
data_write(Port, Slot, Bytes) when is_port(Port), ?IS_WORD(Slot), is_binary(Bytes) ->
    case port_control(Port, ?ERX_PROGRAM_CONTROL_DATA_WRITE, [<<Slot:64>>, Bytes]) of
        <<"ok">> -> ok;
        <<$e, _/binary>> = Refused -> {error, binary_to_atom(Refused)}
    end.

-doc """
Replaces the namespace table of the program `Port` runs with `Table`, whole,
in start/1's form (docs/design-file-requests.md, One resolver): its later
file calls resolve over `Table`, and one already resolving keeps the table
it started with. `{error, einval}` for a program not running or a table the
driver refuses.
""".
-spec replace_table(port(), [map()]) -> ok | {error, atom()}.
replace_table(Port, Table) when is_port(Port), is_list(Table) ->
    case port_control(Port, ?ERX_PROGRAM_CONTROL_REPLACE, table_text(Table)) of
        <<"ok">> -> ok;
        <<$e, _/binary>> = Refused -> {error, binary_to_atom(Refused)}
    end.

%% A start's file fields as the driver reads them (include/erx/file_core.h,
%% erx_file_start_read): the user, the group, the working directory, then the table.
file_start(Spec) ->
    %% The domain's one user and group, 0, whatever the spec holds (design-tmp.md, Operations).
    [<<"0 0 ">>,
     text(names(maps:get(place, Spec, []))), table_text(maps:get(table, Spec, []))].

%% A table: its count, then each entry's provider kind, rights, dev, mount point and root.
table_text(Table) ->
    [integer_to_binary(length(Table)), $\s
     | [entry_text(Entry) || Entry <- Table]].

entry_text(#{point := Point, root := Root, rights := Rights, provider := Provider} = Entry) ->
    [integer_to_binary(provider_kind(Provider)), $\s, integer_to_binary(rights(Rights)), $\s,
     integer_to_binary(maps:get(dev, Entry, 0)), $\s, text(names(Point)), text(names(Root))].

%% Plain names joined by single slashes; lists:join/2 is not preloaded.
names([]) -> [];
names([Name | Names]) -> [Name | [[$/, N] || N <- Names]].

%% A text: its length, a space, its bytes and a space.
text(IoData) ->
    Bytes = iolist_to_binary(IoData),
    [integer_to_binary(byte_size(Bytes)), $\s, Bytes, $\s].

%% abi/erx_abi.txt's file_provider_kind, one clause for each provider a program's
%% whole table holds (docs/design-file-requests.md, One resolver), and none for
%% any other, so a provider erx_ns gains fails the start until it is given a kind.
%% {own, ...} has none: only the system domain mounts a tree it serves itself,
%% and it starts no program.
provider_kind(core) -> ?ERX_FILE_PROVIDER_TMP;
provider_kind(release) -> ?ERX_FILE_PROVIDER_RELEASE;
provider_kind({grant, _, _}) -> ?ERX_FILE_PROVIDER_GRANT;
provider_kind({facet, _}) -> ?ERX_FILE_PROVIDER_ROW;
provider_kind({facets, svc}) -> ?ERX_FILE_PROVIDER_ROW;
%% A packaged app's /app image (erx_ns's {erofs, app} mount), which the handler
%% reads through erx_erofs: a row, whose records the core resends to the handler,
%% until the narrowing puts the entry on the session's export
%% (docs/design-files.md, Narrowing for a program).
provider_kind({erofs, _}) -> ?ERX_FILE_PROVIDER_ROW;
provider_kind(ended) -> ?ERX_FILE_PROVIDER_ENDED.

rights(ro) -> ?ERX_FILES_RIGHTS_RO;
rights(rw) -> ?ERX_FILES_RIGHTS_RW;
rights(rx) -> ?ERX_FILES_RIGHTS_RX.

%% What a frame gives the program's credit (docs/design-programs.md, Credit): the
%% reply slot it answers, ?ERX_PROGRAM_SEND_NO_REPLY for none, and the notices it makes due, a
%% {closed, Pipe, End} for each pipe end it gives the program and a {drained,
%% Pipe, End, Writer} for each writer it names gone to a read end. Each kind of
%% descriptor a startup message or a reply carries and each kind of report has a clause of
%% its own, which grants nothing where the kind gives no end and names no writer
%% gone, and nothing falls through: a kind the protocol (abi/protocols/prog.txt)
%% gains fails here until it has its rule, and test/host/erx_program_grants_test.rb
%% walks the protocol for every kind's. A term of no frame to the program fails
%% here too.
grants({erx_start, _, #{fds := Fds}}) ->
    {?ERX_PROGRAM_SEND_NO_REPLY, lists:flatmap(fun({_Fd, Descriptor}) -> descriptor_grants(Descriptor) end, Fds)};
grants({erx_prog, _, Report}) ->
    {?ERX_PROGRAM_SEND_NO_REPLY, report_grants(Report)};
grants({erx_prog, _, Slot, Reply}) when is_integer(Slot), Slot >= 0, Slot < ?ERX_PROGRAM_SEND_NO_REPLY ->
    {Slot, reply_grants(Reply)}.

%% A reply's grants: those of each descriptor it carries, pipe's two ends, and
%% none for kill's, probe's and clunk's, for an open's number or a read's or
%% write's count, for a getattr's attributes, or for the place a chdir reached.
reply_grants({ok, Read, Write}) -> descriptor_grants(Read) ++ descriptor_grants(Write);
reply_grants({ok, Number}) when is_integer(Number) -> [];
%% A core open the handler made for an open it resolved onto /tmp grants no end.
reply_grants({core, Index, Generation}) when is_integer(Index), is_integer(Generation) -> [];
reply_grants({ok, Stat}) when is_map(Stat) -> [];
reply_grants({ok, Place}) when is_binary(Place) -> [];
reply_grants(ok) -> [];
reply_grants({error, _Errno}) -> [].

%% A descriptor's grants: each pipe end it gives, and each writer of a read end
%% it names gone.
descriptor_grants({pipe, write, {Pipe, End}, _WriteEnd}) ->
    [{closed, Pipe, End}];
descriptor_grants({pipe, read, {Pipe, End}, ReadEnd}) ->
    [{closed, Pipe, End} | gone_writers(Pipe, End, ReadEnd)];
descriptor_grants({socketpair, {RPipe, REnd}, ReadEnd, {WPipe, WEnd}, _WriteEnd}) ->
    [{closed, RPipe, REnd}, {closed, WPipe, WEnd} | gone_writers(RPipe, REnd, ReadEnd)];
descriptor_grants({Kind, _Open, _Access}) when Kind =:= file; Kind =:= tty ->
    [];
%% A core open is a row of the session's file core, which the start shared before the
%% message was written; it gives no pipe end.
descriptor_grants({core, _Index, _Generation, _Access}) ->
    [];
descriptor_grants({Kind, _Open}) when Kind =:= dir; Kind =:= socket ->
    [];
descriptor_grants({dup, _Target}) ->
    [];
descriptor_grants({mem, _Page, _Pages}) ->
    [];
descriptor_grants(null) ->
    [].

%% A report's grants: a writer's join marked gone, and a writer's gone, name the
%% writer gone to the read end.
report_grants({pipe_writer, Pipe, End, Writer, _Ring, _RPage, _Size, _Doorbell, gone}) ->
    [{drained, Pipe, End, Writer}];
report_grants({pipe_writer, _Pipe, _End, _Writer, _Ring, _RPage, _Size, _Doorbell, open}) ->
    [];
report_grants({pipe_writer_gone, Pipe, End, Writer}) ->
    [{drained, Pipe, End, Writer}];
report_grants({pipe_reader, _Pipe, _End, _Reader, _Lock, _State}) ->
    [];
report_grants({pipe_reader_gone, _Pipe, _End, _Reader}) ->
    [];
report_grants({pipe_lost, _Pipe, _End}) ->
    [];
report_grants(pipe_server_lost) ->
    [];
report_grants({exit, _Count, _Pid, _Status}) ->
    [];
report_grants({signal, _Signal, _Sender}) ->
    [].

gone_writers(Pipe, End, #{writers := Writers}) ->
    [{drained, Pipe, End, Writer} || {Writer, _Ring, _RPage, _Size, gone} <- Writers].

%% A grant as the driver reads it. A number outside 1..2^32-1, which the grammar
%% refuses, fails here rather than be cut to 32 bits.
grant({closed, Pipe, End}) when ?IS_NUMBER(Pipe), ?IS_NUMBER(End) ->
    <<?ERX_PROGRAM_GRANT_CLOSED, Pipe:32, End:32, 0:32>>;
grant({drained, Pipe, End, Writer}) when ?IS_NUMBER(Pipe), ?IS_NUMBER(End), ?IS_NUMBER(Writer) ->
    <<?ERX_PROGRAM_GRANT_DRAINED, Pipe:32, End:32, Writer:32>>.

%% A refusal is "e" and the status's name, so the whole answer is the status's
%% atom: einval, eagain, enomem.
refused(Port, <<$e, _/binary>> = Status) ->
    port_close(Port),
    {error, binary_to_atom(Status)}.

%% The startup message's value, with the data area's value Data and the file gate's Gate, the window's buffer as
%% a mem range at the buffer place, each hand-off's descriptor with its copies' values in
%% place, in descriptor order, and the pid as the spec gives it; every other key the
%% message needs comes from the spec, and a missing one is the builder's refusal.
message(#{pid := Pid} = Spec, {Data, Gate}, Slots, {Buffer, Hands, Opens}) ->
    Fds = buffer_fds(Buffer) ++ [Fd || Fd <- maps:get(fds, Spec, []), plain(Fd)] ++
        [{N, fill(Descriptor, list_to_tuple(Values))} || {N, _Count, Descriptor, Values} <- Hands] ++
        [{N, {core, Index, Generation, Access}} || {N, Index, Generation, Access} <- Opens],
    maps:merge(maps:with(?MESSAGE_KEYS, Spec),
               #{pid => Pid, data_area => {Data, Slots}, file_gate => Gate, fds => lists:keysort(1, Fds)}).

buffer_fds(none) -> [];
buffer_fds({N, _Lease, Pages}) -> [{N, {mem, ?ERX_PROG_MEM_BASE div ?ERX_PAGE_SIZE, Pages}}].

%% The startup message's frame with the data area's and the file gate's values Objects, the buffer and the
%% hand-offs' values, or its refusal's status. Its size is the channel's bound, the
%% driver's, checked here so that a start past it is e2big before the port opens.
frame(Spec, Objects, Slots, Fds) ->
    case erx_prog_grammar:build_start(message(Spec, Objects, Slots, Fds)) of
        {ok, Frame} = Built ->
            case byte_size(encoded(Frame)) =< ?ERX_PROG_FRAME_MAX of
                true -> Built;
                false -> {error, e2big}
            end;
        {error, Refusal} ->
            {error, refusal(Refusal)}
    end.

%% A frame's bytes in the channel: the one encoding of a frame to the program,
%% which send/2 writes.
encoded(Frame) ->
    term_to_binary(Frame).

%% E2BIG for every refusal that the strings' size causes (docs/design-abi.md,
%% Program protocol), EINVAL for the rest.
refusal({length, Kind}) when Kind =:= arg; Kind =:= env_var; Kind =:= argv; Kind =:= env -> e2big;
refusal({total, args}) -> e2big;
refusal(_) -> einval.

natural(N) -> is_integer(N) andalso N >= 0.

%% The spec's fds as {Buffer, Hands}: the window's buffer, none or {N, Lease, Pages}, and
%% the hand-offs in order, as hands/1 gives them, the plain descriptors aside (plain/1);
%% badarg for fds that are not a list of at most one mem entry, of hand-offs and of plain
%% descriptors.
fds(Fds) when is_list(Fds), length(Fds) =< ?ERX_PROG_FDS_MAX ->
    {Mems, Rest} = lists:partition(fun({_, {mem, _, _}}) -> true; (_) -> false end,
                                   [Fd || Fd <- Fds, not plain(Fd)]),
    {Cores, Pipes} = lists:partition(fun({_, {core_share, _, _}}) -> true; (_) -> false end, Rest),
    case {buffer(Mems), hands(Pipes), shares(Cores)} of
        {badarg, _, _} -> badarg;
        {_, badarg, _} -> badarg;
        {_, _, badarg} -> badarg;
        Parsed -> Parsed
    end;
fds(_) ->
    badarg.

%% A descriptor that names no capability, which the startup message carries as
%% the spec gives it: an open of the handler's table, a dup of another descriptor
%% of the start, or none.
plain({N, {file, Open, Access}}) -> is_integer(N) andalso is_integer(Open) andalso is_atom(Access);
plain({N, {dir, Open}}) -> is_integer(N) andalso is_integer(Open);
plain({N, {dup, Target}}) -> is_integer(N) andalso is_integer(Target);
plain({N, null}) -> is_integer(N);
plain(_) -> false.

buffer([]) ->
    none;
buffer([{N, {mem, Lease, Pages}}]) when is_integer(N), N >= 0, N < ?ERX_PROG_FDS_MAX,
                                        ?IS_LEASE(Lease), ?IS_MEM_PAGES(Pages) ->
    {N, Lease, Pages};
buffer(_) ->
    badarg.

%% The hand-offs a spec's fds name, in order, as {N, Number, Count, Descriptor}, or
%% badarg for fds that are not all {N, {pipe_hand, Number, Descriptor}} entries, each of
%% a form hand_count/2 counts.
hands(Fds) ->
    Hands = [hand(Fd) || Fd <- Fds],
    case lists:member(badarg, Hands) of
        true -> badarg;
        false -> Hands
    end.

hand({N, {pipe_hand, Number, Descriptor}}) ->
    case hand_count(Number, Descriptor) of
        badarg -> badarg;
        Count -> {N, Number, Count, Descriptor}
    end;
hand(_) ->
    badarg.

%% The core opens a spec's fds name, in order, as {N, From, Number}: the open Number of the
%% image whose file core label is From, each a 64-bit word and From never 0; badarg otherwise.
shares(Fds) ->
    Shares = [{N, From, Number} || {N, {core_share, From, Number}} <- Fds,
                                   ?IS_WORD(From), From =/= 0, ?IS_WORD(Number)],
    case length(Shares) =:= length(Fds) of
        true -> Shares;
        false -> badarg
    end.

%% The count of a hand-off's copies: its number lies in 1..2^64-1, and the {hand, I} of
%% its term run from 1 to their count, each once; badarg otherwise.
hand_count(Number, Term) when is_integer(Number), Number >= 1, Number =< 16#ffffffffffffffff ->
    case holes(Term) of
        badarg ->
            badarg;
        Found ->
            Places = lists:sort(Found),
            case Places =:= lists:seq(1, length(Places)) of
                true -> length(Places);
                false -> badarg
            end
    end;
hand_count(_, _) ->
    badarg.

%% Every I of a {hand, I} in Term, in tuples, lists and map values, or badarg once the
%% walk would take more than ?HOLES_WALK_MAX terms or meets a {hand, _} that is no place
%% a hand-off has, so fill/2 meets only places it can fill. A term that shares a subterm
%% names it at each place, more terms than its memory holds, so the walk counts the
%% terms it takes, each tuple's and map's elements as it opens them, never the term's size.
holes(Term) -> holes([Term], ?HOLES_WALK_MAX - 1, []).

holes([], _, Found) -> Found;
holes([{hand, I} | Rest], Left, Found) when is_integer(I), I >= 1, I =< ?ERX_PIPE_HAND_COPIES_MAX ->
    holes(Rest, Left, [I | Found]);
holes([{hand, _} | _], _, _) -> badarg;
holes([Tuple | Rest], Left, Found) when is_tuple(Tuple), tuple_size(Tuple) =< Left ->
    holes(tuple_to_list(Tuple) ++ Rest, Left - tuple_size(Tuple), Found);
holes([[Head | Tail] | Rest], Left, Found) when Left >= 2 -> holes([Head, Tail | Rest], Left - 2, Found);
holes([Map | Rest], Left, Found) when is_map(Map), map_size(Map) =< Left ->
    holes(maps:values(Map) ++ Rest, Left - map_size(Map), Found);
%% A tuple, cons or map that reaches this clause is one the clauses above did not open
%% because its elements would take the walk past its budget.
holes([Term | _], _, _) when is_tuple(Term); is_list(Term), Term =/= []; is_map(Term) -> badarg;
holes([_ | Rest], Left, Found) -> holes(Rest, Left, Found).

%% Term with each {hand, I} replaced by element I of Values, where holes/1 finds them.
fill({hand, I}, Values) -> element(I, Values);
fill(Tuple, Values) when is_tuple(Tuple) -> list_to_tuple(fill(tuple_to_list(Tuple), Values));
fill([Head | Tail], Values) -> [fill(Head, Values) | fill(Tail, Values)];
fill(Map, Values) when is_map(Map) -> maps:map(fun(_, Value) -> fill(Value, Values) end, Map);
fill(Other, _) -> Other.

%% The 64-bit big-endian words of a driver's answer.
words(Bytes) -> [Word || <<Word:64>> <= Bytes].

%% Whether the image holds a 0 byte.
has_nul(<<0, _/binary>>) -> true;
has_nul(<<_, Rest/binary>>) -> has_nul(Rest);
has_nul(<<>>) -> false.

-doc """
The label of the running program's image in the session's file core, from which
a child's start shares the image's core opens as `{core_share, Label, Number}`
fds: `{ok, Label}`, or `{error, einval}` for a program whose start failed. Only
the port's owner, the program's handler, reads it; no program names a label.
""".
-spec file_label(port()) -> {ok, pos_integer()} | {error, atom()}.
file_label(Port) when is_port(Port) ->
    case port_control(Port, ?ERX_PROGRAM_CONTROL_FILE_LABEL, []) of
        <<"ok", Label:64>> -> {ok, Label};
        <<$e, _/binary>> = Status -> {error, binary_to_atom(Status)}
    end.

-doc """
Makes `Place`, plain names, the working directory of the program `Port` runs, which
the session's file core alone keeps (docs/design-file-requests.md, The working
directory has one keeper, the core): its later relative paths resolve from there,
whichever way they go. `{error, einval}` for a program not running or names that
are no place. Only the port's owner, the program's handler, sets it, for a chdir it
resolved.
""".
-spec set_cwd(port(), [binary()]) -> ok | {error, atom()}.
set_cwd(Port, Place) when is_port(Port), is_list(Place) ->
    case port_control(Port, ?ERX_PROGRAM_CONTROL_CWD, names(Place)) of
        <<"ok">> -> ok;
        <<$e, _/binary>> = Refused -> {error, binary_to_atom(Refused)}
    end.

-doc """
Where a path of the program `Port` runs starts, as the session's file core keeps it:
for `cwd` its working directory, and for `{core, Index, Generation}`, a directory open
of its table in the core, the place that directory's description holds
(docs/design-file-requests.md, The handler's places). `{ok, Place}`, plain names; or
`{error, einval}` for a program not running, `ebadf` for an open its table does not
hold and `enotdir` for one that holds no place. Only the port's owner, the program's
handler, reads it, to resolve a path from it.
""".
-spec place(port(), cwd | {core, non_neg_integer(), pos_integer()}) -> {ok, [binary()]} | {error, atom()}.
place(Port, Base) when is_port(Port) ->
    Control = case Base of
                  cwd -> [];
                  {core, Index, Generation} when ?IS_WORD(Index), ?IS_WORD(Generation), Index =< 16#ffffffff,
                                                 Generation >= 1, Generation =< 16#ffffffff ->
                      <<Generation:32, Index:32>>
              end,
    case port_control(Port, ?ERX_PROGRAM_CONTROL_PLACE, Control) of
        <<"ok">> -> {ok, []};
        <<"ok", Names/binary>> -> {ok, binary:split(Names, <<"/">>, [global])};
        <<$e, _/binary>> = Refused -> {error, binary_to_atom(Refused)}
    end.

-doc """
Opens `Below`, names under the root of the `core` entry at mount point `Point` of
the running program's table, as the program's own open of the session's file core
(docs/design-file-requests.md, The handler's places), with the open's 9P2000.L
`Flags` and `Mode`, the mode a create gives or `none` for an open that creates
nothing: `{ok, {core, Index, Generation}}`, the open's number in the image's own
table, which counts against its opens and the programs' pool; or the core's
refusal, `{error, eisdir}` for a directory, which stays the handler's, `emfile`
and `enfile` among them. The core takes the entry's rights from its own copy of
the table, never from the caller. Only the port's owner, the program's handler,
opens so.
""".
-spec open_core(port(), [binary()], [binary()], non_neg_integer(), none | non_neg_integer()) ->
          {ok, {core, non_neg_integer(), pos_integer()}} | {error, atom()}.
open_core(Port, Point, Below, Flags, Mode) when is_port(Port), is_list(Point), is_list(Below), ?IS_WORD(Flags) ->
    PointText = iolist_to_binary(names(Point)),
    Created = case Mode of
                  none -> 16#ffffffffffffffff;
                  _ when is_integer(Mode), Mode >= 0 -> Mode
              end,
    Control = [<<Flags:64, Created:64, (byte_size(PointText)):64>>, PointText, names(Below)],
    case port_control(Port, ?ERX_PROGRAM_CONTROL_OPEN_CORE, Control) of
        <<"ok", Generation:32, Index:32>> -> {ok, {core, Index, Generation}};
        <<$e, _/binary>> = Status -> {error, binary_to_atom(Status)}
    end.
