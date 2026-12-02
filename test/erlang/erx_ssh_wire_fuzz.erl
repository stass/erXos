%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The fuzz target of erx_ssh_wire, the system domain's reader of what SSH hands it
%% (docs/design-ssh.md, "Verification"). Each round hands one reader an input: an
%% encoding of known content written here from the RFCs, not taken from erx_ssh_wire,
%% the same encoding mutated (bytes flipped, cut, inserted, a length word rewritten),
%% random bytes, or another term. Exchange inputs reach the bound and cross it, and
%% their strings run to the input's last byte as often as they leave a tail.
%% Whatever arrives, a reader returns {ok, _} or {error, badarg}, never raises and
%% makes no atom. What it accepts encodes back to the input: a signature or key blob
%% is the input whole, and an exchange's five strings are the input's front, its
%% server payload beginning with SSH_MSG_KEXINIT and the cookie it answers. An
%% encoding as written decodes to its content, an exchange's only within the bound
%% and with a server payload of that shape. The bound comes from the generated ABI
%% header; the seed from make check-fuzz.

-module(erx_ssh_wire_fuzz).
-export([run/1]).

-include("generated/erx_abi.hrl").

-define(ROUNDS, 30000).
-define(MIN_ACCEPTED, ?ROUNDS div 10).
%% RFC 8709, sections 4 and 6; RFC 4253, sections 7.1 and 12.
-define(NAME, <<"ssh-ed25519">>).
-define(KEXINIT, 20).
-define(MAX, ?ERX_SSH_EXCHANGE_INPUT_MAX).

run([Seed]) ->
    rand:seed(exsss, {20, 26, list_to_integer(Seed)}),
    %% Loading a module makes atoms; a round must not, so every module the rounds reach is loaded first.
    ok = erx_fuzz_warm:closure(?MODULE),
    Accepted = lists:sum([round_of() || _ <- lists:seq(1, ?ROUNDS)]),
    case Accepted >= ?MIN_ACCEPTED of
        true -> io:format("fuzz: ~p rounds ok, ~p accepted~n", [?ROUNDS, Accepted]);
        false -> error({too_few_accepted, Accepted})
    end.

%% 1 when the round's input was accepted.
round_of() ->
    case rand:uniform(3) of
        1 -> blob(signature, 64);
        2 -> blob(key_blob, 32);
        3 -> exchange()
    end.

%% A signature or key blob: the name and Size bytes, each length-prefixed. One in four
%% carries a payload a byte short or long, its length word matching it, which no reader
%% may take.
blob(Reader, Size) ->
    Length = lists:nth(rand:uniform(8), [Size - 1, Size + 1, Size, Size, Size, Size, Size, Size]),
    Content = rand:bytes(Length),
    Encoded = iolist_to_binary([string(?NAME), string(Content)]),
    {Input, Written} = varied(Encoded),
    AsWritten = Written andalso Length =:= Size,
    %% The encoding is one-to-one, so a blob of Size bytes that encodes back to its
    %% input decodes an encoding as written to its content.
    case {read(Reader, Input), AsWritten} of
        {{ok, Read}, _} ->
            byte_size(Read) =:= Size orelse error({wrong_size, Reader, Input, Read}),
            iolist_to_binary([string(?NAME), string(Read)]) =:= Input orelse error({not_its_input, Reader, Input, Read}),
            1;
        {{error, badarg}, false} -> 0;
        {Refused, true} -> error({refused_as_written, Reader, Input, Refused})
    end.

%% An exchange's hash input: five strings, the server's payload of the shape the reader
%% answers or not, and a tail it does not read, sized at times to the bound or past it.
exchange() ->
    Cookie = rand:bytes(16),
    Shaped = rand:uniform(8) > 1,
    ServerKexinit = case Shaped of
                        true -> <<?KEXINIT, Cookie/binary, (rand:bytes(rand:uniform(40) - 1))/binary>>;
                        false -> unshaped_kexinit()
                    end,
    Strings = [rand:bytes(rand:uniform(40) - 1), rand:bytes(rand:uniform(40) - 1),
               rand:bytes(rand:uniform(60) - 1), ServerKexinit, rand:bytes(rand:uniform(60) - 1)],
    Front = iolist_to_binary([string(S) || S <- Strings]),
    Encoded = <<Front/binary, (tail(byte_size(Front)))/binary>>,
    {Input, AsWritten} = varied(Encoded),
    Expected = Shaped andalso AsWritten andalso byte_size(Input) =< ?MAX,
    case {read(exchange, Input), Expected} of
        {{ok, Read}, true} ->
            #{client_version := C, server_version := S, client_kexinit := CK, server_kexinit := SK,
              host_key := H, server_cookie := Got} = Read,
            {[C, S, CK, SK, H], Got} =:= {Strings, Cookie} orelse error({decoded_differs, exchange, Input, Read}),
            1;
        {{ok, Read}, false} ->
            fronts(Input, Read) orelse error({not_its_input, exchange, Input, Read}),
            1;
        {{error, badarg}, false} -> 0;
        {Refused, true} -> error({refused_as_written, exchange, Input, Refused})
    end.

