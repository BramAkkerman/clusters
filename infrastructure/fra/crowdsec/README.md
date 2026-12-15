# CrowdSec (fra)

Steps 4-5 of the CrowdSec plan in the personal repo's `plans.md`.

**Status: step 4, observe only (since 2026-12-15).** Agents (DaemonSet)
read Traefik's JSON access logs (`ClientHost` is the real visitor address
thanks to PROXY protocol on the TCP LB, see `../traefik/release.yaml`).
The LAPI collects alerts and decisions. **Nothing blocks yet**: there's no
bouncer, so a decision is only a log entry. Plan: look at the alerts for
about a week, then step 5.

## Looking at it

```sh
c() { kubectl --context ak-fra-oidc -n crowdsec exec deploy/crowdsec-lapi -- cscli "$@"; }
c alerts list                 # what would have been banned, and why
c alerts inspect <id> -d      # the log lines behind an alert
c decisions list              # current (unenforced) bans
c metrics                     # per-source: lines read / parsed / unparsed
```

`metrics` on an agent (`kubectl -n crowdsec exec ds/crowdsec-agent -- cscli
metrics`, on the node where Traefik runs) shows whether Traefik's lines
parse; "unparsed" climbing means the log format and parser disagree.

False positive -> add the address to the allowlist in `release.yaml`
(`config.parsers.s02-enrich`) instead of deleting decisions by hand.

## Unban yourself (step 5 onwards)

Never through Traefik, so it works while you're blocked:

```sh
kubectl --context ak-fra-oidc -n crowdsec exec deploy/crowdsec-lapi -- cscli decisions delete --ip <your IP>
```

## Notes

- Allowlist: own node/pod networks, fra node egress `81.24.14.145`,
  `zitadel-vm` (`81.24.6.55`), home. RFC1918 is already allowlisted by
  `crowdsecurity/whitelists`.
- The LAPI registers with CrowdSec's Central API by default: it receives the
  community blocklist and shares its own alerts (attacker IP + scenario).
- LAPI data/config PVCs aren't backed up on purpose: alerts are disposable,
  and the CAPI registration and bouncer key can be recreated.
- Resource requests lowered from the chart default (500m CPU per pod).
