# k8up (backups)

[k8up](https://k8up.io) runs restic backups from per-namespace `Schedule`
resources. This folder only installs the operator (`release.yaml`, chart
4.10.x, namespace `k8up-system`); each app owns its own `Schedule`, next to
its manifests. Everything with state is covered since 2026-12-08.

## Where everything goes

One S3 bucket, `k8up`, on Cyso Cloud/Fuga fra (`https://fra.fuga.cloud:8080`),
with one prefix (= one restic repository) per app.

- `k8up-s3-credentials`: the bucket's access key, stored once in OpenBao at
  `secret/shared/k8up-s3-credentials` and synced into every namespace that
  backs up (keys `access-key-id`, `secret-access-key`).
- `k8up-repo-password`: each app's own restic password, OpenBao
  `secret/<namespace>/k8up-repo-password` (key `password`). New app:
  `openssl rand -base64 32 | tr -d '\n' | bao kv put -mount=secret <ns>/k8up-repo-password password=-`
  before pushing the ExternalSecret (Flux waits on it).

| App | Prefix | What | Pattern | Details |
|---|---|---|---|---|
| OpenBao | `k8up/openbao-fra` | raft snapshot, hourly | backup command | clusters `infrastructure/fra/openbao/README.md` |
| Gitea (**fra** since 2026-12-11) | `k8up/gitea`, `k8up/gitea-pg-fra` | shared storage PVC; Postgres | plain + CNPG barman | clusters `apps/gitea/` + fra patches in `clusters/fra/gitea.yaml` |
| Dawarich (**fra** since 2026-12-11) | `k8up/dawarich`, `k8up/dawarich-pg-fra` | PVCs; Postgres | plain + CNPG barman | apps `dawarich/README.md` + fra patch in `clusters/fra/apps.yaml` |
| OpenCloud (**fra** since 2026-12-11) | `k8up/opencloud` | files + LDAP | plain | apps `opencloud/README.md` |
| Vaultwarden (**fra** since 2026-12-11) | `k8up/vaultwarden` | vault | SQLite dump (staging PVC) | apps `vaultwarden/README.md` |
| media (**fra** since 2026-12-15) | `k8up/media` | *arr config (and Jellyfin until 2026-12-21) | SQLite dump | apps `media/README.md` |
| jellyfin (since 2026-12-21) | `k8up/jellyfin` | Jellyfin config | SQLite dump | apps `jellyfin/README.md` |
| Uptime Kuma (**fra** since 2026-12-15) | `k8up/uptime-kuma` | monitors, history | SQLite dump | apps `uptime-kuma/README.md` |
| Jellyseerr (**fra** since 2026-12-15) | `k8up/jellyseerr` | requests, settings | SQLite dump | apps `jellyseerr/README.md` |
| wg-easy (**fra** since 2026-12-11) | `k8up/wireguard` | VPN server + client keys | SQLite dump | apps `wireguard/README.md` |
| freegamesbot (**fra** since 2026-12-11) | `k8up/freegamesbot` | bot DB, config | SQLite dump | apps `freegamesbot/README.md` |
| Technitium (**fra** since 2026-12-11) | `k8up/technitium` | DNS config, stats | plain | apps `technitium/README.md` |
| Filestash (**fra** since 2026-12-11) | `k8up/filestash` | config, shares | plain | apps `filestash/README.md` |
| Zitadel (zitadel-vm) | `k8up/zitadel-pg` | Postgres: users, every OIDC app | CNPG barman | below |

No backup on purpose: cividle (saves are in Steam Cloud, the rest is
re-downloadable Steam/Flatpak), homepage and yopass (stateless), and media's
downloads, rclone cache and transcodes volumes (disposable).

The one-off move copies `k8up/cividle`, `k8up/vaultwarden-migration` and
`k8up/media-downloads-migration` (used only to carry volumes to fra,
2026-12-11/15) were deleted on 2026-12-15, in fra and in the ams copy
(`k8up-backup/current/`). Same day, with the ams shoot being deleted:
ams's own archives `k8up/gitea-pg`, `k8up/dawarich-pg` and `k8up/openbao`.

## Zitadel (zitadel-vm)

Zitadel's Postgres runs on the separate `zitadel-vm` k3s box, not this
cluster: no k8up, no ESO there. Since 2026-12-08 its CNPG `Cluster`
(`apps/zitadel/postgresql-cluster.yaml`) archives WAL continuously and
takes a nightly base backup (`apps/zitadel/scheduledbackup.yaml`, 01:30
UTC) to `s3://k8up/zitadel-pg`, retention 30 days (point-in-time restore).
Before that the database lived only on the VM's local disk.

The S3 credentials Secret is hand-made on the VM, copied from this
cluster without printing it:

    kubectl --context ak-fra-oidc -n gitea get secret k8up-s3-credentials -o json \
      | jq '{apiVersion:"v1",kind:"Secret",type:"Opaque",metadata:{name:"k8up-s3-credentials",namespace:"zitadel"},data:.data}' \
      | kubectl --context zitadel-vm apply -f -

`../backup-check/` checks it from here by reading the bucket (newest base
backup and WAL file). Restore = a new CNPG `Cluster` with
`bootstrap.recovery` from that object store (optionally a
`recoveryTarget` time), plus the masterkey from sops
(`secrets/zitadel.yaml`, in this repo and in the personal repo): without
the masterkey the database's encrypted secrets are unreadable.

**Restore test (2026-12-08, passed).** A throwaway CNPG `Cluster`
`restore-test` in the `zitadel` namespace with `bootstrap.recovery` from an
`externalClusters` entry (`barmanObjectStore`, `destinationPath:
s3://k8up/zitadel-pg`, `serverName: postgresql`, the same S3 Secret) and
**no** `backup:` section of its own (so it can't write into the live
backup path). Healthy about a minute later (3 GB). Compared with the live
database: identical event count (1992) and aggregates (511) up to the
newest restored event, identical size, and identical rows in the main
projections (18 apps, 6 projects, 5 project roles, 4 users, 3 user
grants, 1 org). Then `kubectl delete cluster restore-test` (CNPG removes
its PVC). The masterkey wasn't re-tested by starting a second Zitadel
(the VM's memory is ~75% used): the sops copy is hash-identical to the key
the live Zitadel runs with on this same data.

**Database size (2026-12-09).** 99% of the 3 GB was `auth.auth_requests`:
1.47M login requests that never completed, created by Uptime Kuma
monitors following oauth2-proxy's redirect into Zitadel every 60 s
(Zitadel v2.67 never deletes them). The monitors now use ungated health
paths or internal URLs (apps `uptime-kuma/README.md`), and the rows were
removed with
`DELETE FROM auth.auth_requests WHERE coalesce(request->>'UserID','') = '' AND creation_date < now() - interval '1 hour'`
plus `VACUUM FULL auth.auth_requests` (100 s table lock: it reads the
whole old table). Database 2985 MB -> 18 MB; the 97 completed logins were
kept. Followed by a manual base backup so a restore doesn't replay the
3 GB WAL burst. If the table grows again, look for a new monitor going
through a gate before anything else.


- **Plain**: k8up backs up the PVC's files as they are. Fine for config
  files that are rarely written.
- **SQLite dump**: a copy of a live SQLite file (+ WAL) isn't a safe restore
  point. A `db-dump` CronJob (03:30 Amsterdam) uses SQLite's online backup
  API (python's `sqlite3`, `python:3.15.2-alpine`, since the app images have
  no sqlite3 CLI) to write `db-dumps/` on the same volume, runs
  `PRAGMA integrity_check` on the copy, and runs as the files' owner so it
  never leaves root-owned `-wal`/`-shm` files behind. It needs `podAffinity`
  to the app pod (RWO volume), and an init container that creates
  `db-dumps/` as root when the volume root is root-owned. k8up runs an hour
  or more later. Restore from `db-dumps/`, not the live `.db`. Template:
  `apps/media/backup.yaml`.
- **Backup command**: a `k8up.io/backupcommand` pod annotation makes k8up
  exec a command in the running pod and store its stdout as one file
  (`/<namespace>-<container><file-extension>` in the snapshot). k8up splits
  the command itself and execs it directly (no shell): wrap in `sh -c` for
  pipes or variables. Used by OpenBao.
- **Postgres** (Gitea, Dawarich): CNPG's own `barmanObjectStore`, not k8up;
  a file copy of a live Postgres data dir isn't a valid restore point.

## Gotchas

- **Every PVC in a namespace with a Schedule is backed up unless annotated
  otherwise**, RWO included (`BACKUP_SKIP_WITHOUT_ANNOTATION=false`; some
  k8up docs say only RWX). Give every PVC an explicit
  `k8up.io/backup: "true"`/`"false"` in its git manifest (Flux strips
  live-only annotations). Found when a test backup swept up Vaultwarden's
  live SQLite PVC. The Postgres PVCs get `"false"` through the CNPG
  `Cluster`'s `spec.inheritedMetadata` (since 2026-12-15; before that it
  was set by hand on ams and got lost in the move to fra, which backup-check
  caught as unreadable `pgdata` files).
- **The backup pod runs as k8up's non-root user by default.** Files that are
  0600/0770 for the app's user fail with "error occurred during backup", and
  the Backup still reports Succeeded. Set `backup.podSecurityContext.runAsUser`
  to the app's uid (OpenCloud, Filestash, media use 1000). Check the first
  run's log for errors.
- **Expected errors**: `lost+found` (root-only) on every volume; wg-easy's
  `wg0.conf` (root 0600, rebuilt from its DB on start); Radarr/Sonarr
  `logs.db-shm`/`-wal`, which SQLite deletes when the log DB closes, sometimes
  between restic's scan and read (first seen 2026-12-23; only log data).
- RWO volumes: k8up places the backup pod on the node the volume is
  attached to by itself; only the hand-made CronJobs need `podAffinity`.
- The "prometheus send failed" error in every backup log is k8up trying to
  push metrics to a pushgateway that doesn't exist. Harmless.

## Alerting

`../backup-check/` checks every backup hourly (snapshot age, failed
Backups, unreadable files, CNPG, dump CronJobs) and reports to Uptime
Kuma's "Backups" push monitor. A new dump CronJob must be added to its
`DUMP_CRONJOBS` list; new Schedules are picked up automatically.

## Running and restoring

Snapshots: `kubectl -n <ns> get snapshots`. One-off backup: a `Backup`
resource with `spec.backend` (and `podSecurityContext`) copied from the
Schedule.

Restore with a k8up `Restore` in the app's namespace:
`spec.snapshot: <id>`, `restoreMethod.folder.claimName: <pvc>`,
`podSecurityContext.runAsUser: 0` (fresh volumes are root-owned),
`backend` copied from the Schedule. Files land at the volume root. For the
live PVC: suspend the app's Flux Kustomization and scale it to 0 first;
for SQLite apps, then copy `db-dumps/<db>` over the database and delete its
`-wal`/`-shm`. Single files: `restic dump latest <path>` with the repo
`s3:https://fra.fuga.cloud:8080/k8up/<prefix>` and the password from
OpenBao.

Restore tests passed: OpenBao (raft snapshot into a throwaway namespace) and
Uptime Kuma (2026-12-08, SQLite-dump pattern end to end: apps
`uptime-kuma/README.md`, "Restore test"). Worth repeating for another app
now and then.
