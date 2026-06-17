#!/usr/bin/env bash
set -euo pipefail

# Health gate for agent-image-webui.
# Both OpenCode and AionUi must be reachable for the container to be
# considered healthy.

OPENCODE_URL="http://127.0.0.1:${OPENCODE_PORT:-4096}/"
AIONUI_URL="http://127.0.0.1:${AIONUI_PORT:-3000}/"

if ! curl -fsS --max-time 3 "${OPENCODE_URL}" > /dev/null 2>&1; then
    echo "[healthcheck] OpenCode not ready: ${OPENCODE_URL}" >&2
    exit 1
fi

if ! curl -fsS --max-time 3 "${AIONUI_URL}" > /dev/null 2>&1; then
    echo "[healthcheck] AionUi not ready: ${AIONUI_URL}" >&2
    exit 1
fi

exit 0
