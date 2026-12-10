# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../lib/erx/abi'
require_relative '../lib/erx/abi_record_layout'

# The file record's C decoder: a form byte, then a head and a slot, whose bytes
# past the record's tail are a reply to it. Seeds are records of the current
# layout and version (abi/protocols/file.txt): a close answered an errno, an
# owner's getattr of a grant's two names answered a walk stopped at a link
# after the first, and a caller's open of a path.
schema = Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: File.expand_path('../..', __dir__), architecture: 'aarch64'))
protocol = schema.protocols.find { |item| item.key?(:records) }
layout = Erx::ABI::RecordLayout.of(protocol)
version = layout.fetch(:version)
names = [3, 'usr', 3, 'lib'].pack('va3va3')
qid = [0x80, 3, 99].pack('CVQ<')
# A walk stopped at a link after one name: the place field 0, a count of 1, and two qids.
walked = [protocol.fetch(:statuses).fetch('walked'), 0, 0, 1, '', 0, 2 * qid.bytesize, 0].pack('l<VCCa2l<VV') + (qid * 2)
Erx::PackFuzz.declare_target(
  sources: ['liberx/erx_file_record.c', 'liberx/erx_utf8.c', 'build/gen/liberx/generated/file_record.c'],
  seeds: {
    'close' => [1, 2, version, 0, 9].pack('CvvVQ<') + [2, 0].pack('l<V'),
    'getattr' => [1, 5, version, 0, 1, '', 7, names.bytesize, 1, ''].pack('CvvVCa7QVCa3') + names + walked,
    'open' => [0, 1, version, 0, 3, '', 3, 1, '', 0, 0, 1, '', 0, 0, 0].pack('CvvVCa7VCa3VVCa3VVV') + 'a/b'
  }
)
