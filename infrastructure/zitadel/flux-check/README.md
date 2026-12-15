# flux-check (zitadel-vm)

Every 15 minutes a CronJob checks this VM and pushes the result to Uptime
Kuma's push monitor **"Zitadel VM"** on the fra cluster:

- every Flux object (Kustomizations, HelmReleases, sources) is Ready and
  not suspended. Not Ready only counts after 30 minutes in that state:
  during a normal update objects are briefly Unknown or "dependency not
  ready" (seen on the first run, 2026-12-15);
- Zitadel's Deployment has all replicas available;
- the CNPG cluster `zitadel/postgresql` is "Cluster in healthy state".

`status=up` with "OK: ...", or `status=down` with the reasons. The monitor's
heartbeat interval is 3600 s, so Kuma also alerts when pushes stop: VM down,
k3s broken, or this CronJob failing. Why it exists: on 2026-09-22 Flux's
GitHub token expired and nobody noticed until 2026-12-08.

Run by hand: `kubectl --context zitadel-vm -n flux-check create job --from=cronjob/flux-check manual`
and read its log.

## How the push gets in

`status.meneerak.nl` is behind oauth2-proxy, so the apps repo has a separate
route for `/api/push/` (`uptime-kuma/push-ingress.yaml`): no login, but
only open to this VM's address `81.24.6.55` (Traefik `ipAllowList`, which
works because fra's LB sends PROXY protocol). **If the VM's public IP
changes, update that allowlist**, or every push gets a 403 and Kuma
reports the VM as silent.

## Hand-made Secret

`flux-check/uptime-kuma-push`, key `push-url` =
`https://status.meneerak.nl/api/push/<token>`. The original is in OpenBao
`secret/zitadel-vm/uptime-kuma` (key `push-url`). Copy (needs `bao-pf` +
`bao-login`), nothing is printed:

```sh
export BAO_ADDR=http://localhost:8200
bao kv get -mount=secret -field=push-url zitadel-vm/uptime-kuma \
  | kubectl --context zitadel-vm -n flux-check create secret generic uptime-kuma-push \
      --from-file=push-url=/dev/stdin --dry-run=client -o yaml \
  | kubectl --context zitadel-vm apply -f -
```