%% A server payload the reader refuses: another message number, or too short for a cookie.
unshaped_kexinit() ->
    case rand:uniform(2) of
        1 -> <<(rand:uniform(255) bxor ?KEXINIT), (rand:bytes(rand:uniform(30) + 15))/binary>>;
        2 -> <<?KEXINIT, (rand:bytes(rand:uniform(16) - 1))/binary>>
    end.

%% What follows the host key: mostly empty or short, rarely filling the input to the
%% bound or one byte past it.
tail(FrontSize) ->
    case rand:uniform(50) of
        1 -> rand:bytes(?MAX - FrontSize);
        2 -> rand:bytes(?MAX + 1 - FrontSize);
        N when N =< 25 -> <<>>;
        _ -> rand:bytes(rand:uniform(40))
    end.

%% Whether an accepted exchange is the front of its input: the five strings encode to
%% it, the server's payload begins with SSH_MSG_KEXINIT and the cookie, and the input
%% is within the bound.
fronts(Input, #{client_version := C, server_version := S, client_kexinit := CK, server_kexinit := SK,
                host_key := H, server_cookie := Cookie}) ->
    Front = iolist_to_binary([string(X) || X <- [C, S, CK, SK, H]]),
    byte_size(Input) =< ?MAX andalso binary:longest_common_prefix([Front, Input]) =:= byte_size(Front)
        andalso binary:part(SK, 0, min(17, byte_size(SK))) =:= <<?KEXINIT, Cookie/binary>>.

%% An input of a round and whether it is the encoding as written: the encoding, a
%% mutation of it, random bytes or another term.
varied(Encoded) ->
    case rand:uniform(10) of
        N when N =< 4 -> {Encoded, true};
        N when N =< 8 -> {mutated(Encoded), false};
        9 -> {rand:bytes(rand:uniform(120) - 1), false};
        10 -> {lists:nth(rand:uniform(4), [Encoded, binary_to_list(Encoded), {Encoded}, 42]), false}
    end.

%% A mutation can leave the encoding as it was; the readers then accept it, which the
%% round's soundness check covers.
mutated(<<>>) -> rand:bytes(rand:uniform(4));
mutated(Bytes) ->
    At = rand:uniform(byte_size(Bytes)) - 1,
    <<Before:At/binary, Byte, After/binary>> = Bytes,
    case rand:uniform(4) of
        1 -> <<Before/binary, (Byte bxor rand:uniform(255)), After/binary>>;
        2 -> Before;
        3 -> <<Before/binary, (rand:bytes(rand:uniform(4)))/binary, Byte, After/binary>>;
        4 -> length_rewritten(Bytes)
    end.

%% The first length word of the encoding rewritten to a nearby or a large value.
length_rewritten(<<Length:32, Rest/binary>>) ->
    New = case rand:uniform(3) of
              1 -> Length + rand:uniform(5) - 3;
              2 -> byte_size(Rest) + rand:uniform(3) - 2;
              3 -> rand:uniform(1 bsl 32) - 1
          end,
    <<(max(0, New)):32, Rest/binary>>;
length_rewritten(Short) -> Short.

read(Reader, Input) ->
    Atoms = erlang:system_info(atom_count),
    Read = try reader(Reader, Input)
           catch Class:Reason -> error({reader_raised, Reader, Class, Reason})
           end,
    erlang:system_info(atom_count) =:= Atoms orelse error({atoms_made, Reader}),
    case Read of
        {ok, _} -> Read;
        {error, badarg} -> Read;
        Other -> error({not_a_reader_answer, Reader, Other})
    end.

%% Each reader called by name, so erx_fuzz_warm:closure/1 finds the module in the imports.
reader(signature, Input) -> erx_ssh_wire:signature(Input);
reader(key_blob, Input) -> erx_ssh_wire:key_blob(Input);
reader(exchange, Input) -> erx_ssh_wire:exchange(Input).

string(Bytes) -> [<<(byte_size(Bytes)):32>>, Bytes].
