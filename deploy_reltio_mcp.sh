#!/usr/bin/env bash
# =============================================================================
# deploy_reltio_mcp.sh
# Deploys the Reltio MCP Server to GCP Cloud Run.
#
# Steps:
#   1. Enable required GCP APIs
#   2. Create a dedicated Service Account for Cloud Run
#   3. Store Reltio credentials in Secret Manager
#   4. Build & push the Docker image to Artifact Registry
#   5. Deploy to Cloud Run with secrets mounted as env vars
#   6. Health-check the live endpoint
#
# Prerequisites:
#   - gcloud CLI authenticated: `gcloud auth login`
#   - Project set: `gcloud config set project <PROJECT_ID>`
#   - Docker daemon running (for local build)
#   - jq installed (brew install jq)
#
# Usage:
#   ./deploy_reltio_mcp.sh [--project PROJECT_ID] [--region REGION]
#
# Environment (can also be set as shell vars before running):
#   RELTIO_CLIENT_ID, RELTIO_CLIENT_SECRET, RELTIO_AUTH_SERVER,
#   RELTIO_TENANT, RELTIO_SERVER_NAME, RELTIO_ENVIRONMENT
# =============================================================================
set -euo pipefail

# ---------------------------------------------------------------------------
# Defaults (override via CLI flags or pre-set env vars)
# ---------------------------------------------------------------------------
PROJECT_ID="${GOOGLE_CLOUD_PROJECT:-cm-poc-491120}"
REGION="${CLOUD_RUN_REGION:-us-central1}"
SERVICE_NAME="reltio-mcp-server"
REPO_NAME="reltio-mcp"
IMAGE_TAG="latest"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MCP_ENV_FILE="${SCRIPT_DIR}/.env"

# Use Python to safely parse .env — avoids shell failures with special characters
# in values (e.g. `?`, `#`, `&` in the Reltio client secret).
_parse_env() {
  local key="$1"
  python3 - "${MCP_ENV_FILE}" "${key}" <<'PYEOF'
import sys, re
env_file, key = sys.argv[1], sys.argv[2]
with open(env_file) as f:
    for line in f:
        line = line.strip()
        if not line or line.startswith('#'):
            continue
        m = re.match(r'^([A-Za-z_][A-Za-z0-9_]*)=["\']?(.*?)["\']?$', line)
        if m and m.group(1) == key:
            print(m.group(2), end='')
            break
PYEOF
}

if [[ -f "${MCP_ENV_FILE}" ]]; then
  # Read each credential individually using the safe Python parser
  [[ -z "${RELTIO_CLIENT_ID:-}"     ]] && RELTIO_CLIENT_ID="$(_parse_env RELTIO_CLIENT_ID)"
  [[ -z "${RELTIO_CLIENT_SECRET:-}" ]] && RELTIO_CLIENT_SECRET="$(_parse_env RELTIO_CLIENT_SECRET)"
  [[ -z "${RELTIO_AUTH_SERVER:-}"   ]] && RELTIO_AUTH_SERVER="$(_parse_env RELTIO_AUTH_SERVER)"
  [[ -z "${RELTIO_TENANT:-}"        ]] && RELTIO_TENANT="$(_parse_env RELTIO_TENANT)"
  [[ -z "${RELTIO_SERVER_NAME:-}"   ]] && RELTIO_SERVER_NAME="$(_parse_env RELTIO_SERVER_NAME)"
  [[ -z "${RELTIO_ENVIRONMENT:-}"   ]] && RELTIO_ENVIRONMENT="$(_parse_env RELTIO_ENVIRONMENT)"
fi

RELTIO_CLIENT_ID="${RELTIO_CLIENT_ID:?'RELTIO_CLIENT_ID must be set in .env or environment'}"
RELTIO_CLIENT_SECRET="${RELTIO_CLIENT_SECRET:?'RELTIO_CLIENT_SECRET must be set in .env or environment'}"
RELTIO_AUTH_SERVER="${RELTIO_AUTH_SERVER:-https://auth.reltio.com}"
RELTIO_TENANT="${RELTIO_TENANT:?'RELTIO_TENANT must be set in .env or environment'}"
RELTIO_SERVER_NAME="${RELTIO_SERVER_NAME:-RELTIO_MCP_SERVER}"
RELTIO_ENVIRONMENT="${RELTIO_ENVIRONMENT:-production}"

