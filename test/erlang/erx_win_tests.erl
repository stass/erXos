%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% erx_win against the window system on stock OTP (test/host/erx_win_test.rb): erx_winfs
%% under the single policy, its grants started as erx_fs grants of this domain, erx_window
%% and erx_screen over a driver model, with erx_memdraw's NIF built for the host and its
%% stand-in pixel area. The client is erx_win with erx_pixels, over stand-ins of erx's
%% registries (erx:cap/1, erx:owner/1 and erx_facets:file_grant/2) and of erx_area that
%% the Ruby test writes: erx:cap(screen) answers the grant this test minted and
%% erx:owner/1 the grantee, erx_facets:file_grant(screen, rw) the grant's rw handle, and
%% erx_area:open/1 the same stand-in area the display reads.
%%
%% Cases: a window opens with a buffer of the screen's size, draws and presents a pixel
%% the screen shows; a change of the screen's size answers an r record, after which
%% resized/1 answers an image at the new size over the same buffer and allocates nothing;
%% kbd reads a typed rune and label takes a write; a kbd read too short for the head
%% record fails with einval and leaves it for the next read; the single policy refuses
%% resize/2; an area with no room for a second buffer answers enomem and leaves no
%% window behind; no grant answers none, as does a grant with no allocator running, which
%% leaves no window behind.
%% A window opened with buffer => none over a full area allocates nothing, answers its
%% peer, rectangle and channel, refuses image/1, lease/2 and present/2, and presents a
%% range of the area it does not own through present/3, at the range's own size after
%% the screen shrinks past it; a present/3 in the area's last page is shown up to the
%% area's last byte and refused a word past it.
%%
%% with/1 and flushed/0 are also the fixture of test/erlang/erx_draw_tests.erl, which
%% opens draw connections under the erx_win_sup this fixture starts.

