#!/usr/bin/env ruby
# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=900 targets=ErxNetAdmitFuzz::FAULTS

# Runs test/erlang/erx_net_admit_fuzz.erl, the fuzz target of the network stack's admission
# of messages from the other domain (docs/design-network-stack.md, "Untrusted input"), for
# one target, against the sources as they are, compiled with every module they call
# (Erx::FuzzWarm.closure), and against the sources with each of the target's seeded faults
# planted at its erx-seed marker, each of which must fail it with the verdict it breaks:
#   admit  erx_net_admit:request/2, with the comparison of the reply alias's domain dropped;
#          erx_net_admit:request/4, with the domain check of an accept's acceptor dropped;
#          erx_net_admit:request/4, with the bound of a UDP send_to's data dropped;
#          erx_net_admit:mint/2, with the refusal of the system domain as a grantee dropped;
#   sock   erx_sock_admit:answer/3, with the interface name's bound of 15 bytes dropped;
#          erx_sock_admit:push/4, with the bound of a pushed datagram's data dropped;
#          erx_sock_admit:push/4, with the 2 MiB bound of a send credit push dropped.

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

module ErxNetAdmitFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_net_admit_fuzz'
  DEADLINE_SECONDS = '300'
  PASSED = /^fuzz: \d+ inputs ok$/

  Seed = Erx::FuzzSeed::Seed

  # The seeded faults of each target.
  FAULTS = {
    'admit' => [
      Seed.new(name: 'net-admit-reply-alias', fault: "a grant that does not compare the reply alias's domain",
               from: ' andalso domain(Alias) =:= Grantee', to: '', verdict: 'request2_admitted_bad'),
      Seed.new(name: 'net-admit-send-to-bound', fault: 'a send_to check without the datagram bound',
               from: ' andalso byte_size(Data) =< ?MAX_UDP', to: '', verdict: 'request3_admitted_bad'),
      Seed.new(name: 'net-admit-accept-domain', fault: "an accept check without the acceptor's domain",
               from: '{accept, SockProc, _}, Grantee) -> domain(SockProc) =:= Grantee',
               to: '{accept, _SockProc, _}, _Grantee) -> true', verdict: 'request3_admitted_bad'),
      Seed.new(name: 'net-admit-route-address', fault: "a route get check that takes any tuple as its destination",
               from: 'is_tuple(Dst) andalso ?IS_IP4(Dst)', to: 'is_tuple(Dst)', verdict: 'request2_admitted_bad'),
      Seed.new(name: 'net-admit-mint-system', fault: 'a mint that admits the system domain as a grantee',
               from: 'Grantee =:= System', to: 'Grantee =:= -1', verdict: 'mint_admitted_bad')
    ],
    'sock' => [
      Seed.new(name: 'net-sock-ifname-bound', fault: 'an interfaces check without the name bound',
               from: 'byte_size(Name) =< ?IFNAMSIZ, ', to: '', verdict: 'answer_admitted_bad'),
      Seed.new(name: 'net-sock-route-source', fault: 'a route answer check without the closed list of sources',
               from: ' andalso lists:member(Source, ?SOURCES)', to: '', verdict: 'answer_admitted_bad'),
      Seed.new(name: 'net-sock-interfaces-route-source',
               fault: "an interfaces check without the closed list of a route's sources",
               from: 'Fine = lists:member(Source, ?SOURCES) andalso ', to: 'Fine = ', verdict: 'answer_admitted_bad'),
      Seed.new(name: 'net-sock-push-bound', fault: 'a datagram push check without the datagram bound',
               from: ', byte_size(Data) =< ?MAX_UDP', to: '', verdict: 'push_admitted_bad'),
      Seed.new(name: 'net-sock-credit-bound', fault: 'a send credit push check without the 2 MiB bound',
               from: ', Bytes =< ?MAX_SEND_CREDIT', to: '', verdict: 'push_admitted_bad'),
      Seed.new(name: 'net-sock-accept-node',
               fault: 'an accept check that does not compare the node of the connection',
               from: '{accept, Node}, {ok, Conn}) when is_pid(Conn), node(Conn) =:= Node',
               to: '{accept, _Node}, {ok, Conn}) when is_pid(Conn)', verdict: 'result_admitted_bad')
    ]
  }.freeze

  module_function

  def run(target:, seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    seeds = FAULTS.fetch(target)
    Erx::FuzzSeed.prove(seeds: seeds, sources: closure.sources, passes: PASSED) do |planted|
      fuzz(closure, planted, target: target, seed: seed)
    end
    puts "erx_net_admit #{target}: every input passed, and #{seeds.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed run.
  def fuzz(closure, planted, target:, seed:)
    Dir.mktmpdir('erx-net-admit-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', target, seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  target = nil
  seed = 1
  OptionParser.new do |flags|
    flags.on('--target NAME', ErxNetAdmitFuzz::FAULTS.keys) { |value| target = value }
    flags.on('--seed N', Integer) { |value| seed = value }
  end.parse!
  abort("usage: #{$PROGRAM_NAME} --target #{ErxNetAdmitFuzz::FAULTS.keys.join('|')} [--seed N]") unless target
  ErxNetAdmitFuzz.run(target: target, seed: seed)
end
