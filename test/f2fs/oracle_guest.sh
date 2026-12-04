#!/bin/bash
# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
#
# The F2FS oracle guest's batch (docs/design-f2fs.md, "The Linux oracle guest"): bash
# runs it from the start of the batch disk, as the kernel command line's systemd.run
# asks. tools/lib/erx/f2fs_oracle_guest.rb appends the `hashed` bytes, a `tools` line, a
# `check` line per image, a `probe` line per format of Linux's own, a `churn` line per
# read-write mount of a copy of an image, with Linux's churn, a cut or none, an `erlang` line and a `corpus` line per run of
# the file-semantics corpus, and `finish`; the bytes after `finish` are never
# read. Each image is a read-only loop device over its extent of the read-only batch disk,
# so nothing the guest runs writes it; a churn writes only its copy on a scratch tmpfs. Every result is a line
# beginning `erx-f2fs: ` on the serial console, and the host alone judges them, so no
# command's error messages may reach the console.

set -o pipefail
batch=/dev/disk/by-id/virtio-erxbatch
sbin=/run/f2fs-tools/usr/sbin
exec >/dev/ttyAMA0 2>&1
dmesg -n 1
# The newline ends whatever systemd last wrote to the console, its terminal queries among
# them, so the first line of the batch starts at a line's start.
printf '\nerx-f2fs: kernel %s\n' "$(uname -r)"

# out STEP NAME: stdin as base64, in `erx-f2fs: out NAME STEP CHUNK` lines, then
# `erx-f2fs: size NAME STEP BYTES SHA256` of the bytes, so the host refuses a step
# whose lines the console lost. A step whose bytes cannot be kept prints no size line.
out() {
	cat >/run/erx-out || exit 1
	base64 -w 3000 </run/erx-out | while IFS= read -r chunk; do
		printf 'erx-f2fs: out %s %s %s\n' "$2" "$1" "$chunk"
	done
	printf 'erx-f2fs: size %s %s %s %s\n' "$2" "$1" "$(stat -c %s /run/erx-out)" "$(sha256sum </run/erx-out | head -c 64)"
}

# status STEP NAME CODE: the step's exit status.
status() {
	printf 'erx-f2fs: exit %s %s %s\n' "$2" "$1" "$3"
}

# tools OFFSET SIZE: unpacks f2fs-tools' package from its extent of the batch disk.
tools() {
	dd if="$batch" iflag=skip_bytes,count_bytes skip="$1" count="$2" bs=1M status=none >/run/f2fs-tools.deb || exit 1
	dpkg-deb -x /run/f2fs-tools.deb /run/f2fs-tools || exit 1
	mkdir -p /mnt/f2fs /mnt/probe || exit 1
	dmesg -C
}

# record: the tree under the current directory, each name as seven NUL-terminated
# fields, the form erx_f2fs_listing:record_reader/1 reads: its path, its type and
# permission bits as find prints them (%y, %m), its link count, its inode, its size, and
# `=` and the SHA-256 of a regular file's first $hashed bytes or a symlink's target, `!`
# for content Linux does not let it read (an encrypted file without its key or a path
# past PATH_MAX among them), or nothing for any other kind. find walks by directory, so
# no path length stops it, and a failing find fails the record.
record() {
	find . -printf '%p\0%y\0%m\0%n\0%i\0%s\0' 2>/dev/null | while IFS= read -r -d '' path; do
		IFS= read -r -d '' type && IFS= read -r -d '' mode && IFS= read -r -d '' links &&
			IFS= read -r -d '' inode && IFS= read -r -d '' size || exit 1
		printf '%s\0%s\0%s\0%s\0%s\0%s\0' "$path" "$type" "$mode" "$links" "$inode" "$size"
		case $type in
		f) sum=$(head -c "$hashed" 2>/dev/null <"$path" | sha256sum) && printf '=%.64s' "$sum" || printf '!' ;;
		l) target=$(readlink -n -- "$path" 2>/dev/null && printf x) && printf '=%s' "${target%x}" || printf '!' ;;
		esac
		printf '\0'
	done
}

