#!/bin/sh
# Every minute from cron: if the local Kuma answers, push "up" to the
# primary Kuma's "Kuma watch VM" push monitor. When this VM or its Kuma is
# down the pushes stop and the primary Kuma alerts. So the two watch each
# other. The push URL is a secret-ish token: /etc/kuma-watch/push-url,
# root-only, put there by hand (README.md).
set -eu
curl -fsS -m 10 -o /dev/null http://127.0.0.1:3001/api/entry-page
curl -fsS -m 20 -o /dev/null "$(cat /etc/kuma-watch/push-url)?status=up&msg=OK"
