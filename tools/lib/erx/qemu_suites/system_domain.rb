# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../qemu_gate'
require_relative '../system_domain'

# The system domain with ERTS domains running under it, under HVF at each CPU count
# (tools/lib/erx/system_domain.rb), booted from a test image: first the system domain
# calls the echo facet that one configured domain serves through the test-only
# erx_echo_test, and reads the domain service's refusals of that domain's hostile
# provides; that domain then sends the system domain a message and an exit reason naming
# atoms the system domain lacks, which it decodes in safe mode, its atom table unchanged;
# a child the system domain spawns there takes that domain's init as its group leader,
# and group_leader/2 on it fails with badarg;
# then service_kill ends one configured domain's system side
# with another domain's {domain_down, D2, x}, which its watcher sees as noconnection, and
# the other by having it kill its agent behind a burst it published, which halts it with
# status 69; the burst arrives whole, then the exit (the lane driver's finish), and the end fires
# {domain_down, D, {halt, 69}} on its watcher's link, monitor and pending spawn, while
# library calls into it (gen, erpc, rpc, the spawn family) keep stock's node-level
# results; before those ends, the two domains' introduced connection goes down from one
# side by erlang:disconnect_node/1, behind a burst only the other side's finish delivers,
# and by a malformed frame, each with noconnection at both ends and its objects deleted
# before the pair is introduced again; then it kills the domain service and sees the
# runtime end with its slogan and the
# machine end by itself. The same image boots again per cell for a reboot
# (SystemDomain::Reboot): peer is made to ignore its stop, erx_machine is asked to reboot,
# and erts's end and, within the 4 s wait, the stop's line naming peer alone come before
# the machine ends. A second test image then boots per cell (SystemDomain::Regrant):
# erts, the echo server, and peer, its grantee, each restart once, and each restart makes
# the grants anew, for peer and the system domain, bound to the new incarnation; root's
# session, root_1, which the console logs in at boot, is granted echo through the
# session template, and erts's restart ends its facet and gives it one of the new
# incarnation; then, with the system domain, peer and root_1 calling erts's echo over and
# over, the system domain's runtime aborts, and the crash record of that fault is read from
# the console once the machine has ended. Run raises on the first disagreement, which the gate reports as this suite
# failing. check_qemu builds the kernel before any suite runs, so this suite does not.
# Its multi-CPU cells pass under TCG on a second host, so it declares offload (QemuGate::Suite).
cpus = [1, 4]
Erx::QemuGate.declare_suite(
  cells: Erx::SystemDomain::Run.cells(cpus),
  offload: true,
  run: lambda do |context|
    ran = Erx::SystemDomain::Run.new(root: context.root).call(cpus: cpus, jobs: context.jobs, build: false,
                                                                    placement: context.placement)
    Erx::QemuGate.result(ran)
  end
)