# examine NAME DEVICE: fsck.f2fs's full check, answering no to every question, within 60 s
# (a status of 124 or 137 past it), then an
# ro,norecovery mount, the mounted tree's record and the kernel's messages, the
# unmount's among them.
examine() {
	yes n 2>/dev/null | timeout -k 5 60 "$sbin/fsck.f2fs" -f --dry-run "$2" 2>&1 | out fsck "$1"
	status fsck "$1" "${PIPESTATUS[1]}"
	mount -t f2fs -o ro,norecovery "$2" /mnt/f2fs 2>&1 | out mount "$1"
	mounted=${PIPESTATUS[0]}
	status mount "$1" "$mounted"
	if [ "$mounted" = 0 ]; then
		(cd /mnt/f2fs && record) | out list "$1"
		status list "$1" "${PIPESTATUS[0]}"
		umount /mnt/f2fs || exit 1
	fi
	dmesg -c | out dmesg "$1"
}

# check NAME OFFSET SIZE: examines the image at its extent of the batch disk.
check() {
	dev=$(losetup -r -f --show -o "$2" --sizelimit "$3" "$batch") || exit 1
	examine "$1" "$dev"
	losetup -d "$dev"
}

# probe NAME MIB [ARGUMENT...]: mkfs.f2fs's format, with the arguments, of a blank image
# of MIB MiB on a scratch tmpfs; the image, gzipped, then examined as erXos's are.
probe() {
	name=$1 image=/mnt/probe/$1.img
	mount -t tmpfs -o size=$(($2 + 16))M tmpfs /mnt/probe || exit 1
	truncate -s "$2M" "$image" || exit 1
	shift 2
	"$sbin/mkfs.f2fs" "$@" "$image" 2>&1 | out mkfs "$name"
	status mkfs "$name" "${PIPESTATUS[0]}"
	gzip -1 -c "$image" | out image "$name"
	dev=$(losetup -r -f --show "$image") || exit 1
	examine "$name" "$dev"
	losetup -d "$dev"
	umount /mnt/probe || exit 1
}

# workload DEVICE: Linux's churn of the read-write mount at /mnt/f2fs, in the image's
# directory, over the files erx_f2fs_volume_tests:churn_seed_workload/2 made. It reads
# d/big's first block and overwrites block 10 (in its inode), block 3500 (under the
# direct node beneath the indirect node erXos wrote) and block 4600 (a new direct node
# beneath it); appends to d/small; removes gone, and with it its direct node; makes, fills, renames and removes files and
# directories, in all more than a segment of data and of file nodes; fsyncs; and writes
# a file of a cold extension, which it adds to the volume's list through the device's
# sysfs directory first, and a sparse file reaching an indirect node of its own. Each
# command's output goes to the churn's step; the first failure ends it.
workload() {
	set -e
	cd /mnt/f2fs
	cmp -n 4096 d/big <(head -c 4096 /dev/zero | tr '\0' '\1')
	printf ' and more' >>d/small
	printf 'z%.0s' {1..4096} | dd of=d/big bs=4096 seek=10 conv=notrunc status=none
	printf 'y%.0s' {1..4096} | dd of=d/big bs=4096 seek=3500 conv=notrunc status=none
	printf 'x%.0s' {1..4096} | dd of=d/big bs=4096 seek=4600 conv=notrunc status=none
	rm gone
	mkdir many
	for i in $(seq 1 1500); do printf 'file %s\n' "$i" >"many/f$i"; done
	for i in $(seq 1 3); do head -c 8M /dev/zero | tr '\0' "$i" >"bulk$i"; done
	sync bulk1
	for i in $(seq 1 1200); do mkdir "dirs$i"; done
	for i in $(seq 1 2 1200); do rmdir "dirs$i"; done
	for i in $(seq 1 3 1500); do rm "many/f$i"; done
	mv many/f2 d/renamed
	mv dirs2 d/e/moved
	mv bulk3 bulk1
	printf '[c]cold' >"/sys/fs/f2fs/${1#/dev/}/extension_list"
	head -c 4M /dev/zero | tr '\0' c >frozen.cold
	printf 'w%.0s' {1..4096} | dd of=sparse bs=4096 seek=3600 status=none
	sync sparse d/big
}

# power_cut DEVICE IMAGE: Linux's power cut after an fdatasync (docs/design-f2fs.md, "The
# Linux oracle guest"), at the root of the mounted copy. It writes a file, unmounts and
# mounts the volume again, so the file is checkpointed, prints `ino` and the file's
# inode number, which is its node id, appends a block, fdatasyncs it, and copies IMAGE,
# the loop device's backing file, to IMAGE.cut while the volume is still mounted, so the
# copy holds what a cut there leaves: the checkpoint and the roll-forward chain of that
# fdatasync. Linux 7.0's fsync of the file took a checkpoint instead, on erXos's format
# and Linux's own alike; its fdatasync of an append took none (erxos-history
# g13-chain-2026-12-04).
power_cut() {
	set -e
	cd /mnt/f2fs
	head -c 16384 /dev/zero | tr '\0' u >fsynced
	cd /
	umount /mnt/f2fs
	mount -t f2fs "$1" /mnt/f2fs
	cd /mnt/f2fs
	stat -c 'ino %i' fsynced
	printf 'v%.0s' {1..4096} >>fsynced
	sync -d fsynced
	cp --sparse=always "$2" "$2.cut"
}

