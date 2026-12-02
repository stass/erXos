# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
"""Bumble's side of the Bluetooth board check (tools/ble_bumble_check.rb).

Usage: board_peer.py TRANSPORT NAME LEVELS

LEVELS is a JSON object from a characteristic's label, its service's UUID and its own
joined by a slash, to the level abi/gatt declares for its read (open, encrypted,
authenticated or bonded); a characteristic without an entry, GAP's and GATT's own,
reads open. The board must hold no bond for this script's address (PEER_ADDRESS), or
the link starts with a key and a protected read answers Insufficient Encryption.

As a central on the HCI controller TRANSPORT names (a Bumble transport spec), the
script scans for the board advertising as NAME, connects, exchanges the MTU,
discovers the table, reads every characteristic (a read of one without read must
be refused; a read of one whose level is above open must be refused with Insufficient
Authentication, as the link has no key), subscribes to every one that notifies or indicates, writes every
writable one and waits for its service to notify, sends a Pairing Request, which with no
`btpair` window open must be refused while the link stays up, and disconnects. It prints one JSON object a line on standard output, in order:

  {"step": S, "status": T, "detail": D}   one step's result; T is passed, failed,
                                          unsupported or timed out
  {"fact": "advertised", "uuids": [U]}    the service UUIDs the board advertises
  {"fact": "table", "services": [...]}    the discovered table: each service's
                                          uuid and characteristics, each with its
                                          uuid, properties and descriptor uuids
  {"done": true}                          the last line of a run that finished

A step whose failure leaves nothing for the next one to do (no advertisement, no
connection, no table) ends the run without the done line, and so does an ATT
request that timed out: ATT has no transaction identifiers, so a late answer
would be taken for the next request's, and the bearer is not used again (ATT
ends a bearer whose transaction timed out). A UUID is written as abi/gatt spells
it: four hexadecimal digits for a 16-bit one, the 8-4-4-4-12 form for a 128-bit
one, in lower case.

What the board sends is untrusted radio input. Nothing of it is printed as text:
values appear as hexadecimal octets, at most DETAIL_OCTETS of them, UUIDs and
numbers as the script formats them, error names as Bumble's enums name them,
and every other word of a detail is the script's own. The table is bounded by
MAX_SERVICES, MAX_CHARACTERISTICS and MAX_DESCRIPTORS, and every wait on the
radio by a deadline. Bumble's own log, which may quote what the board sent, goes
to standard error, the runner's log, never to a terminal.
"""

import asyncio
import json
import logging
import sys

from bumble import att, core, gatt, smp
from bumble.core import AdvertisingData
from bumble.device import Device, Peer
from bumble.transport import open_transport

Properties = gatt.Characteristic.Properties

# A random static address of the peer's own (two top bits set).
PEER_ADDRESS = "F0:5E:12:B7:00:01"
PROBE = b"erxos"
# ATT answers 247 (docs/design-bluetooth.md, "The ATT server").
MTU = 247
MAX_SERVICES = 32
MAX_CHARACTERISTICS = 64
MAX_DESCRIPTORS = 128
DETAIL_OCTETS = 32
SCAN_SECONDS = 20.0
CONNECT_SECONDS = 15.0
REQUEST_SECONDS = 10.0
# SMP's own timer is 30 s (Vol 3 Part H, 3.4).
PAIRING_SECONDS = 35.0
NOTIFY_SECONDS = 5.0
# How long the link must outlive a refused pairing.
LINGER_SECONDS = 2.0

# The level a characteristic without an entry in LEVELS reads at: the table's own GAP
# and GATT characteristics, which abi/gatt does not declare, are open.
OPEN = "open"
DEVICE_NAME = "2a00"
# The configuration each kind of subscription writes, notify preferred.
SUBSCRIPTIONS = ((Properties.NOTIFY, b"\x01\x00", True), (Properties.INDICATE, b"\x02\x00", False))
UUID_LISTS = (AdvertisingData.COMPLETE_LIST_OF_16_BIT_SERVICE_CLASS_UUIDS,
              AdvertisingData.COMPLETE_LIST_OF_128_BIT_SERVICE_CLASS_UUIDS)


class Timeout(Exception):
    """A wait on the radio outlived its deadline."""


class Stop(Exception):
    """A step failed in a way that leaves nothing for the next one; its text is
    the script's own."""


def emit(**line):
    print(json.dumps(line, sort_keys=True), flush=True)


def step(name, status, detail):
    emit(step=name, status=status, detail=detail)


