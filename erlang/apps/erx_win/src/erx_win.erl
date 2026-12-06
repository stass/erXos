%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_win).
-moduledoc """
The client library for windows (docs/design-display.md, "Erlang clients"),
for an Erlang process in any domain that holds a display's grant.

`open(Display, Options)` makes a window in the domain's directory of the
display's tree with the caller as its holder, so the window ends when the
caller does, and allocates its buffer at the screen's size from the
domain's pixel area through `erx_pixels`, owned by the caller too. The
answer is a handle holding the opens of the window's files, the display's
channel, the buffer and the window's rectangle. The opens are the
caller's, ended at its end; any process of the domain may use the handle
meanwhile (docs/design-file-requests.md, "Crossings"), as a
renderer linked to the widget server that opened its window does
(docs/design-display.md, "The widget server"), and as the draw connection
the caller opens on it with `erx_draw:open/1` does, which ends with the
caller too.

`image/1` answers an `erx_memdraw` image over the buffer at the window's
size, clipped to the buffer, and `image_rect/1` and `chan/1` that image's
rectangle and channel; `lease/2` takes a lease of the buffer for the
draw connection that draws in it; `present/2` writes a present of rectangles of
that image and waits for its answer; `mouse/1` and `kbd/1` read one record
each, waiting for one; `resized/1`, after an `r` record, reads the
window's rectangle again and answers an image at the new size over the
same buffer, clipped to it, allocating nothing; `resize/2` and `label/2`
write `wctl` and `label`.

**A program's input** (docs/design-display.md, "Erlang clients"). A
program's draw connection keeps the program's reads of `kbd` and `mouse`
while it serves the program's other requests. `send_read/4` sends such a
read and answers its request id at once; the display's reply arrives as a
message, which `reply/2` takes for that id, held to its request as every
reply here is, and the end of the display's owner, or of the domain's
sender, answers the read `{error, eio}`. `send_flush/2` cancels the read an
id names: the display answers the read, with `{error, eintr}` or the
record it had already taken, and the cancel has no answer of its own. A
display of another domain answers a read it holds `held` on a work entry,
and the domain's sender sends it again on a wait entry, so a session holds
the input of eight windows at one display at once
(docs/design-file-requests.md, "Admission").

**A window over a range it does not own** (docs/design-display.md, "Erlang
clients"). `open(Display, #{buffer => none})` makes the window and
allocates nothing, so the window holds no buffer and its end frees none.
`info/1` answers the window's `peer`, `rect`, `chan`, `scale` and
`palette`, from which a renderer sizes a buffer someone else owns, and `present/3` presents
rectangles of a named `buffer()`, drawn at its own width and height. The
display checks such a present against the client's whole pixel area and
clips the buffer to the window; keeping it inside the range it names is
the caller's. Of a window with no buffer, `image/1`, `lease/2` and
`present/2` answer `{error, none}`, and `resized/1` answers `none` for the image.

Every request to the display is a file record (docs/design-file-requests.md,
"The file record") on the handle `erx_facets:file_grant(Display, rw)` gives,
the one writable handle a grant taken by name carries; its owner holds each
record to the grammar, and each reply is held to its record, here for an
owner of the caller's domain and by the domain's sender for one of another.
Every answer read back passes a reader of `erx_win_core`, so a display's
bytes reach the caller only as a checked term or `{error, eio}`.

**The screen's size.** The window tree serves no `screen` file
(TODO.md, the window tree's `screen`), so `open/2` takes the screen's size
from the new window's rectangle, which the single policy sets to the
screen's; for the same reason the buffer is allocated after the window is
made, and an area with no room answers `{error, enomem}` after the
`windows` quota rather than before it.
""".

-include("generated/erx_abi.hrl").

-export([open/2, info/1, image/1, image_rect/1, chan/1, lease/2, present/2, present/3, mouse/1,
         kbd/1, resized/1, resize/2, label/2, read_at/4, write_at/4, send_read/4, reply/2,
         send_flush/2]).
-export([clipboard/1, clipboard_open/2, clipboard_read/3, clipboard_write/3, clipboard_close/1]).
-export_type([window/0, options/0, buffer/0, info/0, clipboard/0, request/0]).