# churn NAME OFFSET SIZE WORKLOAD: the image at its extent of the batch disk copied to a
# scratch tmpfs, mounted read-write, which runs Linux's recovery of it, and churned by
# WORKLOAD, `workload`, `power_cut` or `true` for none, given the device and the copy's path,
# its output and status as the `churn` step; then, unmounted, printed, gzipped, and
# examined as erXos's are through a read-only loop device, so the bytes examined are
# the bytes printed. A cut's image is the copy it took before the unmount.
churn() {
	name=$1 image=/mnt/probe/$1.img
	mount -t tmpfs -o size=$(($3 / 524288 + 16))M tmpfs /mnt/probe || exit 1
	dd if="$batch" of="$image" iflag=skip_bytes,count_bytes skip="$2" count="$3" bs=1M conv=sparse status=none || exit 1
	dev=$(losetup -f --show "$image") || exit 1
	(set -e; mount -t f2fs "$dev" /mnt/f2fs; ("$4" "$dev" "$image"); umount /mnt/f2fs) 2>&1 | out churn "$name"
	status churn "$name" "${PIPESTATUS[0]}"
	if mountpoint -q /mnt/f2fs; then umount /mnt/f2fs || exit 1; fi
	losetup -d "$dev"
	# A cut that failed before its copy leaves the unmounted image, under its failed status.
	if [ -e "$image.cut" ]; then mv "$image.cut" "$image" || exit 1; fi
	gzip -1 -c "$image" | out image "$name"
	dev=$(losetup -r -f --show "$image") || exit 1
	examine "$name" "$dev"
	losetup -d "$dev"
	umount /mnt/probe || exit 1
}

# erlang OFFSET SIZE ROOT ROOTDIR BINDIR BOOT CODE INPUT: unpacks the Erlang bundle, stock OTP's
# tree for Linux with the corpus's modules and input, from its extent of the batch disk
# onto a tmpfs at ROOT, the prefix its programs were built for; ROOTDIR is OTP's root
# there, BINDIR its ERTS bin directory, BOOT the boot the node starts with, CODE the
# corpus's modules and INPUT its input, each as tools/lib/erx/f2fs_oracle_guest.rb
# names it.
erlang() {
	mkdir -p "$3" /mnt/corpus || exit 1
	mount -t tmpfs -o size=512M tmpfs "$3" || exit 1
	dd if="$batch" iflag=skip_bytes,count_bytes skip="$1" count="$2" bs=1M status=none | tar -x -C "$3" || exit 1
	rootdir=$4 erts=$5 boot=$6 code=$7 input=$8
}

# corpus NAME KIND SECONDS: erx_f2fs_backend_posix:guest/1 on stock OTP runs every
# workload of the corpus over a fresh KIND (f2fs or tmpfs) each, mounted at /mnt/corpus,
# an F2FS image on a scratch tmpfs, within SECONDS; the node's output and status as the
# `corpus` step and the traces it wrote as the `traces` step.
corpus() {
	mount -t tmpfs -o size=256M tmpfs /mnt/probe || exit 1
	rm -f /run/erx-traces
	ROOTDIR=$rootdir BINDIR=$erts EMU=beam PROGNAME=erl \
		timeout -k 5 "$3" "$erts/erlexec" -noshell -boot "$boot" -pa "$code" \
		-eval 'erx_f2fs_backend_posix:guest(init:get_plain_arguments())' \
		-extra "$2" /mnt/corpus /mnt/probe "$sbin" "$input" /run/erx-traces 2>&1 </dev/null | out corpus "$1"
	status corpus "$1" "${PIPESTATUS[0]}"
	if mountpoint -q /mnt/corpus; then umount /mnt/corpus || exit 1; fi
	cat /run/erx-traces 2>/dev/null | out traces "$1"
	umount /mnt/probe || exit 1
}

finish() {
	printf 'erx-f2fs: done\n'
	poweroff -f
	exit 0
}

