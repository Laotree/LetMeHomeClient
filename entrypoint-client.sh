#!/usr/bin/env bash
set -euo pipefail

# ─── Required environment variables ─────────────────
: "${SERVER_URL:?SERVER_URL is required}"
INVITE_CODE="${INVITE_CODE:-}"
NAS_URL="${NAS_URL:-}"
SUBDOMAIN="${SUBDOMAIN:-}"

TUNNEL_CONFIG="/data/tunnel.json"

# ─── Detect environment ─────────────────────────────
OS_TYPE="linux"
ARCH=$(dpkg --print-architecture)  # amd64 / arm64
HOSTNAME_VAL=$(hostname 2>/dev/null || echo "unknown")

echo "[INFO] System: ${OS_TYPE}/${ARCH}, hostname: ${HOSTNAME_VAL}"

# ─── Check for saved tunnel config ──────────────────
if [ -f "${TUNNEL_CONFIG}" ]; then
    echo "[INFO] Found saved tunnel config, skipping registration"
    CLIENT_ID=$(jq -r '.client_id' "${TUNNEL_CONFIG}")
    RUN_COMMAND=$(jq -r '.run_command' "${TUNNEL_CONFIG}")
    PUBLIC_URL=$(jq -r '.public_url' "${TUNNEL_CONFIG}")
    echo "[INFO] Client ID: ${CLIENT_ID}"
    echo "[INFO] Public URL: ${PUBLIC_URL}"
else
    # ─── Validate registration-only env vars ─────────
    if [ -z "${INVITE_CODE}" ]; then
        echo "[ERROR] No saved tunnel config and INVITE_CODE is not set. Cannot register."
        exit 1
    fi
    if [ -z "${NAS_URL}" ]; then
        echo "[ERROR] No saved tunnel config and NAS_URL is not set. Cannot register."
        exit 1
    fi

    echo "[INFO] Registering with server at ${SERVER_URL}..."

    # ─── Build registration payload ──────────────────
    PAYLOAD=$(jq -n \
        --arg ic "${INVITE_CODE}" \
        --arg nu "${NAS_URL}" \
        --arg hn "${HOSTNAME_VAL}" \
        --arg ot "${OS_TYPE}" \
        --arg oa "${ARCH}" \
        --arg sd "${SUBDOMAIN}" \
        '{
            invite_code: $ic,
            nas_local_url: $nu,
            hostname: $hn,
            os_type: $ot,
            os_arch: $oa,
            cloudflared_installed: true,
            subdomain: (if $sd == "" then null else $sd end)
        }')

    # ─── Register with server ────────────────────────
    RESPONSE=$(curl -sSL -w "\n%{http_code}" \
        -X POST "${SERVER_URL}/api/register" \
        -H "Content-Type: application/json" \
        -d "${PAYLOAD}" 2>&1) || true

    HTTP_CODE=$(echo "${RESPONSE}" | tail -1)
    BODY=$(echo "${RESPONSE}" | sed '$d')

    if [ "${HTTP_CODE}" != "200" ]; then
        DETAIL=$(echo "${BODY}" | jq -r '.detail // "unknown error"' 2>/dev/null || echo "${BODY}")
        echo "[ERROR] Registration failed (HTTP ${HTTP_CODE}): ${DETAIL}"
        exit 1
    fi

    echo "[OK] Registration successful!"

    # ─── Parse response ──────────────────────────────
    CLIENT_ID=$(echo "${BODY}" | jq -r '.client_id')
    RUN_COMMAND=$(echo "${BODY}" | jq -r '.run_command')
    PUBLIC_URL=$(echo "${BODY}" | jq -r '.public_url')

    echo "[INFO] Client ID: ${CLIENT_ID}"
    echo "[INFO] Public URL: ${PUBLIC_URL}"

    # ─── Save tunnel config ──────────────────────────
    mkdir -p "$(dirname "${TUNNEL_CONFIG}")"
    jq -n \
        --arg cid "${CLIENT_ID}" \
        --arg cmd "${RUN_COMMAND}" \
        --arg url "${PUBLIC_URL}" \
        '{ client_id: $cid, run_command: $cmd, public_url: $url }' \
        > "${TUNNEL_CONFIG}"
    echo "[INFO] Saving tunnel config to ${TUNNEL_CONFIG}"
fi

# ─── Graceful shutdown handler ───────────────────────
cleanup() {
    echo "[INFO] Shutting down, notifying server..."
    curl -sSL -X POST "${SERVER_URL}/api/clients/${CLIENT_ID}/stop" >/dev/null 2>&1 || true
    echo "[INFO] Server notified. Exiting."
    exit 0
}
trap cleanup SIGTERM SIGINT

# ─── Run cloudflared in the foreground ───────────────
echo "[INFO] Starting cloudflared tunnel..."
# The run_command from the server is e.g.:
#   cloudflared tunnel --no-autoupdate run --token <TOKEN>
# Execute it directly (foreground) so Docker can manage the process.
${RUN_COMMAND} &
CHILD_PID=$!
wait ${CHILD_PID}
EXIT_CODE=$?

if [ ${EXIT_CODE} -ne 0 ]; then
    echo "[ERROR] cloudflared exited with code ${EXIT_CODE}."
    echo "[ERROR] Tunnel config may be invalid. Try removing the volume and re-registering,"
    echo "[ERROR] or contact the administrator."
    exit ${EXIT_CODE}
fi
