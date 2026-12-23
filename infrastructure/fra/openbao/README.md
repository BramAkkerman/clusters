# OpenBao

Secret store behind External Secrets Operator (`../external-secrets`,
`../external-secrets-config`). Apps keep using ordinary Kubernetes Secrets;
ESO creates them from `ExternalSecret` objects that name an OpenBao path
(`secret/<app>/<name>`), never a value.

Single node, Raft storage, static-key auto-unseal, k8up snapshot backups.
Chart `openbao` 0.30.x (OpenBao v2.7.3). Set up 2026-12.

## Keys - where they live

| What | In the cluster | Copies outside |
|---|---|---|
| Static seal key (32 bytes) | Secret `openbao/openbao-unseal-key` (created by hand) | Vaultwarden, `secrets/openbao.yaml` (sops) |
| Recovery keys (5 shares, 3 needed) | - | Vaultwarden, `secrets/openbao.yaml` |
| Root token | revoked 2026-12-08 (log in via Zitadel, see below) | - |
| Backup's restic password (`k8up/openbao-fra`, own password since 2026-12-15, before that shared with `k8up/gitea`) | Secret `openbao/k8up-repo-password` (by hand) | `secrets/openbao.yaml` (`k8up_repo_password`, since 2026-12-08) |

Without that restic password the OpenBao backup can't be read, and the
password otherwise lives only inside OpenBao itself: the sops copy breaks
that loop. The S3 keys for the bucket aren't copied: new ones can be made
in the Cyso dashboard. Zitadel's masterkey and DB passwords have a GitHub
copy too (`secrets/zitadel.yaml`, same as `personal/secrets/zitadel.yaml`).

