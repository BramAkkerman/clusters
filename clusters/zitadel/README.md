# zitadel-vm

Single-node k3s VM (`owntracks`, public IP `81.24.6.55`, kube context
`zitadel-vm`) running Zitadel at `auth.meneerak.nl`. Its Flux reads this
repo over HTTPS from GitHub.

## Hand-made Secrets

The VM can't reach OpenBao (it only lives inside the ak cluster) and has
no External Secrets, so three Secrets are copies made by hand. OpenBao is
the original for both; re-run the copy after a rotation. Both copies pipe
the value straight from source to the VM: nothing is printed.

| Secret on the VM | Original | Used by |
|---|---|---|
| `flux-system/flux-system` (`username` + `password`) | OpenBao `secret/zitadel-vm/github`, key `flux-token` | Flux, to fetch this repo from GitHub |
| `zitadel/k8up-s3-credentials` | ak cluster `gitea/k8up-s3-credentials` (ESO, from OpenBao `secret/shared/k8up-s3-credentials`) | CNPG's WAL archive and base backups to `s3://k8up/zitadel-pg` |
| `flux-check/uptime-kuma-push` (`push-url`) | OpenBao `secret/zitadel-vm/uptime-kuma` | the flux-check CronJob's push to Uptime Kuma |

### GitHub token for Flux

A fine-grained PAT for `BramAkkerman/clusters` only, permission
**Contents: Read-only**, **with an expiry date** (the one before 2026-12-09
had none, and an earlier one expired unnoticed from 2026-09-22 until
2026-12-08: the VM silently stopped syncing). Set a reminder a few weeks
before it expires.

Rotation:

1. Create the new PAT on GitHub (copy it).
2. Store it in OpenBao, from your own terminal:

   ```sh
   bao-pf          # separate terminal: port-forward to OpenBao
   bao-login       # OIDC login; BAO_ADDR is set in ~/.zshrc
   pbpaste | bao kv put secret/zitadel-vm/github flux-token=-
   pbcopy < /dev/null
   ```

3. Copy it to the VM (needs the `bao-pf` port-forward and a `bao-login`
   token), keeping the old one as `flux-system-previous` for a rollback:

   ```sh
   export BAO_ADDR=http://localhost:8200
   k(){ kubectl --context zitadel-vm -n flux-system "$@"; }
   k get secret flux-system -o json \
     | jq '{apiVersion:"v1",kind:"Secret",type:.type,metadata:{name:"flux-system-previous",namespace:"flux-system"},data:.data}' \
     | k apply -f -
   bao kv get -field=flux-token secret/zitadel-vm/github \
     | jq -Rr '@base64' | jq -R '{data:{password:.}}' \
     | k patch secret flux-system --type merge --patch-file /dev/stdin
   k annotate gitrepository flux-system reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite
   ```

4. Check that `flux --context zitadel-vm get sources git` stays Ready with
   a fresh "stored artifact" time. Then delete the old PAT on GitHub and
   `k delete secret flux-system-previous`.

Rollback (new token broken): copy `flux-system-previous`'s `password` back
the same way, from `k get secret flux-system-previous -o json`.

### S3 credentials for the Zitadel backups

See `infrastructure/fra/k8up/README.md`, section Zitadel, for the copy
command.

## Alerting

Since 2026-12-15: `infrastructure/zitadel/flux-check/` (README there)
checks Flux, Zitadel and Postgres every 15 minutes and pushes to Uptime
Kuma's "Zitadel VM" monitor, which also alerts when pushes stop. Manual
check: `flux --context zitadel-vm get all -A --status-selector ready=false`.