%% The display's name for its clipboard at the window tree's root.
-define(CLIPBOARD, <<"clipboard">>).
%% The window's files read_at/4 and write_at/4 relay for a program: every one but
%% ctl, which presents any range of the client's pixel area.
-define(RELAYED(File), (File =:= kbd orelse File =:= mouse orelse File =:= wctl orelse File =:= label)).
%% A kbd record is at most a kind byte, the runes of a read's worth and a NUL; a read
%% of the display's whole queue takes any record it holds.
-define(KBD_READ, ?ERX_WINDOWS_QUEUE_BYTES).
%% A record's tag as this module builds it; sent/2 sets its own (abi/protocols/file.txt).
-define(TAG, {work, 0, 0}).
-define(DOWN(Monitor), {'DOWN', Monitor, process, _, _}).

-doc """
What `open/2` takes: `name`, the window's directory, else a name of its
own; `buffer => none` for a window that allocates no buffer.
""".
-type options() :: #{name => binary(), buffer => none}.

-doc """
A buffer in the client's pixel area: the range's offset and the width and
height its frame is drawn at (docs/design-display.md, "Windows and buffers").
""".
-type buffer() :: #{offset := non_neg_integer(), width := 1..?ERX_WINDOWS_SIDE_MAX,
                    height := 1..?ERX_WINDOWS_SIDE_MAX}.

-doc """
What `info/1` answers: the display's peer, the window's rectangle, the
display's channel, and the window's scale and palette, as its `ctl` reads.
""".
-type info() :: #{peer := non_neg_integer(), rect := erx_win_core:rect(),
                  chan := erx_win_core:chan(), scale := {pos_integer(), pos_integer()},
                  palette := erx_theme:palette()}.

-doc """
A window, as `open/2` answers it; its fields are this module's. `own` is
the window's own buffer with the area it lies in, or `none` for a window
opened with `buffer => none`.
""".
-opaque window() :: #{tree := tree(),
                      peer := non_neg_integer(),
                      name := binary(),
                      opens := #{ctl | mouse | kbd | wctl | label => non_neg_integer()},
                      chan := erx_win_core:chan(),
                      scale := {pos_integer(), pos_integer()},
                      palette := erx_theme:palette(),
                      own := none | #{area := term(), buffer := buffer()},
                      rect := erx_win_core:rect()}.

%% The display's tree as erx_facets:file_grant/2 hands it: its owner, the grant's
%% number and the rights rw.
-type tree() :: {pid(), pos_integer(), rw}.

-doc """
Makes a window on the display `Display`, the name of its grant in this
domain's registry, with the caller as holder. `{error, none}` when the
domain holds no grant of that name or, for a window with a buffer, has no
pixel area to the display, `{error, eacces}` when the grant of that name is
not an `rw` grant of the `windows` interface, `{error, enomem}` when the area has no room for
the buffer, `{error, eio}` for an answer of the display outside its
format, and the file protocol's error of a request it refuses, such as
`eexist` for a name in use and `edquot` past the grant's `windows`.
""".
-spec open(atom(), options()) -> {ok, window()} | {error, atom()}.
open(Display, Options) when is_atom(Display), is_map(Options) ->
    maybe
        {ok, Tree} ?= tree(Display),
        open_on(Tree, erx:owner(erx:cap(Display)), name(Options), allocation(Options))
    end.

-doc "The window's display peer, its rectangle as last read, the display's channel and the window's scale and palette.".
-spec info(window()) -> info().
info(Window) ->
    maps:with([peer, rect, chan, scale, palette], Window).

