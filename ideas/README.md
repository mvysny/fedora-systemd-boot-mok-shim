# Ideas

One markdown file per idea. Future improvements and brainstorms that are out of
scope for the current implementation but worth revisiting.

> Older ideas still live in the top-level [`../IDEAS.md`](../IDEAS.md) blob and
> have not yet been migrated into this folder.

## Index

- [migrate-boot-off-btrfs.md](migrate-boot-off-btrfs.md) — pre-empt Ubuntu 26.10's
  signed-GRUB btrfs drop by moving `/boot` to ext4 (boot chain is unaffected, but
  the release-upgrader and grub hooks may complain).
