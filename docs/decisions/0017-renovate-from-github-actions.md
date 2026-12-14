---
status: accepted
date: 2026-12-12
---

# Renovate runs from GitHub Actions, as our own GitHub App

## Context

Renovate ran as the hosted Mend Renovate app ([ADR 0008](0008-renovate-for-dependency-updates.md)).
Pull requests are only opened in a window on Monday morning. The hosted app ran about every
three days, not every few hours as expected, so it missed the window: on Monday 30 November
2026 no pull request was opened, with 24 updates waiting (#170). The free hosted app gives no
promise of when it runs. It is also a third-party app with write access to the repository,
which ADR 0008 lists as a downside.

## Options

- **Mend's hosted app, with a wider window or no window**: no setup. But we still do not
  control when it runs, and the third-party app keeps its write access.
- **Our own workflow with a personal access token**: simple. But the token belongs to my
  account, so pull requests show up as mine, and it has to be renewed when it expires.
- **Our own workflow, logged in as our own GitHub App** (chosen): runs on a schedule we set,
  logs in the Actions tab, and the app only has the permissions Renovate needs, on this
  repository only.
- **A Renovate CronJob in the cluster**: the cluster would need write access to GitHub, and
  Renovate would stop when the cluster is down.

The workflow's built-in `GITHUB_TOKEN` is not enough: pull requests made with it do not start
other workflows, so the required checks would never run and the pull requests could not be
merged.

## Decision

Chosen: `.github/workflows/renovate.yml` runs Renovate every morning, by hand, and when a box
in the Dependency Dashboard is ticked, with a short-lived token from the GitHub App
`larma-homelab-renovate`. The same pattern as Flux's app ([ADR 0009](0009-github-app-for-flux.md)).
Renovate itself, its configuration and the Monday window stay as they were.

## Consequences

- Good: we set the schedule, and every run has a log in the Actions tab. (Update
  2026-12-14: not exact after all. GitHub starts scheduled runs here 8 to 15 hours late,
  so the morning window was missed on Monday 14 December. The workflow now runs every 3
  hours, and the window is all of Monday and Thursday.)
- Good: no third-party app with write access. Renovate's version is pinned in the workflow,
  and Renovate updates it.
- Good: free, because the repository is public.
- Bad: the app's private key does not expire. It is an environment secret, readable only by
  the Renovate job on `main`, and can be rotated in the app settings.
- Bad: we lose Mend's web portal and the Merge Confidence badges in pull requests.
- Bad: one more workflow to maintain, and a ticked box takes a few minutes instead of seconds.

## More information

[docs/operations/dependencies.md](../operations/dependencies.md),
[docs/development/github.md: Renovate's GitHub App](../development/github.md#renovates-github-app),
[renovatebot/github-action](https://github.com/renovatebot/github-action), issue #170.