-module(erx_win_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-export([info/1, export/3, with/1, flushed/0]).

-define(XRGB32, 16#68081828).
-define(WIDTH, 8).
-define(HEIGHT, 4).
-define(DRIVER, erx_win_test_driver).
-define(SYSTEM, 1).
-define(SERVICE, screen).
-define(SESSION, 10).
-define(PAGE, 4096).
-define(AREA, 16384).
-define(WAIT, 5000).
%% A domain the test stands the display's grant in for, so its records pass the sender.
-define(OTHER_DOMAIN, 99).

-doc false.
info(Driver) ->
    gen_server:call(Driver, info).

-doc false.
export(_Grant, _Rights, _Peer) ->
    ok.

%% Fixtures ------------------------------------------------------------------

driver() ->
    Test = self(),
    {ok, Screen} = erx_memdraw:alloc(?XRGB32, {0, 0, ?WIDTH, ?HEIGHT}, {0, 0, ?WIDTH, ?HEIGHT},
                                     false, 16#000000ff),
    Info = #{width => ?WIDTH, height => ?HEIGHT, chan => <<"x8r8g8b8">>, screen => Screen,
             partial => true, direct => false},
    Pid = spawn(fun() -> serve(Test, Info) end),
    true = register(?DRIVER, Pid),
    {Pid, Screen}.

serve(Test, Info) ->
    receive
        {'$gen_call', From, info} ->
            gen_server:reply(From, Info);
        {'$gen_call', From, {flush, Rects, _Image}} ->
            Test ! {flushed, Rects},
            gen_server:reply(From, ok)
    end,
    serve(Test, Info).

%% The window system and screen over the driver model, a grant minted for ?SESSION over a
%% stand-in area, installed where the stand-in erx:cap/1 finds it, and the client's
%% supervisor with its allocator. The area is one page of the host's, 16 KiB on Apple's,
%% which the stand-in maps whole: four of erXos's pages. The grant holds two windows, so a second window
%% is refused by the area, not by the windows quota.
start() ->
    _ = [kill(Pid) || Name <- [erx_screen, erx_winfs, erx_win_sup, erx_pixels, ?DRIVER], Pid <- [whereis(Name)],
                      is_pid(Pid)],
    Test = self(),
    {Driver, Image} = driver(),
    {ok, Area, _} = erx_memdraw:test_area(?AREA, write),
    persistent_term:put({erx_area_stand_in, ?SESSION}, {ok, Area, ?AREA}),
    {ok, Winfs} = erx_winfs:start_link(#{service => ?SERVICE, system => ?SYSTEM, exports => ?MODULE,
                                         minted => fun(Tag, Reply) -> Test ! {minted, Tag, Reply} end,
                                         area => fun erx_area:open/1, clients => own, provide => false,
                                         policy => {erx_wm_single, #{}}, palette => dark}),
    {ok, Screen} = erx_screen:start_link({?MODULE, ?DRIVER}, light),
    {ok, Client} = erx_win_sup:start_link(),
    [true = unlink(P) || P <- [Winfs, Screen, Client]],
    Tag = erlang:unique_integer([positive]),
    erx_winfs ! {erx_origin, ?SYSTEM,
                 {erx_facet_mint, Tag, ?SERVICE, ?SESSION, root, #{session => true, windows => 2}}},
    Grant = receive {minted, Tag, {ok, G, _Tree}} -> G after ?WAIT -> error(no_mint) end,
    persistent_term:put({erx_stand_in, cap, ?SERVICE}, Grant),
    persistent_term:put({erx_stand_in, file_grant, ?SERVICE}, erlang:append_element(Grant, rw)),
    persistent_term:put({erx_stand_in, owner, Grant}, ?SESSION),
    #{image => Image, grant => Grant, procs => [Client, Screen, Winfs, Driver]}.

stop(#{procs := Procs}) ->
    _ = [kill(P) || P <- Procs],
    _ = [persistent_term:erase(K) || {K, _} <- persistent_term:get(),
                                     is_tuple(K), element(1, K) =:= erx_stand_in
                                         orelse element(1, K) =:= erx_area_stand_in],
    ok.

kill(Pid) ->
    Ref = monitor(process, Pid),
    exit(Pid, kill),
    receive {'DOWN', Ref, process, Pid, _} -> ok end.

-doc false.
with(Case) ->
    Fixture = start(),
    try Case(Fixture) after stop(Fixture) end.

-doc false.
flushed() ->
    receive {flushed, Rects} -> Rects after ?WAIT -> error(no_flush) end.

%% Cases ---------------------------------------------------------------------

open_draw_present_test() ->
    with(fun(#{image := Screen}) ->
        {ok, Window} = erx_win:open(?SERVICE, #{name => <<"main">>}),
        {ok, Image} = erx_win:image(Window),
        {ok, _} = erx_memdraw:load(Image, {2, 1, 3, 2}, <<16#11, 16#22, 16#33, 0>>),
        ok = erx_win:present(Window, [{2, 1, 3, 2}]),
        _ = flushed(),
        {ok, Pixel} = erx_memdraw:read(Screen, {2, 1, 3, 2}),
        ?assertEqual(<<16#11, 16#22, 16#33>>, binary:part(Pixel, 0, 3)),
        ?assertEqual({error, eexist}, erx_win:open(?SERVICE, #{name => <<"main">>}))
    end).

resized_test() ->
    with(fun(#{image := Screen}) ->
        {ok, Window} = erx_win:open(?SERVICE, #{}),
        {ok, Before} = erx_pixels:alloc(?SESSION, 1),
        %% The screen shrinks: the window's size changes and its next mouse read is r.
        _ = erx_winfs:attach({0, 0, 6, 3}, <<"x8r8g8b8">>),
        ?assertMatch({ok, {resized, _, _, _, _}}, erx_win:mouse(Window)),
        {ok, Resized, Image} = erx_win:resized(Window),
        ?assertEqual({ok, <<0:(6 * 32)>>}, erx_memdraw:read(Image, {0, 0, 6, 1})),
        ?assertEqual({error, einval}, erx_memdraw:read(Image, {0, 0, 7, 1})),
        ?assertEqual({0, 0, 6, 3}, maps:get(rect, Resized)),
        %% present/2 sends the buffer at the window's size, the stride the image is drawn at.
        {ok, _} = erx_memdraw:load(Image, {5, 2, 6, 3}, <<16#77, 16#88, 16#99, 0>>),
        ok = erx_win:present(Resized, [{5, 2, 6, 3}]),
        _ = flushed(),
        {ok, Pixel} = erx_memdraw:read(Screen, {5, 2, 6, 3}),
        ?assertEqual(<<16#77, 16#88, 16#99>>, binary:part(Pixel, 0, 3)),
        %% Nothing was allocated between the two probes but the probes themselves.
        {ok, After} = erx_pixels:alloc(?SESSION, 1),
        ?assertEqual(Before + ?PAGE, After)
    end).

kbd_label_resize_test() ->
    with(fun(_) ->
        {ok, Window} = erx_win:open(?SERVICE, #{}),
        %% Keys reach the window once its frame is on the screen.
        ok = erx_win:present(Window, []),
        %% A keyboard driver's record of KEY_A going down, evdev code 30.
        ok = erx_winfs:input(<<"kbd">>, {key, down, 30}),
        ?assertEqual({ok, {down, "a"}}, erx_win:kbd(Window)),
        ?assertEqual({ok, {typed, $a}}, erx_win:kbd(Window)),
        ok = erx_win:label(Window, <<"a label">>),
        ?assertEqual({error, einval}, erx_win:resize(Window, {0, 0, 4, 4}))
    end).

%% A kbd read whose count cannot hold the record at the head of the queue fails with
%% EINVAL and leaves it there (docs/design-display.md, "The window tree"): with Ctrl and
%% Shift held, KEY_A's down is a 9-byte k record, which a 6-byte read refuses and a
%% 64-byte read then takes.
a_short_kbd_read_leaves_its_record_test() ->
    with(fun(_) ->
        {ok, Window} = erx_win:open(?SERVICE, #{}),
        ok = erx_win:present(Window, []),
        ok = erx_winfs:input(<<"kbd">>, {key, down, ?ERX_EVDEV_KEY_LEFTCTRL}),
        ok = erx_winfs:input(<<"kbd">>, {key, down, ?ERX_EVDEV_KEY_LEFTSHIFT}),
        held_runes(Window, 2),
        ok = erx_winfs:input(<<"kbd">>, {key, down, ?ERX_EVDEV_KEY_A}),
        ?assertEqual({error, einval}, erx_win:read_at(Window, kbd, 0, 6)),
        {ok, Record} = erx_win:read_at(Window, kbd, 0, 64),
        ?assertEqual(9, byte_size(Record)),
        {ok, {down, Runes}} = erx_win_core:kbd(Record),
        ?assert(lists:member($a, Runes))
    end).

%% Reads the window's kbd until a k record holds Count runes.
held_runes(Window, Count) ->
    {ok, Record} = erx_win:read_at(Window, kbd, 0, 64),
    case erx_win_core:kbd(Record) of
        {ok, {down, Runes}} when length(Runes) =:= Count -> ok;
        _ -> held_runes(Window, Count)
    end.

%% A program's /dev tree relays kbd, mouse, wctl and label on the handle's
%% fids (docs/design-files.md, "A program's window"): a label written at an
%% offset reads back, a kbd record reads raw, and ctl has no clause.
relay_test() ->
    with(fun(_) ->
        {ok, Window} = erx_win:open(?SERVICE, #{}),
        ?assertMatch({ok, 7, _}, erx_win:write_at(Window, label, 0, <<"a label">>)),
        ?assertEqual({ok, <<"label">>}, erx_win:read_at(Window, label, 2, 64)),
        ok = erx_win:present(Window, []),
        ok = erx_winfs:input(<<"kbd">>, {key, down, 30}),
        ?assertMatch({ok, <<"k", _/binary>>}, erx_win:read_at(Window, kbd, 0, 64)),
        ?assertError(function_clause, erx_win:read_at(Window, ctl, 0, 144)),
        ?assertError(function_clause, erx_win:write_at(Window, ctl, 0, <<"present">>))
    end).

%% A draw connection keeps a program's kbd read while it serves others
%% (docs/design-display.md, "Erlang clients"): send_read/4 answers at once, the
%% display's reply arrives as a message reply/2 takes for its id, and a flush of
%% a read the display holds cancels it, which the display answers eintr. ctl has
%% no clause.
send_read_test() ->
    with(fun(_) ->
        {ok, Window} = erx_win:open(?SERVICE, #{}),
        ok = erx_win:present(Window, []),
        ok = erx_winfs:input(<<"kbd">>, {key, down, 30}),
        {ok, Read} = erx_win:send_read(Window, kbd, 0, 64),
        ?assertMatch({ok, <<"k", _/binary>>}, answer(Read)),
        %% The key down queued its c record too, which the next read takes.
        {ok, Typed} = erx_win:send_read(Window, kbd, 0, 64),
        ?assertMatch({ok, <<"c", _/binary>>}, answer(Typed)),
        {ok, Held} = erx_win:send_read(Window, kbd, 0, 64),
        ok = erx_win:send_flush(Window, Held),
        ?assertEqual({error, eintr}, answer(Held)),
        ?assertError(function_clause, erx_win:send_read(Window, ctl, 0, 144)),
        ?assertError(function_clause, erx_win:send_read(Window, wctl, 0, 64))
    end).

%% The answer to Id among the messages that arrive, as a keeper's loop takes it,
%% passing the others by.
answer(Id) ->
    receive
        Message ->
            case erx_win:reply(Message, Id) of
                {reply, Answer} -> Answer;
                no_reply -> answer(Id)
            end
    after ?WAIT -> error(no_reply)
    end.

no_room_test() ->
    with(fun(#{grant := Grant}) ->
        {ok, _} = erx_win:open(?SERVICE, #{name => <<"first">>}),
        %% Each buffer of the 8 by 4 screen is one page: the last three go to probes.
        [{ok, _} = erx_pixels:alloc(?SESSION, 1) || _ <- [1, 2, 3]],
        ?assertEqual({error, enomem}, erx_win:open(?SERVICE, #{name => <<"second">>})),
        %% The refused window was removed: its name is free and no walk reaches it.
        ?assertMatch({ok, _}, getattr(Grant, <<"first">>)),
        ?assertEqual({error, enoent}, getattr(Grant, <<"second">>))
    end).

no_grant_test() ->
    ?assertEqual({error, none}, erx_win:open(no_such_display, #{})).

%% A domain that holds the grant and erx_win's code but runs no allocator has no pixel
%% area for a buffer: the open answers none and leaves no window behind.
no_allocator_test() ->
    with(fun(#{grant := Grant}) ->
        Pixels = whereis(erx_pixels),
        kill(Pixels),
        ?assertEqual({error, none}, erx_win:open(?SERVICE, #{name => <<"first">>})),
        ?assertEqual({error, enoent}, getattr(Grant, <<"first">>))
    end).

%% A grant whose opens are all spent: the window's mkdir is refused emfile with its
%% open, so no window is made that no open holds. Once the opens are back the name is
%% free (docs/design-file-requests.md, "The file record").
no_open_left_test() ->
    with(fun(#{grant := {Owner, No} = Grant}) ->
        Fill = fun(_) -> {ok, Open, _} = record(Owner, {open, make_ref(), {grant, No, [], follow}, none, [], 0}), Open end,
        Opens = lists:map(Fill, lists:seq(1, erx_fs_owner:opens_max())),
        ?assertEqual({error, emfile}, erx_win:open(?SERVICE, #{name => <<"spent">>, buffer => none})),
        [ok = record(Owner, {close, make_ref(), Open}) || Open <- Opens],
        ?assertEqual({error, enoent}, getattr(Grant, <<"spent">>)),
        ?assertMatch({ok, _}, erx_win:open(?SERVICE, #{name => <<"spent">>, buffer => none}))
    end).

%% A record of this domain sent to Owner, and its reply.
record(Owner, Record) ->
    Tag = element(2, Record),
    Owner ! ?ERX_FILE_MSG_RECORD(self(), Record),
    receive ?ERX_FILE_MSG_REPLY(Tag, Reply) -> Reply after ?WAIT -> error({no_reply, Record}) end.

%% A range allocated by someone else, as a program's handler lends one, and the area
%% filled behind it: an open that allocated anything would answer enomem.
lent_range() ->
    {ok, Range} = erx_pixels:alloc(?SESSION, ?PAGE),
    [{ok, _} = erx_pixels:alloc(?SESSION, 1) || _ <- [1, 2, 3]],
    ?assertEqual({error, enomem}, erx_pixels:alloc(?SESSION, 1)),
    Range.

lent_range_test() ->
    with(fun(#{image := Screen}) ->
        Range = lent_range(),
        {ok, Window} = erx_win:open(?SERVICE, #{buffer => none}),
        %% The window's ctl names the display's channel, the scale 1/1 and the palette
        %% the window system was started with.
        #{peer := ?SESSION, rect := {0, 0, ?WIDTH, ?HEIGHT}, chan := #{text := <<"x8r8g8b8">>,
                                                                     code := Code},
          scale := {1, 1}, palette := dark} =
            erx_win:info(Window),
        ?assertEqual({error, none}, erx_win:image(Window)),
        ?assertEqual({error, none}, erx_win:lease(Window, self())),
        ?assertEqual({error, none}, erx_win:present(Window, [])),
        {ok, Area, _} = erx_area:open(?SESSION),
        {ok, Image} = erx_memdraw:wrap(Area, Range, {0, 0, ?WIDTH, ?HEIGHT}, Code),
        {ok, _} = erx_memdraw:load(Image, {5, 2, 6, 3}, <<16#44, 16#55, 16#66, 0>>),
        Buffer = #{offset => Range, width => ?WIDTH, height => ?HEIGHT},
        ok = erx_win:present(Window, Buffer, [{5, 2, 6, 3}]),
        _ = flushed(),
        {ok, Pixel} = erx_memdraw:read(Screen, {5, 2, 6, 3}),
        ?assertEqual(<<16#44, 16#55, 16#66>>, binary:part(Pixel, 0, 3))
    end).

lent_range_resized_test() ->
    with(fun(_) ->
        Range = lent_range(),
        {ok, Window} = erx_win:open(?SERVICE, #{buffer => none}),
        _ = erx_winfs:attach({0, 0, 6, 3}, <<"x8r8g8b8">>),
        ?assertMatch({ok, {resized, _, _, _, _}}, erx_win:mouse(Window)),
        {ok, Resized, none} = erx_win:resized(Window),
        ?assertMatch(#{rect := {0, 0, 6, 3}}, erx_win:info(Resized)),
        %% The range keeps the size it was drawn at; the display clips it to the window.
        ?assertEqual(ok, erx_win:present(Resized, #{offset => Range, width => ?WIDTH,
                                                     height => ?HEIGHT}, []))
    end).

present_area_end_test() ->
    with(fun(_) ->
        {ok, Window} = erx_win:open(?SERVICE, #{buffer => none}),
        Last = ?AREA - ?PAGE,
        Present = fun(Offset, Width, Height) ->
                      erx_win:present(Window, #{offset => Offset, width => Width, height => Height}, [])
                  end,
        %% A buffer's bytes are its rows and the word past them (erx_chan:bytes/3). In the
        %% area's last page: 127 rows of 32 bytes and the word fit with room to spare; one
        %% row of 1,023 pixels and the word end at the area's last byte; one of 1,024
        %% pixels passes it by a word, as does a buffer at the area's end.
        ?assertEqual(ok, Present(Last, ?WIDTH, 127)),
        ?assertEqual(ok, Present(Last, 1023, 1)),
        ?assertEqual({error, einval}, Present(Last, 1024, 1)),
        ?assertEqual({error, einval}, Present(?AREA, ?WIDTH, 1))
    end).

%% The attributes of Name at the root of the grant's tree, by a record sent as a client
%% of the owner's own domain sends it: bare, tagged with a reference.
getattr({Owner, No}, Name) ->
    Tag = make_ref(),
    Owner ! ?ERX_FILE_MSG_RECORD(self(), {getattr, Tag, {grant, No, [Name], follow}}),
    receive ?ERX_FILE_MSG_REPLY(Tag, Reply) -> Reply after ?WAIT -> error({no_reply, Name}) end.

%% A display of another domain (docs/design-file-requests.md, "Crossings"): the window's
%% records pass the domain's sender, so its mkdir is the sender's, and the window ends at
%% its caller's end because the sender closes the caller's open of its directory. Its
%% name is then free again and the grant's windows quota spent on it is back.
a_window_of_another_domain_ends_with_its_caller_test() ->
    with(fun(#{grant := {Owner, _} = Grant}) ->
        persistent_term:put({erx_dist, Owner}, ?OTHER_DOMAIN),
        Sender = sender(),
        try
            {{ok, Window}, Caller} = in_caller(fun() -> erx_win:open(?SERVICE, #{name => <<"far">>,
                                                                                 buffer => none}) end),
            ?assertMatch({ok, _}, getattr(Grant, <<"far">>)),
            ?assertEqual(ok, erx_win:label(Window, <<"far">>)),
            ok = ended(Caller),
            ?assertEqual({error, enoent}, gone_soon(Grant, <<"far">>, 50)),
            {{ok, _}, Again} = in_caller(fun() -> erx_win:open(?SERVICE, #{name => <<"far">>,
                                                                           buffer => none}) end),
            {{ok, _}, Second} = in_caller(fun() -> erx_win:open(?SERVICE, #{buffer => none}) end),
            [ok = ended(Pid) || Pid <- [Again, Second]]
        after
            kill(Sender),
            persistent_term:erase({erx_dist, Owner})
        end
    end).

%% Runs Fun in a process of its own that stays alive until ended/1: Fun's answer and the
%% process.
in_caller(Fun) ->
    Test = self(),
    Caller = spawn(fun() -> Test ! {held, self(), Fun()}, receive stop -> ok end end),
    receive {held, Caller, Answer} -> {Answer, Caller} after ?WAIT -> error(no_caller) end.

ended(Caller) ->
    Ref = monitor(process, Caller),
    Caller ! stop,
    receive {'DOWN', Ref, process, Caller, _} -> ok end.

%% Name's getattr once it answers enoent, or its last answer after Tries tries.
gone_soon(Grant, Name, Tries) ->
    case getattr(Grant, Name) of
        {error, enoent} = Gone -> Gone;
        Answer when Tries =:= 0 -> Answer;
        _ -> timer:sleep(20), gone_soon(Grant, Name, Tries - 1)
    end.

%% A stand-in for the domain's sender, registered as erx_file_sender: it sends each
%% caller's record to its owner under a tag of its own, answers the caller under the
%% caller's reference, keeps the opens each caller holds from their replies, and closes
%% them at the caller's end (docs/design-file-requests.md, "The sender closes an ended
%% caller's opens"). A cancel it sends on as the owner's cancel of its own tag.
sender() ->
    Pid = spawn(fun() -> sending(#{}, #{}) end),
    true = register(erx_file_sender, Pid),
    Pid.

sending(Sent, Opens) ->
    receive
        ?ERX_FILE_MSG_SEND(Caller, Ref, Owner, Record) ->
            Tag = make_ref(),
            Owner ! ?ERX_FILE_MSG_RECORD(self(), setelement(2, Record, Tag)),
            Watched = case Opens of
                          #{Caller := _} -> Opens;
                          #{} -> _ = monitor(process, Caller), Opens#{Caller => []}
                      end,
            sending(Sent#{Tag => {Caller, Ref, Owner, Record}}, Watched);
        ?ERX_FILE_MSG_CANCEL(Caller, Ref) ->
            _ = [Owner ! ?ERX_FILE_MSG_RECORD(self(), {cancel, Tag})
                 || {Tag, {C, R, Owner, _}} <- maps:to_list(Sent), C =:= Caller, R =:= Ref],
            sending(Sent, Opens);
        ?ERX_FILE_MSG_REPLY(Tag, Reply) when is_map_key(Tag, Sent) ->
            {{Caller, Ref, Owner, Record}, Rest} = maps:take(Tag, Sent),
            Caller ! ?ERX_FILE_MSG_ANSWER(Ref, Reply),
            Held = maps:get(Caller, Opens, []),
            sending(Rest, Opens#{Caller => held(Owner, Record, Reply, Held)});
        ?ERX_FILE_MSG_REPLY(_, _) ->
            %% The answer to a close sent at a caller's end.
            sending(Sent, Opens);
        {'DOWN', _, process, Caller, _} ->
            _ = [Owner ! ?ERX_FILE_MSG_RECORD(self(), {close, make_ref(), N})
                 || {Owner, N} <- maps:get(Caller, Opens, [])],
            sending(Sent, maps:remove(Caller, Opens))
    end.

held(Owner, {open, _, _, _, _, _}, {ok, N, _}, Held) -> [{Owner, N} | Held];
held(Owner, {mkdir, _, _, _, _, true}, {ok, N, _}, Held) -> [{Owner, N} | Held];
held(Owner, {close, _, N}, _, Held) -> lists:delete({Owner, N}, Held);
held(Owner, {remove, _, N}, ok, Held) -> lists:delete({Owner, N}, Held);
held(_Owner, _Record, _Reply, Held) -> Held.
