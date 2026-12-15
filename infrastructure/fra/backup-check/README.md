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
