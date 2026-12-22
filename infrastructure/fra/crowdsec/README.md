# CrowdSec (fra)

Steps 4-5 of the CrowdSec plan in the personal repo's `plans.md`.

**Status: step 5, bouncer (2026-12-21).** Agents (DaemonSet) read
Traefik's JSON access logs (`ClientHost` is the real visitor address thanks
to PROXY protocol on the TCP LB, see `../traefik/release.yaml`). The LAPI
collects alerts and decisions. Traefik enforces them with the
[crowdsec-bouncer plugin](https://github.com/maxlerebourg/crowdsec-bouncer-traefik-plugin)
as middleware `traefik-crowdsec@kubernetescrd` (`bouncer.yaml`), on the
websecure entrypoint: a banned IP gets 403 on every HTTPS route. Git SSH
(TCP) and WireGuard (UDP) aren't covered.

Fail-open on purpose: `stream` mode caches the ban list in Traefik (synced
every 60s), `updateMaxFailure: -1` keeps serving when the LAPI is down, and
`streamStartupBlock: false` doesn't hold Traefik's startup on CrowdSec. The
bouncer key (OpenBao `crowdsec/bouncer-traefik`) is `optional` in both
pods.

Observe-only review (2026-12-15 to 12-21): 963 alerts, all scanners except
Jellyseerr use from work (Cyso IPs) tripping `http-crawl-non_statics`; fixed
with the `own-apps-success` whitelist in `release.yaml`.

2026-12-22: the work IP (`93.94.224.189`, Cyso's egress towards Fuga; not
the address websites outside Cyso see) was banned for 4h, so every site
returned 403. Cause: Dawarich's map page loads dozens of extensionless JS
modules (304s), which together with Homepage and wg-easy polling passed
`http-crawl-non_statics` (40 GETs per IP over all hosts). The bouncer's
403s then also triggered `http-probing`. `own-apps-success` now covers
successful GET/HEAD on all `meneerak.nl` hosts; 4xx and POSTs still count.

## Looking at it

```sh
c() { kubectl --context ak-fra-oidc -n crowdsec exec deploy/crowdsec-crowdsec-lapi -- cscli "$@"; }
c alerts list                 # what would have been banned, and why
c alerts inspect <id> -d      # the log lines behind an alert
c decisions list              # current (unenforced) bans
c metrics                     # per-source: lines read / parsed / unparsed
```

`metrics` on an agent (`kubectl -n crowdsec exec ds/crowdsec-crowdsec-agent -- cscli
metrics`, on the node where Traefik runs) shows whether Traefik's lines
parse; "unparsed" climbing means the log format and parser disagree.

False positive -> add the address to the allowlist in `release.yaml`
(`config.parsers.s02-enrich`) and to `clientTrustedIPs` in `bouncer.yaml`,
or a narrow expression like `own-apps-success`, instead of deleting
decisions by hand. `c bouncers list` shows whether Traefik checks in.

## Unban yourself

Never through Traefik, so it works while you're blocked:

```sh
kubectl --context ak-fra-oidc -n crowdsec exec deploy/crowdsec-crowdsec-lapi -- cscli decisions delete --ip <your IP>
```

## Notes

- Allowlist: own node/pod networks, fra node egress `81.24.14.145`,
  `zitadel-vm` (`81.24.6.55`), home. RFC1918 is already allowlisted by
  `crowdsecurity/whitelists`.
- The LAPI registers with CrowdSec's Central API by default: it receives the
  community blocklist and shares its own alerts (attacker IP + scenario).
- LAPI data/config PVCs aren't backed up on purpose: alerts are disposable,
  and the CAPI registration can be recreated (the bouncer key comes from
  OpenBao).
- Resource requests lowered from the chart default (500m CPU per pod).