def octets(value):
    value = bytes(value)
    shown = value[:DETAIL_OCTETS].hex()
    return shown + "..." if len(value) > DETAIL_OCTETS else shown or "(empty)"


def spelling(uuid):
    return uuid.to_hex_str("-").lower()


def protocol_error(error):
    return f"{error.error_namespace} error 0x{int(error.error_code):02x} {error.error_name}"


async def deadline(awaitable, seconds):
    try:
        return await asyncio.wait_for(awaitable, seconds)
    except asyncio.TimeoutError as error:
        raise Timeout from error


async def scan(device, name):
    """The address and advertised UUIDs of the first advertisement whose complete
    local name is NAME. Scanning actively, Bumble reports a scannable
    advertisement with its scan response, their data joined, so the UUID lists of
    the advertising data and the name of the scan response arrive together."""
    wanted = name.encode()
    found = asyncio.get_running_loop().create_future()

    def on_advertisement(advertisement):
        data = advertisement.data
        if not found.done() and data.get(AdvertisingData.COMPLETE_LOCAL_NAME, raw=True) == wanted:
            found.set_result((advertisement.address,
                              [spelling(uuid) for kind in UUID_LISTS for uuid in (data.get(kind) or [])]))

    device.on("advertisement", on_advertisement)
    await device.start_scanning(legacy=True, active=True, filter_duplicates=False)
    try:
        return await deadline(found, SCAN_SECONDS)
    finally:
        device.remove_listener("advertisement", on_advertisement)
        await device.stop_scanning()


async def discover(peer):
    """The table's services, each with its characteristics and their descriptors,
    within the bounds."""
    services = await deadline(peer.discover_services(), REQUEST_SECONDS)
    if len(services) > MAX_SERVICES:
        raise Stop(f"{len(services)} services, more than the {MAX_SERVICES} the check takes")
    for service in services:
        await deadline(peer.discover_characteristics(service=service), REQUEST_SECONDS)
    characteristics = [characteristic for service in services for characteristic in service.characteristics]
    if len(characteristics) > MAX_CHARACTERISTICS:
        raise Stop(f"{len(characteristics)} characteristics, more than the {MAX_CHARACTERISTICS} the check takes")
    for characteristic in characteristics:
        await deadline(peer.discover_descriptors(characteristic), REQUEST_SECONDS)
    descriptors = sum(len(characteristic.descriptors) for characteristic in characteristics)
    if descriptors > MAX_DESCRIPTORS:
        raise Stop(f"{descriptors} descriptors, more than the {MAX_DESCRIPTORS} the check takes")
    emit(fact="table", services=[
        {"uuid": spelling(service.uuid),
         "characteristics": [{"uuid": spelling(characteristic.uuid),
                              "properties": int(characteristic.properties),
                              "descriptors": [spelling(descriptor.type) for descriptor in characteristic.descriptors]}
                             for characteristic in service.characteristics]}
        for service in services])
    return services


def label(service, characteristic):
    return f"{spelling(service.uuid)}/{spelling(characteristic.uuid)}"


