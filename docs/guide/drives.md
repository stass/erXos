# Drives and removable media

A USB stick or other removable medium shows up as a drive under
`/media`: `disk0`, `disk1` and so on. A drive's directory holds
`status`, what the drive holds, one `NAME` and value a line; `ctl`, to
which you write `eject` before you pull the medium out; and, while the
medium is mounted, one directory for each of its volumes, `s1`, `s2`
and on. So the files of a stick's first partition are under
`/media/disk0/s1`. What each `status` line means is in
[design-drives.md](../design-drives.md#the-media-tree), and which
formats are read and written in
[its Volumes section](../design-drives.md#volumes).

```text
cat /media/disk0/status            what the stick holds; s1_mount says rw or ro
ls /media/disk0/s1                 its first volume's files
mount /media/disk0/s1 /mnt         the same files also at /mnt, in this session
mount -r /media/disk0/s1 /mnt      the same, read-only through /mnt
umount /mnt                        the /mnt entry gone; nothing flushed, nothing ejected
echo eject > /media/disk0/ctl      every write on the stick made durable; safe to pull
```

`mount` and `umount` place and remove an entry in your session's
namespace only; the media domain mounts the stick's volumes itself, and
`eject` is what makes the stick safe to pull
([design-drives.md](../design-drives.md#placing-a-volume)).

A volume that mounts read-only names why on its `sN_ro_reason` line.
A stick pulled or a machine stopped without an `eject` leaves the FAT's
dirty flag set. When the flag is all that is wrong, the mount checks
the volume, writes the flag clean and mounts it `rw`
([design-drives.md](../design-drives.md#the-writable-rule)).
`the FAT's dirty flag is set` says the mount could not clear it: the
check found more behind the flag, such as a change half made, or the
volume could not be checked or written. `fsck_fat -n /media/raw/disk0/s1.data` lists what is wrong
and writes nothing; `fsck_fat -y /media/raw/disk0/s1.data` repairs it,
after which the volume mounts `rw`
([design-fsck-fat.md](../design-fsck-fat.md#options)).

## How many files a FAT volume serves at once

A mounted FAT volume serves at most about 114 files and directories
held open at once, counted across every session that uses it, so the
files another session holds count too. A program holds a file from
when it opens it until it closes it, and the directory the file is in
with it; a command that works on a path, such as `ls`, `cp` or `rm`,
holds its files only while it runs. Past the limit, opening, creating
or naming any further file or directory on the volume, `ls` among
them, answers `ENFILE`, which, as on FreeBSD, means the shared table
of open files is full; closing files makes room. Why the limit is
where it is: [design-drives.md](../design-drives.md#time-and-memory).
