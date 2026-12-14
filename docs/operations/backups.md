# Backups

What is backed up, where, and how to restore it. Everything here is local: the copies are
in the same pool as the data, so losing the pool loses both. Offsite copies come later.

## ZFS snapshots (TrueNAS)

Periodic snapshot tasks under Data Protection. A snapshot protects against deleting or
overwriting files, not against losing the pool.

| Dataset | Schedule | Kept |
|---|---|---|
| `AnorLondo` (recursive) | Daily | 30 days |
| `BlightTown` (recursive), `UndeadParish` (recursive), `Catacombs` (recursive) | Daily | 14 days |
| `DukesArchives` | Weekly (Sunday) | 2 weeks |

"Allow taking empty snapshots" is on for every task. Each snapshot expires when its time is
up, whether or not a newer one exists: without it, a dataset that does not change for longer
than the retention ends up with no snapshot at all. An unchanged snapshot only costs a few KB
of metadata.

To get a file back, browse `.zfs/snapshot/<name>/` in the dataset, or roll back the dataset
in the TrueNAS UI (rollback throws away everything newer than the snapshot).

## TrueNAS config

TrueNAS keeps its whole configuration (users, shares, snapshot tasks, network, apps settings)
in one SQLite file on its boot disk, `/data/freenas-v1.db`. Some fields in it (passwords,
API keys, cloud credentials) are encrypted with the **secret seed**, `/data/pwenc_secret`.
A config without its seed still restores, but those fields are lost.

A cron job on TrueNAS saves both every night, in the same tar format as the UI's
"Download File" with "Export Password Secret Seed" (checked against `plugins/config.py` in the
middleware for 25.10.7: an uncompressed tar with `freenas-v1.db` and `pwenc_secret`). It goes to
`Catacombs/backups/truenas/truenas-config-<date>.tar`, and copies older than 90 days are
deleted. The folder is `root:root`, mode `700`, and not shared: the seed decrypts the
secrets in the config.

TrueNAS also keeps a copy of the database by itself, every day and without the seed, in the
system dataset: `/var/db/system/configs-<id>/<version>/<date>.db`. Those are a fallback.

### Set up the cron job (once)

System, Advanced Settings, Cron Jobs, Add:

