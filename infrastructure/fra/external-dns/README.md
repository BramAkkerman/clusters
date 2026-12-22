# external-dns (fra)

**Status: steps 1-4 done (2026-12-22), step 5 (`policy: sync`) left open
on purpose.** Records for every Ingress host plus `vpn`; no wildcard any
more, so **a hostname without an Ingress (or a hostname annotation on a
Service) doesn't resolve**.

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
- The zone lives in **ams2** (Keystone `core.fuga.cloud`), the credential is
  OpenBao `external-dns/openstack-ams`. A credential made in fra logs in
  but sees 0 zones.

Why, given the Traefik LB IPs are pinned (`loadBalancerIP` +
`keep-floatingip` in `../traefik/release.yaml`): the records follow the
cluster if those IPs ever change (new project, IPs released), DNS for the
cluster lives in git, and without the wildcard only real hostnames resolve.

## Adding a hostname

An Ingress (or Service annotation
`external-dns.kubernetes.io/hostname`) is enough: the record appears
within a minute (`interval: 1m`). An IngressRoute on its own gets **no**
record. Taking over an existing hand-made record without a gap: add its
ownership TXT `a-<host>` = `heritage=external-dns,external-dns/owner=ak-cluster,external-dns/resource=<kind>/<namespace>/<name>`
by hand (that's how `vpn` was adopted).

**Annotation prefix is `external-dns.kubernetes.io/`**, not the older
`external-dns.alpha.kubernetes.io/`: since v0.22 the `alpha` form is
silently ignored (no `--enable-legacy-annotation-prefix` here). Found
2026-12-22: Traefik's `vpn` hostname and cividle's opt-out used it, so
`vpn` wasn't really managed (it only survived because of upsert-only; under
`policy: sync` it would have been deleted).

**Keeping an Ingress out of DNS**: annotation
`external-dns.kubernetes.io/controller: none` (any value other than
`dns-controller`). With upsert-only, delete its existing A and `a-<host>`
TXT by hand afterwards.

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
4. **Drop the wildcard**: done 2026-12-22, `*.meneerak.nl` deleted by hand.
   Checked right after: every hostname in the `apps`/`clusters` repos and
   all 17 Uptime Kuma monitor hostnames still resolve. The Gitea SSH
   (`IngressRouteTCP`, on `git`) and WireGuard (`IngressRouteUDP`, on `vpn`)
   routes ride on hosts that have records.
5. **Open on purpose**: after a few weeks without surprises, `policy: sync`,
   so removing an Ingress also removes its record. Until then a removed
   app's record stays; delete it (and its `a-<host>` TXT) by hand.

## Debugging

`OS_DEBUG=1` on the webhook container logs every Designate API call
(may include tokens - only briefly, and don't paste the output anywhere).
