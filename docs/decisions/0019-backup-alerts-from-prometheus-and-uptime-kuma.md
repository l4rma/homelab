---
status: accepted
date: 2026-12-14
---

# Backup alerts from Prometheus for the CronJobs, Uptime Kuma push for the rest

## Context

The nightly backups (#76) run unattended: the etcd and app backups as CronJobs in the cluster,
the TrueNAS config as a cron job on TrueNAS. A backup that silently stops running is only found
when it is needed. On 2026-12-14 the qBittorrent backup wrote an empty archive and reported
success; it was found by reading the logs by hand.

The issue (#83) planned an Uptime Kuma push monitor for every backup job, with the push URLs in
SSM. While building it, it turned out Prometheus already has what is needed for the CronJobs:
kube-state-metrics exports each CronJob's last successful run, and the chart's `KubeJobFailed`
already reports a failed job (warning, so mail).

## Options

- **Uptime Kuma push monitors for every job**: each job calls a push URL after it succeeds,
  and Uptime Kuma alerts when a push is late. Works for anything that can run `curl`, and
  Uptime Kuma is outside the cluster. But one URL per job in SSM, a `curl` in every script, and
  a monitor made by hand in the UI for every new app.
- **Prometheus rule for all backup CronJobs** (chosen for the cluster): one `PrometheusRule` in
  Git on `kube_cronjob_status_last_successful_time`, for every CronJob named `*-backup`. No
  secrets, no change to the scripts, and a new backup job is covered by its name alone. It runs
  in the cluster, but if the cluster is down the Watchdog heartbeat (#130) is what reports it.
- **Uptime Kuma push for what Prometheus cannot see** (chosen for TrueNAS): the TrueNAS cron
  job calls a push URL after it succeeds. The URL is typed into the TrueNAS UI, not Git.

## Decision

Both: `BackupJobMissed` (a `*-backup` CronJob with no successful run in 26 hours, severity
`warning`, so mail) for the CronJobs, and an Uptime Kuma push monitor for the TrueNAS config
cron job (to Telegram). rest-server, which runs in the cluster, is covered by the normal
Kubernetes alerts, plus an Uptime Kuma HTTP monitor on `restic.magelssen.io` that checks it the
way the laptops reach it.

## Consequences

- Good: the cluster's backups are covered from Git, with no secrets, including future ones.
- Good: a failed job (`KubeJobFailed`) and a job that stopped running (`BackupJobMissed`) are
  both reported.
- Bad: a job that succeeds but saves nothing useful is not caught by either. The script now
  fails when it finds nothing to back up (#198), and restore tests (#84) are the real check.
- Bad: two places for backup alerts. `docs/operations/backups.md` lists which job is watched
  by what.
- Bad: the push monitor and the HTTP monitor live in Uptime Kuma's database, not in Git. They
  are written down in the docs, so they can be made again.

## More information

- Issue #83, ADR 0011 (alerting), ADR 0018 (local-path backups)
- `kubernetes/infrastructure/kube-prometheus-stack/backup-prometheusrule.yaml`
- [Backups](../operations/backups.md#alerts-when-a-backup-stops)
