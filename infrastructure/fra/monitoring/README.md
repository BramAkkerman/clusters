# Monitoring (fra): Prometheus, Grafana, Loki

Metrics, logs and alert mails for the fra cluster, next to Uptime Kuma
(which stays the up/down and backup check, `apps` repo `uptime-kuma/`).
Plan: personal repo `plans.md`, "Monitoring / observability".

| Part | Release | What |
|---|---|---|
| Prometheus, Alertmanager, Grafana, kube-state-metrics, node-exporter, operator | `kube-prometheus-stack.yaml` | metrics 15 days (max 8 GB of a 10Gi volume), scraped every 60s; the chart's alert rules and dashboards |
| Loki | `loki.yaml` | logs 14 days, single binary, 10Gi volume (filesystem, no object store) |
| Alloy | `alloy.yaml` | sends all pod logs and Kubernetes events to Loki (one pod, reads via the API) |

Grafana: **https://grafana.meneerak.nl**, login through Zitadel with the
`ops` role only (same role as ops.meneerak.nl). Loki is a Grafana data
source: Explore -> Loki, e.g. `{namespace="media"} |= "error"` or
`{job="kubernetes-events"} |= "OOMKilling"`.

## Sizing: one node

Memory **requests** (what the scheduler and the autoscaler count, not what
Homepage shows as free) were 66-71% per node before this; the apps leave
roughly 1.8-2.2 GiB unrequested per node. The central pods together request
about 1.3 GiB:

| Pod | Request | Limit |
|---|---|---|
| Prometheus (+ config reloader) | 512Mi | 1536Mi |
| Loki | 256Mi | 768Mi |
| Grafana + 2 sidecars (CPU 200m) | 160Mi + 2x48Mi | 384Mi |
| Alloy | 128Mi | 384Mi |
| operator, kube-state-metrics | 64Mi each | 192Mi |
| Alertmanager | 48Mi | 128Mi |
| node-exporter (DaemonSet, every node) | 32Mi | 64Mi |

All central pods carry `meneerak.nl/stack: observability` and *prefer* a
node where pods with that label already run, so they gather on one node.
Preferred, not required: if that node is full they go elsewhere rather than
stay Pending. **Required: never the `worker-media` node** (node affinity on
`worker.gardener.cloud/pool`). The first install landed there, and Grafana
went 503 within the hour: active downloads keep that node's 2 vCPUs busy
with kernel work (VPN encryption) plus hypervisor steal, and a 20m CPU
request gets almost no share under contention. Grafana now requests 200m. The three volumes (Prometheus, Loki, Grafana) are Cinder disks
in one zone, so after the first start the stack stays in that zone.

Left out on purpose:

- **API server, etcd, scheduler, controller-manager, kube-proxy**: Gardener
  runs the control plane in the seed and monitors it; scraping the API
  server would add tens of thousands of series. Their rules and `...Down`
  alerts are off too (`defaultRules`).
- **KubeMemoryOvercommit / KubeCPUOvercommit**: would be on permanently;
  the autoscaler adds a node when pods don't fit.
- **Loki caches (memcached), gateway, canary**: the chart's chunks cache
  alone requests 8Gi.
- **Gardener's own node-exporter** (port 16909) isn't reused: it has no
  network metrics.
- **No backup**: metrics and logs are disposable. Grafana's volume only
  holds users and hand-made dashboards; dashboards worth keeping go into
  git as a ConfigMap with label `grafana_dashboard: "1"` (the sidecar loads
  them).

## Alerts

Mails were off 2026-12-22/23 (root route to the `null` receiver in
`external-secrets.yaml`) while the first-day alerts got fixed, see
`plans.md` in the personal repo. Same switch if it gets noisy again; alerts
still show in Grafana (Alerting) and Alertmanager.

Alertmanager mails `warning` and `critical` alerts through Cyso's TES
(formerly pidge; `ams.ingress.simplemailservice.eu:587`, STARTTLS, from
`alerts@meneerak.nl`), grouped per
alert and namespace, repeated every 12h while firing, plus a "resolved"
mail. `info` alerts (e.g. CPUThrottlingHigh), `Watchdog` and
`InfoInhibitor` go nowhere. The config is rendered by the
`alertmanager-config` ExternalSecret (`external-secrets.yaml`), not by the
chart, so login and recipient stay out of git.

Own rules: `additionalPrometheusRulesMap` in `kube-prometheus-stack.yaml`:

- `meneerak-node`: NodeSystemSaturation split in two: the upstream
  threshold (load per CPU > 2 for 15 min) on every node except
  worker-media, and > 4 for 1 h on worker-media
  (`NodeSystemSaturationMedia`), where downloads keep the load high. The
  upstream rule is in `defaultRules.disabled`.
- `meneerak-apps`: `ContainerOOMKilled` (any OOM kill, 10 min window),
  `FluxResourceNotReady` (a Flux object not Ready for 30 min).
- `meneerak-services` (2026-12-23): `TraefikHigh5xxRate` (> 10% 5xx and
  > ~1/min for one backend, 10 min), `TLSCertificateExpiringSoon` (< 14
  days), `PostgresDown` (critical), `PostgresConnectionsNearLimit` (> 80%),
  `PostgresWALArchivingStuck` (> 10 WAL files waiting 30 min),
  `CrowdSecNotReadingLogs`, `CrowdSecBouncerSilent`. Apps going down is
  left to Kuma.

A noisy alert: turn it off in `defaultRules.disabled` (by alert name) with a
comment why, or fix what it points at. Silence for a while: Alertmanager UI
via `kubectl -n monitoring port-forward svc/kps-alertmanager 9093`.

