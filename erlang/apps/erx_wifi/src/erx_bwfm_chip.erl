%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_chip).
-moduledoc """
The chip's cores and RAM as a pure core (docs/design-wifi.md, "The ROM and the
RAM"): the enumeration ROM into the cores the bring-up uses, and the ARM CR4's
capability and bank words into the RAM's size, as OpenBSD's
`bwfm_chip_dmp_erom_scan` and `bwfm_chip_tcm_ramsize` find them
(bwfm.c:1128-1242, 1533-1557).

Every word comes from the chip. The ROM is read as one block of
`bwfm_erom_bytes`, in one read for each 32 KiB backplane window it touches
(`rom_reads/1`), since an access past a window's end would reach function 1's
own registers. The block is walked with a cursor that each descriptor
advances: a component is two descriptors, an address descriptor one, or two
when it is wide, and one or two more when a size descriptor follows it. A
component without its second descriptor is refused, and so is a block that
ends before the end-of-table descriptor, inside a descriptor or not, so the
walk ends within the block.

A component is a core when it has wrappers, or is the PMU, which has none
(bwfm.c:1166-1168). Its base is its first 4 or 8 KiB slave port and its
wrapper its first 4 or 8 KiB wrapper, a master wrapper when a master port
follows the component, a slave wrapper otherwise (bwfm.c:1189-1240). Only a
32-bit address is taken, since the backplane is 32 bits wide; OpenBSD reads a
wide one's low word. The cores kept are the five `bwfm.txt` names; another
component is walked and dropped. A ROM that names one of the five twice, gives
one no base, or gives one but the PMU no wrapper is refused, and so is one
without the common core, the SDIO device core or the ARM CR4.

The RAM is the sum of the CR4's banks, `(size + 1)` blocks of 8 KiB, or of
1 KiB where the bank says so, over the two 4-bit bank counts of its capability
word: at most 30 banks of 1 MiB, so the top of RAM stays inside 32 bits.
""".

-include("generated/erx_abi.hrl").

-export([rom_reads/1, cores/1, banks/1, ram_size/1]).

-export_type([name/0, core/0, cores/0, reason/0]).

-doc "The cores the bring-up uses (bwfmreg.h:68-75).".
-type name() :: common | ieee80211 | pmu | sdio | arm_cr4.
-type address() :: 0..16#FFFFFFFF.
-doc "A core: its revision, its registers' base and its wrapper's, which only the PMU lacks.".
-type core() :: #{revision := byte(), base := address(), wrapper := address() | none}.
-type cores() :: #{name() => core()}.
-doc """
Why the chip was refused: a ROM pointer not word-aligned or whose block passes
the top of the address space (`rom_pointer`), a block that ends before its
end-of-table descriptor (`no_end`), a component without its second descriptor
(`component`), a core the bring-up uses named twice (`duplicate`), missing
(`missing`), or without its base or its wrapper (`address`).
""".
-type reason() :: rom_pointer | no_end | component | address | {duplicate | missing, name()}.

-doc """
The reads of the ROM block from the common core's ROM pointer: `{Address,
Length}`, one for each backplane window the block touches, in order.
""".
-spec rom_reads(address()) -> {ok, [{address(), pos_integer()}, ...]} | {error, {chip, rom_pointer}}.
rom_reads(Pointer) when Pointer band 3 =:= 0, Pointer + ?ERX_BWFM_EROM_BYTES =< 1 bsl 32 ->
    {ok, reads(Pointer, ?ERX_BWFM_EROM_BYTES)};
rom_reads(_Pointer) ->
    {error, {chip, rom_pointer}}.

reads(_Address, 0) ->
    [];
reads(Address, Bytes) ->
    Length = min(Bytes, ?ERX_BWFM_WINDOW_BYTES - (Address band ?ERX_BWFM_WINDOW_OFFSET_MASK)),
    [{Address, Length} | reads(Address + Length, Bytes - Length)].

-doc "The ROM block's cores the bring-up uses, by name.".
-spec cores(binary()) -> {ok, cores()} | {error, {chip, reason()}}.
cores(Rom) ->
    try
        named(descriptors(Rom, []))
    catch
        throw:Reason -> {error, {chip, Reason}}
    end.

%% The walk: each component with the ports that follow it, to the end-of-table descriptor.
%% Any other descriptor between components is passed over, as both drivers pass it.
descriptors(<<Word:4/binary, Rest/binary>> = Bytes, Cores) ->
    case type(Word) of
        ?ERX_BWFM_DMP_TYPE_END -> lists:reverse(Cores);
        ?ERX_BWFM_DMP_TYPE_COMPONENT ->
            {Component, After} = component(Bytes),
            {Ports, Next} = ports(After, []),
            descriptors(Next, [core(Component, Ports) | Cores]);
        _Other -> descriptors(Rest, Cores)
    end;
descriptors(_Bytes, _Cores) -> throw(no_end).

