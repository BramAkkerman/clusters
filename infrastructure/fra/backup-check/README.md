# backup-check (fra)

Runs in **fra** since 2026-12-15 (moved from ams with the last apps; ams's
copy in `infrastructure/emk/backup-check` is no longer deployed).

Hourly CronJob (`:50`) that checks every backup in the cluster and reports
to Uptime Kuma's **Backups** push monitor. Added 2026-12-08 because backups
failed silently: k8up marks a Backup "Succeeded" even when restic couldn't
read files (the first media run skipped 29 of them).

What it checks (`cronjob.yaml`, script inline):

- **k8up**: every `Schedule` has a snapshot newer than 26h (2h for hourly
  ones: OpenBao), the latest finished `Backup` succeeded, and its pod log has
  no unreadable files besides the expected ones (`lost+found`, wg-easy's
  `wg0.conf`, see `../k8up/README.md`).
- **CNPG Postgres** (Gitea, Dawarich): `ContinuousArchiving` is True and the
  last completed base backup is newer than 26h.
- **CNPG clusters on other machines** (`S3_PG`, now Zitadel on
  zitadel-vm): read straight from the bucket (stdlib SigV4, no extra
  image): the newest `DONE` base backup must be newer than 26h and the
  newest archived WAL file newer than 6h.
- **SQLite dump CronJobs** listed in `DUMP_CRONJOBS`: last success newer than
  26h and the last scheduled run didn't fail. **Add new dump CronJobs to
  that list.**

New Schedules and CronJobs get 26h of grace before "never ran" counts.

Result: `status=up` with "OK: N checks", or `status=down` with the reasons
in the message (shown in Kuma and in its notification). Kuma only notifies
on a change. If this job itself stops (crash, RBAC, image pull), no push
arrives and the monitor goes down after its heartbeat interval. The full
report is in the job's log:

    kubectl -n backup-check create job --from=cronjob/backup-check check-manual
    kubectl -n backup-check logs job/check-manual

## Setup

1. In Uptime Kuma: new monitor, type **Push**, name "Backups", heartbeat
   interval 7200 s (two missed hourly runs), retries 0, with your
   notification channel. Copy the push token from its URL.
2. Store the internal URL (the public one is behind oauth2-proxy):

       bao kv put -mount=secret backup-check/uptime-kuma push-url=http://uptime-kuma.uptime-kuma.svc.cluster.local:3001/api/push/<token>

3. Push; Flux applies this folder (`backup-check` Kustomization, waits for
   the ExternalSecret).

RBAC is a read-only ClusterRole on k8up/CNPG objects, CronJobs, pods and
pod logs.

## Second copy in ams (`replica-cronjob.yaml`, since 2026-12-15)

Nightly (08:00) `rclone sync` of the whole `k8up` bucket (fra,
`fra.fuga.cloud:8080`) to bucket `k8up-backup` in ams
(`core.fuga.cloud:8080`):

- `k8up-backup/current/` mirrors `k8up` (same layout: `current/<app>` is
  each restic repo, `current/<app>-pg*/` each barman archive).
- `k8up-backup/deleted/<date>/` holds what that night's sync would have
  deleted or overwritten in `current/`, kept 30 days (purged by directory
  date; moved objects keep their old mtime, so `--min-age` would purge them
  at once). Protects against an emptied/damaged source propagating.
- Key: OpenBao `secret/backup-replica/ams-s3` (`access-key-id`,
  `secret-access-key`), an **ams-region** key used only for this. Fuga S3
  keys are per region, so the fra key can't reach this bucket and vice
  versa.
- Watched like the dump jobs: `backup-check/k8up-replica` is in
  `DUMP_CRONJOBS` (last success < 26h, last run not failed).

**Restore from the ams copy** (fra S3 down): same procedures as in
`infrastructure/emk/k8up/README.md`, with endpoint
`https://core.fuga.cloud:8080`, the ams key above, and bucket
`k8up-backup/current/<app>` (k8up: `bucket: k8up-backup/current/<app>`;
CNPG: `destinationPath: s3://k8up-backup/current/<app>-pg`). Restic repo
passwords are unchanged (in OpenBao). If OpenBao itself is what's lost:
its raft snapshots are in `current/openbao-fra` (restic; that repo's
password, the seal key and recovery keys are in `secrets/openbao.yaml`,
sops), restore steps in `infrastructure/emk/openbao/README.md`.
