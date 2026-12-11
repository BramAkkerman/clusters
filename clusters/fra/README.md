# fra (shoot `ak-cluster`)

Migration target for the ams cluster (`clusters/emk`), see the fra plan in
`~/personal/plans.md`. Region fra (Cyso/Fuga Frankfurt), 3 zones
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
