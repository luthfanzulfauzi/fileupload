#!/usr/bin/env bash
# GitLab runner disk cleanup (docker executor) — install on every runner VM:
#   runner-elitery, gitlab-runner-2, gitlab-runner-3.
#
# Why: CI jobs leave images, stopped containers, build cache and the runner's per-project cache
# volumes behind; on 2026-11-24 five pipelines failed with "No space left on device".
#
# What it does (Docker never removes anything a running job uses):
#   1. always: stopped containers, dangling images, build cache and unused networks older than
#      KEEP_HOURS (default 72 h), plus the runner's own clear-docker-cache helper if installed;
#   2. only when the Docker disk is still above HIGH_PCT (default 80 %): every unused image and
#      every unused volume (the runner's cache volumes too: the next job downloads again — slower,
#      not broken).
# Logs one line per run to syslog (tag runner-cleanup): `journalctl -t runner-cleanup`.
#
# Install (as root on each runner):
#   install -m 0755 runner-cleanup.sh /usr/local/sbin/runner-cleanup
#   echo '17 3 * * * root /usr/local/sbin/runner-cleanup' > /etc/cron.d/runner-cleanup
#   /usr/local/sbin/runner-cleanup && journalctl -t runner-cleanup -n 3   # first run by hand
# Undo: rm /etc/cron.d/runner-cleanup /usr/local/sbin/runner-cleanup
set -euo pipefail

KEEP_HOURS=${KEEP_HOURS:-72}
HIGH_PCT=${HIGH_PCT:-80}
DOCKER_ROOT=$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || echo /var/lib/docker)

used_pct() { df --output=pcent "$DOCKER_ROOT" | tail -1 | tr -dc '0-9'; }
log() { logger -t runner-cleanup -- "$*"; echo "$*"; }

before=$(used_pct)

# 1. Routine: old leftovers only.
docker container prune -f --filter "until=${KEEP_HOURS}h" >/dev/null
docker image prune -f --filter "until=${KEEP_HOURS}h" >/dev/null          # dangling images
docker builder prune -f --filter "until=${KEEP_HOURS}h" >/dev/null 2>&1 || true
docker network prune -f --filter "until=${KEEP_HOURS}h" >/dev/null
if [ -x /usr/share/gitlab-runner/clear-docker-cache ]; then
  /usr/share/gitlab-runner/clear-docker-cache prune >/dev/null 2>&1 || true   # runner cache containers/volumes
fi

# 2. Pressure: still above the threshold -> everything unused, cache volumes included.
mid=$(used_pct)
if [ "$mid" -ge "$HIGH_PCT" ]; then
  docker image prune -af >/dev/null
  docker volume prune -af >/dev/null 2>&1 || docker volume prune -f >/dev/null
  docker builder prune -af >/dev/null 2>&1 || true
  mode=aggressive
else
  mode=routine
fi

after=$(used_pct)
log "mode=$mode disk ${before}% -> ${after}% ($DOCKER_ROOT, keep ${KEEP_HOURS}h, high ${HIGH_PCT}%)"
if [ "$after" -ge 90 ]; then
  log "WARNING: still ${after}% after cleanup - enlarge the runner disk"
fi