## Secrets (by hand, before the first deploy)

Both in OpenBao, mount `secret` (`bao-pf` + `bao-login` first). Without them
the ExternalSecrets stay unready, Grafana doesn't start, and the HelmRelease
rolls back after its retries.

1. **Grafana OIDC client**: in Zitadel, in the **same project as the
   `homepage-ops` app** (that project has the `ops` role, role assertion on,
   and the flow that fills `my:zitadel:grants`; apps repo
   `homepage/README.md`), create a Web application, code flow with PKCE,
   auth method Basic, redirect URI
   `https://grafana.meneerak.nl/login/generic_oauth`, post-logout
   `https://grafana.meneerak.nl/login`. Then, with the client secret on the
   clipboard:
   ```sh
   pbpaste | bao kv put -mount=secret monitoring/grafana-oidc client_id=<client id> client_secret=-
   ```
2. **SMTP for Alertmanager**: its own TES SMTP credential (not Zitadel's
   or Vaultwarden's). With the password on the clipboard:
   ```sh
   pbpaste | bao kv put -mount=secret monitoring/alertmanager-smtp username=<pidge user> to=<your address> password=-
   ```

## Break-glass (Zitadel down)

The login form is off, but basic auth on the API still works with the admin
account the chart generated (Secret `kps-grafana`, keys `admin-user`,
`admin-password`). To get the UI back temporarily, set
`grafana.ini.auth.disable_login_form: false` in git, or port-forward
(`kubectl -n monitoring port-forward svc/kps-grafana 3000:80`) and use the
API.

## Checking it

```sh
kubectl -n monitoring get pods -o wide            # all on one node?
kubectl -n monitoring port-forward svc/kps-prometheus 9090   # Status -> Targets: all up?
kubectl -n monitoring logs deploy/alloy | tail    # pushing to Loki without errors?
```

## Gotchas (first install, 2026-12-22)

- **Grafana's first start takes minutes**: hundreds of database migrations
  at ~0.5s each on the Cinder volume. The chart's liveness probe (60s +
  10x10s) killed it midway and the install hit Helm's 10m timeout; Flux
  then uninstalled, which deletes Grafana's volume, so the retry starts
  from zero. Now: liveness `initialDelaySeconds: 900`, SQLite WAL on,
  HelmRelease `timeout: 20m`.
- **Uninstall hangs on finalizers**: Helm removes the operator before the
  `Prometheus`/`Alertmanager` objects, whose `monitoring.coreos.com/status-cleanup`
  finalizer only the operator removes. If an uninstall sits on "Running
  'uninstall'" with those two objects marked for deletion:
  ```sh
  kubectl -n monitoring patch prometheus kps-prometheus --type=json -p='[{"op":"remove","path":"/metadata/finalizers"}]'
  kubectl -n monitoring patch alertmanager kps-alertmanager --type=json -p='[{"op":"remove","path":"/metadata/finalizers"}]'
  ```
  The Prometheus volume survives (StatefulSet volume claim, not a chart object).

## Scraped besides Kubernetes itself (since 2026-12-23)

| What | How |
|---|---|
| Traefik | chart `metrics.prometheus.service` + `serviceMonitor` (`../traefik/release.yaml`) |
| CrowdSec LAPI + agents | chart `lapi/agent.metrics.serviceMonitor` (`../crowdsec/release.yaml`), port 6060 |
| CNPG (Gitea, Dawarich) | `spec.monitoring.enablePodMonitor` in each `postgresql-cluster.yaml` |
| Flux controllers | `flux-podmonitor.yaml` |
| Flux object status | kube-state-metrics `customResourceState` -> `gotk_resource_info` |

On a rebuild from scratch the Traefik and CrowdSec charts may skip their
ServiceMonitor when the CRD doesn't exist yet (installed before this
stack), and the CNPG operator's install fails on its PodMonitor until it
exists: reconcile those HelmReleases once more afterwards.

## Dashboards

Besides the chart's Kubernetes/node dashboards. All provisioned, so not
editable in the UI (save a copy, or change the JSON in git).

| Dashboard | From |
|---|---|
| Traefik Official Kubernetes Dashboard | `dashboards/traefik.json`, traefik repo `contrib/grafana/traefik-kubernetes.json` |
| Flux Cluster Stats, Flux Control Plane | `dashboards/flux-*.json`, fluxcd `flux2-monitoring-example` |
| CrowdSec Overview, CrowdSec LAPI | `dashboards/crowdsec-*.json`, crowdsecurity `grafana-dashboards` `dashboards_v5` |
| CloudNativePG | the CNPG operator chart (`grafanaDashboard.create`, ConfigMap in `cnpg-system`), matches the operator version |

The JSON files become ConfigMaps through `kustomization.yaml` here (label
`grafana_dashboard: "1"`; Grafana's sidecar reads all namespaces). A new
YAML file in this folder must be listed in that file's `resources`.

Changed from upstream (fetched 2026-12-23):

- CrowdSec: `${DS_PROMETHEUS}` -> `prometheus` (data source uid; they have
  no data source variable), `cs_bucket_created_total` ->
  `cs_bucket_instantiation_total` (renamed in CrowdSec), and in the LAPI
  dashboard `endpoint` -> `exported_endpoint` (the ServiceMonitor's own
  `endpoint` label wins; the chart has no honorLabels option).
- All: `__inputs`/`__requires` removed, `id` null.
- Traefik's needs Traefik's own `service` label: `honorLabels: true` on its
  ServiceMonitor (`../traefik/release.yaml`).
