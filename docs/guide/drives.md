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
