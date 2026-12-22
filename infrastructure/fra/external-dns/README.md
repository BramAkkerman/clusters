# external-dns (fra)

**Status: step 2 (2026-12-22): deployed next to the wildcard.** Was
prepared first, credential (step 1) created by hand.

Writes DNS records for `meneerak.nl` in Cyso Cloud DNS (OpenStack Designate,
nameservers `anycast-eu.dns.fuga.cloud` / `unicast-eu.dns.fuga.cloud`)
through the [inovex Designate webhook](https://github.com/inovex/external-dns-openstack-webhook)
(the old in-tree Designate provider was removed from external-dns). Public
DNS stays outside the cluster on purpose: a cluster outage or rebuild must
not take down `auth.meneerak.nl` (zitadel-vm), the mail records or the way
back in. Technitium stays the VPN resolver only.

## What it manages, and what not

- Every Ingress host gets an A record pointing at the address in the
  Ingress status (Traefik's TCP LB, `81.24.13.30`), plus an ownership TXT
  record (`a-<host>`, owner `ak-cluster`). It only ever changes records with
  its own ownership TXT, so hand-made records are left alone.
- `policy: upsert-only` at first: creates and updates, never deletes.
- `managedRecordTypes: [A, CNAME]`: never touches MX, TXT (SPF) or anything
  else for mail.
- Stays by hand: `auth` (zitadel-vm, not in the cluster), MX/SPF/DKIM for
  mail. The wildcard `*.meneerak.nl` until step 4.

Honest value: the Traefik LB IPs are pinned (`loadBalancerIP` +
`keep-floatingip` in `../traefik/release.yaml`), so a rebuild that keeps the
floating IPs doesn't need DNS changes anyway. What this adds: the records
follow the cluster if those IPs ever change (new project, IPs released),
DNS for the cluster lives in git, and the wildcard can go (step 4), so only
real hostnames resolve.

## Rollout

1. **Credential** (by hand, Cyso dashboard): an application credential in
   **ams2**, the region that holds the `meneerak.nl` zone, role `member`. If
   the dashboard offers access rules, limit it to the `dns` service. fra and
   ams2 have separate Keystones: a credential made in fra logs in fine but
   sees 0 zones (2026-12-22), and ams2's Keystone (`core.fuga.cloud`)
   doesn't know it. Then:

   ```sh
   bao kv put -mount=secret external-dns/openstack-ams app_credential_id=<id> app_credential_secret=-   # paste the secret, Ctrl-D
   ```

2. **Deploy, coexisting with the wildcard**: add a Kustomization
   `external-dns` to `clusters/fra/infrastructure.yaml` (`dependsOn:
   external-secrets-config`). It then creates explicit A records for the
   ~19 Ingress hosts, all pointing where the wildcard already points: no
   visible change. Check the log (`kubectl -n external-dns logs
   deploy/external-dns -c external-dns`) and a few hosts with
   `dig @anycast-eu.dns.fuga.cloud <host>`.
3. **Take over the bare domain and `vpn`**: annotate the Traefik Services in
   `../traefik/release.yaml`: `external-dns.alpha.kubernetes.io/hostname:
   meneerak.nl` on the TCP one, `vpn.meneerak.nl` on the UDP one. The
   hand-made records have no ownership TXT, so first delete each one in the
   dashboard; external-dns recreates it within a minute (gap of at most a
   minute; lower the TTL to 60 an hour before if that matters).
4. **Drop the wildcard** (optional): delete `*.meneerak.nl` in the
   dashboard. From then on only hosts with an Ingress resolve; a new app
   gets its record within a minute of its Ingress. Watch out: anything
   reached by a hostname without an Ingress (IngressRoutes, the git SSH
   port on `git.meneerak.nl` is fine since that host has an Ingress) stops
   resolving - check `kubectl get ingressroute -A` first.
5. After a few weeks without surprises: `policy: sync`, so removing an
   Ingress also removes its record.

## Debugging

`OS_DEBUG=1` on the webhook container logs every Designate API call
(may include tokens - only briefly, and don't paste the output anywhere).
