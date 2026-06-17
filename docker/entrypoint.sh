#!/usr/bin/env bash
set -euo pipefail

# Runtime entrypoint for agent-image-webui.
#
# Responsibilities:
#   1. Validate required runtime paths exist (/app, /data).
#   2. Make sure AionUi data directory is writable.
#   3. Hand off to supervisord to launch OpenCode + AionUi.
#
# This script never fabricates user data, never injects credentials,
# never performs any non-deterministic side effect on user volumes.

log() {
    printf '[entrypoint] %s\n' "$*"
}

# /app is the OpenCode project workdir. agent-master will subPath-mount the
# user's runtime/ directory here at deploy time; the in-image default is a
# fall-through for local docker run.
if [[ ! -d /app ]]; then
    log "ERROR: /app is missing"
    exit 1
fi

# /data is the AionUi SQLite + uploads volume.
if [[ ! -d /data ]]; then
    log "WARN: /data not present, creating empty directory (no NAS mount detected)"
    mkdir -p /data
fi

if [[ ! -w /data ]]; then
    log "ERROR: /data is not writable; AionUi cannot persist sessions"
    exit 1
fi

log "OpenCode bind: ${OPENCODE_HOSTNAME}:${OPENCODE_PORT}"
log "AionUi bind:  ${AIONUI_HOSTNAME}:${AIONUI_PORT} (data=${AIONUI_DATA_DIR})"

if [[ "${1:-}" == "supervisord" ]]; then
    exec /usr/bin/supervisord -c /etc/supervisor/supervisord.conf
fi

exec "$@"
