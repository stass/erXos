# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=600

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of a domain's connection agent, erx_connections, as the installer of
# facets a configured domain minted for its domain (test/erlang/erx_connections_install_fuzz.erl):
# random installations and other messages in the system connection's envelope, in other
# domains' envelopes and bare, with every registry write and acknowledgement checked
# against a model. Compiled from source and run on stock's emulator (ERX_ERL and ERX_ERLC,
# the oracle's). It runs the agent as it is, then a copy that installs from any domain's
# envelope, which the target must catch. The agent writes the registry through its owner,
# erx_facets, a preloaded module stock's emulator lacks, compiled beside it with the 9P
# grammar it checks a tree's name with, generated.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxConnectionsInstallFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_connections_install_fuzz'
  STAND_INS = %w[otp/erts/preloaded/src/erx_facets.erl
                  build/gen/otp/erts/preloaded/src/erx_9p_grammar.erl].freeze
  DEADLINE_SECONDS = '300'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'connections-install-an-installation-taken-from-any-domain', fault: 'an installation taken from any domain',
                            from: '{erx_origin, SystemId, {erx_facets_install, Tag, Name, Interface, Facet}}', to: '{erx_origin, _AnyDomain, {erx_facets_install, Tag, Name, Interface, Facet}}',
                            verdict: 'check_failed')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ sequences ok$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_connections installs only from the system connection, acknowledges each installation, and counts the rest, and its seeded fault fails its verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-connections-install-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxConnectionsInstallFuzz.run(seed: options.fetch(:seed))
end
