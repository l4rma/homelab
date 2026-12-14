# Dependency updates (Renovate)

[Renovate](https://docs.renovatebot.com/) watches every version pinned in this repository and
opens a pull request when a newer one is out. The configuration is
[`.github/renovate.json5`](../../.github/renovate.json5). It runs in GitHub Actions
([`.github/workflows/renovate.yml`](../../.github/workflows/renovate.yml)) and logs in as our
own GitHub App, `larma-homelab-renovate`, so its pull requests and commits show up as
`larma-homelab-renovate[bot]`. Nothing runs in the homelab.

## How it runs

- **Every 3 hours**, at 17 minutes past (00:17, 03:17, ... UTC). Pull requests are only
  opened in the Monday and Thursday windows (below); on the other days a run only updates
  the Dependency Dashboard. GitHub starts scheduled runs late, here 8 to 15 hours (the
  04:17 run on 13 December started at 19:10), so a single run a day missed the morning
  window. Several runs a day make sure some of them land on Monday and Thursday.
- **When a box in the Dependency Dashboard is ticked**: the edit starts a run within a few
  minutes. Renovate's own edits to the dashboard do not.
- **By hand**: Actions → renovate → Run workflow. Also the way to test a change to
  `renovate.json5` after the merge.
- **Logs**: each run in the Actions tab. Look for `ERROR` and `WARN` lines.
- **Version**: `renovate-version` in the workflow pins Renovate's image, and Renovate updates
  it (in the "CI tools" group).

The app, its permissions and the secret are described in
[github.md](../development/github.md#renovates-github-app). Why it runs this way and not as
the hosted Mend app: [ADR 0017](../decisions/0017-renovate-from-github-actions.md).

## What it watches

| Where | What | Renovate manager |
|---|---|---|
| `kubernetes/**/helmrelease.yaml` | Helm chart versions, looked up in the matching HelmRepository | `flux` |
| `kubernetes/clusters/homelab/flux-system/gotk-components.yaml` | Flux itself. The pull request regenerates the whole file, like `flux install --export` | `flux` |
| `kubernetes/**` | Container images (`image:`) in Deployments, DaemonSets and upstream manifests | `kubernetes` |
| `kubernetes/apps/*/postgres-cluster.yaml` | The CloudNativePG images (`imageName:`) | regex |
| `kubernetes/**` | An image tag in a HelmRelease's values, marked with a `# renovate: datasource=docker depName=<image>` comment on the line above (Nextcloud) | regex |
| `.github/workflows/` | Actions (the SHA and the version comment together), the flux-schema image, the pre-commit version, Hugo (`HUGO_VERSION`) | `github-actions`, regex |
| `.pre-commit-config.yaml` | Hook revisions (`rev: <sha> # frozen: vX.Y.Z`) | `pre-commit` |
| `hugo/go.mod` | The docs website's theme (hugo-book), a Hugo module | `gomod` |

Not in Git, so not seen by Renovate: Proxmox, TrueNAS, the node OS, Kubernetes itself
(kubeadm), containerd, Flannel and everything in the LXCs. Those stay in
[versions.md](versions.md).

## How it behaves

- **Dependency Dashboard:** an issue named "Dependency Dashboard" (in the Issues tab, made and
  kept up to date by Renovate) lists every dependency, what is waiting, and what needs
  approval. The waiting updates have checkboxes: click one, and Renovate opens that pull
  request within a few minutes, without waiting for the schedule or the approval.
- **Mondays and Thursdays:** pull requests are opened by any run on Monday or Thursday (Oslo
  time). Fixes for vulnerabilities that GitHub reports (Dependabot
  alerts, here mostly for actions) skip the schedule and are opened at once.
- **14 days old:** a version is only proposed when it has been out for 14 days, because most
  broken or hijacked releases are found within days (the same rule as for actions and hooks).
  Some registries do not publish a release date, and those versions are proposed at once.
- **Majors wait for approval:** a major update shows up in the dashboard, and the pull
  request is only opened after ticking it.
- **Grouped:** Immich server and machine learning (they must match), all CI tools (actions
  and pre-commit hooks, minor and patch), and flux-schema in the workflow and the docs.
- **Labels:** `dependencies` on every pull request, `area/*` from the path labeler, and
  `manual-step` on stateful apps (Immich, Nextcloud, their Postgres, CloudNativePG,
  Jellyfin, Home Assistant): back up or snapshot before merging.
- **At most 10 open at once:** the Monday and Thursday runs open everything that is waiting,
  up to 10 open Renovate pull requests in all (Renovate's default). The rest show up in the
  dashboard and are opened in a later window, as open ones are merged or closed. So the
  Monday batch merged by Thursday means a new batch on Thursday. Renovate's default of 2 new
  pull requests an hour is turned off (`prHourlyLimit: 0`), so the first run of the day
  opens them all.
- **No automerge.** Merging to `main` deploys to the cluster, so a human merges every update.

## Reviewing a Renovate pull request

1. Read the release notes in the pull request description. Look for breaking changes and
   for steps to take before or after.
2. Check that the checks are green. `kubernetes` validates a chart bump against the schemas,
   but not the chart's values: helm-controller checks those when it installs.
3. For a `manual-step` pull request, take the backup first (see [backups.md](backups.md)).
4. Images must stay multi-arch (amd64 and arm64), because `pi5` is arm64.
5. Merge, and watch Flux roll it out: `flux get helmreleases -A`, or the pods.
6. To roll back, revert the squash commit (`git revert`) in a new pull request. Jellyfin and
   database majors have no way back, so restore from backup instead.

A pull request that is not wanted yet: close it, and Renovate will not open it again for that
version. Put a note on why in the pull request.

Why Renovate, and what else was considered: [ADR 0008](../decisions/0008-renovate-for-dependency-updates.md).
Why it runs from GitHub Actions: [ADR 0017](../decisions/0017-renovate-from-github-actions.md).
