#!/usr/bin/env ruby
# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=900 targets=ErxNetResolverFuzz::FAULTS

# Runs test/erlang/erx_net_resolver_fuzz.erl, the fuzz target of name resolution's
# untrusted inputs (docs/design-network-stack.md, "Name resolution"), for one target,
# against the sources as they are and against a copy with the target's seeded fault,
# which must fail it:
#   config  erx_inet:resolver_config/1, with the host-name rule's label bound of 63 bytes
#           dropped (erx_host_name);
#   dns     inet_dns:decode/1, whose too-short header raises instead of throwing;
#   host    erx_cmd_host's lines, with the field escape left out.

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

module ErxNetResolverFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_net_resolver_fuzz'
  DEADLINE_SECONDS = '300'
  PASSED = /^fuzz: \d+ inputs ok$/

  INET_DNS = 'otp/lib/kernel/src/inet_dns.erl'
  FAULTS = {
    'config' => Erx::FuzzSeed::Seed.new(name: 'resolver-label-bound', fault: 'a check without the label bound',
                                        from: ', byte_size(Label) =< 63', to: '', verdict: 'config_accepted_bad'),
    'dns' => Erx::FuzzSeed::Seed.new(name: 'resolver-short-header', fault: 'a decoder whose short header raises',
                                     from: 'throw(?DECODE_ERROR)', to: 'error(?DECODE_ERROR)',
                                     verdict: 'decode_raised'),
    'host' => Erx::FuzzSeed::Seed.new(name: 'resolver-host-escape', fault: 'host without the field escape',
                                      from: 'erx_text:escape_field(list_to_binary(Name))', to: 'list_to_binary(Name)',
                                      verdict: 'host_unescaped')
  }.freeze

  module_function

  # The kernel's inet_dns is a stand-in for the emulator's own, whose copy the run
  # replaces by the one compiled here.
  def run(target:, seed:)
    fault = FAULTS.fetch(target)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: [INET_DNS])
    Erx::FuzzSeed.prove(seeds: [fault], sources: closure.sources, passes: PASSED) do |planted|
      fuzz(closure, planted, target: target, seed: seed)
    end
    puts "erx_net_resolver #{target}: every input passed, and #{fault.fault} failed with #{fault.verdict}"
  end

  # In a directory of its own, which also takes the crash dump of a failed run. The
  # kernel's inet_dns is replaced by the copy compiled here, so the run is -nostick.
  def fuzz(closure, planted, target:, seed:)
    Dir.mktmpdir('erx-net-resolver-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-nostick', '-pa', work,
                      '-eval', 'code:purge(inet_dns), {module, inet_dns} = code:load_abs("inet_dns")',
                      '-run', TARGET, 'run', target, seed.to_s, '-s', 'init', 'stop',
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  target = nil
  seed = 1
  OptionParser.new do |flags|
    flags.on('--target NAME', ErxNetResolverFuzz::FAULTS.keys) { |value| target = value }
    flags.on('--seed N', Integer) { |value| seed = value }
  end.parse!
  abort("usage: #{$PROGRAM_NAME} --target #{ErxNetResolverFuzz::FAULTS.keys.join('|')} [--seed N]") unless target
  ErxNetResolverFuzz.run(target: target, seed: seed)
end
