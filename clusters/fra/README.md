# fra (shoot `ak-cluster`)

The only app cluster since 2026-12-15. It replaced the ams cluster (shoot
`ak`, `clusters/emk` + `infrastructure/emk`, deleted 2026-12-15; still in
git history), see the fra plan in `~/personal/plans.md`. Region fra (Cyso/Fuga Frankfurt), 3 zones
(fra-a/b/c), s5.small workers, autoscaler max 5. Context `ak-fra-oidc`
(OIDC via Zitadel; ClusterRoleBinding `oidc-bram-admin` made by hand, like
on ams).

## Bootstrap (2026-12-09)

Not `flux bootstrap` (that pushes to GitHub itself):

1. `flux install --version=v2.9.3 --export > clusters/fra/flux-system/gotk-components.yaml`
   (identical to ams's) and `kubectl apply -f` it.
2. `flux create secret git flux-system --url=ssh://git@github.com/BramAkkerman/clusters -n flux-system`:
   its own ECDSA deploy key (not ams's), public half added on GitHub as a
   **read-only** deploy key "flux fra ak-cluster".
3. Push, then `kubectl apply -f clusters/fra/flux-system/gotk-sync.yaml`;
   from then on Flux manages itself from `clusters/fra`.

## What's here so far

`infrastructure.yaml`: Traefik, cert-manager (+ ClusterIssuer), CNPG
operator, k8up, External Secrets operator, from `infrastructure/fra/`
(copies of `infrastructure/emk/`). Traefik differs: two LBs (TCP
`81.24.13.30` with PROXY protocol on, UDP/WireGuard `81.24.14.127`), see
the comments in `infrastructure/fra/traefik/release.yaml`.

## OpenBao (step 5)

`infrastructure/fra/openbao` (copy of emk's, backup to its **own** restic
repo `k8up/openbao-fra`) and `infrastructure/fra/external-secrets-config`.
Prerequisite Secrets in `openbao`, copied from ams by pipe (identical by
hash; the seal key also matches `secrets/openbao.yaml`):
`openbao-unseal-key`, `k8up-repo-password`, `k8up-s3-credentials`.

Restore from ams (pod running, uninitialized):

1. Init with a throwaway recovery config and keep the root token inside
   the pod (nothing printed).
2. Stream the latest ams snapshot (`k8up/openbao`, `/openbao-openbao.snap`)
   with a temporary restic pod in `openbao` (uses the copied secrets)
   straight into `openbao-0:/tmp/openbao.snap`.
3. `bao operator raft snapshot restore -force` with the throwaway token.
   Afterwards the real recovery keys (`secrets/openbao.yaml`, rotated
   2026-12-09) and Zitadel OIDC login apply.
4. Check: unsealed, same KV paths as ams, ESO's ClusterSecretStore Ready.

**Done 2026-12-11** from ams snapshot `442872f6` (10:17 UTC, includes the
recovery keys rotated 2026-12-09): unsealed, ESO's ClusterSecretStore
Ready with fra's own service account, `shared/k8up-s3-credentials` read
through it identical to ams's, first backup to `k8up/openbao-fra`
succeeded (so the `k8up-snapshot` role works here too).

Until the apps have moved, **ams's OpenBao stays the original**: add or
change secrets there, and re-run the restore here before migrating apps
that need them.

Not yet: `backup-check` (would report every not-yet-migrated app), apps.

## Gitea (first app to move)

**Moved 2026-12-11** (Gitea down 11:21-11:40 UTC, longest part waiting for
the DNS change to publish). DB recovered to the last activity before the
stop (5 repos, 30 issues, 6 users); volume from snapshot `8a403c13`; all
SSH host keys identical; `git.meneerak.nl` -> `81.24.13.30`; ams's Flux
fetches `Ak/apps` from it. ams fallback: Flux Kustomization `apps`
**suspended** (resuming it would scale ams's Gitea back up), Gitea at 0,
CNPG hibernated, its k8up Schedule and ScheduledBackup deleted (so they
don't write stale copies into `k8up/gitea`). Delete ams's leftovers after
~1 week (2026-12-18). backup-check (ams) watches `gitea-pg-fra` via S3;
fra's k8up backup of the Gitea volume isn't watched until backup-check
moves to fra.

`clusters/fra/gitea.yaml` reuses `./apps/gitea` with fra-only patches:
CNPG recovers from ams's barman archive (`s3://k8up/gitea-pg`, server
`postgresql`) and archives to its own `s3://k8up/gitea-pg-fra`; Gitea
starts with `replicaCount: 0` until its volume is restored. The file is
only committed/pushed at cutover (recovery replays the WAL archive once,
when the Cluster is created).

Cutover (Gitea down ~15 min; ams's Flux can't fetch `Ak/apps` meanwhile,
running apps are unaffected):

1. ams: `flux suspend ks apps` (the gitea Kustomization), scale
   `gitea/gitea` to 0.
2. ams: one-off k8up `Backup` in `gitea` (final copy of
   gitea-shared-storage to `k8up/gitea`); `SELECT pg_switch_wal()` on
   `postgresql-1` and wait until that WAL is archived; then hibernate the
   CNPG cluster (`cnpg.io/hibernation=on`) so nothing writes after it.
3. Copy `gitea-tls` (with its cert-manager annotations) ams -> fra by pipe,
   so the certificate is valid before DNS moves.
4. Commit + push `clusters/fra/gitea.yaml`. Wait: CNPG recovery done
   (Cluster healthy), chart created the empty PVC.
5. fra: k8up `Restore` of the latest `k8up/gitea` snapshot into
   `gitea-shared-storage` (runAsUser 1000, like the backup).
6. Remove the `replicaCount: 0` patch, push. Gitea starts.
7. Test before DNS: `curl --resolve git.meneerak.nl:443:81.24.13.30`,
   `ssh -o HostKeyAlias=git.meneerak.nl git@81.24.13.30` (same host keys,
   they're on the restored volume), repo/issue counts vs ams.
8. DNS: `git.meneerak.nl` A record -> `81.24.13.30`. Check ams's and
   fra's Flux both fetch `Ak/apps` from it.
9. Keep ams's hibernated Gitea ~1 week as fallback (rollback = un-hibernate,
   scale up, DNS back). backup-check on ams reports Gitea as down from
   step 2 on: adjust it to the migration state.

## Apps from `Ak/apps` (`apps.yaml`)

fra pulls `Ak/apps` with its **own** read-only deploy key ("flux fra
ak-cluster"; Secret `flux-system/gitea-apps-auth`, made by hand with
`flux create secret git`), source in `gitea-apps-source.yaml`.

Moved 2026-12-11: **yopass** (stateless), **cividle**, **opencloud**,
**dawarich**, **freegamesbot**, **filestash**, **vaultwarden**, **wireguard**, **technitium**, and on
2026-12-15 **media** (Jellyfin, *arrs, qBittorrent), **jellyseerr**,
**uptime-kuma**, **homepage**: everything has moved. DNS: at the move these had no own A record, the wildcard
`*.meneerak.nl` pointed at fra (`81.24.13.30`). Since 2026-12-22 external-dns creates a record per
Ingress host and the wildcard is gone (`infrastructure/fra/external-dns/README.md`).

Procedure per stateful app (what worked):
1. ams: `flux suspend ks <app>`, scale Deployments to 0. CNPG: `select
   pg_switch_wal()`, wait until `pg_stat_archiver.last_archived_wal` has
   it, then annotate the Cluster `cnpg.io/hibernation=on`.
2. ams: one-off k8up `Backup` (same backend as the app's Schedule) per
   namespace, then delete its Schedule/ScheduledBackup on ams.
3. fra: namespace, TLS Secret (piped, with cert-manager annotations),
   PVCs with ams's spec/labels/annotations (Helm ones too, so the chart
   adopts them), a short busybox pod to bind them, then a k8up `Restore`
   per PVC (`runAsUser: 0` keeps ownership) with temporary copies of
   the repo password + S3 keys. Check size/file count/owners.
4. Add the Kustomization here; CNPG apps get the recovery patch (see
   dawarich: `bootstrap.recovery` from the ams archive, back up to
   `<app>-pg-fra`). Compare row counts with ams afterwards.
5. **Gotcha:** PVCs pre-created with `kubectl apply` make Flux fail with
   `spec is immutable` (field manager conflict). Fix: `kubectl patch pvc
   X --type=json -p '[{"op":"replace","path":"/metadata/managedFields","value":[{}]}]'`
   and reconcile (Flux then owns the fields). Doing this right after
   `kubectl create` of the PVCs (before Flux applies) avoids the error
   (worked for freegamesbot/filestash).
6. Remove the temporary restore Secrets/Restores on fra and ams.

ams leftovers: all gone on 2026-12-15. Volumes deleted, shoot deleted,
`clusters/emk` and `infrastructure/emk` removed from git, the one-off
`k8up/cividle`, `k8up/vaultwarden-migration` and
`k8up/media-downloads-migration` repos and ams's archives deleted from S3.

Vaultwarden specifics: its normal backup is a SQLite dump that needs the
app running, so for the move the app was stopped and the whole
`vaultwarden-data` volume backed up (annotation temporarily
`k8up.io/backup=true` on ams) to `k8up/vaultwarden-migration`. Verified on
fra before start: `pragma integrity_check` ok, same user/cipher/folder/org
counts and a matching checksum over all other files (RSA keys, config).
On a fresh cluster `vaultwarden-backup-staging` stays Pending (first
consumer is the 03:00 job) and Flux's health check waits on it: run
`kubectl create job --from=cronjob/vaultwarden-backup ...` once. backup-check runs in fra since 2026-12-15
(`infrastructure/fra/backup-check`), covering all of the above.

WireGuard: the web UI moved to `wg.meneerak.nl` (TCP LB; record by external-dns since 2026-12-22);
`vpn.meneerak.nl` has its own A record to the UDP LB `81.24.14.127` (external-dns since 2026-12-22), so
client configs (`Endpoint = vpn.meneerak.nl:51820`) didn't change.
wg-easy's DB was byte-identical after the restore (sha256). Technitium
follows wg-easy's node (podAffinity) and keeps ClusterIP `100.64.0.53`
(same service range as ams); VPN DNS goes tunnel -> CoreDNS sidecar ->
that ClusterIP, no node IPs involved. VPN traffic now exits via fra's
egress IP `81.24.14.145`.

Media (2026-12-15): qBittorrent stopped first, then waited for rclone's
`to upload 0` before stopping media-stack (pending uploads would be lost).
The disposable volumes (rclone cache, transcodes) were recreated empty;
`media-downloads` was carried over once, only because a download was in
progress (one-off backup to `k8up/media-downloads-migration`, annotations
flipped temporarily so it didn't land in `k8up/media`). qBittorrent was
held at 0 replicas by a temporary Kustomization patch until that restore
finished, so Jellyfin didn't wait for it; its torrent state lives on
`media-config` and Sonarr's queue picked the download up again.