- Description: `Config backup with secret seed (docs/operations/backups.md)`
- Command (one line, without `%`, which cron treats as a line break):

  ```sh
  umask 077 && cd /data && d=/mnt/Firelink/Catacombs/backups/truenas && f=truenas-config-$(date -I).tar && tar -cf "$d/.tmp-$f" freenas-v1.db pwenc_secret && mv "$d/.tmp-$f" "$d/$f" && find "$d" -name 'truenas-config-*.tar' -mtime +89 -delete && curl -fsS -m 10 -o /dev/null 'http://192.168.20.10:3001/api/push/<token>?status=up&msg=OK'
  ```

  The last part pings Uptime Kuma, only when everything before it worked (see
  [Set up the Uptime Kuma monitors](#set-up-the-uptime-kuma-monitors-once)). `<token>` is
  replaced with the real token in the TrueNAS UI, never in Git: anyone with it can report a
  backup that did not happen.

- Run As User: `root`
- Schedule: daily, 03:45
- Hide Standard Output: on. Hide Standard Error: off, so errors are emailed (once TrueNAS email is set up, #132).

Then click **Run Now** once and check the file:

```sh
ls -l /mnt/Firelink/Catacombs/backups/truenas/
tar -tvf /mnt/Firelink/Catacombs/backups/truenas/truenas-config-<date>.tar   # freenas-v1.db and pwenc_secret
```

### Restore the TrueNAS config

Follow [Managing the System Configuration](https://www.truenas.com/docs/scale/25.10/scaletutorials/systemsettings/advanced/managesysconfig/)
in the TrueNAS docs:

1. On a running TrueNAS of the same or a newer version (a fresh install after losing the boot
   disk is fine), go to System, Advanced Settings, Manage Configuration, **Upload File**, and
   pick the tar file. TrueNAS replaces its configuration and reboots.
2. After the reboot, check that `Firelink` is imported (Storage) and that the shares, apps and
   tasks are back. If the pool is missing, import it under Storage, Import Pool.

On a fresh install, the backup is on `Firelink`, so first import the pool, copy the newest tar
out of `Catacombs/backups/truenas` to the computer you use for the web UI, then upload it.

## Control plane (etcd and PKI)

The CronJob `etcd-backup/etcd-backup` (manifests in `kubernetes/infrastructure/etcd-backup/`)
runs every night at 03:30 on lenovo1:

1. `etcdctl snapshot save` takes a snapshot of etcd: every object in the cluster, Secrets too.
2. `etcdutl snapshot status` checks that the snapshot can be read. If not, the job fails.
3. The snapshot (gzip) and a tarball of `/etc/kubernetes/pki` (the cluster CA, the etcd CA,
   the service account key and the other certificates) go to `Catacombs/backups/control-plane`:

   ```text
   control-plane/
   ├── etcd/etcd-<UTC time>.db.gz
   └── pki/pki-<UTC time>.tar.gz
   ```

4. Copies older than 14 days are deleted. Catacombs' daily ZFS snapshots keep them 14 days more.

**Both contain secrets in plain text** (Secrets are not encrypted in etcd, and `pki/` has the
private keys). The folder is `root:root`, mode `700`, not shared over SMB, and its NFS share only
allows lenovo1 (`192.168.30.10`), with root mapped to root.

### Set up on TrueNAS (once)

1. In a TrueNAS shell, as root:

   ```sh
   mkdir -m 700 /mnt/Firelink/Catacombs/backups/control-plane
   ```

2. Shares, NFS, Add: path `/mnt/Firelink/Catacombs/backups/control-plane`, Hosts `192.168.30.10`
   only, Advanced: Maproot User `root`, Maproot Group `root`.

### Check that it runs

```sh
kubectl get cronjob,jobs -n etcd-backup
kubectl logs -n etcd-backup job/<job> -c verify   # snapshot hash, revision, keys, size
kubectl logs -n etcd-backup job/<job> -c copy     # the files on the NAS
```

To run it now instead of waiting for the night (needs a kubeconfig that can create Jobs):

```sh
kubectl create job -n etcd-backup --from=cronjob/etcd-backup etcd-backup-manual
```

### Restore etcd and the PKI

Follow [Restoring an etcd cluster](https://kubernetes.io/docs/tasks/administer-cluster/configure-upgrade-etcd/#restoring-an-etcd-cluster)
in the Kubernetes docs. For this cluster (one control plane node, lenovo1), on lenovo1 as root:

1. Get `etcdutl` of the same version as the cluster's etcd (3.6.8, see
   [versions.md](versions.md)) from the [etcd releases](https://github.com/etcd-io/etcd/releases),
   and copy the snapshot you want from `Catacombs/backups/control-plane/etcd/`. Unpack it with
   `gunzip`.
2. Stop the API server and etcd by moving their manifests out of the folder the kubelet watches,
   and wait until `crictl ps` no longer lists them:

   ```sh
   mkdir -p /root/manifests-stopped
   mv /etc/kubernetes/manifests/{etcd,kube-apiserver}.yaml /root/manifests-stopped/
   ```

3. Restore into a new data folder, and swap it in:

   ```sh
   etcdutl snapshot restore etcd-<time>.db --data-dir /var/lib/etcd-restored \
     --name lenovo1 \
     --initial-cluster lenovo1=https://192.168.30.10:2380 \
     --initial-advertise-peer-urls https://192.168.30.10:2380
   mv /var/lib/etcd /var/lib/etcd.before-restore
   mv /var/lib/etcd-restored /var/lib/etcd
   ```

4. Put the manifests back, then restart the kubelet on every node, so the controllers do not act
   on what they remember from before the restore:

   ```sh
   mv /root/manifests-stopped/*.yaml /etc/kubernetes/manifests/
   systemctl restart kubelet
   ```

5. Check `kubectl get nodes` and `kubectl get kustomizations -A`. Flux then brings back anything
   newer in Git than the snapshot.

On a **reinstalled** lenovo1, unpack the PKI first (`tar -xzf pki-<time>.tar.gz -C /etc/kubernetes`),
so the cluster keeps its CA and the workers and kubeconfigs still trust it. Then restore etcd into
`/var/lib/etcd` as in step 3 and run `kubeadm init` with
`--ignore-preflight-errors=DirAvailable--var-lib-etcd`. This path is tested in DR drill 2 (#147).

## App data on local-path

Volumes on `local-path` are on a node's own disk, outside ZFS, so the snapshots above do not
cover them. Each one that matters gets a CronJob, `<app>-backup`, in the app's folder, that
copies the volume every night to `Catacombs/backups/k8s/<app>/<app>-<UTC time>.tar.gz` and
keeps 14 days ([ADR 0018](../decisions/0018-local-path-backups-with-cronjobs.md)).

| App | CronJob | Volume | Time | Skipped |
|---|---|---|---|---|
| Jellyfin | `media/jellyfin-backup` | `jellyfin-config-pvc` (lenovo2) | 04:00 | `cache`, `log`, `data/transcodes`, `data/metadata` |
| Sonarr | `media/sonarr-backup` | `sonarr-config-pvc` (pi5) | 04:10 | `logs`, `Backups`, `MediaCover` |
| Radarr | `media/radarr-backup` | `radarr-config-pvc` (pi5) | 04:20 | `logs`, `Backups`, `MediaCover` |
| Prowlarr | `media/prowlarr-backup` | `prowlarr-config-pvc` (pi5) | 04:30 | `logs`, `Backups` |
| qBittorrent | `media/qbittorrent-backup` | `qbittorrent-config-pvc` (pi5) | 04:40 | `qBittorrent/logs` |
| Audiobookshelf | `media/audiobookshelf-backup` | `audiobookshelf-config-pvc` and `-metadata-pvc` (pi5), as `config/` and `metadata/` in one archive | 04:50 | `metadata/cache`, `logs`, `streams`, `backups` |
| Homarr | `homarr/homarr-backup` | `homarr-appdata-pvc` (pi5) | 05:00 | Nothing |

All of them run the same script, `kubernetes/components/local-path-backup/backup.sh`, which an
app's `kustomization.yaml` adds under `components:`. It:

1. finds the SQLite databases (by name, then by their header), and copies each with
   `sqlite3 .backup`, which gives a consistent copy while the app keeps running (a plain copy
   of a database that is being written can be corrupt);
2. checks each copy with `PRAGMA integrity_check`, and fails the job if one is not `ok`;
3. copies all other files as they are, without the paths in `EXCLUDE`;
4. packs everything into one `tar.gz` (written under a temporary name, then renamed, mode
   `600`: the copies hold password hashes and API keys), and deletes copies older than 14 days.

The job runs as the app's user, on the volume's node (local-path's node affinity puts it
there; ReadWriteOnce allows two pods on the same node). The NFS share
`Catacombs/backups/k8s` allows `192.168.30.0/24` and squashes root; the folder belongs to
`larma` (3000:3000).

### Add an app to the backups

1. Copy `kubernetes/apps/media/jellyfin-backup-cronjob.yaml` into the app's folder, and change
   the name, `APP`, `EXCLUDE`, the PVC, the user (the one that owns the files) and the time.
2. Add the file and `components: [../../components/local-path-backup]` to the app's
   `kustomization.yaml`.
3. If the app does not run as 3000, the job cannot write to `Catacombs/backups/k8s`. Create
   `Catacombs/backups/k8s/<app>` on TrueNAS, owned by that user, first.
4. Add a row to the table above.

### Check that the app backups run

```sh
kubectl get cronjob,jobs -n media
kubectl logs -n media job/<job>      # files, each database "ok", and the copies on the NAS
kubectl create job -n media --from=cronjob/jellyfin-backup jellyfin-backup-manual   # run it now
```

### Restore an app's volume

Jellyfin as the example. The archive holds the volume's files as they were, with each
database as one consistent file.

1. Stop Flux from starting the app again, then stop the app:

   ```sh
   flux suspend kustomization apps
   kubectl scale -n media deployment/jellyfin --replicas=0
   ```

2. Find the volume's folder on its node:

   ```sh
   kubectl get pv "$(kubectl get pvc -n media jellyfin-config-pvc -o jsonpath='{.spec.volumeName}')" \
     -o jsonpath='{.spec.hostPath.path}{"\n"}'
   ```

3. On that node (lenovo2) as root: copy the archive from
   `Catacombs/backups/k8s/jellyfin/` (for example with `scp` from TrueNAS), move the current
   contents aside, and unpack:

   ```sh
   cd /opt/local-path-provisioner/<folder from step 2>
   mkdir /root/jellyfin-before-restore && mv ./* ./.[!.]* /root/jellyfin-before-restore/
   tar -xzf /root/jellyfin-<time>.tar.gz -C .
   chown -R 3000:3000 .
   ```

4. Start it again: `flux resume kustomization apps` (Flux sets the replicas back to 1).

For Audiobookshelf, the archive has `config/` and `metadata/`: unpack each into its own
volume's folder (two PVs, both on pi5).

The excluded folders are rebuilt by Jellyfin: `cache`, `log` and `data/transcodes` by
themselves, and the posters and backdrops in `data/metadata` by a library scan (Dashboard,
Libraries, Scan All Libraries; it takes hours). Images picked by hand are lost. The archive
includes `.restored`, so Jellyfin's restore guard lets it start.

## Laptops (restic)

restic's `rest-server` runs in Kubernetes at `https://restic.magelssen.io` (manifests in
`kubernetes/apps/restic/`). The repositories are in `Catacombs/backups/restic`, one per laptop
user. restic encrypts everything on the laptop before it is sent.

- **Append-only:** a laptop can add backups, but not delete or change old ones. Ransomware or a
  mistake on the laptop cannot destroy its history. The flip side: `restic forget` and
  `restic prune` fail from the laptop, so old snapshots are cleaned up on the server (planned:
  a CronJob, which needs each repository's password in SSM).
- **Private repositories:** each user logs in with its own name and can only reach the
  repository under `/<user>/`.
- Reachable on the home network only, so laptops back up when they are home.

Each laptop has two passwords. Keep both in the password manager:

| Password | Used for |
|---|---|
| Login | rest-server's login for that user. Only its hash is in SSM (`/homelab/restic/htpasswd`) |
| Repository password | Encrypts the laptop's repository. **Without it the backups cannot be read**, and nobody can recover it |

### Add a laptop

1. Pick a user name, for example `<user>-<hostname>`, and create the login hash (needs
   `apache2-utils`). It asks for the login password:

   ```sh
   htpasswd -nB <user>-<hostname>
   ```

2. Add the printed line to the SSM parameter `/homelab/restic/htpasswd`, one line per laptop.
   The Secret refreshes within an hour (to hurry it, annotate the ExternalSecret:
   `kubectl annotate externalsecret -n restic rest-server-htpasswd force-sync=$(date +%s) --overwrite`),
   and rest-server reloads the file by itself.
3. On the laptop, install restic (`sudo apt install restic`, or see the
   [install guide](https://restic.readthedocs.io/en/stable/020_installation.html)), and put the
   settings in a file only you can read, for example `~/.config/restic/env`:

   ```sh
   export RESTIC_REPOSITORY="rest:https://<user>-<hostname>:<login-password>@restic.magelssen.io/<user>-<hostname>/"
   export RESTIC_PASSWORD_FILE="$HOME/.config/restic/password"   # the repository password
   ```

4. Create the repository and take the first backup:

   ```sh
   . ~/.config/restic/env
   restic init
   restic backup ~ --exclude-caches --exclude ~/Downloads --exclude ~/.cache
   ```

5. Schedule it with a systemd user timer (or cron) that runs the same `restic backup` command,
   for example every hour. For a desktop app instead of the command line,
   [Backrest](https://github.com/garethgeorge/backrest) is a web UI for restic that can use the
   same repository and schedule the backups.

### Restore

```sh
. ~/.config/restic/env
restic snapshots
restic restore latest --target /tmp/restore          # or a snapshot ID instead of latest
restic restore latest --target /tmp/restore --include /home/<user>/Documents/file.txt
restic mount /mnt/restic                             # browse all snapshots as folders
```

A new or reinstalled laptop needs only the two passwords and the repository URL.

## Alerts when a backup stops

A backup that fails, or silently stops running, is reported
([ADR 0019](../decisions/0019-backup-alerts-from-prometheus-and-uptime-kuma.md)):

| Backup | Watched by | Alert | Goes to |
|---|---|---|---|
| Every CronJob named `*-backup` (etcd and the apps) | Prometheus | `KubeJobFailed`: a job failed | Gmail |
| Every CronJob named `*-backup` | Prometheus | `BackupJobMissed`: no successful run in 26 hours (also when the CronJob is suspended) | Gmail |
| TrueNAS config (cron job on TrueNAS) | Uptime Kuma push monitor | no push in 25 hours | Telegram |
| rest-server (`restic.magelssen.io`) | Uptime Kuma HTTP monitor, and the Kubernetes alerts | not reachable | Telegram |

A new app backup is covered by its name alone: call the CronJob `<app>-backup`. A CronJob that
is deleted is no longer watched; that only happens through Git, so it is on purpose. The rule
is `kubernetes/infrastructure/kube-prometheus-stack/backup-prometheusrule.yaml`.

`KubeJobFailed` keeps firing while the failed job exists (the CronJob keeps the last failed
one). After fixing the cause, delete it: `kubectl delete job -n <namespace> <job>`.

### Set up the Uptime Kuma monitors (once)

The monitors live in Uptime Kuma's database, not in Git. Both notify through a Telegram
notification in Uptime Kuma (Settings → Notifications), with the same bot token and chat id as
Alertmanager (in SSM, see [Alerting](alerting.md)).

**TrueNAS config backup** (a push monitor: Uptime Kuma waits for a ping, and alerts when none
comes in 25 hours):

1. In Uptime Kuma (`https://uptime-kuma.magelssen.io`), Add New Monitor:
   - Monitor Type: `Push`
   - Friendly Name: `TrueNAS config backup`
   - Heartbeat Interval: `90000` (seconds, 25 hours)
   - Retries: `0`
   - Notifications: Telegram
2. Uptime Kuma shows a push URL like
   `https://uptime-kuma.magelssen.io/api/push/AbC123xYz?status=up&msg=OK&ping=`. Take **only the
   token**, the part between `/api/push/` and `?` (`AbC123xYz` here). Save the monitor.
3. On TrueNAS, System → Advanced Settings → Cron Jobs, edit the config backup job. At the end of
   the command, after `-delete`, there is
   `&& curl -fsS -m 10 -o /dev/null 'http://192.168.20.10:3001/api/push/<token>?status=up&msg=OK'`
   (add it if it is missing). Put the token in place of `<token>`, and keep exactly one `?` in
   the URL. The address is the LXC's IP and port, not `uptime-kuma.magelssen.io`, which goes
   through the cluster: the ping must work when the cluster is down. Save.
4. Click **Run Now** on the cron job. The monitor turns green within seconds.

If it stays grey, test the ping in the TrueNAS shell (System → Shell). Cron errors are not shown
anywhere until TrueNAS email is set up (#132).

```sh
curl -v -m 10 'http://192.168.20.10:3001/api/push/<token>?status=up&msg=OK'
```

- `{"ok":true}`: the ping works, so the cron command is wrong. Check the end of it.
- `{"ok":false,"msg":"Monitor not found or not active."}`: wrong token, or the monitor is not
  saved or is paused.
- `Connection timed out` or `Failed to connect`: VLAN 10 cannot reach `192.168.20.10:3001`
  (a firewall rule in Omada).

**rest-server** (an HTTP monitor), Add New Monitor:

- Monitor Type: `HTTP(s)`
- Friendly Name: `rest-server`
- URL: `https://restic.magelssen.io/`
- Heartbeat Interval: `300`
- Advanced → Accepted Status Codes: only `401`. Every path needs a login, so 401 means it answers.
- Notifications: Telegram

It turns green right after saving.

### Test the alerts

- `BackupJobMissed`: in Grafana's Explore (or Prometheus), run the expression from the rule
  without `> 26 * 3600`. It lists every backup CronJob with the seconds since its last
  successful run, all below 93600 (26 hours) when all is well.
- The push monitor: disable the TrueNAS cron job, or change the token in the command to a
  wrong one, and wait 25 hours. Or lower the heartbeat interval to 60 seconds for a minute.

## Not backed up on purpose

- Proxmox VMs and LXCs (decided 2026-11-04). They are small and can be rebuilt.
- `DukesArchives` beyond the weekly snapshot, for now: 4 TiB does not fit twice on the pool.
  The media is wanted, so revisit it with offsite backups (phase 16).
- Grafana's volume (`grafana.db` on `local-path`): only what is made in the UI. Dashboards and
  data sources that matter go in Git as ConfigMaps, and the admin password is in a Secret
  made by the chart.
- Prometheus' volume: 30 days of metrics, which start again from empty after a loss.

## Not backed up yet

- **The Postgres databases** (`immich-db`, `nextcloud-db`, CloudNativePG on `local-path`): a file
  copy is not enough for Postgres. Immich dumps its own database into `AnorLondo/immich`
  (daily, 14 kept); Nextcloud's is below. They get an `<app>-backup` CronJob one by one, like Jellyfin
  ([App data on local-path](#app-data-on-local-path)).
- **Actual Budget** (`/data` on `local-path` on pi5): the server password and the budgets.
  Every device that has a budget open keeps a full copy and syncs it back, and a budget can
  be exported in the UI (Settings, Export data). A copy to the NAS comes with the other
  `local-path` data in phase 14.
- **Nextcloud's database** (`nextcloud-db`, on `local-path` on lenovo2): the file index,
  shares and app data. The user files are in `AnorLondo/nextcloud` and are snapshotted, but
  the database is outside ZFS. A `pg_dump` to the NAS comes in phase 14
  ([nextcloud.md](../services/nextcloud.md#backups-and-restore)).
