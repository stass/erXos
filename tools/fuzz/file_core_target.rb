# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../lib/erx/abi'
require_relative '../lib/erx/abi_record_layout'

# The file core's gate input and owners' replies: events of a kind byte, a 16-bit length
# and their bytes (tools/fuzz/file_core_fuzz.c): steps, a slot's bytes, replies in two pieces
# and in one, image ends and owner ends. Seeds are of the current record layout and
# version (abi/protocols/file.txt): a read of slot 0 answered with four bytes, the same read
# sent twice and cancelled, a read whose image ends before its reply, a read answered in one
# piece, and a read whose owner ends before its reply. Kinds 8 to 15 run a description or
# /tmp step (fuzz_desc); the seed tmp makes a file, shares, unlinks and closes it, and ends
# the image that held it. Kinds 0xf0 and up are a program's calls by name through the gate
# (fuzz_named), over a namespace that narrows the tree's directory sub as /w, rw, /r,
# read-only, and /e, rx: the seed names makes sub, a directory and a file, renames and links
# the file within /w and across entries of other rights, links the directory, changes the
# file's mode and asks its execution through /e, moves the working directory into /w/d for
# relative calls, and reads and removes a link.
schema = Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: File.expand_path('../..', __dir__), architecture: 'aarch64'))
protocol = schema.protocols.find { |item| item.key?(:records) }
version = Erx::ABI::RecordLayout.of(protocol).fetch(:version)
event = ->(kind, bytes) { [kind, bytes.bytesize].pack('Cv') + bytes }
desc = ->(kind, args, names = '') { event.call(kind, args.pack('C4') + names) }
call = ->(number) { [number, 0, ''].pack('VCa3') }
# A call by name (fuzz_named): its call's index, the image and follow bits, a mode or flags
# in two bytes (fuzz_named), the path and the second text.
named_calls = %i[mkdir unlink rename link symlink readlink access setattr chdir]
named = lambda do |name, path, second = '', image: 0, follow: false, extra: [0, 0]|
  event.call(0xf0 + named_calls.index(name), [image | (follow ? 2 : 0), path.bytesize, *extra].pack('C4') + path + second)
end
read = event.call(0, call.call(1) + [3, version, 0, 3, 0, 64, 0].pack('vvVQ<Q<VV'))
cancel = event.call(0, call.call(1) + [24, version, 0].pack('vvV'))
answer = event.call(2, [16].pack('v') + [0, 0, 4, 0].pack('l<VVV') + 'abcd')
Erx::PackFuzz.declare_target(
  sources: ['liberx/erx_file_core.c', 'liberx/erx_file_serve.c', 'liberx/erx_file_lane.c', 'liberx/erx_file_client.c', 'liberx/erx_file_reserve.c',
            'liberx/erx_avl.c', 'liberx/erx_file_desc.c', 'liberx/erx_resolve.c', 'liberx/release_fs.c', 'liberx/erx_tmp_tree.c', 'liberx/erx_file_record.c', 'liberx/erx_utf8.c',
            'build/gen/liberx/generated/file_record.c'],
  includes: %w[include liberx],
  seeds: {
    'read' => read + answer + read + event.call(0, call.call(2) + [3, version, 0, 3, 0, 64, 0].pack('vvVQ<Q<VV')),
    'cancel' => read + read + cancel + answer,
    'ended' => read + event.call(3, '') + answer + read,
    'whole' => read + event.call(5, [0, 0, 4, 0].pack('l<VVV') + 'abcd'),
    'owner-end' => read + event.call(4, '') + event.call(6, '') + answer + read,
    'tmp' => desc.call(8, [0, 3, 0, 3], 'a') + desc.call(10, [6, 0, 0, 0]) + desc.call(12, [5, 1, 0, 0]) +
      desc.call(15, [0, 0, 0, 3], 'a') + desc.call(11, [4, 0, 0, 0]) + desc.call(12, [5, 1, 0, 0]) +
      desc.call(14, [0, 0, 0, 0], 'a') + event.call(3, '') + desc.call(12, [5, 1, 0, 0]),
    'names' => named.call(:mkdir, '/tmp/sub', extra: [0x1e, 0xd0]) + named.call(:mkdir, '/w/d', extra: [0x1e, 0xd0]) +
      desc.call(8, [0, 3, 0, 3], 'sub/f') + named.call(:rename, '/w/f', '/w/g') + named.call(:link, '/w/g', '/w/k') +
      named.call(:link, '/r/g', '/w/x') + named.call(:link, '/w/d', '/w/y') +
      named.call(:setattr, '/w/g', follow: true, extra: [0x14, 0x01]) + named.call(:access, '/e/g', follow: true, extra: [4, 0]) +
      named.call(:symlink, '/w/l', 'g') + named.call(:readlink, '/r/l') + named.call(:chdir, '/w/d') +
      named.call(:mkdir, 'e', extra: [0x1e, 0xd0]) + named.call(:rename, '../k', 'e/k') + named.call(:access, '../l', follow: true) +
      named.call(:unlink, 'e', extra: [1, 0]) + named.call(:unlink, 'e/k') + named.call(:unlink, 'e', extra: [1, 0]) +
      named.call(:chdir, '/r') + named.call(:unlink, '/w/l') + named.call(:mkdir, '/dev/m', image: 1)
  }
)
