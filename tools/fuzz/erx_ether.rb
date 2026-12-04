# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=300

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'

# fuzz_ether (test/erlang/erx_ether_fuzz.erl): random terms of the `ether` interface's
# messages and offers, and terms of no such shape, through the link's one decoder,
# erx_ether_message:decode/4, as the driver and the lender each read the other's, the
# lender's reader of the driver's messages in their envelope, erx_ether_lender:message/3,
# and erx_ether:offered/1, against a reference written with the plain list and map
# functions, compiled from source and run alone on stock's emulator (ERX_ERL and ERX_ERLC,
# the oracle's), so it needs no hosted build. It runs the decoder as it is, then a copy
# whose frames list may hold one entry past its bound, which the target must catch.
module ErxEtherFuzz
  ROOT = File.expand_path('../..', __dir__)
  ETHER = File.join(ROOT, 'erlang/apps/erx_net/erxos/erx_ether.erl')
  MESSAGE = File.join(ROOT, 'erlang/apps/erx_net_client/erxos/erx_ether_message.erl')
  LENDER = File.join(ROOT, 'erlang/apps/erx_net_client/erxos/erx_ether_lender.erl')
  FUZZ = File.join(ROOT, 'test/erlang/erx_ether_fuzz.erl')
  Erx::Generated.ensure(root: ROOT)
  INCLUDE = Erx::Generated.path('erlang/apps/erx/include', root: ROOT)
  NET_INCLUDE = File.join(ROOT, 'erlang/apps/erx_net/include')
  BOUNDED = 'case bounded(Frames, ?ERX_ETHER_CREDIT_MAX) of'
  UNBOUNDED = 'case bounded(Frames, ?ERX_ETHER_CREDIT_MAX + 1) of'
  DEADLINE_SECONDS = '240'

  module_function

  def run(seed:)
    text = File.binread(MESSAGE)
    raise "no frames bound in #{MESSAGE}" unless text.scan(BOUNDED).size == 1

    output, status = fuzz(text, seed: seed)
    abort(output) unless status.success? && output.match?(/^fuzz: \d+ rounds ok, \d+ targets$/)
    puts output
    output, status = fuzz(text.sub(BOUNDED, UNBOUNDED), seed: seed)
    abort("a frames list past its bound passed:\n#{output}") if status.success? || !output.include?('{decode,')
    puts 'erx_ether_message agrees with its reference; a frames list past its bound does not'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(text, seed:)
    Dir.mktmpdir('erx-ether-fuzz') do |work|
      path = File.join(work, 'erx_ether_message.erl')
      File.binwrite(path, text)
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-I', INCLUDE, '-I', NET_INCLUDE, '-o', work, path,
                                       ETHER, LENDER, FUZZ, stdin_data: '')
      raise output unless status.success?

      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', 'erx_ether_fuzz', 'run', seed.to_s, '-s', 'init', 'stop',
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxEtherFuzz.run(seed: options.fetch(:seed))
end
