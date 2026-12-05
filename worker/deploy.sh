#!/usr/bin/env bash
set -euo pipefail

# Deploy worker/worker.js to Cloudflare Workers using only curl + python3 (no npm/wrangler needed).
# Usage: CLOUDFLARE_API_TOKEN=xxx ./worker/deploy.sh [worker-name]

TOKEN="${CLOUDFLARE_API_TOKEN:-}"
NAME="${1:-simonradio-proxy}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

if [ -z "$TOKEN" ]; then
  echo "Missing CLOUDFLARE_API_TOKEN" >&2
  exit 1
fi

ACCOUNT_ID="${CLOUDFLARE_ACCOUNT_ID:-}"
if [ -z "$ACCOUNT_ID" ]; then
  ACCOUNT_ID=$(curl -fsS -H "Authorization: Bearer $TOKEN" "https://api.cloudflare.com/client/v4/accounts" | python3 -c "import sys,json; r=json.load(sys.stdin)['result']; print(r[0]['id'])")
fi

# Upload ES module worker
curl -fsS -X PUT \
  "https://api.cloudflare.com/client/v4/accounts/${ACCOUNT_ID}/workers/scripts/${NAME}" \
  -H "Authorization: Bearer $TOKEN" \
  -F 'metadata={"main_module":"worker.js","compatibility_date":"2024-11-01"};type=application/json' \
  -F "worker.js=@${SCRIPT_DIR}/worker.js;type=application/javascript+module" \
  | python3 -c "import sys,json; d=json.load(sys.stdin); assert d.get('success'), d; print('UPLOAD_OK:', d['result']['id'])"

# Enable workers.dev subdomain route
curl -fsS -X POST \
  "https://api.cloudflare.com/client/v4/accounts/${ACCOUNT_ID}/workers/scripts/${NAME}/subdomain" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"enabled":true}' >/dev/null

SUB=$(curl -fsS -H "Authorization: Bearer $TOKEN" "https://api.cloudflare.com/client/v4/accounts/${ACCOUNT_ID}/workers/subdomain" | python3 -c "import sys,json; print(json.load(sys.stdin)['result']['subdomain'])")
echo "WORKER_URL: https://${NAME}.${SUB}.workers.dev"
