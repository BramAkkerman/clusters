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

Not yet (step 5): OpenBao (restore from ams's snapshot first, and keep its
backup out of the `k8up/openbao` restic repo while ams's still writes
there), `external-secrets-config`, `backup-check`, apps.
