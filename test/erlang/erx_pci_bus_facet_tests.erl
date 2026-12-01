%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The EUnit case of the pci_bus facet's floor (erx_pci_bus_facet;
%% docs/design-pcie.md, "The rows and the facets' limits"): the widest report the
%% PCIe domain's enumerator can send fits pci_bus_max_request_min
%% (abi/services/pci_bus.txt), the least max_request the manifest check lets a
%% pci_bus facet name, so erx_facet never drops a report a conforming enumerator
%% sends: at most pcie_bridges_max bridges' pcie_functions_max records, each one
%% erx_abi_layout:encode/2 takes.
-module(erx_pci_bus_facet_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

%% A report carries every function of every bridge the domain holds, each its
%% erx_pcie_function record at every field's widest value and kept false, in the
%% call envelope erx_facet measures, whose caller's pid and alias, a reference of
%% five words, the most one has, each carry a node name of 255 bytes, past the 127
%% of erXos's longest (docs/design-system.md). The decoder takes it, and its encoded
%% size is at most the floor and more than half of it, the floor being the report
%% rounded up to a power of two.
widest_report_fits_the_floor_test() ->
    Report = {report, lists:duplicate(?ERX_PCIE_BRIDGES_MAX * ?ERX_PCIE_FUNCTIONS_MAX,
                                      #{record => widest_function(), kept => false})},
    ?assertEqual({ok, Report}, erx_pci_bus_facet:decode(Report)),
    Size = erlang:external_size(envelope(Report)),
    ?assert(Size =< ?ERX_PCI_BUS_MAX_REQUEST_MIN),
    ?assert(Size > ?ERX_PCI_BUS_MAX_REQUEST_MIN div 2).

%% The call envelope of Request, as erx_facet:admitted/2 measures it.
envelope(Request) ->
    Node = binary:copy(<<"n">>, 255),
    Pid = binary_to_term(<<131, 88, 119, 255, Node/binary, 0:32, 0:32, 16#ffffffff:32>>),
    Alias = binary_to_term(<<131, 90, 5:16, 119, 255, Node/binary, 16#ffffffff:32, 0:160>>),
    {'$gen_call', {Pid, [alias | Alias]}, Request}.

%% The record at every field's widest value the decoder takes: the device and function
%% at the highest a bus holds, every other integer at its width's top. encode/2's
%% clause takes a map with every field of the layout and each integer within its width,
%% so a field the layout gains, or an integer past its width, fails the case until the
%% record follows.
widest_function() ->
    Function = #{bridge => ones(32), bus => ones(8), device => ?ERX_PCIE_DEVICE_MAX,
                 function => ?ERX_PCIE_FUNCTION_MAX,
                 state => widest(pcie_state), vendor => ones(16), device_id => ones(16),
                 class_code => ones(32), revision => ones(8), header => ones(8),
                 subsystem_vendor => ones(16), subsystem => ones(16), pin => ones(8),
                 bars => lists:duplicate(6, widest_bar()), msi_offset => ones(8),
                 msi_flags => widest(pcie_msi_flags), msi_vectors => ones(8),
                 msix_offset => ones(8), msix_table_size => ones(16), msix_table_bar => ones(8),
                 msix_table_offset => ones(32), express_offset => ones(8), express_type => ones(8),
                 express_flags => widest(pcie_express_flags),
                 virtio_common => widest_region(), virtio_notify => widest_region(),
                 virtio_isr => widest_region(), virtio_device => widest_region()},
    _ = erx_abi_layout:encode(erx_pcie_function, Function),
    Function.

widest_bar() ->
    #{kind => widest(pcie_bar_kind), flags => widest(pcie_bar_flags), size_log2 => ones(8),
      address => ones(64)}.

widest_region() ->
    #{bar => ones(8), offset => ones(32), length => ones(32), stride => ones(32)}.

ones(Bits) -> (1 bsl Bits) - 1.

%% The widest name of a one-byte enum or flag set: its longest member, or its full set.
widest(Type) ->
    Names = [Name || Value <- lists:seq(0, 255), {ok, Name} <- [erx_abi_enums:name(Type, Value)]],
    {_Size, Widest} = lists:max([{erlang:external_size(Name), Name} || Name <- Names]),
    Widest.
