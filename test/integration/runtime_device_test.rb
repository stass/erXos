# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/oracle'
require_relative '../../tools/lib/erx/runtime'

# erx_device from Erlang on the hosted runtime, through its stand-in: plain memory for a
# window and software objects for lines, so the BIFs' dispatch and the NIF's bindings run
# under real terms and a real event table. `make check-runtime-hosted` builds the runtime
# and runs this.
class RuntimeDeviceTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  OUTPUT = Erx::Runtime.output(root: ROOT)
  BUDGET_SECONDS = 60

  # Each test reads the hosted build, so it runs holding the runtime tree's lock
  # shared, and a build waits for it (Runtime.reading).
  def run = Erx::Runtime.reading(root: ROOT) { super }

  def setup = Erx::Runtime.check_current(root: ROOT)

  def test_a_register_goes_by_name_and_only_as_the_table_allows
    assert_equal 'ok', evaluate(<<~'ERLANG')
      {ok, D} = erx_device:open(#{peripheral => pl011, window => stand_in, lines => []}),
      ok = erx_device:write(D, imsc, 16),
      16 = erx_device:read(D, imsc),
      1 = erx_device:read_field(D, imsc, rxim),
      ok = erx_device:write_field(D, imsc, txim, 1),
      48 = erx_device:read(D, imsc),
      ok = erx_device:write_field(D, imsc, rxim, 0),
      32 = erx_device:read(D, imsc),
      ok = erx_device:write(D, dr, 65),
      65 = erx_device:read_field(D, dr, data),
      ok = erx_device:write(D, icr, erx_device:read(D, ris)),
      ok = erx_device:write_field(D, icr, txic, 1),
      1 = erx_device:field(D, dr, oe, 16#800),
      0 = erx_device:field(D, dr, fe, 16#800),
      16#ab = erx_device:field(D, dr, data, 16#8ab),
      io:format("~s~n", [ok]), halt().
    ERLANG
  end

  REFUSED = ['write(D, dr, 16#100)', 'write_field(D, dr, data, 65)', 'read(D, icr)', 'read_field(D, icr, txic)', 'field(D, icr, txic, 1)', 'field(D, dr, data, -1)', 'field(D, dr, no_such, 0)',
             'write(D, fr, 0)', 'write_field(D, fr, rxfe, 1)', 'read(D, no_such_register)',
             'read_field(D, imsc, no_such_field)', 'read_field(D, imsc, data)', 'read(D, 16#38)', 'read(D, {imsc, 0})',
             'read(D, "imsc")', 'read(D + 1000, imsc)', 'read(-1, imsc)', 'read(self(), imsc)', 'write(D, imsc, -1)',
             'write(D, imsc, 1 bsl 70)', 'write(D, imsc, 1 bsl 11)', 'write(D, imsc, an_atom)',
             'write_field(D, imsc, rxim, 2)', 'irq_ack(D, 0)', 'irq_bind(D, 0)',
             'open(#{peripheral => no_such, window => stand_in, lines => []})', 'open(#{peripheral => pl011, lines => []})',
             'open(not_a_map)'].freeze
  # The boot page holds a short command line, so the refusals go a few at a time.
  REFUSED_PER_BOOT = 6
  OPEN_STAND_IN = '{ok, D} = erx_device:open(#{peripheral => pl011, window => stand_in, lines => []}), '

  def test_what_the_table_does_not_allow_is_badarg
    REFUSED.each_slice(REFUSED_PER_BOOT) do |calls|
      checks = calls.map { |call| "{'EXIT', {badarg, _}} = (catch erx_device:#{call}), " }.join
      assert_equal 'ok', evaluate("#{OPEN_STAND_IN}#{checks}io:format(\"~s~n\", [ok]), halt().")
    end
  end

  # An SD command goes only through command/2 (docs/design-runtime.md, "Issuing an SD
  # command"): write/3 refuses the command register, even by a name taken from a map, and
  # command/2 refuses a word that enables DMA, one wider than the register and a device that
  # is not an SD host controller. 16#113A0010 is CMD17 with an R1, its checks, data and a read.
  def test_an_sd_command_is_issued_only_by_command
    assert_equal 'ok', evaluate(<<~'ERLANG')
      {ok, D} = erx_device:open(#{peripheral => sdhci, window => stand_in, lines => []}),
      {ok, U} = erx_device:open(#{peripheral => pl011, window => stand_in, lines => []}),
      Names = #{command => cmdtm},
      {'EXIT', {badarg, _}} = (catch erx_device:write(D, maps:get(command, Names), 16#11000000)),
      ok = erx_device:command(D, 16#113A0010),
      16#113A0010 = erx_device:read(D, cmdtm),
      {'EXIT', {badarg, _}} = (catch erx_device:command(D, 16#113A0011)),
      {'EXIT', {badarg, _}} = (catch erx_device:command(D, 1 bsl 32)),
      {'EXIT', {badarg, _}} = (catch erx_device:command(U, 0)),
      16#113A0010 = erx_device:read(D, cmdtm),
      io:format("~s~n", [ok]), halt().
    ERLANG
  end

  def test_a_hosted_runtime_has_no_real_device
    assert_equal 'ok', evaluate(<<~'ERLANG')
      {error, enotsup} = erx_device:open(#{peripheral => pl011, window => {physical, 16#9000000, 4096}, lines => [33]}),
      {ok, _} = erx_device:open(#{peripheral => pl011, window => stand_in, lines => []}),
      {error, enotsup} = erx_device:open(#{peripheral => pl011, window => {physical, 0, 4096}, lines => []}),
      io:format("~s~n", [ok]), halt().
    ERLANG
  end

  # A given spec decodes on a hosted runtime, where no handle names an object, so its open fails
  # at the window's map with estale, named as that step, and a stand-in xHCI controller, all zeros, reports
  # registers its window cannot hold, with the words it read and no extended capability; one that mixes the forms is badarg before anything is mapped.
  def test_a_given_device_decodes_and_a_mixed_spec_is_badarg
    assert_equal 'ok', evaluate(<<~'ERLANG')
      {error, {estale, {map, window}}} = erx_device:open(#{peripheral => pl011, window => {object, 1, 0, 4096}, lines => [{object, 2}]}),
      {error, {estale, {map, window}}} = erx_device:open(#{peripheral => pl011, window => {object, 1, 0, 4096}, lines => [],
                                                          memory => {object, 3, 8192}}),
      {error, {einval, {layout, _Why, #{caplength := 0, dboff := 0, rtsoff := 0}, []}}} =
          erx_device:open(#{peripheral => xhci, window => stand_in, lines => []}),
      io:format("~s~n", [ok]), halt().
    ERLANG
    assert_equal 'ok', evaluate(<<~'ERLANG')
      {'EXIT', {badarg, _}} = (catch erx_device:open(#{peripheral => pl011, window => {object, 1, 0, 4096}, lines => [2]})),
      {'EXIT', {badarg, _}} = (catch erx_device:open(#{peripheral => pl011, window => {physical, 0, 4096}, lines => [],
                                                       memory => {object, 3, 8192}})),
      {'EXIT', {badarg, _}} = (catch erx_device:open(#{peripheral => pl011, window => {object, 1, 0}, lines => []})),
      {'EXIT', {badarg, _}} = (catch erx_device:open(#{peripheral => pl011, window => {object, 1, 0, 4096}, lines => [],
                                                       memory => {object, 3, 0}})),
      io:format("~s~n", [ok]), halt().
    ERLANG
  end

  # A PCIe function's spec (docs/design-virtio-pci.md, "Placing the clusters"): a window for
  # each placed BAR, here stand-ins, its regions and its MSI-X table in a BAR of its own. A
  # virtio-pci peripheral without an MSI-X route is refused as `route`, an absent region by
  # name, and a register past its region with the numbers compared.
  PCI_SPEC = 'R=#{common=>{4,0,4096,0},notify=>{4,12288,4096,4},isr=>{4,4096,4096,0}},' \
             'M=#{address=>0,data=>0,bar=>1,offset=>0,entries=>2},' \
             'S=#{peripheral=>virtio_pci,windows=>#{1=>stand_in,4=>stand_in},regions=>R,lines=>[]},'

  def test_a_pci_function_s_spec_places_its_clusters_by_its_regions
    assert_equal 'ok', evaluate(PCI_SPEC + <<~'ERLANG')
      {error,{einval,route}}=erx_device:open(S),
      {ok,D}=erx_device:open(S#{msix=>M}),
      0=erx_device:read(D,device_status),
      {error,{einval,{layout,{no_region,isr},_,_}}}=erx_device:open(S#{msix=>M,regions=>maps:remove(isr,R)}),
      {error,{einval,{layout,{past_region,queue_notify,0,0,2,1},_,_}}}=
        erx_device:open(S#{msix=>M,regions=>R#{notify=>{4,12288,1,4}}}),
      io:format("~s~n", [ok]), halt().
    ERLANG
  end

  # What a PCIe function's spec may not say: a window beside its windows, a key that is no
  # BAR, windows of two forms, a region of no name or past the BARs, a table past the BARs,
  # and a table or regions on a spec of one window.
  PCI_REFUSED = ['S#{window=>stand_in}', 'S#{windows=>#{6=>stand_in}}', 'S#{windows=>#{4=>stand_in,a=>1}}',
                 'S#{windows=>#{1=>stand_in,4=>{object,1,0,4096}}}', 'S#{regions=>R#{bogus=>{4,0,1,0}}}',
                 'S#{regions=>R#{isr=>{6,0,1,0}}}', 'S#{msix=>M#{bar=>6}}',
                 '#{peripheral=>pl011,window=>stand_in,lines=>[],msix=>M}',
                 '#{peripheral=>pl011,window=>stand_in,lines=>[],regions=>R}'].freeze

  def test_what_a_pci_function_s_spec_may_not_say_is_badarg
    PCI_REFUSED.each_slice(REFUSED_PER_BOOT) do |specs|
      checks = specs.map { |spec| "{'EXIT',{badarg,_}}=(catch erx_device:open(#{spec}))," }.join
      assert_equal 'ok', evaluate("#{PCI_SPEC}#{checks}io:format(\"~s~n\", [ok]), halt().")
    end
  end

  def test_a_line_reaches_the_process_bound_to_it
    assert_equal 'ok', evaluate(<<~'ERLANG')
      {ok, D} = erx_device:open(#{peripheral => pl011, window => stand_in, lines => [0, 1]}),
      ok = erx_device:irq_bind(D, 1),
      ok = erx_device:stand_in_fire(D, 1),
      receive {erx_irq, D, 1} -> ok after 5000 -> exit(no_delivery) end,
      ok = erx_device:irq_ack(D, 1),
      ok = erx_device:stand_in_fire(D, 1),
      receive {erx_irq, D, 1} -> ok after 5000 -> exit(no_second_delivery) end,
      ok = erx_device:irq_ack(D, 1),
      ok = erx_device:stand_in_fire(D, 0),
      receive {erx_irq, D, 0} -> exit(unbound_line_delivered) after 200 -> ok end,
      io:format("~s~n", [ok]), halt().
    ERLANG
  end

  # Two records on one shared soft line share its entry (docs/design-shared-devices.md,
  # "Verification"): the owner's bind through the first takes a trigger through either, a
  # driver's bind of the shared line is refused, an owner's bind through the second is busy,
  # and the holder is the binder.
  def test_records_on_one_shared_line_have_one_binder
    assert_equal 'ok', evaluate(<<~'ERLANG')
      {ok, A} = erx_device:open(#{peripheral => pl011, window => stand_in, lines => [{shared, 7}]}),
      {ok, B} = erx_device:open(#{peripheral => pl011, window => stand_in, lines => [{shared, 7}]}),
      {error, unbound} = erx_device:irq_holder(B, 0),
      {error, shared} = erx_device:irq_bind(A, 0),
      ok = erx_device:irq_bind_owner(A, 0),
      Me = self(),
      {ok, Me} = erx_device:irq_holder(B, 0),
      {error, ebusy} = erx_device:irq_bind_owner(B, 0),
      ok = erx_device:stand_in_fire(B, 0),
      receive {erx_irq, A, 0} -> ok after 5000 -> exit(no_delivery) end,
      ok = erx_device:irq_ack(A, 0),
      ok = erx_device:irq_bind_owner(A, 0),
      {ok, D} = erx_device:open(#{peripheral => pl011, window => stand_in, lines => [8]}),
      {error, direct} = erx_device:irq_bind_owner(D, 0),
      {error, ebusy} = erx_device:open(#{peripheral => pl011, window => stand_in, lines => [7]}),
      io:format("~s~n", [ok]), halt().
    ERLANG
  end

  # The line owner (docs/design-shared-devices.md, "Verification"): two stand-in drivers
  # joined to one owner are each told of a trigger; the call trace on irq_ack/2 shows the
  # acknowledgement only after the second answer; a trigger after the first answer gives both
  # a second notice after the acknowledgement; a killed driver answers by its exit. A direct
  # line attaches as a plain bind.
  def test_an_owner_acknowledges_a_shared_line_after_every_member_answers
    assert_equal 'ok', evaluate(OWNER_ROUNDS)
  end

  # Each seeded fault of the owner, loaded over the runtime's erx_irq_line, fails its test.
  def test_each_seeded_owner_fault_fails_its_case
    LINE_SEEDS.each do |seed|
      beam = seeded_line_module(seed.anchor, seed.replacement)
      load = '{module, erx_irq_line} = code:load_binary(erx_irq_line, "seeded", ' \
             'base64:decode(string:trim(io:get_line("")))), '
      output = evaluate(load + seed.expression, input: "#{beam}\n")
      refute_equal 'ok', output, "#{seed.fault} passed"
      assert_match seed.failure, output, seed.fault
    end
  end

  LineSeed = Data.define(:fault, :anchor, :replacement, :expression, :failure)

  OWNER_ROUNDS = <<~'ERLANG'
      Me = self(),
      Spec = #{peripheral => pl011, window => stand_in, lines => [{shared, 7}]},
      [{Spec, 0}] = erx_irq_line:owners([{a, [Spec]}, {b, [Spec#{lines => [9, {shared, 7}]}]}]),
      {ok, [Owner]} = erx_irq_line:start_owners([{a, [Spec]}]),
      erlang:trace_pattern({erx_device, irq_ack, 2}, true, [global]),
      1 = erlang:trace(Owner, true, [call]),
      Driver = fun(Name) -> spawn(fun() ->
                 {ok, D} = erx_device:open(Spec), {ok, H} = erx_irq_line:attach(D, 0), Me ! {joined, Name, D},
                 (fun L() -> receive {erx_irq, D, 0} -> Me ! {told, Name}, receive answer -> ok = erx_irq_line:ack(H) end, L() end end)()
               end) end,
      Told = fun(Name) -> receive {told, Name} -> ok after 5000 -> exit({not_told, Name}) end end,
      Acked = fun() -> receive {trace, Owner, call, {erx_device, irq_ack, _}} -> ok after 5000 -> exit(no_ack) end end,
      Quiet = fun() -> receive {trace, Owner, call, {erx_device, irq_ack, _}} -> exit(early_ack) after 300 -> ok end end,
      A = Driver(a), B = Driver(b),
      DA = receive {joined, a, X} -> X after 5000 -> exit(no_join) end,
      receive {joined, b, _} -> ok after 5000 -> exit(no_join) end,
      ok = erx_device:stand_in_fire(DA, 0),
      Told(a), Told(b),
      A ! answer, Quiet(),
      ok = erx_device:stand_in_fire(DA, 0),
      Quiet(),
      B ! answer, Acked(),
      Told(a), Told(b),
      exit(B, kill), Quiet(),
      A ! answer, Acked(),
      {ok, Direct} = erx_device:open(#{peripheral => pl011, window => stand_in, lines => [8]}),
      {ok, Handle} = erx_irq_line:attach(Direct, 0),
      {ok, Me} = erx_device:irq_holder(Direct, 0),
      ok = erx_device:stand_in_fire(Direct, 0),
      receive {erx_irq, Direct, 0} -> ok after 5000 -> exit(no_direct_delivery) end,
      ok = erx_irq_line:ack(Handle),
      io:format("~s~n", [ok]), halt().
  ERLANG

  # An owner that ends after the driver's lookup and before it answers the join: the join's
  # monitor fires and attach is {error, unbound}, never a wait. The suspended owner is the
  # window between irq_holder/2 and the answer; it is killed once the trace shows the join sent.
  def test_attach_fails_when_the_owner_ends_before_the_join_answers
    assert_equal 'ok', evaluate(ATTACH_UNBOUND)
  end

  ATTACH_UNBOUND = <<~'ERLANG'
      Me = self(),
      Spec = #{peripheral => pl011, window => stand_in, lines => [{shared, 5}]},
      {ok, Early} = erx_device:open(Spec),
      {error, unbound} = erx_irq_line:attach(Early, 0),
      {ok, [Owner]} = erx_irq_line:start_owners([{a, [Spec]}]),
      true = unlink(Owner),
      true = erlang:suspend_process(Owner),
      Driver = spawn(fun() -> receive go -> ok end, {ok, D} = erx_device:open(Spec),
                     {ok, Owner} = erx_device:irq_holder(D, 0), Me ! {attached, erx_irq_line:attach(D, 0)} end),
      1 = erlang:trace(Driver, true, [send]),
      Driver ! go,
      receive {trace, Driver, send, Join, Owner} when element(1, Join) =:= erx_irq_join -> ok
      after 5000 -> exit(no_join) end,
      exit(Owner, kill),
      receive {attached, {error, unbound}} -> ok; {attached, Other} -> exit({attached, Other})
      after 5000 -> exit(attach_hangs) end,
      io:format("~s~n", [ok]), halt().
  ERLANG

  LINE_SEEDS = [
    LineSeed.new(fault: 'the join as a plain send and receive with no monitor',
                 anchor: 'Call = erlang:monitor(process, Owner, [{alias, demonitor}]),',
                 replacement: 'Call = erlang:alias(),',
                 expression: ATTACH_UNBOUND, failure: /attach_hangs/),
    LineSeed.new(fault: 'the owner acknowledging at the first answer',
                 anchor: "        {erx_irq_done, Member} when is_reference(Member) ->\n" \
                         '            loop(step({done, Member}, Owner));',
                 replacement: "        {erx_irq_done, Member} when is_reference(Member) ->\n" \
                              '            perform(ack, Owner), loop(step({done, Member}, Owner));',
                 expression: OWNER_ROUNDS, failure: /early_ack/),
    LineSeed.new(fault: 'the owner ignoring a trigger during a round',
                 anchor: "        {erx_irq, Dev, Line} ->\n            loop(step(fire, Owner));",
                 replacement: "        {erx_irq, Dev, Line} ->\n            loop(case erx_irq_line_core:phase(Owner#owner.core) of " \
                              '{round, _, _} -> Owner; _ -> step(fire, Owner) end);',
                 expression: OWNER_ROUNDS, failure: /not_told/)
  ].freeze

  # A successor's binding moves the line, so the late exit of the driver before it changes nothing.
  def test_a_late_exit_leaves_the_successors_binding
    assert_equal 'ok', evaluate(<<~'ERLANG')
      {ok, D} = erx_device:open(#{peripheral => pl011, window => stand_in, lines => [0]}),
      Me = self(),
      Former = spawn(fun() -> ok = erx_device:irq_bind(D, 0), Me ! bound, receive stop -> ok end end),
      receive bound -> ok end,
      Ref = monitor(process, Former),
      ok = erx_device:irq_bind(D, 0),
      Former ! stop,
      receive {'DOWN', Ref, process, Former, normal} -> ok end,
      erlang:yield(),
      ok = erx_device:stand_in_fire(D, 0),
      receive {erx_irq, D, 0} -> ok after 5000 -> exit(lost_to_former) end,
      ok = erx_device:irq_ack(D, 0),
      io:format("~s~n", [ok]), halt().
    ERLANG
  end

  # The driver's exit ends its binding; a restarted driver binds the same line of the same record.
  def test_a_restarted_driver_binds_again
    assert_equal 'ok', evaluate(<<~'ERLANG')
      Spec = #{peripheral => pl011, window => stand_in, lines => [0]},
      {ok, D} = erx_device:open(Spec),
      Me = self(),
      Driver = fun() -> ok = erx_device:irq_bind(D, 0), Me ! bound,
                        receive {erx_irq, D, 0} -> Me ! irq end, ok = erx_device:irq_ack(D, 0) end,
      First = spawn(Driver),
      receive bound -> ok end,
      ok = erx_device:stand_in_fire(D, 0),
      receive irq -> ok after 5000 -> exit(no_delivery) end,
      Ref = monitor(process, First),
      receive {'DOWN', Ref, process, First, _} -> ok end,
      spawn(Driver),
      receive bound -> ok end,
      ok = erx_device:stand_in_fire(D, 0),
      receive irq -> ok after 5000 -> exit(no_delivery_after_restart) end,
      io:format("~s~n", [ok]), halt().
    ERLANG
  end

  # More bindings than the event table has labels (erx_event_table.h), so a label an exit or
  # a move failed to give back ends in `{error, elimit}`.
  def test_a_binding_gives_back_its_label_at_an_exit_and_at_a_move
    assert_equal 'ok', evaluate(<<~'ERLANG')
      {ok, D} = erx_device:open(#{peripheral => pl011, window => stand_in, lines => [0]}),
      Me = self(),
      Bind = fun() -> ok = erx_device:irq_bind(D, 0), Me ! bound end,
      [begin {P, R} = spawn_monitor(Bind), receive bound -> ok end,
       receive {'DOWN', R, process, P, normal} -> ok end end || _ <- lists:seq(1, 300)],
      [ok = erx_device:irq_bind(D, 0) || _ <- lists:seq(1, 300)],
      io:format("~s~n", [ok]), halt().
    ERLANG
  end

  OPEN_VIRTIO = '{ok, D} = erx_device:open(#{peripheral => virtio_mmio, window => stand_in, lines => []}), '

  # The runtime's refusal behind the owned-register chokepoint (whose build check has its own
  # seeded violation in chokepoints_device_test.rb): Erlang storing to a register only the NIF
  # stores to, a ring's address among them, is badarg, while a plain register still reads.
  def test_a_register_the_nif_owns_is_badarg_from_erlang
    assert_equal 'ok', evaluate(OPEN_VIRTIO + <<~'ERLANG')
      2 = erx_device:read(D, version),
      [{'EXIT', {badarg, _}} = (catch erx_device:write(D, R, 0)) || R <- [queue_desc_low, queue_ready, status, queue_notify]],
      {'EXIT', {badarg, _}} = (catch erx_device:write_field(D, status, driver_ok, 1)),
      io:format("~s~n", [ok]), halt().
    ERLANG
  end

  # The NIF glue on a virtio stand-in: negotiate/2 takes a Wanted below 2^64 and accepts
  # VERSION_1 alone of what the stand-in offers, and post/4 takes an out segment only as a binary.
  def test_negotiate_and_post_take_only_their_shapes
    assert_equal 'ok', evaluate(OPEN_VIRTIO + <<~'ERLANG')
      {ok, Q} = erx_device:queue_create(D, 0, 8, 64),
      {'EXIT', {badarg, _}} = (catch erx_device:negotiate(D, -1)),
      {'EXIT', {badarg, _}} = (catch erx_device:negotiate(D, 1 bsl 64)),
      {ok, 16#100000000} = erx_device:negotiate(D, 16#ffffffff),
      {'EXIT', {badarg, _}} = (catch erx_device:post(D, Q, 1, [{out, [<<1>>]}])),
      ok = erx_device:post(D, Q, 1, [{out, <<1>>}]),
      io:format("~s~n", [ok]), halt().
    ERLANG
  end

  # The xHCI TRB ring form's calls (docs/design-usb.md, "The TRB ring form") decode every term
  # before they reach the device: another shape or an integer that does not fit is badarg,
  # and a well-formed call on a device that is not an xHCI controller is `{error, einval}`.
  # The boot page holds a short command line, so the cases go a few at a time.
  TRB_TERMS = 'A = #{route => 0, root_port => 1, speed => 3, tt => #{hub_slot => 1, port => 2, multi => true}, ' \
              'ep0_packet => 64}, B = #{address => 16#81, type => bulk, packet_size => 512, burst => 0, ' \
              'interval_exponent => 0, payload => 512}, Bad = fun(F) -> {\'EXIT\', {badarg, _}} = (catch F()), ok end, '
  TRB_CASES = [
    '[{error, einval} = erx_device:post(D, command, 1, C) || C <- [enable_slot, {disable_slot, 1}, ' \
    '{address_device, 1, A}, {evaluate_context, 1, #{ep0_packet => 64}}, {stop_endpoint, 1, 3}]]',
    '[{error, einval} = erx_device:post(D, command, 1, C) || C <- [{reset_endpoint, 1, 3}, {set_tr_dequeue, 1, 3}, ' \
    '{configure_endpoints, 1, #{add => [B], drop => [3], hub => #{ports => 4, think_time => 0, multi_tt => false}}}]]',
    '[{error, einval} = erx_device:post(D, {1, 1}, 1, T) || T <- [{control, <<0:64>>, none}, ' \
    '{control, <<0:64>>, {in, 8}}, {control, <<0:64>>, {out, <<1>>}}, {normal, {in, 8}}, {normal, {out, <<1>>}}]]',
    '[ok = Bad(fun() -> erx_device:post(D, command, 1, C) end) || C <- [enable, {enable_slot}, {disable_slot, -1}, ' \
    '{disable_slot, 1 bsl 32}, {address_device, 1, #{route => 0}}, {evaluate_context, 1, #{}}, {stop_endpoint, 1, -1}]]',
    '[ok = Bad(fun() -> erx_device:post(D, command, 1, C) end) || C <- [{no_such_command, 1, 1}, ' \
    '{address_device, 1, A#{tt => #{hub_slot => 1, port => 2, multi => 1}}}]]',
    '[ok = Bad(fun() -> erx_device:post(D, command, 1, {configure_endpoints, 1, #{add => Add, drop => Drop, hub => none}}) end) ' \
    '|| {Add, Drop} <- [{[B#{type => isochronous}], []}, {[B#{address => 16#91}], []}, {[], [32]}, {[B | B], []}, ' \
    '{lists:duplicate(64, B), []}]]',
    '[ok = Bad(fun() -> erx_device:post(D, P, 1, T) end) || {P, T} <- [{{1, 1}, {control, <<0:56>>, none}}, ' \
    '{{1, 1}, {control, <<0:64>>, {in, -1}}}, {{1, 1}, {normal, {out, [<<1>>]}}}, {{1, 1}, {bulk, {in, 8}}}]]',
    '[ok = Bad(fun() -> erx_device:post(D, P, 1, {normal, {in, 8}}) end) || P <- [{1}, {1, -1}, events]], ' \
    'ok = Bad(fun() -> erx_device:post(D, command, -1, enable_slot) end)',
    '{error, einval} = erx_device:complete(D, events), ok = Bad(fun() -> erx_device:complete(D, event) end), ' \
    '{error, einval} = erx_device:queue_state(D, {1, 1}), ok = Bad(fun() -> erx_device:queue_state(D, {1, 1, 1}) end), ' \
    'ok = Bad(fun() -> erx_device:queue_state(D + 1000, {1, 1}) end)'
  ].freeze

  def test_the_trb_form_calls_decode_before_they_reach_the_device
    TRB_CASES.each do |calls|
      assert_equal 'ok', evaluate("#{OPEN_VIRTIO}#{TRB_TERMS}#{calls}, io:format(\"~s~n\", [ok]), halt()."), calls
    end
  end

  OPEN_COHERENT = 'S = #{peripheral => virtio_mmio, window => stand_in, lines => []}, ' \
                  '{ok, D} = erx_device:open(S#{coherent => true}), '

  # A region of a coherent stand-in (docs/design-runtime.md, "Regions"): the same Index and
  # Bytes is that region again, other Bytes badarg; a post names it by `{out, {region, R}}`,
  # and only its own device's. A stand-in its spec does not mark coherent has no region.
  def test_a_region_is_named_only_by_its_own_device_s_posts
    assert_equal 'ok', evaluate(OPEN_COHERENT + <<~'ERLANG')
      {ok, E} = erx_device:open(S), {error, enotsup} = erx_device:region(E, 0, 4096),
      {ok, R} = erx_device:region(D, 0, 5000), {ok, R} = erx_device:region(D, 0, 5000),
      {'EXIT', {badarg, _}} = (catch erx_device:region(D, 0, 4096)),
      {ok, Q} = erx_device:queue_create(D, 0, 8, 64), {ok, _} = erx_device:negotiate(D, 0),
      ok = erx_device:post(D, Q, 1, [{out, <<0:64>>}, {out, {region, R}}, {in, 24}]),
      {ok, F} = erx_device:open(S#{coherent => true}), {ok, G} = erx_device:region(F, 0, 4096),
      {'EXIT', {badarg, _}} = (catch erx_device:post(D, Q, 2, [{out, {region, G}}])),
      io:format("~s~n", [ok]), halt().
    ERLANG
  end

  # An erx_memdraw image over a region (docs/design-display.md, "The display device") writes
  # and reads the region's pixels; a name no region has is no backing. The hosted release
  # holds no erx_display, so the module comes in on standard input over the runtime's NIF.
  def test_an_image_wraps_a_region
    load = '{module, erx_memdraw} = code:load_binary(erx_memdraw, "memdraw", ' \
           'base64:decode(string:trim(io:get_line("")))), '
    beam = compiled_module(File.join(ROOT, 'erlang/apps/erx_memdraw/src/erx_memdraw.erl'))
    assert_equal 'ok', evaluate(load + OPEN_COHERENT + <<~'ERLANG', input: "#{beam}\n")
      {ok, R} = erx_device:region(D, 0, 1024), X32 = 16#68081828,
      {'EXIT', {badarg, _}} = (catch erx_memdraw:wrap(R + 1, 0, {0, 0, 16, 16}, X32)),
      {ok, I} = erx_memdraw:wrap(R, 0, {0, 0, 16, 16}, X32),
      {ok, _} = erx_memdraw:load(I, {0, 0, 1, 1}, <<1, 2, 3, 4>>),
      {ok, <<1, 2, 3, 4>>} = erx_memdraw:read(I, {0, 0, 1, 1}),
      {error, einval} = erx_memdraw:wrap(R, 0, {0, 0, 32, 32}, X32),
      io:format("~s~n", [ok]), halt().
    ERLANG
  end

  # A hostile device on a stand-in's queue: after an honest completion, an over-length entry,
  # an index ahead of what is in flight and a foreign head each break the queue, the entries
  # before the bad one still returned, and each negotiate makes it whole again. One chain of an
  # out and an in descriptor on a queue just negotiated has head 0, so descriptor 1 is no head.
  def test_a_malformed_used_entry_breaks_the_queue_until_negotiate
    assert_equal 'ok', evaluate(OPEN_VIRTIO + <<~'ERLANG')
      {ok, Q} = erx_device:queue_create(D, 0, 8, 64),
      Run = fun(Posts, Entries) -> {ok, _} = erx_device:negotiate(D, 0),
                [ok = erx_device:post(D, Q, T, [{out, <<T>>}, {in, 16}]) || T <- lists:seq(1, Posts)],
                ok = erx_device:stand_in_used(D, Q, Entries),
                {erx_device:complete(D, Q), erx_device:complete(D, Q)} end,
      {{ok, [{1, <<_:32>>}]}, {ok, []}} = Run(1, [{next, 4}]),
      {{ok, [{1, <<_:32>>}]}, {error, broken}} = Run(2, [{next, 4}, {next, 17}]),
      {{error, broken}, {error, broken}} = Run(1, [{next, 0}, {next, 0}]),
      {{error, broken}, {error, broken}} = Run(1, [{1, 0}]),
      {error, broken} = erx_device:post(D, Q, 9, [{in, 1}]),
      io:format("~s~n", [ok]), halt().
    ERLANG
  end

  # The driver of a queue the device broke ends; the runtime goes on, and its restart's
  # negotiate returns every buffer the device held, so the restarted driver posts the whole
  # queue again. Each driver posts until the queue is full.
  def test_a_restarted_driver_gets_every_posted_buffer_back
    assert_equal 'ok', evaluate(OPEN_VIRTIO + <<~'ERLANG')
      {ok, Q} = erx_device:queue_create(D, 0, 8, 64), Me = self(),
      Driver = fun() -> {ok, _} = erx_device:negotiate(D, 0),
                   Ok = lists:takewhile(fun(T) -> erx_device:post(D, Q, T, [{in, 64}]) =:= ok end, lists:seq(1, 9)),
                   Me ! {posted, length(Ok)},
                   receive go -> ok end,
                   case erx_device:complete(D, Q) of {error, broken} -> exit(broken) end end,
      Start = fun() -> P = spawn_monitor(Driver), receive {posted, N} -> {P, N} end end,
      {{P1, R1}, 8} = Start(),
      ok = erx_device:stand_in_used(D, Q, [{next, 65}]),
      P1 ! go,
      broken = receive {'DOWN', R1, process, P1, Why} -> Why after 5000 -> exit(driver_lived) end,
      {_, 8} = Start(),
      io:format("~s~n", [ok]), halt().
    ERLANG
  end

  private

  # erx_irq_line with one seed planted, compiled by the stock compiler, as base64 for the
  # runtime's standard input: the command line's page has no room for it.
  def seeded_line_module(anchor, replacement)
    path = File.join(ROOT, 'erlang/apps/erx/src/erx_irq_line.erl')
    source = File.read(path)
    assert_equal 1, source.scan(anchor).size, "no single anchor #{anchor}"
    compiled_module(path, source: source.sub(anchor, replacement))
  end

  # The module at `path`, or `source` in its place, compiled by the stock compiler, as base64.
  def compiled_module(path, source: File.read(path))
    name = File.basename(path, '.erl')
    Dir.mktmpdir("#{name}-") do |work|
      copy = File.join(work, "#{name}.erl")
      File.write(copy, source)
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-o', work, copy, stdin_data: '')
      assert status.success?, output
      [File.binread(File.join(work, "#{name}.beam"))].pack('m0')
    end
  end

  # The one -eval word of every run: it evaluates the expression on standard input's first
  # line, so no test's expression is bounded by the boot page's limit on strings, which is
  # shared with the manifest's words.
  EVAL_STDIN = '{ok, T, _} = erl_scan:string(io:get_line("")), {ok, E} = erl_parse:parse_exprs(T), ' \
               'erl_eval:exprs(E, erl_eval:new_bindings()).'

  # The expression's last printed line. The expression is the first line of standard input and
  # `input` follows it, for the expression's own io:get_line calls.
  def evaluate(expression, input: '')
    output, = Open3.capture2e(Erx::Oracle::CLEAN_ERLANG_ENV, 'gtimeout', '-k', '10', BUDGET_SECONDS.to_s,
                              OUTPUT.beam, OUTPUT.archive, '-noshell', '-eval', EVAL_STDIN,
                              stdin_data: "#{expression.gsub("\n", ' ')}\n#{input}")
    output.lines(chomp: true).last.to_s.then { |line| line == 'ok' ? line : output }
  end
end
