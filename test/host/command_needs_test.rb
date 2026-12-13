# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/lib/erx/checks'
require_relative '../../tools/lib/erx/command_needs'

# The chokepoint that only a command declaring a service's facet reaches that service of
# the system domain (docs/design.md, "Chokepoint checks"; SH1 of docs/design-shell.md):
# the tree passes and its network commands declare net, and the design's seed, the
# declaration dropped from ifconfig, fails, as does a reach from a helper of erx_shell.
class CommandNeedsTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  IFCONFIG = 'erlang/apps/erx_shell/src/erx_cmd_ifconfig.erl'
  NS = "place(data) -> {<<\"/data\">>, [rw]};\nplace(_Name) -> none.\n"
  STACK = { 'erlang/apps/erx_net/src/erx_net.erl' => "-module(erx_net).\n", Erx::NsPlaces::SOURCE => NS }.freeze
  # A system manifest that declares machine, start and bluetooth with interface svc.
  TREES = { 'config/manifest/seeded.txt' =>
              %w[machine start bluetooth].map { |name| "service #{name}\n  server system\n  interface svc\n" }.join }.freeze

  def tree
    paths = Dir.glob(['erlang/apps/**/*.{erl,app.src}', Erx::ServiceNames::MANIFESTS], base: ROOT)
               .select { |path| Erx::CommandNeeds.reads?(path) }
    paths.to_h { |path| [path, File.binread(File.join(ROOT, path))] }
  end

  def found(files) = Erx::CommandNeeds.violations(STACK.merge(files)).map { |violation| [violation.path, violation.line] }

  def command(body, needs: nil, apps: nil)
    ["-module(erx_cmd_seeded).\n-erx_command(seeded).\n-erx_usage(\"seeded\").\n",
     needs && "-erx_needs([#{needs}]).\n", apps && "-erx_needs_apps([#{apps}]).\n", body].join
  end

  # route reads with net and writes the network tree's ctl through erx_svc_client, which
  # only root's sessions hold, so it declares net with -erx_needs and network with
  # -erx_needs_some; seeded, the tree's declaration dropped, the reach is refused.
  def test_route_declares_the_network_tree_with_needs_some
    files = tree
    route = 'erlang/apps/erx_shell/src/erx_cmd_route.erl'
    assert_match(/^-erx_needs\(\[net\]\)\.$/, files.fetch(route))
    assert_match(/^-erx_needs_some\(\[network\]\)\.$/, files.fetch(route))
    seeded = files.fetch(route).sub(/^-erx_needs_some\(\[network\]\)\.\n/, '')
    refute_equal files.fetch(route), seeded
    violations = Erx::CommandNeeds.violations(files.merge(route => seeded))
    assert_equal 1, violations.size
    assert_match(%r{names /svc/network, of the network service, without -erx_needs\(\[network\]\)}, violations.first.to_s)
  end

  # -erx_needs_some holds only a tree of interface svc, a service some manifest declares
  # so, since only erx_svc_client reports a missing tree: a name of the net service, a
  # facet that is no service and a name no manifest serves as svc are refused at the
  # declaration, and so is machine where no manifest is read; machine, of interface svc,
  # passes in the tree. Seeded, the refusal dropped from the check, net passes and the
  # test fails.
  def test_needs_some_names_only_a_tree_of_interface_svc
    files = tree
    path = 'erlang/apps/erx_shell/src/erx_cmd_seeded.erl'
    body = "-erx_needs_some([machine]).\nrun(_, _) -> erx_svc_client:command(<<\"machine\">>, <<>>, 0).\n"
    assert_empty Erx::CommandNeeds.violations(files.merge(path => command(body)))
    %w[net inspect nosuch].each do |name|
      seeded = command("-erx_needs_some([machine, #{name}]).\nrun(_, _) -> ok.\n")
      violations = Erx::CommandNeeds.violations(files.merge(path => seeded))
      assert_equal [[path, 4]], violations.map { |violation| [violation.path, violation.line] }
      assert_match(/-erx_needs_some names #{name}, which is no service of interface svc/, violations.first.to_s)
    end
    assert_equal [[path, 4]], found(path => command("-erx_needs_some([machine]).\nrun(_, _) -> ok.\n"))
  end

  # -erx_needs_some covers a tree only where erx_svc_client reaches it, since only that
  # reports the tree's absence: a direct call of the machine tree's coordinator, or of
  # the start service's module, crashes with undef in a session without the tree, so it
  # still needs -erx_needs, and the refusal says why. Seeded, the narrowing dropped from
  # the check, both pass and the test fails.
  def test_needs_some_covers_only_a_reach_through_erx_svc_client
    path = 'erlang/apps/erx_shell/src/erx_cmd_seeded.erl'
    modules = { 'erlang/apps/erx_domain/src/erx_machine.erl' => '',
                'erlang/apps/erx_starter/src/erx_starter_fs.erl' => '' }.merge(TREES)
    direct = command("-erx_needs_some([machine]).\nrun(_, _) -> erx_machine:stop(system).\n")
    violations = Erx::CommandNeeds.violations(STACK.merge(modules, path => direct))
    assert_equal [[path, 5]], violations.map { |violation| [violation.path, violation.line] }
    assert_match(/names erx_machine, of the machine service, without -erx_needs\(\[machine\]\); -erx_needs_some/,
                 violations.first.to_s)
    started = command("-erx_needs_some([start]).\nrun(_, _) ->\n    erx_starter_fs:control(<<>>).\n")
    assert_equal [[path, 6]], found(modules.merge(path => started))
    both = "-erx_needs_some([machine]).\nrun(_, _) -> erx_svc_client:command(<<\"machine\">>, <<>>, 0), " \
           "erx_machine:stop(system).\n"
    assert_equal [[path, 5]], found(modules.merge(path => command(both)))
    assert_empty found(modules.merge(path => command(both, needs: 'machine')))
  end

  def test_the_tree_passes_and_its_network_commands_declare_net
    files = tree
    assert_empty Erx::CommandNeeds.violations(files).map(&:to_s)
    %w[ifconfig ping host].each do |name|
      assert_match(/^-erx_needs\(\[net\]\)\.$/, files.fetch("erlang/apps/erx_shell/src/erx_cmd_#{name}.erl"))
    end
  end

  # The design's seed: -erx_needs dropped from ifconfig, which then reaches the stack
  # from a session that lacks the facet.
  def test_ifconfig_without_its_declaration_fails
    files = tree
    seeded = files.fetch(IFCONFIG).sub(/^-erx_needs\(\[net\]\)\.\n/, '')
    refute_equal files.fetch(IFCONFIG), seeded
    violations = Erx::CommandNeeds.violations(files.merge(IFCONFIG => seeded))
    assert_equal [IFCONFIG], violations.map(&:path)
    assert_match(/names erx_inet, of the net service, without -erx_needs\(\[net\]\)/, violations.first.to_s)
  end

  def test_socket_modules_resolver_functions_and_a_remote_fun_count
    path = 'erlang/apps/erx_shell/src/erx_cmd_seeded.erl'
    assert_equal [[path, 5]], found(path => command("run(_, _) ->\n    gen_udp:open(0).\n"))
    assert_equal [[path, 4]], found(path => command("run(_, _) -> inet:getaddr(\"h\", inet).\n"))
    assert_equal [[path, 5]], found(path => command("run(_, _) ->\n    F = fun erx_net :interfaces/0, F().\n"))
    assert_equal [[path, 4]], found(path => command("run(_, _) -> net:getaddrinfo(\"h\"), inet:getifaddrs().\n"))
  end

  def test_an_import_and_an_apply_of_a_stack_module_count
    path = 'erlang/apps/erx_shell/src/erx_cmd_seeded.erl'
    assert_equal [[path, 4]], found(path => command("-import(erx_net, [interfaces/0]).\nrun(_, _) -> interfaces().\n"))
    assert_equal [[path, 4]], found(path => command("run(_, _) -> apply(erx_net, interfaces, []).\n"))
    assert_empty found(path => command("run(_, _) -> apply(erx_net, interfaces, []).\n", needs: 'net').sub('[net]', 'net'))
  end

  def test_a_declared_facet_a_comment_a_string_and_a_pure_inet_call_pass
    path = 'erlang/apps/erx_session/src/erx_cmd_seeded.erl'
    assert_empty found(path => command("run(_, _) -> erx_net:interfaces().\n", needs: 'inspect, net'))
    body = "%% erx_net:interfaces()\nrun(_, _) -> io:put_chars(\"erx_net:x\"), inet:ntoa({1, 2, 3, 4}).\n"
    assert_empty found(path => command(body))
  end

  def test_a_module_of_erx_shell_that_is_no_command_fails_and_one_elsewhere_passes
    helper = "-module(seeded).\nf() -> erx_icmp_sock:open(#{}).\n"
    stack = { 'erlang/apps/erx_net/src/erx_icmp_sock.erl' => '' }
    assert_equal [['erlang/apps/erx_shell/src/seeded.erl', 2]],
                 found(stack.merge('erlang/apps/erx_shell/src/seeded.erl' => helper))
    assert_empty found(stack.merge('erlang/apps/erx/src/seeded.erl' => helper))
  end

  # The system domain's own services count as the network stack does: reboot, which
  # reaches the machine by its path, fails without its machine declaration, as does a
  # helper of erx_shell that names the start service's tree, while a module of the
  # domain service beside the machine tree's two is no reach of machine.
  def test_the_machine_and_start_services_count
    files = tree
    reboot = 'erlang/apps/erx_shell/src/erx_cmd_reboot.erl'
    seeded = files.fetch(reboot).sub(/^-erx_needs\(\[machine\]\)\.\n/, '')
    refute_equal files.fetch(reboot), seeded
    violations = Erx::CommandNeeds.violations(files.merge(reboot => seeded))
    assert_equal [reboot], violations.map(&:path)
    assert_match(%r{names /svc/machine, of the machine service, without -erx_needs\(\[machine\]\)},
                 violations.first.to_s)
    helper = "-module(seeded).\nf() -> erx_starter_fs:control(<<>>).\n"
    starter = { 'erlang/apps/erx_starter/src/erx_starter_fs.erl' => '' }
    assert_equal [['erlang/apps/erx_shell/src/seeded.erl', 2]],
                 found(starter.merge('erlang/apps/erx_shell/src/seeded.erl' => helper))
    coordinator = { 'erlang/apps/erx_domain/src/erx_machine.erl' => '' }
    assert_equal [['erlang/apps/erx_shell/src/seeded.erl', 2]],
                 found(coordinator.merge('erlang/apps/erx_shell/src/seeded.erl' =>
                                           "-module(seeded).\nf() -> erx_machine:request(reboot, system).\n"))
    domain = { 'erlang/apps/erx_domain/src/erx_domain.erl' => '' }
    assert_empty found(domain.merge('erlang/apps/erx_shell/src/seeded.erl' => "-module(seeded).\nf() -> erx_domain:f().\n"))
  end

  # A path in a string literal reaches the service whose tree erx_ns mounts at its
  # place, the mount point itself included, from a command or a helper of erx_shell; a
  # declared facet, a doc string, a comment, a longer name and a path below none do not.
  # A tree a manifest declares with interface svc is reached through erx_svc_client by its
  # name, which counts in any of the literal's forms, bluetooth's as machine's; a name no
  # manifest read declares so, a name held in a variable and a comment do not.
  def test_a_path_under_a_services_mount_point_counts
    path = 'erlang/apps/erx_shell/src/erx_cmd_seeded.erl'
    # A place the fixture gives start, which has none in the tree, since start is reached
    # through /svc.
    places = { Erx::NsPlaces::SOURCE => "place(start) -> {<<\"/start\">>, [rw]};\nplace(_Name) -> none.\n" }
    assert_equal [[path, 5]], found(places.merge(path => command("run(_, _) ->\n    file:write_file(<<\"/start/ctl\">>, <<>>).\n")))
    assert_equal [[path, 4]], found(places.merge(path => command("run(_, _) -> file:list_dir(~\"/start\").\n")))
    assert_empty found(places.merge(path => command("run(_, _) -> file:read_file(\"/start/ctl\").\n", needs: 'start')))
    quiet = "-doc \"\"\"\nWrites `/start/ctl`.\n\"\"\".\n%% \"/start/ctl\"\n" \
            "run(_, _) -> file:read_file(\"/started\"), file:read_file(\"/data/x\").\n"
    assert_empty found(places.merge(path => command(quiet)))
    assert_equal [[path, 4]], found(TREES.merge(path => command("run(_, _) -> erx_svc_client:command(<<\"machine\">>, <<>>, 0).\n")))
    assert_equal [[path, 5]], found(TREES.merge(path => command("run(_, _) ->\n    erx_svc_client:read(~\"start\", <<\"status\">>, 1, 0).\n")))
    assert_equal [[path, 4]], found(TREES.merge(path => command("run(_, _) -> erx_svc_client:open(<<\"bluetooth\">>, <<\"pair\">>, []).\n")))
    assert_equal [['erlang/apps/erx_shell/src/seeded.erl', 2]],
                 found(TREES.merge('erlang/apps/erx_shell/src/seeded.erl' => "-module(seeded).\nf() -> erx_svc_client:open(\"machine\", <<\"ctl\">>, []).\n"))
    assert_empty found(TREES.merge(path => command("run(_, _) -> erx_svc_client:command(<<\"machine\">>, <<>>, 0).\n", needs: 'machine')))
    other = "%% erx_svc_client:command(<<\"start\">>, L, 0)\n" \
            "run(_, _) -> erx_svc_client:command(<<\"wifi\">>, <<>>, 0), erx_svc_client:command(N, <<>>, 0).\n"
    assert_empty found(TREES.merge(path => command(other)))
  end

  # The seed of the library rule: newfs_msdos without its -erx_needs_apps, which a
  # release without FAT's read core and the drives' readers would then run to crash.
  def test_newfs_msdos_without_its_library_declaration_fails
    files = tree
    newfs = 'erlang/apps/erx_shell/src/erx_cmd_newfs_msdos.erl'
    seeded = files.fetch(newfs).sub(/^-erx_needs_apps\(\[erx_fat, erx_media\]\)\.\n/, '')
    refute_equal files.fetch(newfs), seeded
    violations = Erx::CommandNeeds.violations(files.merge(newfs => seeded))
    assert_equal [newfs, newfs], violations.map(&:path)
    assert_match(/names erx_fat_format, of erx_shell's optional erx_fat, without -erx_needs_apps\(\[erx_fat\]\)/,
                 violations.first.to_s)
  end

  # A module of an application that the command's own application lists as optional
  # counts, unless it is a service's, which its facet covers; a module of a required
  # application does not, and neither does a module of an optional one where the
  # command's application file is not read. A module of erx_shell that is no command
  # names none.
  def test_a_module_of_an_optional_application_counts
    app = { 'erlang/apps/erx_shell/src/erx_shell.app.src' =>
              "{application, erx_shell,\n [{applications, [erx, erx_fat]},\n  {optional_applications, [erx_fat]}]}.\n",
            'erlang/apps/erx_fat/src/erx_fat_format.erl' => '', 'erlang/apps/erx/src/erx_bytes.erl' => '' }
    path = 'erlang/apps/erx_shell/src/erx_cmd_seeded.erl'
    assert_equal [[path, 4]], found(app.merge(path => command("run(_, _) -> erx_fat_format:layout(1).\n")))
    assert_empty found(app.merge(path => command("run(_, _) -> erx_fat_format:layout(1).\n", apps: 'erx_fat')))
    assert_empty found(app.merge(path => command("run(_, _) -> erx_bytes:f().\n")))
    assert_empty found(path => command("run(_, _) -> erx_fat_format:layout(1).\n"))
    helper = 'erlang/apps/erx_shell/src/seeded.erl'
    assert_equal [[helper, 2]], found(app.merge(helper => "-module(seeded).\nf() -> erx_fat_format:layout(1).\n"))
  end
end