-doc """
An image over the window's buffer at the window's size, clipped to the
buffer; `{error, none}` for a window with no buffer.
""".
-spec image(window()) -> {ok, erx_memdraw:image()} | {error, none | einval | enomem}.
image(#{own := none}) ->
    {error, none};
image(#{own := #{area := Area, buffer := #{offset := Offset}}} = Window) ->
    erx_memdraw:wrap(Area, Offset, image_rect(Window), chan(Window)).

-doc """
The rectangle of the image `image/1` answers, with its origin at (0, 0), of
a window with a buffer.
""".
-spec image_rect(window()) -> erx_win_core:rect().
image_rect(#{own := #{buffer := Buffer}, rect := Rect}) ->
    erx_win_core:image_rect(Rect, extent(Buffer)).

-doc "The channel of the window's buffer, as `erx_memdraw` takes it.".
-spec chan(window()) -> erx_chan:code().
chan(#{chan := #{code := Code}}) ->
    Code.

-doc """
A lease of the window's buffer held by the caller, from `erx_pixels`: the
buffer's range stays out of the free list until the caller has exited,
whenever `Holder`, the window's holder and so the buffer's owner, exits.
`{error, einval}` when `Holder` does not own the buffer. A window's buffer
has one lease at a time: while one is outstanding, a lease for a caller other
than `Holder` is refused with `{error, ebusy}`. `{error, none}` for a
window with no buffer.
""".
-spec lease(window(), pid()) -> {ok, pos_integer(), pos_integer()} | {error, atom()}.
lease(#{own := none}, Holder) when is_pid(Holder) ->
    {error, none};
lease(#{peer := Peer, own := #{buffer := #{offset := Offset}}}, Holder) when is_pid(Holder) ->
    erx_pixels:lend(Peer, Offset, Holder).

-doc """
Presents the rectangles `Rects` of the window's image, all of it for `[]`,
and waits for the display's answer: `present/3` over the window's own
buffer at the window's size, clipped to it. `{error, none}` for a window
with no buffer.
""".
-spec present(window(), [erx_win_core:rect()]) -> ok | {error, atom()}.
present(#{own := none}, Rects) when is_list(Rects) ->
    {error, none};
present(#{own := #{buffer := Buffer}, rect := Rect} = Window, Rects) when is_list(Rects) ->
    {0, 0, Width, Height} = erx_win_core:image_rect(Rect, extent(Buffer)),
    present(Window, Buffer#{width := Width, height := Height}, Rects).

-doc """
Presents the rectangles `Rects` of `Buffer`, all of it for `[]`, and waits
for the display's answer. The display checks the buffer against the
client's pixel area, not against the range the offset begins, and clips it
to the window, so keeping `Buffer` inside a range is the caller's.
""".
-spec present(window(), buffer(), [erx_win_core:rect()]) -> ok | {error, atom()}.
present(Window, #{offset := Offset, width := Width, height := Height}, Rects)
  when is_integer(Offset), is_integer(Width), is_integer(Height), is_list(Rects) ->
    write(Window, ctl, erx_win_core:present(Offset, Width, Height, Rects)).

-doc """
A read of `Count` bytes at `Offset` of the window's file `File`, one of
`kbd`, `mouse`, `wctl` and `label`, on the open `open/2` made, answered as
the display answers it; a program's `/dev` tree relays its program's reads
so (docs/design-files.md, "A program's window"). No clause takes `ctl`, so
no relayed request reaches the window's `ctl`.
""".
-spec read_at(window(), kbd | mouse | wctl | label, non_neg_integer(), non_neg_integer()) ->
          {ok, binary()} | {error, atom()}.
read_at(#{tree := Tree, opens := Opens}, File, Offset, Count) when ?RELAYED(File) ->
    one(Tree, {read, ?TAG, map_get(File, Opens), Offset, Count}).

-doc """
A write of `Bytes` at `Offset` of the window's file `File`, `wctl` or
`label` as the display opens them for writing (or `kbd` and `mouse`, which
the display refuses), on the open `open/2` made: `{ok, Count, At}` as the
display answers it, `At` where the bytes landed, or its error.
""".
-spec write_at(window(), kbd | mouse | wctl | label, non_neg_integer(), binary()) ->
          {ok, non_neg_integer(), non_neg_integer()} | {error, atom()}.
write_at(#{tree := Tree, opens := Opens}, File, Offset, Bytes) when ?RELAYED(File), is_binary(Bytes) ->
    one(Tree, {write, ?TAG, map_get(File, Opens), Offset, Bytes}).

-doc "A read `send_read/4` sent, not yet answered.".
%% A record sent and not yet answered: where it went, to an owner of the caller's own
%% domain under the record's tag or to the domain's sender under the reference it
%% answers by; a monitor of that process; and the record the reply is held to.
-record(request_id, {route :: {own, pid(), reference()} | {sender, pid(), reference()},
                     monitor :: reference(), record :: tuple()}).
-opaque request() :: #request_id{}.

-doc """
Sends a read of `Count` bytes at `Offset` of the window's `kbd` or `mouse`
on the open `open/2` made, and answers its id without waiting for the
display, which answers the read when a record arrives; `reply/2` takes
the answer, which is `read_at/4`'s. `{error, eio}` when the display is of
another domain and this one runs no sender.
""".
-spec send_read(window(), kbd | mouse, non_neg_integer(), non_neg_integer()) ->
          {ok, request()} | {error, eio}.
send_read(#{tree := Tree, opens := Opens}, File, Offset, Count) when File =:= kbd; File =:= mouse ->
    sent(Tree, {read, ?TAG, map_get(File, Opens), Offset, Count}).

-doc """
`{reply, Answer}` when `Message`, a message the caller received, answers
the request `Id`: the display's reply, `{error, eio}` for one outside the
file protocol, or `{error, eio}` once the display's owner, or the domain's
sender, has ended. `no_reply` for any other message. An answered id is
spent.
""".
-spec reply(term(), request()) -> {reply, {ok, binary()} | {error, atom()}} | no_reply.
reply(Message, #request_id{} = Id) ->
    case answered(Message, Id) of
        {answer, Answer} -> {reply, Answer};
        none -> no_reply
    end.

-doc """
Cancels the read `Id` names (docs/design-file-requests.md, "Admission"):
the display answers the read, `{error, eintr}` when it had taken no record
for it yet or the record it had, and `reply/2` takes that answer for `Id`.
A cancel of a read already answered does nothing.
""".
-spec send_flush(window(), request()) -> ok.
send_flush(#{}, #request_id{route = {own, Owner, Tag}}) ->
    Owner ! ?ERX_FILE_MSG_RECORD(self(), {cancel, Tag}),
    ok;
send_flush(#{}, #request_id{route = {sender, Sender, Ref}}) ->
    Sender ! ?ERX_FILE_MSG_CANCEL(self(), Ref),
    ok.

-doc """
The display's clipboard opened by an open of its own: the display's tree and
the open, which ends with the caller.
""".
-opaque clipboard() :: {tree(), non_neg_integer()}.

-doc """
Whether the domain's grant of the display `Display` carries `clipboard`:
whether the display answers the attributes of `clipboard` at its root.
`false` for a display the domain holds no `rw` grant of.
""".
-spec clipboard(atom()) -> boolean().
clipboard(Display) when is_atom(Display) ->
    case tree(Display) of
        {ok, {_, No, _} = Tree} -> element(1, one(Tree, {getattr, ?TAG, {grant, No, [?CLIPBOARD]}})) =:= ok;
        {error, _} -> false
    end.

-doc """
Opens the display's clipboard with the access mode, `O_TRUNC` and
`O_APPEND` of the 9P2000.L open flags `Flags`, by an open of its own that
ends with the caller, so an open for writing with `O_TRUNC` empties it as
the display answers it (docs/design-files.md, "A program's window"): the
clipboard, or the display's error. Access mode 3, which names no access, is
`{error, einval}`, as the display answers it, and `{error, enodev}` answers
a display the domain holds no `rw` grant of.
""".
-spec clipboard_open(atom(), non_neg_integer()) -> {ok, clipboard()} | {error, atom()}.
clipboard_open(Display, Flags) when is_atom(Display), is_integer(Flags), Flags >= 0 ->
    case {tree(Display), access(Flags band ?ERX_P9_O_ACCMODE)} of
        {{error, _}, _} ->
            {error, enodev};
        {_, none} ->
            {error, einval};
        {{ok, {_, No, _} = Tree}, Access} ->
            Kept = [Flag || {Flag, Bit} <- [{trunc, ?ERX_P9_O_TRUNC}, {append, ?ERX_P9_O_APPEND}],
                            Flags band Bit =/= 0],
            case one(Tree, {open, ?TAG, {grant, No, [?CLIPBOARD]}, Access, Kept, 0}) of
                {ok, Open, _Qids} -> {ok, {Tree, Open}};
                Refused -> refused(Refused)
            end
    end.

-doc "A read of `Count` bytes at `Offset` of the clipboard, as the display answers it.".
-spec clipboard_read(clipboard(), non_neg_integer(), non_neg_integer()) -> {ok, binary()} | {error, atom()}.
clipboard_read({Tree, Open}, Offset, Count) ->
    one(Tree, {read, ?TAG, Open, Offset, Count}).

-doc "A write of `Bytes` at `Offset` of the clipboard: `{ok, Count, At}` as the display answers it.".
-spec clipboard_write(clipboard(), non_neg_integer(), binary()) ->
          {ok, non_neg_integer(), non_neg_integer()} | {error, atom()}.
clipboard_write({Tree, Open}, Offset, Bytes) when is_binary(Bytes) ->
    one(Tree, {write, ?TAG, Open, Offset, Bytes}).

-doc "Closes the clipboard's open.".
-spec clipboard_close(clipboard()) -> ok.
clipboard_close({Tree, Open}) ->
    close(Tree, [Open]).

-doc "Reads one `mouse` record, waiting for one.".
-spec mouse(window()) -> {ok, erx_win_core:pointer()} | {error, atom()}.
mouse(Window) ->
    read_with(Window, mouse, ?ERX_WINDOWS_MOUSE_RECORD, fun erx_win_core:mouse/1).

-doc "Reads one `kbd` record, waiting for one.".
-spec kbd(window()) -> {ok, erx_win_core:key()} | {error, atom()}.
kbd(Window) ->
    read_with(Window, kbd, ?KBD_READ, fun erx_win_core:kbd/1).

-doc """
After an `r` record: reads the window's rectangle again and answers the
window and an image at the new size over the same buffer, clipped to it,
or `none` for a window with no buffer.
""".
-spec resized(window()) -> {ok, window(), erx_memdraw:image() | none} | {error, atom()}.
resized(Window) ->
    maybe
        {ok, #{rect := Rect}} ?= placed(Window),
        Resized = Window#{rect := Rect},
        {ok, Image} ?= resized_image(Resized),
        {ok, Resized, Image}
    end.

resized_image(#{own := none}) -> {ok, none};
resized_image(Window) -> image(Window).

-doc "Asks the window's policy for the rectangle `Rect`; `einval` where it refuses.".
-spec resize(window(), erx_win_core:rect()) -> ok | {error, atom()}.
resize(Window, {X0, Y0, X1, Y1} = Rect) when is_integer(X0), is_integer(Y0), is_integer(X1),
                                             is_integer(Y1) ->
    write(Window, wctl, erx_win_core:resize(Rect)).

-doc "Replaces the window's label with `Label`.".
-spec label(window(), binary()) -> ok | {error, atom()}.
label(Window, Label) when is_binary(Label) ->
    write(Window, label, Label).

%% Opening --------------------------------------------------------------------

%% The domain's handle on the display's tree: rw only for an rw grant of the windows
%% interface (erx_facets:file_grant/2), none for a display it holds no grant of.
tree(Display) ->
    case erx_facets:file_grant(Display, rw) of
        {ok, {Owner, No, rw}} -> {ok, {Owner, No, rw}};
        {error, enoent} -> {error, none};
        {error, eacces} -> {error, eacces}
    end.

name(#{name := Name}) when is_binary(Name) -> Name;
name(#{}) -> <<"w", (integer_to_binary(erlang:unique_integer([positive])))/binary>>.

%% Whether the window allocates its own buffer: `alloc` unless the options say `none`.
allocation(#{buffer := none}) -> none;
allocation(Options) when not is_map_key(buffer, Options) -> alloc.

%% Makes the window, then opens its directory with no access and each of its files, all
%% in one round, reads its channel and place and allocates its buffer. A failure once
%% its directory is open removes it through that open, which the owner
%% removes only while the name still names the node that open reached, so a refused
%% open never removes a window another process made under the same name.
open_on({_, No, rw} = Tree, Peer, Name, Allocation) ->
    case one(Tree, {mkdir, ?TAG, {grant, No, []}, Name, 8#755}) of
        {ok, _Qid} -> opened_window(Tree, Peer, Name, Allocation);
        Refused -> refused(Refused)
    end.

%% The window's directory was made: open it whole or remove it.
opened_window({_, No, rw} = Tree, Peer, Name, Allocation) ->
    Records = [{open, ?TAG, {grant, No, [Name]}, none, [directory], 0}
               | [{open, ?TAG, {grant, No, [Name, atom_to_binary(File)]}, Access, [], 0}
                  || {File, Access} <- files()]],
    [DirAnswer | Answers] = records(Tree, Records),
    Opens = maps:from_list([{File, Open} || {{File, _}, {ok, Open, _}} <- lists:zip(files(), Answers)]),
    %% The handle as far as the files: what read_with/4 and placed/1 need.
    Files = #{tree => Tree, peer => Peer, name => Name, opens => Opens},
    Answer = maybe
                 ok ?= first_refusal([DirAnswer | Answers]),
                 {ok, #{chan := Chan} = Display} ?= read_with(Files, ctl, ?ERX_WINDOWS_LINE_MAX, fun erx_win_core:ctl/1),
                 {ok, #{rect := Rect}} ?= placed(Files),
                 {ok, Own} ?= own(Allocation, Peer, Rect, Chan),
                 {ok, maps:merge(Files, Display#{own => Own, rect => Rect})}
             end,
    case {Answer, DirAnswer} of
        {{ok, _}, {ok, Dir, _}} ->
            close(Tree, [Dir]),
            Answer;
        {{error, _} = Refused, {ok, Dir, _}} ->
            %% A remove ends the open it names only when it removes; any other answer
            %% leaves the open to close.
            Removed = one(Tree, {remove, ?TAG, Dir}),
            close(Tree, [Dir || Removed =/= ok] ++ maps:values(Opens)),
            Refused;
        {{error, _} = Refused, _} ->
            %% No open reached the directory, so nothing removes the window here: it
            %% ends with its holder.
            close(Tree, maps:values(Opens)),
            Refused
    end.

%% The first of a round's answers that is not an open, as refused/1 reads it, or ok.
first_refusal(Answers) ->
    case [Answer || Answer <- Answers, element(1, Answer) =/= ok] of
        [] -> ok;
        [First | _] -> refused(First)
    end.

%% A record's refusal: its error, or eio for any other answer an open or a mkdir of a
%% window's names cannot have, a walk stopped at a link among them.
refused({error, _} = Refused) -> Refused;
refused(_) -> {error, eio}.

%% The window's own buffer at the window's size, allocated from the domain's pixel area,
%% or none. A range once allocated stays the caller's, as every range of erx_pixels does,
%% so the area is opened first.
own(none, _Peer, _Rect, _Chan) ->
    {ok, none};
own(alloc, Peer, {X0, Y0, X1, Y1}, #{depth := Depth}) ->
    maybe
        {ok, Bytes} ?= sized(erx_win_core:bytes(X1 - X0, Y1 - Y0, Depth)),
        {ok, Area, _} ?= erx_area:open(Peer),
        {ok, Offset} ?= erx_pixels:alloc(Peer, Bytes),
        {ok, #{area => Area, buffer => #{offset => Offset, width => X1 - X0, height => Y1 - Y0}}}
    end.

extent(#{width := Width, height := Height}) -> {Width, Height}.

%% A window's files as the ABI's windows_file lists them, each with the access it is
%% opened with: the display serves mouse and kbd read-only.
files() -> [{File, open_access(File)} || {File, _} <- ?ERX_WINDOWS_FILE_MEMBERS].

open_access(File) when File =:= mouse; File =:= kbd -> read;
open_access(_File) -> rdwr.

%% The record access of a 9P2000.L access mode; none for mode 3, which names none.
access(0) -> read;
access(?ERX_P9_O_WRONLY) -> write;
access(?ERX_P9_O_RDWR) -> rdwr;
access(_) -> none.

%% A window of no pixels on a side, as an unplaced window's wctl reads, has no buffer;
%% the reader already refuses a side past 16,384.
sized({ok, _} = Bytes) -> Bytes;
sized({error, einval}) -> {error, eio}.

close(Tree, Opens) ->
    _ = records(Tree, [{close, ?TAG, Open} || Open <- Opens]),
    ok.

%% Files ----------------------------------------------------------------------

placed(Window) ->
    read_with(Window, wctl, ?ERX_WINDOWS_LINE_MAX, fun erx_win_core:wctl/1).

read_with(#{tree := Tree, opens := Opens}, File, Count, Reader) ->
    case one(Tree, {read, ?TAG, maps:get(File, Opens), 0, Count}) of
        {ok, Bytes} -> Reader(Bytes);
        {error, _} = Refused -> Refused
    end.

%% One write of Data whole; a display that takes less than all of it answers outside the
%% file's format.
write(#{tree := Tree, opens := Opens}, File, Data) ->
    Size = byte_size(Data),
    case one(Tree, {write, ?TAG, maps:get(File, Opens), 0, Data}) of
        {ok, Size, _} -> ok;
        {ok, _, _} -> {error, eio};
        {error, _} = Refused -> Refused
    end.

one(Tree, Record) ->
    [Answer] = records(Tree, [Record]),
    Answer.


%% The records to the display ---------------------------------------------------

%% Every record the window sends passes here or sent/2, the two halves of one exchange:
%% records to the display's owner, every one sent before any reply is taken, and their
%% answers in order (erx_file_remote's records, docs/design-file-requests.md,
%% "Crossings"). The owner holds each record to the file protocol's grammar and refuses
%% a malformed one einval.
-spec records(tree(), [tuple()]) -> [term()].
records(Tree, Records) ->
    [taken(Sent) || Sent <- [sent(Tree, Record) || Record <- Records]].

%% A record to an owner of the caller's own domain goes bare, its tag a reference made
%% here, under a monitor of the owner; one to an owner of another domain goes to the
%% domain's sender, under a monitor of the sender, which tags it with an entry of its
%% pools and answers it under a reference. eio when the domain runs no sender.
-spec sent(tree(), tuple()) -> {ok, request()} | {error, eio}.
sent({Owner, _, rw}, Record) ->
    case erx_dist:owner(Owner) =:= erx_dist:owner(self()) of
        true ->
            Tag = make_ref(),
            Monitor = erlang:monitor(process, Owner),
            Tagged = setelement(2, Record, Tag),
            Owner ! ?ERX_FILE_MSG_RECORD(self(), Tagged),
            {ok, #request_id{route = {own, Owner, Tag}, monitor = Monitor, record = Tagged}};
        false ->
            case whereis(erx_file_sender) of
                undefined ->
                    {error, eio};
                Sender ->
                    %% erx_file_sender:send/2's message, sent to the pid monitored.
                    Ref = make_ref(),
                    Monitor = erlang:monitor(process, Sender),
                    Sender ! ?ERX_FILE_MSG_SEND(self(), Ref, Owner, Record),
                    {ok, #request_id{route = {sender, Sender, Ref}, monitor = Monitor, record = Record}}
            end
    end.

%% Waits for what answers a record sent: its reply, or eio at its owner's or its
%% sender's end.
taken({ok, #request_id{route = {own, _, Tag}, monitor = Monitor} = Id}) ->
    receive
        ?ERX_FILE_MSG_REPLY(Tag, _) = Message -> answer(Message, Id);
        ?DOWN(Monitor) = Message -> answer(Message, Id)
    end;
taken({ok, #request_id{route = {sender, _, Ref}, monitor = Monitor} = Id}) ->
    receive
        ?ERX_FILE_MSG_ANSWER(Ref, _) = Message -> answer(Message, Id);
        ?DOWN(Monitor) = Message -> answer(Message, Id)
    end;
taken({error, eio}) ->
    {error, eio}.

answer(Message, Id) ->
    {answer, Answer} = answered(Message, Id),
    Answer.

%% What a message the caller received is to Id: {answer, Answer} for its reply or its
%% owner's or sender's end, else none. An owner of the own domain's reply is held to
%% its record, as it was sent, by the grammar here: a count
%% or bytes past what the record asked, or any shape not the record's, is eio. The
%% sender has held a reply from another domain to its record already. The record is
%% spent once answered.
answered(Message, #request_id{route = {own, _, Tag}, monitor = Monitor, record = Record}) ->
    case Message of
        ?ERX_FILE_MSG_REPLY(Tag, Reply) ->
            erlang:demonitor(Monitor, [flush]),
            {answer, checked(Record, Reply)};
        ?DOWN(Monitor) ->
            {answer, {error, eio}};
        _ ->
            none
    end;
answered(Message, #request_id{route = {sender, _, Ref}, monitor = Monitor}) ->
    case Message of
        ?ERX_FILE_MSG_ANSWER(Ref, Answer) ->
            erlang:demonitor(Monitor, [flush]),
            {answer, Answer};
        ?DOWN(Monitor) ->
            {answer, {error, eio}};
        _ ->
            none
    end.

checked(Record, Reply) ->
    case erx_file_grammar:decode_reply(Record, Reply) of
        {ok, Valid} -> Valid;
        {error, eio} -> {error, eio}
    end.