# ---------------------------------------------------------------------------
# Parse CLI overrides
# ---------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --project) PROJECT_ID="$2"; shift 2 ;;
    --region)  REGION="$2";     shift 2 ;;
    *)         echo "Unknown flag: $1"; exit 1 ;;
  esac
done

ARTIFACT_REGISTRY_HOST="${REGION}-docker.pkg.dev"
IMAGE_URI="${ARTIFACT_REGISTRY_HOST}/${PROJECT_ID}/${REPO_NAME}/${SERVICE_NAME}:${IMAGE_TAG}"
SA_NAME="reltio-mcp-sa"
SA_EMAIL="${SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"

echo "================================================================="
echo "  Reltio MCP Server — Cloud Run Deployment"
echo "  Project : ${PROJECT_ID}"
echo "  Region  : ${REGION}"
echo "  Image   : ${IMAGE_URI}"
echo "================================================================="

# ---------------------------------------------------------------------------
# Step 1 — Enable required APIs
# ---------------------------------------------------------------------------
echo ""
echo "▶ Step 1/6 — Enabling required GCP APIs..."
gcloud services enable \
  run.googleapis.com \
  secretmanager.googleapis.com \
  artifactregistry.googleapis.com \
  cloudbuild.googleapis.com \
  --project="${PROJECT_ID}" \
  --quiet

echo "  ✅ APIs enabled."

# ---------------------------------------------------------------------------
# Step 2 — Create dedicated Service Account
# ---------------------------------------------------------------------------
echo ""
echo "▶ Step 2/6 — Creating Service Account: ${SA_EMAIL}"
if gcloud iam service-accounts describe "${SA_EMAIL}" --project="${PROJECT_ID}" &>/dev/null; then
  echo "  ✅ Service account already exists."
else
  gcloud iam service-accounts create "${SA_NAME}" \
    --display-name="Reltio MCP Server (Cloud Run)" \
    --project="${PROJECT_ID}"
  echo "  ✅ Service account created. Waiting 15s for IAM propagation..."
  sleep 15
fi

# Grant Secret Manager accessor role
gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${SA_EMAIL}" \
  --role="roles/secretmanager.secretAccessor" \
  --condition=None \
  --quiet > /dev/null
echo "  ✅ roles/secretmanager.secretAccessor granted."

# ---------------------------------------------------------------------------
# Step 3 — Store Reltio credentials in Secret Manager
# ---------------------------------------------------------------------------
echo ""
echo "▶ Step 3/6 — Storing credentials in Secret Manager..."

create_or_update_secret() {
  local secret_name="$1"
  local secret_value="$2"

  if gcloud secrets describe "${secret_name}" --project="${PROJECT_ID}" &>/dev/null; then
    echo "  ↻ Updating existing secret: ${secret_name}"
    echo -n "${secret_value}" | \
      gcloud secrets versions add "${secret_name}" --data-file=- --project="${PROJECT_ID}" --quiet
  else
    echo "  + Creating secret: ${secret_name}"
    echo -n "${secret_value}" | \
      gcloud secrets create "${secret_name}" \
        --data-file=- \
        --replication-policy="automatic" \
        --project="${PROJECT_ID}" \
        --quiet
  fi
}

create_or_update_secret "RELTIO_CLIENT_ID"     "${RELTIO_CLIENT_ID}"
create_or_update_secret "RELTIO_CLIENT_SECRET" "${RELTIO_CLIENT_SECRET}"
create_or_update_secret "RELTIO_AUTH_SERVER"   "${RELTIO_AUTH_SERVER}"
create_or_update_secret "RELTIO_TENANT"        "${RELTIO_TENANT}"

echo "  ✅ All Reltio secrets stored."

# ---------------------------------------------------------------------------
# Step 4 — Build & push Docker image to Artifact Registry
# ---------------------------------------------------------------------------
echo ""
echo "▶ Step 4/6 — Building & pushing Docker image..."

