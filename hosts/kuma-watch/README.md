# kuma-watch: a second Uptime Kuma that watches the first

The primary Uptime Kuma (`apps/uptime-kuma`, `status.meneerak.nl`) runs on
the fra cluster it watches: if the cluster goes down, so does Kuma, and
nobody hears about it. This VM runs a second, minimal Kuma somewhere else
that checks only the primary one and mails when it's gone.

- Public IP **81.24.11.237** (since 2026-12-23).
- Cyso Cloud **ams2** (a different region from the fra cluster), smallest
  flavor, Ubuntu 24.04, Docker Compose. Directly on network `public` (the
  port's own address, no floating IP: those only work behind a router).
  SSH: user `ubuntu`, key `~/.ssh/kuma`. Not Kubernetes, no Flux: one
  container, these files are the whole config.
- Only SSH is open (Cyso security group + ufw). The UI listens on
  127.0.0.1 and is reached through an SSH tunnel. No DNS record, no
  certificate, no Zitadel login.
- Mail through Cyso TES (`ams.ingress.simplemailservice.eu:587`, STARTTLS)
  with **its own** TES SMTP credential, not Alertmanager's.
- It and the primary watch each other: `push-heartbeat.sh` pushes to a
  push monitor on the primary every minute.

## Checks

| Where | Monitor | What |
|---|---|---|
| kuma-watch | Primary Kuma | HTTP keyword `https://status.meneerak.nl/api/entry-page`, keyword `entryPage`, every 60 s, 2 retries |
| primary | Kuma watch VM | Push, heartbeat interval 300 s (fed by `push-heartbeat.sh`) |

`/api/entry-page` is the only path of the primary Kuma that's reachable
without oauth2-proxy (Ingress `uptime-kuma-watch` in `apps/uptime-kuma`,
exact path, only from this VM's IP). It answers
`{"type":"entryPage","entryPage":"dashboard"}`: the process is up and
reachable through the cluster's LB and Traefik. Don't point the check at
`/` instead: every check would create a Zitadel login request
(`apps/uptime-kuma/README.md`).

## Setup

1. **Cyso Cloud dashboard, region ams2:**
   - Security group `kuma-watch`: inbound TCP 22 only.
   - Instance `kuma-watch`: image Ubuntu 24.04, smallest flavor, your SSH
     key, the security group, a public IP. Paste `cloud-init.yaml` as
     user data / customization script.
2. **Tell Claude the public IP.** It goes into the primary's allowlists
   (`apps/uptime-kuma/watch-ingress.yaml` and `push-ingress.yaml`).
3. **Start Kuma:**
   ```
   scp -i ~/.ssh/kuma compose.yaml push-heartbeat.sh ubuntu@81.24.11.237:/tmp/
   ssh -i ~/.ssh/kuma ubuntu@81.24.11.237 'sudo install -m 644 /tmp/compose.yaml /opt/kuma-watch/ \
     && sudo install -m 755 /tmp/push-heartbeat.sh /usr/local/bin/ \
     && sudo docker compose -f /opt/kuma-watch/compose.yaml up -d'
   ```
4. **UI:** `ssh -i ~/.ssh/kuma -L 3001:127.0.0.1:3001 ubuntu@81.24.11.237`, open
   http://localhost:3001. Setup wizard: embedded SQLite, an admin user
   (store it in Vaultwarden).
5. **Notification** (Settings → Notifications, "Default enabled"): SMTP,
   host `ams.ingress.simplemailservice.eu`, port 587, security STARTTLS,
   the new TES credential, from `Kuma watch <alerts@meneerak.nl>`, to your
   address. Send a test.
6. **Monitor** "Primary Kuma" as in the table above.
7. **Heartbeat back:** in the primary Kuma, add push monitor "Kuma watch
   VM" (interval 300 s), copy its push URL **without** the `?status=...`
   part, then on the VM:
   ```
   ssh -i ~/.ssh/kuma ubuntu@81.24.11.237
   sudo install -d -m 700 /etc/kuma-watch
   sudo sh -c 'umask 077; cat > /etc/kuma-watch/push-url'   # paste URL, Enter, Ctrl-D
   echo '* * * * * root /usr/local/bin/push-heartbeat.sh' | sudo tee /etc/cron.d/kuma-watch
   ```

## Maintenance

- Security updates and reboots (04:30) are automatic; Kuma comes back by
  its restart policy.
- Kuma updates: bump the tag in `compose.yaml` together with
  `apps/uptime-kuma`, copy it over, then `C="sudo docker compose -f
  /opt/kuma-watch/compose.yaml"; $C pull && $C up -d` (`/opt/kuma-watch` is
  root-only, so `-f` instead of `cd`).
- No backup: losing the VM means redoing steps 4-7 (a few minutes).
- IP changes: update both allowlists in `apps/uptime-kuma`.
