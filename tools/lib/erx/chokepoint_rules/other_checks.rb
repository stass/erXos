# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

module Erx
  module ChokepointRules
    # Rules other checks enforce, each with the test that seeds its violation.
    declare_group(
      rules: [
        Chokepoints::Elsewhere.new(
          name: 'core-archive-imports', rule: "the cores' archive leaves undefined only the erx_effect_* functions " \
                                               "and Fiasco's memcpy and memset",
          design: "#{FIASCO}#interfaces", check: 'CoreArchive::UNDEFINED', test: 'test/host/core_archive_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'arch-terms', rule: "an architecture's terms appear only in its layer and its documents",
          design: "#{KERNEL}#chokepoint-checks", check: 'ArchTerms', test: 'test/host/arch_terms_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'generated-files', rule: 'generated files are never checked in or edited',
          design: "#{KERNEL}#chokepoint-checks",
          check: 'Erx::Generated.ensure (refuses a tree file at a generated path; regenerates over an edited output)',
          test: 'test/host/generated_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'kernel-stack-proof', rule: 'kernel C recurses only through musttail, and every frame is proven',
          design: "#{KERNEL}#chokepoint-checks", check: 'StackProof', test: 'test/host/stack_proof_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'examples-unlisted', rule: "no file of the build's tools, the board manifests or the test fixtures names " \
                                           "the examples directory or an example's application, but the files " \
                                           "ExampleLists::EXEMPT lists: the kiosk cell's, which pack one through the SDK",
          design: 'docs/design-packaging.md#examples', check: 'ExampleLists, in Checks', test: 'test/host/sdk_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'erofs-reads', rule: 'the EROFS reader reaches an image only through erx_verity:read/3, and only erx_verity ' \
                                     'reaches the window behind it, and only erx_storage_system opens an image ' \
                                     'with erx_verity:open/2, whose handle is all erx_erofs:mount/2 takes',
          design: 'docs/design-storage.md#reading-erofs-images', check: 'ErofsReads, in Checks',
          test: 'test/host/erofs_reads_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'test-image-builder', rule: "only the QEMU harnesses Checks::TEST_IMAGE_BUILDERS lists call the " \
                                            "production image's test entry point, and no other tools source passes a " \
                                            "literal true for the packer's test keyword",
          design: "#{FIASCO}#the-production-image", check: 'Checks::TEST_IMAGE_BUILDERS',
          test: 'test/host/checks_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'login-key-builder', rule: 'only the QEMU harnesses Checks::LOGIN_KEY_BUILDERS lists pass the ' \
                                           "production image's login key, so the website's images carry none",
          design: 'docs/design-ssh.md#login-keys', check: 'Checks::LOGIN_KEY_BUILDERS',
          test: 'test/host/checks_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'net-atoms', rule: 'no module of erx_net names binary_to_atom, list_to_atom or binary_to_term',
          design: 'docs/design-network-stack.md#build-checks', check: 'NetChecks, in Checks',
          test: 'test/host/net_checks_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'net-payload-copy', rule: 'the modules a TCP payload passes through copy one only at the sites ' \
                                          "COPY_SITES lists, for the reasons the design's Copies gives",
          design: 'docs/design-network-stack.md#copies', check: 'NetChecks, in Checks',
          test: 'test/host/net_checks_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'net-seq-wrap', rule: 'among the TCP modules of erx_net, only erx_tcp_seq does sequence-space wrap arithmetic',
          design: 'docs/design-network-stack.md#build-checks', check: 'NetChecks, in Checks',
          test: 'test/host/net_checks_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'net-notices', rule: "the FreeBSD files the header of a module of erx_net names are those NOTICE-freebsd " \
                                     'lists for it, and the reverse',
          design: 'docs/design-network-stack.md#provenance-and-notices', check: 'NetChecks, in Checks',
          test: 'test/host/net_checks_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'net-grant-key', rule: "in erx_net_client, only erx_inet reads the application's grant key, so every " \
                                       'answer of the grant passes erx_sock_admit through erx_inet:call/1',
          design: 'docs/design-network-stack.md#build-checks', check: 'NetChecks, in Checks',
          test: 'test/host/net_checks_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'net-call-timeout', rule: 'in erx_net and erx_net_client, every gen_server, gen_statem and gen call ' \
                                          'waits with the literal infinity',
          design: 'docs/design-network-stack.md#build-checks', check: 'NetChecks, in Checks',
          test: 'test/host/net_checks_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'net-origin', rule: 'in erx_net and erx_net_client, only erx_net_admit, erx_sock_admit and erx_ether_lender name erx_origin, ' \
                                    'the envelope of a message from another domain',
          design: 'docs/design-network-stack.md#build-checks', check: 'NetChecks, in Checks',
          test: 'test/host/net_checks_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'command-needs', rule: "only a command that declares a service's facet with -erx_needs, or a tree of " \
                                       "interface svc with -erx_needs_some, names a module " \
                                       "of that service of the system domain or a path under its tree's mount point, " \
                                       'and no other module of erx_shell names one',
          design: 'docs/design-shell.md#invariants', check: 'CommandNeeds, in Checks',
          test: 'test/host/command_needs_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'facet-names', rule: 'a domain reaches another domain only through a facet the table of abi/services ' \
                                     'and the system manifest declares, each interface citing its design section',
          design: 'docs/design-abi.md#services-facets-and-their-parameter-schemas', check: 'FacetNames, in Checks',
          test: 'test/host/facet_names_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'json-input', rule: 'host tooling parses JSON only through JsonInput',
          design: 'docs/design-build.md', check: 'Checks::JSON_OUTSIDE_WRITING', test: 'test/host/checks_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'counter-reads', rule: "only erx_fiasco_counter reads the timer's counter in a linked program, " \
                                       'and the read sits between two ISBs',
          design: 'docs/design-arch-aarch64.md#timer', check: 'CounterReads, on every NativeRoot link',
          test: 'test/host/counter_reads_test.rb'
        ),
        Chokepoints::Elsewhere.new(
          name: 'area-mappers', rule: 'only the connection agent, erx_connections, calls erx_area:map/4, and only ' \
                                      'erx_pixels erx_area:lend/5 and unlend/1; only erx_program_drv.c calls the lease functions, ' \
                                      'and only erx_area_lease_map maps into a space other than ERX_CAP_SELF',
          design: 'docs/design-display.md#chokepoints', check: 'AreaMappers, in Checks',
          test: 'test/host/area_mappers_test.rb'
        )
      ]
    )
  end
end