%% Every descriptor's type is its low 4 bits (bwfmreg.h:121), read through the address
%% layout, whose type bits they are.
type(Word) ->
    {ok, #{address := #{type := Type}}} = erx_abi_layout:decode(bwfm_dmp_address, Word),
    Type.

component(<<Pair:8/binary, Rest/binary>>) ->
    {ok, #{part := #{id := Id}, ports := Ports}} = erx_abi_layout:decode(bwfm_dmp_component, Pair),
    maps:get(ports_type, Ports) =:= ?ERX_BWFM_DMP_TYPE_COMPONENT orelse throw(component),
    {Ports#{id => Id}, Rest};
component(_Bytes) -> throw(no_end).

%% A component's master ports and addresses, up to the next component, the end or the
%% block's last whole word, which the walk reads next.
ports(<<Word:4/binary, Rest/binary>> = Bytes, Ports) ->
    case type(Word) of
        Stop when Stop =:= ?ERX_BWFM_DMP_TYPE_COMPONENT; Stop =:= ?ERX_BWFM_DMP_TYPE_END ->
            {lists:reverse(Ports), Bytes};
        ?ERX_BWFM_DMP_TYPE_MASTER_PORT -> ports(Rest, [master_port | Ports]);
        Type when Type band bnot ?ERX_BWFM_DMP_TYPE_WIDE =:= ?ERX_BWFM_DMP_TYPE_ADDRESS ->
            {Port, Next} = address(Word, Type band ?ERX_BWFM_DMP_TYPE_WIDE =/= 0, Rest),
            ports(Next, [Port | Ports]);
        _Other -> ports(Rest, Ports)
    end;
ports(Bytes, Ports) -> {lists:reverse(Ports), Bytes}.

%% An address, its high word when it is wide, and its size descriptor when its size is
%% given by one, itself wide or not (bwfm.c:1214-1228). Only a 32-bit address of 4 or
%% 8 KiB is a candidate for a base or a wrapper.
address(Word, Wide, Bytes) ->
    {ok, #{address := #{size := Size, port_kind := Kind, base := Base}}} =
        erx_abi_layout:decode(bwfm_dmp_address, Word),
    Rest = skip(Wide, Bytes),
    Next = case Size of
               ?ERX_BWFM_DMP_SIZE_DESCRIPTOR -> size_descriptor(Rest);
               _Fixed -> Rest
           end,
    Candidate = not Wide andalso (Size =:= ?ERX_BWFM_DMP_SIZE_4K orelse Size =:= ?ERX_BWFM_DMP_SIZE_8K),
    {{address, Candidate, Kind, Base}, Next}.

size_descriptor(<<Word:4/binary, Rest/binary>>) ->
    skip(type(Word) band ?ERX_BWFM_DMP_TYPE_WIDE =/= 0, Rest);
size_descriptor(_Bytes) -> throw(no_end).

skip(Wide, Bytes) ->
    Words = case Wide of true -> 1; false -> 0 end,
    case Bytes of
        <<_High:(Words * 32), Rest/binary>> -> Rest;
        _Short -> throw(no_end)
    end.

core(#{id := Id, revision := Revision, master_wrappers := Masters, slave_wrappers := Slaves}, Ports) ->
    case Masters + Slaves > 0 orelse Id =:= ?ERX_BWFM_CORE_PMU of
        true ->
            WrapperKind = case Ports of
                              [master_port | _] -> ?ERX_BWFM_DMP_MASTER_WRAPPER;
                              _ -> ?ERX_BWFM_DMP_SLAVE_WRAPPER
                          end,
            {Id, #{revision => Revision, base => first(?ERX_BWFM_DMP_SLAVE, Ports),
                   wrapper => first(WrapperKind, Ports)}};
        false ->
            none
    end.

first(Kind, Ports) ->
    case [Base || {address, true, K, Base} <- Ports, K =:= Kind] of
        [Base | _] -> Base;
        [] -> none
    end.

%% The five cores by name, each once, each with its base and, but the PMU, its wrapper.
named(Found) ->
    Named = [{name(Id), Core} || {Id, Core} <- Found, name(Id) =/= other],
    Cores = lists:foldl(fun({Name, Core}, Acc) ->
                                is_map_key(Name, Acc) andalso throw({duplicate, Name}),
                                Acc#{Name => addressed(Name, Core)}
                        end, #{}, Named),
    [is_map_key(Name, Cores) orelse throw({missing, Name}) || Name <- [common, sdio, arm_cr4]],
    {ok, Cores}.

addressed(_Name, #{base := none}) -> throw(address);
addressed(pmu, Core) -> Core;
addressed(_Name, #{wrapper := none}) -> throw(address);
addressed(_Name, Core) -> Core.

name(?ERX_BWFM_CORE_COMMON) -> common;
name(?ERX_BWFM_CORE_80211) -> ieee80211;
name(?ERX_BWFM_CORE_PMU) -> pmu;
name(?ERX_BWFM_CORE_SDIO) -> sdio;
name(?ERX_BWFM_CORE_ARM_CR4) -> arm_cr4;
name(_Id) -> other.

-doc "The number of the CR4's banks its capability word gives, at most 30.".
-spec banks(0..16#FFFFFFFF) -> 0..30.
banks(Cap) ->
    (Cap band ?ERX_BWFM_CR4_CAP_BANKS_A_MASK)
        + ((Cap band ?ERX_BWFM_CR4_CAP_BANKS_B_MASK) bsr ?ERX_BWFM_CR4_CAP_BANKS_B_SHIFT).

-doc "The RAM's size in bytes from each bank's information word, in bank order.".
-spec ram_size([0..16#FFFFFFFF]) -> non_neg_integer().
ram_size(Banks) ->
    lists:sum([((Info band ?ERX_BWFM_CR4_BANK_SIZE_MASK) + 1) * block(Info) || Info <- Banks]).

block(Info) when Info band ?ERX_BWFM_CR4_BANK_1K =/= 0 -> 1024;
block(_Info) -> 8192.
