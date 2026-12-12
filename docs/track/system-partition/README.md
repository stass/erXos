The work that brings the code to the target design of
[design-storage.md](../../design-storage.md#the-system-tree): each slot is a
boot partition and a read-only EROFS system partition, the storage domain
serves the booted slot's system partition as the `system` tree, every
package is a self-checking file there read through a grant, and the boot
image holds what the placement puts there and no package. Index:
[docs/track](..), Major initiatives.

Each item lands with its tests, each passing case beside a seeded fault
that proves the code under test ran.