`secrets/openbao.yaml` is encrypted with the same age key as
`personal/secrets/` (`.sops.yaml` at this repo's root). It's outside
any `clusters/<cluster>` path, so Flux never applies it. Read it with
`sops -d secrets/openbao.yaml`. **Not in Vaultwarden alone**: Vaultwarden
runs in this cluster, so after losing the cluster only a logged-in,
recently-synced device would still have it. The GitHub copy only needs
the age key.

Why a static seal: OpenBao has no OpenStack Barbican seal, and the cloud
KMS seals are plugins since 2.7.0. Shamir means a manual unseal after every
pod restart/node replacement. A static key is as safe as the Kubernetes
Secrets everything else already uses, and makes a stolen volume or
snapshot useless on its own.

With an auto-unseal seal, `operator init` gives **recovery keys**, not
unseal keys: they can't unseal anything. They authorize root-token
generation and seal changes.

## One-time setup (after the first deploy)

Before the first deploy, these Secrets must exist in `openbao` (all by hand):
- `openbao-unseal-key` (key `key`, the raw 32 bytes)
- `k8up-repo-password`, `k8up-s3-credentials` (copied from `gitea`)

Then, with the pod running but not Ready (uninitialized):

```sh
k() { kubectl --context ak-fra-oidc -n openbao "$@"; }
# init - output goes straight into secrets/openbao.yaml, never the terminal
k exec openbao-0 -- bao operator init -format=json > init.json   # then sops it, delete init.json
export BAO_TOKEN=<root token>   # inside the pod: k exec -it openbao-0 -- sh
bao secrets enable -path=secret -version=2 kv
bao auth enable kubernetes
bao write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc
bao policy write eso-read - <<'P'
path "secret/data/*"     { capabilities = ["read"] }
path "secret/metadata/*" { capabilities = ["read", "list"] }
P
bao write auth/kubernetes/role/eso bound_service_account_names=external-secrets \
  bound_service_account_namespaces=external-secrets policies=eso-read ttl=1h
bao policy write k8up-snapshot - <<'P'
path "sys/storage/raft/snapshot" { capabilities = ["read"] }
P
bao write auth/kubernetes/role/k8up-snapshot bound_service_account_names=openbao \
  bound_service_account_namespaces=openbao policies=k8up-snapshot ttl=5m
```

## Logging in (Zitadel)

OIDC auth method `oidc/`, role `admin` (policy `admin`: everything), set up
2026-12-08. Zitadel app "OpenBao" in the **Infrastructure** project: Web
app, auth method **Code** (confidential client with a secret - OpenBao
exchanges the code server-side, so not PKCE), Development Mode on for the
two `http://localhost` redirect URIs below. Project role `openbao-admin`
is granted to Bram.

Who can log in is enforced by OpenBao, not just Zitadel: the role has
`bound_claims` on `sub` = `384926891728961632` (Bram's Zitadel user ID,
the same one RBAC binds as `oidc:384926891728961632`). Zitadel puts project
roles in a nested map claim (`urn:zitadel:iam:org:project:roles`), which
OpenBao's `bound_claims` can't match, so the `openbao-admin` role isn't
what's checked. To add someone, add their `sub` to the role's
`bound_claims` list.

No public ingress. Two ways in:

- **VPN on**: `export BAO_ADDR=http://10.8.0.1:8200` (UI at
  `http://10.8.0.1:8200/ui`), through a proxy in the wg-easy pod (apps
  repo `wireguard/README.md`, "OpenBao over the VPN"). The UI's OIDC login
  needs `http://10.8.0.1:8200/ui/vault/auth/oidc/oidc/callback` in the
  Zitadel app's redirect URIs and the role's `allowed_redirect_uris`; the
  CLI's localhost callback works as is.
- **Port-forward**:

```sh
kubectl --context ak-fra-oidc -n openbao port-forward svc/openbao 8200:8200
# UI: http://localhost:8200/ui -> method OIDC, role "admin"
# CLI (brew install openbao):
export BAO_ADDR=http://localhost:8200
bao login -method=oidc role=admin   # opens a browser, callback on :8250
```

On Bram's Mac these are shortcuts: `bao-pf` (the port-forward), `bao-login`
(the login), and `BAO_ADDR` is exported in `~/.zshrc`.

The client secret lives only in OpenBao's own config
(`auth/oidc/config`). If it's rotated in Zitadel:
`bao write auth/oidc/config oidc_client_secret=...` (the other fields
stay).

### Root token

Revoked 2026-12-08, once Zitadel login worked. When a root token is
really needed **without a login** (OIDC broken, policy lockout), use 3 of
the 5 recovery keys. Since OpenBao 2.5.3 the unauthenticated endpoints for
this are off by default, and 2.6+'s replacement (`sys/generate-root-token`)
needs a token, so the plain `bao operator generate-root` CLI gets **403**,
and even its `-decode` asks the API first. Tested end to end on fra
2026-12-11 (recovery keys rotated 2026-12-09 work):

1. Temporarily allow the legacy endpoint: in the `openbao` HelmRelease's
   `listener "tcp"` block add `disable_unauthed_generate_root_endpoints = false`
   (or, if Flux/Git is what's broken: `flux suspend hr openbao`, edit
   ConfigMap `openbao/openbao-config` by hand), then `kubectl delete pod
   openbao-0` (auto-unseals).
2. Inside the pod (`BAO_ADDR=http://127.0.0.1:8200`, no `BAO_TOKEN`):
   ```sh
   bao write -format=json -f sys/generate-root/attempt          # -> nonce, otp
   bao write sys/generate-root/update key=<recovery key> nonce=<nonce>   # 3x
   ```
   The third answer has `encoded_token`.
3. Decode by hand (the CLI's `-decode` needs a login): base64-decode
   `encoded_token` (add `=` padding), XOR it bytewise with the OTP string;
   the result is the token. With `base64`, `xxd` and `awk` that's a
   one-liner in the pod (the 2026-12-11 test script is in the Claude
   session log of that day; don't keep it in Git).
4. Do the work, then `bao token revoke -self`, remove the listener line
   again, restart the pod, `flux resume hr openbao`. Check:
   `bao write -f sys/generate-root/attempt` without a token answers
   `405 unsupported operation` again.

Pipe the recovery keys from `secrets/openbao.yaml`
(`sops -d --extract '["openbao"]["recovery_keys_base64"][N]'`) straight
into the pod; never decrypt the whole file to the terminal.

## Mounts

- `secret/` (KV v2): everything the cluster uses, path
  `secret/<namespace>/<secret-name>`. ESO's `eso-read` policy can read all
  of it.
- `personal/` (KV v2, since 2026-12-08): credentials that are **not** for
  the cluster, e.g. `personal/claude-bot/gitea` (claude-bot's Gitea token,
  used from the Mac). Deliberately outside ESO's policy, so no
  `ExternalSecret` can pull it into a namespace.
- `secret/zitadel-vm/` (since 2026-12-09): originals of the hand-made
  Secrets on the Zitadel VM, which has no ESO. See `clusters/zitadel/README.md`.

## Adding a secret

```sh
bao kv put secret/media/rclone rclone.conf=@rclone.conf
```

For a value you have on the clipboard (a token), read it from stdin so it
lands neither on screen nor in the shell history:

```sh
pbpaste | bao kv put secret/<path> <key>=-
pbcopy < /dev/null
bao kv metadata get secret/<path>   # check: a new version, no value shown
```

Running `kv put` twice just makes a second version; harmless.

then an `ExternalSecret` next to the app (see
`../external-secrets-config/cluster-secret-store.yaml`).

## Backups

`backup-schedule.yaml`: hourly k8up backup to `k8up/openbao-fra` in the
shared fra bucket (ams wrote to `k8up/openbao`). k8up runs the `k8up.io/backupcommand` annotation (in
`release.yaml`) inside the pod. It logs in with the pod's own service
account (role `k8up-snapshot`), runs `bao operator raft snapshot save` and
stores the snapshot. The data PVC itself is excluded
(`k8up.io/backup: "false"`): live Raft files aren't a consistent copy.

Check: `kubectl -n openbao get snapshots.k8up.io`.

## Restore

A snapshot is encrypted with the seal: **restoring needs the same static
key**. On a fresh install:
1. Create `openbao-unseal-key` from `secrets/openbao.yaml` (same key and
   `current_key_id`), deploy, `bao operator init` the empty node (throwaway
   root token).
2. Get the snapshot: `restic -r s3:https://fra.fuga.cloud:8080/k8up/openbao-fra dump latest /openbao-openbao.snap > openbao.snap`
   (run `restic snapshots` first for the exact file name).
3. `kubectl cp` it into the pod and run
   `bao operator raft snapshot restore -force /tmp/openbao.snap` with the
   throwaway root token. Afterwards the old root token and recovery keys
   from `secrets/openbao.yaml` apply again.

## Updates

The chart's StatefulSet uses `updateStrategyType: OnDelete`: after a chart
or config change, delete `openbao-0` to pick it up (it auto-unseals).
