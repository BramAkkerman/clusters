# external-dns (fra)

**Status: steps 2-3 done (2026-12-22).** Manages 19 Ingress hosts plus
`vpn`; next: optionally drop the wildcard (step 4), later `policy: sync`. Was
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
- Stays by hand: the bare domain `meneerak.nl` (shares its name with the
  SPF TXT), `auth` (zitadel-vm, not in the cluster), MX/SPF/DKIM for mail.
  The wildcard `*.meneerak.nl` until step 4.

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
3. **Take over `vpn` and `git`** (2026-12-22: step 2 created 17 records;
   `meneerak.nl` and `git` were skipped, they had hand-made records).
   - `git`: delete the hand-made A record in the dashboard. No gap: the
     wildcard points at the same IP until external-dns recreates it
     (within a minute) from Gitea's Ingress.
   - `vpn` (the WireGuard endpoint): **don't delete it** (the wildcard
     would answer `81.24.13.30`, the TCP LB, for a minute, and a device
     resolving then caches the wrong IP for the 30-minute TTL). Instead add
     the ownership record by hand, so external-dns adopts the existing
     record: TXT `a-vpn.meneerak.nl`, value
     `heritage=external-dns,external-dns/owner=ak-cluster,external-dns/resource=service/traefik/traefik-traefik-udp`.
     The Service is annotated in `../traefik/release.yaml`.
   - The bare domain `meneerak.nl` stays by hand: the SPF TXT record shares
     its name, and external-dns' ownership TXT must never touch that. The
     IP is pinned, so there's little to gain.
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