# Ensure Artifact Registry repository exists
if ! gcloud artifacts repositories describe "${REPO_NAME}" \
    --location="${REGION}" --project="${PROJECT_ID}" &>/dev/null; then
  echo "  Creating Artifact Registry repository: ${REPO_NAME}"
  gcloud artifacts repositories create "${REPO_NAME}" \
    --repository-format=docker \
    --location="${REGION}" \
    --description="Reltio MCP Server images" \
    --project="${PROJECT_ID}" \
    --quiet
fi

# Configure docker auth for Artifact Registry
gcloud auth configure-docker "${ARTIFACT_REGISTRY_HOST}" --quiet

# Build from the Cloud Run-specific Dockerfile (no baked-in .env)
# --platform linux/amd64 required: Cloud Run only accepts amd64 images;
# Apple Silicon Macs build arm64 by default without this flag.
docker build \
  --platform linux/amd64 \
  --file "${SCRIPT_DIR}/Dockerfile.cloudrun" \
  --tag "${IMAGE_URI}" \
  "${SCRIPT_DIR}"

docker push "${IMAGE_URI}"
echo "  ✅ Image pushed: ${IMAGE_URI}"

# ---------------------------------------------------------------------------
# Step 5 — Deploy to Cloud Run
# ---------------------------------------------------------------------------
echo ""
echo "▶ Step 5/6 — Deploying to Cloud Run..."

gcloud run deploy "${SERVICE_NAME}" \
  --image="${IMAGE_URI}" \
  --platform=managed \
  --region="${REGION}" \
  --project="${PROJECT_ID}" \
  --service-account="${SA_EMAIL}" \
  --set-secrets="\
RELTIO_CLIENT_ID=RELTIO_CLIENT_ID:latest,\
RELTIO_CLIENT_SECRET=RELTIO_CLIENT_SECRET:latest,\
RELTIO_AUTH_SERVER=RELTIO_AUTH_SERVER:latest,\
RELTIO_TENANT=RELTIO_TENANT:latest" \
  --set-env-vars="\
RELTIO_SERVER_NAME=${RELTIO_SERVER_NAME},\
RELTIO_ENVIRONMENT=${RELTIO_ENVIRONMENT}" \
  --allow-unauthenticated \
  --min-instances=0 \
  --max-instances=3 \
  --memory=512Mi \
  --cpu=1 \
  --timeout=60 \
  --port=8080 \
  --quiet

# Capture the service URL
SERVICE_URL=$(gcloud run services describe "${SERVICE_NAME}" \
  --region="${REGION}" \
  --project="${PROJECT_ID}" \
  --format="value(status.url)")

echo "  ✅ Cloud Run service deployed: ${SERVICE_URL}"

# ---------------------------------------------------------------------------
# Step 6 — Health check
# ---------------------------------------------------------------------------
echo ""
echo "▶ Step 6/6 — Verifying health endpoint..."
SSE_ENDPOINT="${SERVICE_URL}/sse"
HTTP_STATUS=$(curl --silent --output /dev/null --write-out "%{http_code}" \
  --max-time 30 "${SSE_ENDPOINT}")

if [[ "${HTTP_STATUS}" =~ ^(200|307|400)$ ]]; then
  # 400 is acceptable — SSE endpoint rejects non-SSE GET requests
  echo "  ✅ Endpoint reachable (HTTP ${HTTP_STATUS}): ${SSE_ENDPOINT}"
else
  echo "  ⚠️  Unexpected HTTP status ${HTTP_STATUS} from ${SSE_ENDPOINT}"
  echo "     Check Cloud Run logs: gcloud run services logs read ${SERVICE_NAME} --region=${REGION}"
fi

echo ""
echo "================================================================="
echo "  🎉 Deployment complete!"
echo "  SSE Endpoint : ${SERVICE_URL}/sse"
echo "================================================================="
echo ""
echo "  Next steps:"
echo "  1. Add RELTIO_MCP_URL=${SERVICE_URL} to contract-management/.env"
echo "  2. Run src/common/reltio_service.py health check against the above URL"
echo "  3. Deploy extract_contract Cloud Function with the new env var"
