# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
"""The reads of test/bt/board_peer.py against a stand-in for a board whose link has no key
(test/host/ble_board_peer_test.rb runs it, in Bumble's environment).

Usage: board_peer_test.py BOARD_PEER

BOARD_PEER is the path of the script under test, so a copy with a seeded fault is run
by the same driver. The stand-in answers each read as erx_gatt_gate:check/2 does on a
link with no key: the value at level open and Insufficient Authentication above. Exits 0
when every read is judged as the declared level says, and 1 with what differed
on standard error."""

import asyncio
import contextlib
import importlib.util
import io
import json
import sys
from types import SimpleNamespace

from bumble import att
from bumble.core import UUID

SERVICE = UUID("eb417d8e-58b1-4f45-b9f5-e9e24e229b0f")
# bondcheck's three characteristics (abi/gatt/bondcheck.txt), by name.
CHARACTERISTICS = {
    "encrypted": UUID("eb417d8f-58b1-4f45-b9f5-e9e24e229b0f"),
    "authenticated": UUID("eb417d90-58b1-4f45-b9f5-e9e24e229b0f"),
    "bonded": UUID("eb417d91-58b1-4f45-b9f5-e9e24e229b0f"),
}
DEVICE_NAME = UUID("2a00")
NAME = "erxos"


def load(path):
    sys.dont_write_bytecode = True  # the script under test may be in the tree
    specification = importlib.util.spec_from_file_location("board_peer_under_test", path)
    module = importlib.util.module_from_spec(specification)
    specification.loader.exec_module(module)
    return module


class Link:
    """A link with no key: each characteristic answers its declared level's refusal, or
    its value where it has none; answers sets another answer, a value or an error, by label."""

    def __init__(self, module, levels, services, answers=None):
        self.module = module
        self.services = services
        self.levels = levels
        self.answers = answers or {}

    async def read_value(self, characteristic):
        key = self.module.label(SimpleNamespace(uuid=self.services[characteristic.uuid]), characteristic)
        if key in self.answers:
            if isinstance(self.answers[key], Exception):
                raise self.answers[key]
            return self.answers[key]
        if self.levels.get(key, "open") != "open":
            raise att.ATT_Error(att.ErrorCode.INSUFFICIENT_AUTHENTICATION)
        return NAME.encode() if characteristic.uuid == DEVICE_NAME else b"value"


def reads(module, levels, answers=None):
    """The status, by step name, of every read step of a board whose services are bondcheck's and
    the GAP service's Device Name."""
    properties = module.Properties.READ
    services = [SimpleNamespace(uuid=SERVICE, characteristics=[
        SimpleNamespace(uuid=uuid, properties=properties, handle=0) for uuid in CHARACTERISTICS.values()]),
        SimpleNamespace(uuid=UUID("1800"), characteristics=[SimpleNamespace(uuid=DEVICE_NAME, properties=properties, handle=0)])]
    owners = {uuid: SERVICE for uuid in CHARACTERISTICS.values()}
    owners[DEVICE_NAME] = UUID("1800")
    board = module.Board(Link(module, levels, owners, answers), NAME, levels)
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        asyncio.run(board.characteristics(services))
    return {line["step"]: line["status"] for line in map(json.loads, out.getvalue().splitlines())}


def main(path):
    module = load(path)
    base = f"{module.spelling(SERVICE)}/"
    levels = {base + module.spelling(CHARACTERISTICS[name]): name for name in CHARACTERISTICS}
    problems = []

    def expect(what, got, wanted):
        if got != wanted:
            problems.append(f"{what}: {got}, wanted {wanted}")

    steps = reads(module, levels)
    for name, uuid in CHARACTERISTICS.items():
        expect(f"{name} refused at its level", steps.get(f"read {base}{module.spelling(uuid)}"), "passed")
    expect("Device Name, in no table of levels", steps.get("read 1800/2a00"), "passed")

    # A characteristic above open that answers a value is a failure.
    first = base + module.spelling(CHARACTERISTICS["encrypted"])
    steps = reads(module, levels, {first: b"leak"})
    expect("a protected value read on a link with no key", steps.get(f"read {first}"), "failed")

    # So is one that answers another refusal than the gate's on a link with no key.
    steps = reads(module, levels, {first: att.ATT_Error(att.ErrorCode.INSUFFICIENT_ENCRYPTION)})
    expect("another refusal", steps.get(f"read {first}"), "failed")

    # A characteristic declared open reads its value.
    steps = reads(module, {})
    expect("open characteristics read", [steps.get(f"read {base}{module.spelling(u)}") for u in CHARACTERISTICS.values()],
           ["passed"] * 3)
    for problem in problems:
        print(problem, file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
