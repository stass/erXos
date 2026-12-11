# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
#
# The modules the emulator preloads, the one list: erts/preloaded/src's
# Makefile compiles them, erts/emulator's embeds them (PRELOAD_BEAM) and
# erts.app names them, each by including this file.

PRE_LOADED_ERL_MODULES = \
	erl_prim_loader \
	init \
	prim_buffer \
	prim_file \
	erx_file_remote \
	erx_9p_grammar \
	erx_file_grammar \
	erx_file_record \
	erx_path \
	erx_facets \
	erx_verity \
	erx_verity_tree \
	erx_erofs \
	erx_erofs_file \
	erx_core_file \
	erx_prog \
	erx_prog_grammar \
	erx_program \
	prim_inet \
	zlib \
	prim_zip \
	erl_init \
	erts_code_purger \
	erlang \
	erts_internal \
	erl_tracer \
	erts_literal_area_collector \
	erts_trace_cleaner \
	erts_dirty_process_signal_handler \
	atomics \
	counters \
	persistent_term

PRE_LOADED_BEAM_MODULES = \
	prim_eval

PRE_LOADED_MODULES = $(PRE_LOADED_ERL_MODULES) $(PRE_LOADED_BEAM_MODULES)