class Board:
    """The ATT steps on one connected board. Each step reports as it ends; an ATT
    request that timed out raises Stop once reported, as the bearer is then not
    used again. received holds, by handle, for each subscribed characteristic, an event set
    by each value it notifies or indicates."""

    def __init__(self, peer, name, levels):
        self.peer = peer
        self.name = name
        self.levels = levels
        self.received = {}

    async def run(self, name, action):
        """Runs action, which returns (status, detail), as the step name."""
        try:
            status, detail = await action()
        except Timeout:
            step(name, "timed out", f"no answer within {REQUEST_SECONDS:g} s")
            raise Stop(f"{name} timed out") from None
        except core.ProtocolError as error:
            status, detail = "failed", protocol_error(error)
        step(name, status, detail)
        return status

    async def request(self, awaitable):
        return await deadline(awaitable, REQUEST_SECONDS)

    async def mtu(self):
        answered = await self.request(self.peer.request_mtu(MTU))
        # Bumble keeps the smaller of the two, so a board answering more also shows 247.
        return ("passed" if answered == MTU else "failed"), f"MTU {answered}, the smaller of the two"

    async def read(self, service, characteristic):
        """A read on a link with no key: the value where the level is open, and
        Insufficient Authentication where it is above (erx_gatt_gate:check/2)."""
        level = self.levels.get(label(service, characteristic), OPEN)
        try:
            value = await self.request(self.peer.read_value(characteristic))
        except att.ATT_Error as error:
            if level != OPEN and error.error_code == att.ErrorCode.INSUFFICIENT_AUTHENTICATION:
                return "passed", f"Insufficient Authentication, as its level {level} says"
            raise
        if level != OPEN:
            return "failed", f"read {octets(value)} of a characteristic at level {level} on a link with no key"
        if spelling(characteristic.uuid) == DEVICE_NAME and bytes(value) != self.name.encode():
            return "failed", f"Device Name {octets(value)} is not the advertised name"
        return "passed", octets(value)

    async def refused_read(self, characteristic):
        try:
            value = await self.request(self.peer.read_value(characteristic))
        except att.ATT_Error as error:
            if error.error_code == att.ErrorCode.READ_NOT_PERMITTED:
                return "passed", "Read Not Permitted, as its properties say"
            return "failed", protocol_error(error)
        return "failed", f"read {octets(value)} of a characteristic without read"

    async def subscribe(self, characteristic, configuration, prefer_notify):
        cccd = characteristic.get_descriptor(gatt.GATT_CLIENT_CHARACTERISTIC_CONFIGURATION_DESCRIPTOR)
        if cccd is None:
            return "failed", "no Client Characteristic Configuration descriptor"
        received = asyncio.Event()
        await self.request(self.peer.subscribe(characteristic, lambda _value: received.set(),
                                               prefer_notify=prefer_notify))
        value = await self.request(self.peer.read_value(cccd))
        if bytes(value) != configuration:
            return "failed", f"configuration reads {octets(value)}, not {octets(configuration)}"
        self.received[characteristic.handle] = received
        return "passed", f"configuration reads back {octets(configuration)}"

    async def write(self, characteristic):
        try:
            await self.request(self.peer.write_value(characteristic, PROBE, with_response=True))
        except att.ATT_Error as error:
            # The board answers Unlikely Error for a service no app serves, and for a
            # handler that failed (docs/design-bluetooth.md, "The `ble` facet").
            if error.error_code == att.ErrorCode.UNLIKELY_ERROR:
                return "unsupported", "answered Unlikely Error: no app serves the service, or its handler failed"
            return "failed", protocol_error(error)
        if not characteristic.properties & Properties.READ:
            return "passed", f"wrote {octets(PROBE)}; not readable, so not read back"
        value = await self.request(self.peer.read_value(characteristic))
        if bytes(value) != PROBE:
            return "failed", f"wrote {octets(PROBE)}, read back {octets(value)}"
        return "passed", f"wrote and read back {octets(PROBE)}"

    async def write_command(self, characteristic):
        await self.request(self.peer.write_value(characteristic, PROBE, with_response=False))
        return "unsupported", f"sent {octets(PROBE)}; ATT answers no command, so only a notification shows it"

    async def characteristics(self, services):
        for service in services:
            for characteristic in service.characteristics:
                if characteristic.properties & Properties.READ:
                    await self.run(f"read {label(service, characteristic)}", lambda: self.read(service, characteristic))
                else:
                    await self.run(f"read {label(service, characteristic)}, refused",
                                   lambda: self.refused_read(characteristic))
        for service in services:
            for characteristic in service.characteristics:
                for kind, configuration, prefer_notify in SUBSCRIPTIONS:
                    if characteristic.properties & kind:
                        await self.run(f"subscribe {label(service, characteristic)}",
                                       lambda: self.subscribe(characteristic, configuration, prefer_notify))
                        break
        for service in services:
            await self.service_writes(service)

    async def service_writes(self, service):
        """Writes each writable characteristic of the service, then, when the
        service has a subscribed characteristic, waits for it to notify: a value
        that follows the writes, not one that came before them."""
        subscribed = [self.received[characteristic.handle] for characteristic in service.characteristics
                      if characteristic.handle in self.received]
        writable = [characteristic for characteristic in service.characteristics
                    if characteristic.properties & (Properties.WRITE | Properties.WRITE_WITHOUT_RESPONSE)]
        if not writable:
            return
        for received in subscribed:
            received.clear()
        taken = []
        for characteristic in writable:
            if characteristic.properties & Properties.WRITE:
                taken.append(await self.run(f"write {label(service, characteristic)}",
                                            lambda: self.write(characteristic)) == "passed")
            if characteristic.properties & Properties.WRITE_WITHOUT_RESPONSE:
                await self.run(f"write command {label(service, characteristic)}",
                               lambda: self.write_command(characteristic))
        if subscribed:
            await self.run(f"notification {spelling(service.uuid)}", lambda: self.notification(subscribed, any(taken)))

    async def notification(self, subscribed, taken):
        waits = [asyncio.ensure_future(received.wait()) for received in subscribed]
        done, pending = await asyncio.wait(waits, timeout=NOTIFY_SECONDS, return_when=asyncio.FIRST_COMPLETED)
        for wait in pending:
            wait.cancel()
        if done:
            return "passed", "the service notified after the writes"
        if not taken:
            return "unsupported", f"no write was taken and nothing notified within {NOTIFY_SECONDS:g} s"
        return "timed out", f"no notification or indication within {NOTIFY_SECONDS:g} s of the writes"


