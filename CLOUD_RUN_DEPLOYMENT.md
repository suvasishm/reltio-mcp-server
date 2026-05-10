# Reltio MDM Integration — Cloud Run Deployment Guide

> **GCP Project**: `cm-poc-491120` · **Region**: `us-central1`  
> **Cloud Run Service**: `reltio-mcp-server`

This document describes how the Reltio MCP Server is packaged, deployed, and integrated with the Contract Management PoC pipeline.

---

## What Changed (vs. Local Dev)

| Component | Local Dev | Cloud Run (Production) |
|---|---|---|
| `Dockerfile` | `Dockerfile` — bakes in `.env` | `Dockerfile.cloudrun` — no `.env` |
| Port | `8000` (hardcoded) | `$PORT` (Cloud Run assigned, default `8080`) |
| Secrets | `.env` file | GCP Secret Manager via `--set-secrets` |
| Run command | `docker compose up` | `gcloud run deploy` (via `deploy_reltio_mcp.sh`) |

---

## Files Added

| File | Description |
|---|---|
| `Dockerfile.cloudrun` | Two-stage Alpine image for Cloud Run. No `.env`, reads secrets from env. |
| `deploy_reltio_mcp.sh` | Idempotent 6-step deployment script (see below). |
| `main.py` (updated) | Binds to `host=0.0.0.0, port=$PORT`; loads `.env` only if present (local mode). |

---

## `deploy_reltio_mcp.sh` — Step by Step

```
Step 1 — Enable APIs:
    run.googleapis.com
    secretmanager.googleapis.com
    artifactregistry.googleapis.com
    cloudbuild.googleapis.com

Step 2 — Service Account:
    Name   : reltio-mcp-sa
    Email  : reltio-mcp-sa@cm-poc-491120.iam.gserviceaccount.com
    Role   : roles/secretmanager.secretAccessor

Step 3 — GCP Secret Manager (created/updated from .env):
    RELTIO_CLIENT_ID
    RELTIO_CLIENT_SECRET
    RELTIO_AUTH_SERVER
    RELTIO_TENANT

Step 4 — Artifact Registry + Docker build/push:
    Registry  : us-central1-docker.pkg.dev/cm-poc-491120/reltio-mcp
    Image     : .../reltio-mcp-server:latest
    Dockerfile: Dockerfile.cloudrun

Step 5 — Cloud Run deploy:
    --set-secrets  maps the 4 secrets above as env vars
    --allow-unauthenticated (PoC only)
    --min-instances=0, --max-instances=3
    --memory=512Mi, --cpu=1, --timeout=60

Step 6 — Health check:
    curl GET <SERVICE_URL>/sse  →  expects 2xx or 400 (SSE handshake)
```

---

## Deploying

```bash
# From this directory:
./deploy_reltio_mcp.sh

# Override project or region if needed:
./deploy_reltio_mcp.sh --project my-project --region europe-west1
```

After deployment, the script prints:
```
SSE Endpoint : https://reltio-mcp-server-xxxx-uc.a.run.app/sse
```

Add this to `contract-management/.env`:
```env
RELTIO_MCP_URL=https://reltio-mcp-server-xxxx-uc.a.run.app
RELTIO_TENANT_ID=im01di01
```

---

## Checking Logs

```bash
gcloud run services logs read reltio-mcp-server \
  --region=us-central1 \
  --project=cm-poc-491120 \
  --limit=50
```

---

## Re-deploying After Code Changes

The script is idempotent — just re-run it:

```bash
./deploy_reltio_mcp.sh
```

It will rebuild the image with the `latest` tag, push, and update the Cloud Run revision automatically.
