# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=600 targets=ErxDomainMintsFuzz::SEEDS

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz targets of erx_domain_mints, the domain service's pure core for facets configured
# domains serve (test/erlang/erx_domain_mints_fuzz.erl): report drives it with ready reports
# whose provides are any term a server could send, reply with mint replies and acknowledgements
# from the right and wrong domains and tags. Compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), so it needs no hosted build. It runs the sources as they are, then, for each seeded
# fault, the sources with the fault planted at its erx-seed marker, which must fail with the
# verdict the fault breaks.
module ErxDomainMintsFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_domain_mints_fuzz'
  DEADLINE_SECONDS = '300'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = {
    'report' => [
      Erx::FuzzSeed::Seed.new(name: 'domain-mints-stale-system-grant',
                              fault: "a system domain's grant installed for a grantee incarnation no longer current",
                              from: 'case grantee_id(Grantee, State) of',
                              to: 'case Id of', verdict: 'check_failed'),
      Erx::FuzzSeed::Seed.new(name: 'domain-mints-owner-node',
                              fault: 'a mint owner check without its node',
                              from: 'node(Pid) =:= Node',
                              to: 'is_atom(Node)', verdict: 'check_failed'),
      Erx::FuzzSeed::Seed.new(name: 'domain-mints-session',
                              fault: "an unmarked grant's mint that keeps its facet row's session",
                              from: 'maps:remove(session, Limits)',
                              to: 'Limits', verdict: 'check_failed')
    ],
    'reply' => [
      Erx::FuzzSeed::Seed.new(name: 'domain-mints-any-facet',
                              fault: 'a reply check that takes any facet',
                              from: 'is_owned(Pid, {ServerId, Node}, State)',
                              to: 'is_atom(Node) orelse State =:= ServerId', verdict: 'check_failed'),
      Erx::FuzzSeed::Seed.new(name: 'domain-mints-refuse-own',
                              fault: "a reply check that refuses the server's own facet",
                              from: '{ok, Pid}',
                              to: '{error, bad_reply}', verdict: 'check_failed'),
      Erx::FuzzSeed::Seed.new(name: 'domain-mints-tree-name',
                              fault: 'a reply check that takes any tree',
                              from: 'erx_9p_grammar:is_name(Tree)',
                              to: 'Tree =/= none', verdict: 'check_failed'),
      Erx::FuzzSeed::Seed.new(name: 'domain-mints-grant-number',
                              fault: 'a reply check that takes a grant number that is no positive integer',
                              from: 'is_integer(No), No > 0',
                              to: 'No =/= none', verdict: 'check_failed'),
      Erx::FuzzSeed::Seed.new(name: 'domain-mints-interface',
                              fault: 'an installation that carries the files interface for every service',
                              from: 'maps:get({Server, Service}, Interfaces)',
                              to: 'maps:get({Server, Service}, maps:map(fun(_, _) -> ?ERX_SERVICE_FILES end, Interfaces))', verdict: 'check_failed')
    ]
  }.freeze

  module_function

  def run(target:, seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    passes = /^fuzz: \d+ sequences ok$/
    output = Erx::FuzzSeed.prove(seeds: SEEDS.fetch(target), sources: closure.sources, passes: passes) do |planted|
      fuzz(closure, planted, target: target, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_domain_mints keeps every property over its #{target} inputs, and #{SEEDS.fetch(target).size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, target:, seed:)
    Dir.mktmpdir('erx-domain-mints-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', target, seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1, target: nil }
  OptionParser.new do |flags|
    flags.on('--seed N', Integer) { |value| options[:seed] = value }
    flags.on('--target NAME', ErxDomainMintsFuzz::SEEDS.keys) { |value| options[:target] = value }
  end.parse!
  raise OptionParser::MissingArgument, '--target report or reply' unless options[:target]

  ErxDomainMintsFuzz.run(**options)
end