def refusal(error, link_up):
    """The pairing step's verdict on the board's answer, a ProtocolError, with no window
    open: Pairing Failed, Pairing Not Supported, and the link still up."""
    if error.error_namespace != "smp" or error.error_code != smp.ErrorCode.PAIRING_NOT_SUPPORTED:
        return "failed", protocol_error(error)
    if not link_up:
        return "failed", "Pairing Not Supported (0x05), but the board ended the link"
    return "passed", "Pairing Failed, Pairing Not Supported (0x05), the link still up"


async def pairing(connection):
    """What the board answers a Pairing Request while no `btpair` window is open: Pairing
    Failed, Pairing Not Supported, the link staying up (docs/design-bluetooth.md, "On QEMU
    against Bumble", stage 4's row of a pairing with no window open). The pairing card's
    pairing rows run inside a window (tools/ble_bumble_check.rb --pair)."""
    ended = []
    connection.on("disconnection", ended.append)
    try:
        await deadline(connection.pair(), PAIRING_SECONDS)
    except Timeout:
        return "timed out", f"no SMP answer within {PAIRING_SECONDS:g} s"
    except core.ProtocolError as error:
        # The board's end of the link follows its Pairing Failed, if it comes at all.
        await asyncio.sleep(LINGER_SECONDS)
        return refusal(error, not ended)
    return "failed", "paired with no btpair window open"


async def disconnect(connection):
    ended = asyncio.get_running_loop().create_future()
    connection.on("disconnection", lambda reason: ended.done() or ended.set_result(reason))
    try:
        await deadline(connection.disconnect(), REQUEST_SECONDS)
        reason = await deadline(ended, REQUEST_SECONDS)
    except Timeout:
        return "timed out", f"no disconnection within {REQUEST_SECONDS:g} s"
    return "passed", f"disconnected, reason 0x{int(reason):02x}"


async def connected(connection, name, levels):
    """The steps on a connection, ending in its disconnection whatever they do."""
    board = Board(Peer(connection), name, levels)
    try:
        await board.run("exchange MTU", board.mtu)
        try:
            services = await discover(board.peer)
        except Timeout:
            step("discover", "timed out", f"a discovery request got no answer within {REQUEST_SECONDS:g} s")
            return False
        except Stop as error:
            step("discover", "failed", str(error))
            return False
        step("discover", "passed", f"{len(services)} services")
        await board.characteristics(services)
        step("pairing request", *await pairing(connection))
        return True
    except Stop:
        return False
    finally:
        step("disconnect", *await disconnect(connection))


async def check(transport, name, levels):
    async with await open_transport(transport) as (source, sink):
        device = Device.with_hci("erxos-check", PEER_ADDRESS, source, sink)
        await device.power_on()
        try:
            address, advertised = await scan(device, name)
        except Timeout:
            step("scan", "timed out", f"no advertisement named as asked within {SCAN_SECONDS:g} s")
            return
        step("scan", "passed", f"found at {address}")
        emit(fact="advertised", uuids=advertised)

        try:
            connection = await device.connect(address, timeout=CONNECT_SECONDS)
        except (asyncio.TimeoutError, core.TimeoutError):
            step("connect", "timed out", f"no connection within {CONNECT_SECONDS:g} s")
            return
        except core.BaseBumbleError as error:
            step("connect", "failed", type(error).__name__)
            return
        step("connect", "passed", f"connection handle 0x{connection.handle:04x}")
        if await connected(connection, name, levels):
            emit(done=True)


def main(arguments):
    if len(arguments) != 3 or not arguments[1].isascii() or not arguments[1].isprintable():
        print("usage: board_peer.py TRANSPORT NAME LEVELS", file=sys.stderr)
        return 2
    logging.basicConfig(level=logging.WARNING, stream=sys.stderr)
    asyncio.run(check(arguments[0], arguments[1], json.loads(arguments[2])))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
