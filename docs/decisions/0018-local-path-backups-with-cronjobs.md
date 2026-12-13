---
status: accepted
date: 2026-12-13
---

# local-path volumes backed up by a CronJob per app with a shared script

## Context

App config and SQLite databases (Jellyfin, the *arr apps, Homarr, Actual Budget and others)
are on `local-path`: the node's own disk, outside ZFS, so the NAS snapshots do not cover them.
Phase 14 (#76) is local backups only: a nightly copy to `Catacombs/backups/k8s` on the NAS,
14 days kept. Offsite copies come later (phase 16). local-path has no CSI snapshots, and the
apps keep running during the backup, so a plain file copy of a live SQLite database can be
corrupt.

## Options

- **Velero** (file-system backup): backs up Kubernetes objects and volumes, through a
  privileged node agent on every node, to object storage (S3 or MinIO, which is not here
  yet). The objects are already in Git. A consistent SQLite copy needs a backup hook inside
  each app's container, and most app images have no `sqlite3`.
- **VolSync** or **k8up**: operators with CRDs that copy PVCs with restic. Without CSI
  snapshots they copy the live files, so SQLite has the same problem, or needs commands run
  inside each app's pod. More moving parts to learn and upgrade, for about ten small volumes.
- **A CronJob per volume with a shared script** (chosen): a short shell script (in a
  kustomize component) that copies SQLite databases with `sqlite3 .backup`, checks them with
  `PRAGMA integrity_check`, copies the other files, and writes a `tar.gz` to NFS.

## Decision

Chosen: a CronJob per volume with a shared script, because it gives consistent SQLite copies
without touching the apps' pods, uses only what is already here (NFS to TrueNAS, an Alpine
image with `sqlite3`), and each backup is a plain `tar.gz` that can be restored with `tar`.

## Consequences

- Good: one script for all apps, reviewed in Git, and a restore needs no extra tool.
- Good: Catacombs' ZFS snapshots and, later, the offsite copy of `Catacombs/backups` cover
  these files too.
- Bad: a full copy every night, no deduplication. The volumes are small (MBs to a few GBs),
  so 14 copies are fine. Revisit with phase 16 if they grow.
- Bad: each app needs its own CronJob file (volume, user, node, schedule). The copy steps
  are in `docs/operations/backups.md`.
- Bad: `docker.io/keinos/sqlite3` is a small image from one maintainer. It is pinned to a
  version and updated by Renovate after 14 days.
- Postgres (CloudNativePG) is not covered: it needs `pg_dump` or Barman, not a file copy.

## More information

[docs/operations/backups.md](../operations/backups.md#app-data-on-local-path), issue #80,
`kubernetes/components/local-path-backup/`.
