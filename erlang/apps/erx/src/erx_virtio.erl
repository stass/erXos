%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_virtio).
-moduledoc """
The virtio drivers' transport calls (docs/design-virtio-pci.md, "The drivers"): where
virtio-mmio and virtio-pci differ for a driver, which is its bring-up and its interrupt
status, and nothing else. A driver meets its transport only here, as the one value
identify/3 answers and it keeps.

The module reaches no device: a driver hands it funs that read and write its own device's
registers by name and negotiate through the device NIF, so the driver applications stay
the only code that names the NIF (the device-callers chokepoint), and the cases run on the
host (test/erlang/erx_virtio_tests.erl). The `pci` facet is reached through erx_pci, its
one client.
""".

-export([identify/3, interrupt/3, negotiate/4, name/1]).

-export_type([transport/0, reason/0]).

-include("generated/erx_abi.hrl").

-doc "A device's virtio transport, which its record says.".
-type transport() :: virtio_mmio | virtio_pci.

-doc """
Why a transport is refused: `no_device` for an empty one, or the identification word that
disagreed, with the value read.
""".
-type reason() :: no_device | {magic | version | device_id, non_neg_integer()}.

-doc """
The transport of the device `Spec` records, once it is known to be a device of `DeviceId`.

A spec with a `place` is a PCIe function, whose kind the device service matched to the
function's vendor and device id when the PCIe domain reported it, so it is `virtio_pci`
without a read. Any other is a virtio-mmio transport, whose first registers `Read` reads:
the magic is checked first, then device id 0, an empty transport, then the version and the
device id. A driver must ignore an empty transport without reporting an error (virtio 1.2,
section 4.2.2.2), so it is `no_device` whatever version it reports: QEMU's transports offer
the legacy interface (version 1) unless told otherwise, and an empty one is no device, not
a device of the wrong version. A driver ignores `no_device` with no log line, and logs any
other reason once.
""".
-spec identify(map(), fun((magic | version | device_id) -> non_neg_integer()), pos_integer()) ->
          {ok, transport()} | {error, reason()}.
identify(#{place := _}, _Read, _DeviceId) ->
    {ok, virtio_pci};
identify(_Spec, Read, DeviceId) ->
    Magic = Read(magic),
    Version = Read(version),
    Found = Read(device_id),
    if
        Magic =/= ?ERX_VIRTIO_MMIO_MAGIC -> {error, {magic, Magic}};
        Found =:= 0 -> {error, no_device};
        Version =/= ?ERX_VIRTIO_MMIO_VERSION -> {error, {version, Version}};
        Found =/= DeviceId -> {error, {device_id, Found}};
        true -> {ok, virtio_mmio}
    end.

-doc """
The device's interrupt status, at a delivery of its line, before the driver acknowledges
the line and drains: bit 0 a queue's progress, bit 1 a configuration change.

On virtio-mmio the status is read and written back to the acknowledge (section 4.2.2). On
virtio-pci the ISR status is read once, which clears it (section 4.1.4.5); its bit 1 is the
one sign of a configuration change on the function's one message, and bit 0 stays clear
under MSI-X, so a driver drains every queue on every delivery whatever the status says.
""".
-spec interrupt(transport(), fun((atom()) -> non_neg_integer()),
                fun((atom(), non_neg_integer()) -> ok)) -> non_neg_integer().
interrupt(virtio_mmio, Read, Write) ->
    Status = Read(interrupt_status) band 3,
    ok = Write(interrupt_ack, Status),
    Status;
interrupt(virtio_pci, Read, _Write) ->
    Read(isr_status) band 3.

-doc """
The device's negotiation through `Negotiate`, the driver's fun over the device NIF's
negotiation, for the features `Wanted`.

On virtio-mmio it is one call. On virtio-pci the call stops at `reset`, once the device is
reset and its MSI-X table written and before any queue's address is, the function is let
master the bus (erx_pci:master/1), and the call with `continue` finishes it
(docs/design-pcie.md, "Who programs what, and when"). Each half's refusal is the answer,
and an answer of any other shape, a `reset` on virtio-mmio or none on virtio-pci, is
`{error, {negotiate, Answer}}`, so the function never runs without its master.
""".
-spec negotiate(transport(),
                fun((non_neg_integer() | continue) -> {ok, non_neg_integer()} | reset | {error, term()}),
                map(),
                non_neg_integer()) -> {ok, non_neg_integer()} | {error, term()}.
negotiate(virtio_mmio, Negotiate, _Spec, Wanted) ->
    answer(Negotiate(Wanted));
negotiate(virtio_pci, Negotiate, Spec, Wanted) ->
    maybe
        reset ?= Negotiate(Wanted),
        ok ?= erx_pci:master(Spec),
        answer(Negotiate(continue))
    else
        {error, _Reason} = Refused -> Refused;
        Other -> {error, {negotiate, Other}}
    end.

%% A negotiation's last answer: its features or its refusal, and nothing else.
answer({ok, Features} = Done) when is_integer(Features) -> Done;
answer({error, _Reason} = Refused) -> Refused;
answer(Other) -> {error, {negotiate, Other}}.

-doc "The transport as a driver's log line names it.".
-spec name(transport()) -> string().
name(virtio_mmio) -> "virtio-mmio version " ++ integer_to_list(?ERX_VIRTIO_MMIO_VERSION);
name(virtio_pci) -> "virtio-pci".
