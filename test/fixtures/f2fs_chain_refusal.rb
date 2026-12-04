# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The mount reader's refusal of a roll-forward chain (erx_f2fs_mount.erl), and the seeded
# fault that leaves it out, so that a chain passes as an interrupted checkpoint's blocks.
# The mount's host test seeds it against the host's own chains, the oracle guest's test
# against a chain Linux left.
module F2fsChainRefusal
  ANCHOR = '            require(not has(Flag, ?ERX_F2FS_NODE_MARK_FSYNC),'
  LEFT_OUT = '            require(true orelse has(Flag, ?ERX_F2FS_NODE_MARK_FSYNC),'
end
