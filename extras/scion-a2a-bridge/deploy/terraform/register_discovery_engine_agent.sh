#!/usr/bin/env bash
# Copyright 2026 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# Registers a deployed scion-a2a-bridge A2A Agent Card with Google Cloud
# Discovery Engine (Gemini Enterprise).
#
# All parameters are supplied via flags or environment variables — no project
# IDs, URLs, or credentials are hardcoded.

set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  register_discovery_engine_agent.sh \
    --project-id <PROJECT_ID> \
    --location <LOCATION> \
    --engine-id <ENGINE_ID> \
    --agent-card-url <https://.../agent-card.json> \
    --display-name <DISPLAY_NAME> \
    [--collection <COLLECTION>] \
    [--assistant <ASSISTANT_ID>] \
    [--description <DESCRIPTION>] \
    [--auth-id <AUTH_RESOURCE_ID>] \
    [--dry-run]

Environment variable equivalents:
  PROJECT_ID, DE_LOCATION (default: global), ENGINE_ID, COLLECTION (default: default_collection),
  ASSISTANT_ID (default: default_assistant), AGENT_CARD_URL, DISPLAY_NAME, DESCRIPTION, AUTH_ID.
EOF
}

PROJECT_ID="${PROJECT_ID:-}"
DE_LOCATION="${DE_LOCATION:-global}"
COLLECTION="${COLLECTION:-default_collection}"
ENGINE_ID="${ENGINE_ID:-}"
ASSISTANT_ID="${ASSISTANT_ID:-default_assistant}"
AGENT_CARD_URL="${AGENT_CARD_URL:-}"
DISPLAY_NAME="${DISPLAY_NAME:-}"
DESCRIPTION="${DESCRIPTION:-Scion A2A Bridge agent}"
AUTH_ID="${AUTH_ID:-}"
DRY_RUN="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-id) PROJECT_ID="$2"; shift 2 ;;
    --location) DE_LOCATION="$2"; shift 2 ;;
    --collection) COLLECTION="$2"; shift 2 ;;
    --engine-id) ENGINE_ID="$2"; shift 2 ;;
    --assistant) ASSISTANT_ID="$2"; shift 2 ;;
    --agent-card-url) AGENT_CARD_URL="$2"; shift 2 ;;
    --display-name) DISPLAY_NAME="$2"; shift 2 ;;
    --description) DESCRIPTION="$2"; shift 2 ;;
    --auth-id) AUTH_ID="$2"; shift 2 ;;
    --dry-run) DRY_RUN="true"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

for required in PROJECT_ID ENGINE_ID AGENT_CARD_URL DISPLAY_NAME; do
  if [[ -z "${!required}" ]]; then
    echo "ERROR: ${required} is required." >&2
    usage >&2
    exit 2
  fi
done

if [[ ! "$AGENT_CARD_URL" =~ ^https:// ]]; then
  echo "ERROR: --agent-card-url must start with https://" >&2
  exit 2
fi

for cmd in curl gcloud python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: required tool not found in PATH: ${cmd}" >&2
    exit 1
  fi
done

# Determine regional vs global Discovery Engine API host.
if [[ "$DE_LOCATION" == "global" ]]; then
  DE_API_HOST="https://discoveryengine.googleapis.com"
else
  DE_API_HOST="https://${DE_LOCATION}-discoveryengine.googleapis.com"
fi

# Fetch the live A2A Agent Card JSON from the bridge using an identity token
# (X-Serverless-Authorization) when Cloud Run IAM is enabled.
echo "==> Fetching A2A Agent Card from ${AGENT_CARD_URL}..."
ID_TOKEN="$(gcloud auth print-identity-token 2>/dev/null || true)"
CURL_CARD_ARGS=(--fail --silent --show-error)
if [[ -n "$ID_TOKEN" ]]; then
  CURL_CARD_ARGS+=(-H "X-Serverless-Authorization: Bearer ${ID_TOKEN}")
fi
AGENT_CARD_JSON="$(curl "${CURL_CARD_ARGS[@]}" "${AGENT_CARD_URL}")"

# Validate the fetched Agent Card JSON and construct the Discovery Engine
# Agent registration payload (a2aAgentDefinition.jsonAgentCard).
PAYLOAD="$(python3 - "$DISPLAY_NAME" "$DESCRIPTION" "$AUTH_ID" "$AGENT_CARD_JSON" <<'PY'
import json
import sys

display_name, description, auth_id, raw_card = sys.argv[1:5]
card = json.loads(raw_card)
if not isinstance(card, dict) or not card.get("name") or not card.get("url"):
    raise SystemExit("ERROR: fetched agent card JSON is missing required 'name' or 'url' fields")

payload = {
    "displayName": display_name,
    "description": description,
    "a2aAgentDefinition": {
        "jsonAgentCard": json.dumps(card, separators=(",", ":")),
    },
}
if auth_id:
    payload["authorizationConfig"] = {
        "toolAuthorizations": [auth_id],
    }

print(json.dumps(payload, indent=2))
PY
)"

ENDPOINT="${DE_API_HOST}/v1alpha/projects/${PROJECT_ID}/locations/${DE_LOCATION}/collections/${COLLECTION}/engines/${ENGINE_ID}/assistants/${ASSISTANT_ID}/agents"

if [[ "$DRY_RUN" == "true" ]]; then
  echo "==> Dry run enabled. Target endpoint:"
  echo "    POST ${ENDPOINT}"
  echo "==> Payload:"
  printf '%s\n' "$PAYLOAD"
  exit 0
fi

echo "==> Obtaining GCP access token via gcloud..."
ACCESS_TOKEN="$(gcloud auth print-access-token)"

echo "==> Registering A2A Agent Card with Discovery Engine..."
curl --fail --silent --show-error \
  -X POST \
  -H "Authorization: Bearer ${ACCESS_TOKEN}" \
  -H "Content-Type: application/json" \
  -H "X-Goog-User-Project: ${PROJECT_ID}" \
  -d "${PAYLOAD}" \
  "${ENDPOINT}"
echo ""
echo "==> Registration complete."
