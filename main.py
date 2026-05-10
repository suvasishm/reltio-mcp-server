"""
Reltio MCP Server Entry Point

Supports two modes:
  - Local dev (docker-compose): reads .env via dotenv, FastMCP uses defaults
    (host=127.0.0.1, port=8000).
  - Cloud Run: FASTMCP_HOST and FASTMCP_PORT are set as env vars before
    mcp.run() is called, so FastMCP's Settings picks them up automatically
    (Cloud Run injects $PORT at runtime).

FastMCP reads host/port from env vars prefixed FASTMCP_ (via pydantic-settings).
We must set FASTMCP_HOST=0.0.0.0 so Cloud Run's health checker can reach the
container, and FASTMCP_PORT to match the Cloud Run $PORT.
"""
import os
from dotenv import load_dotenv

# Only load .env file if it exists (local / docker dev mode).
# Cloud Run injects all env vars directly from Secret Manager via --set-secrets.
if os.path.exists(".env"):
    load_dotenv(".env")

# Cloud Run assigns a port via $PORT; forward it to FastMCP via FASTMCP_PORT.
# Also force 0.0.0.0 binding so Cloud Run's load balancer can reach the container.
port = os.environ.get("PORT", "8000")
os.environ.setdefault("FASTMCP_HOST", "0.0.0.0")
os.environ.setdefault("FASTMCP_PORT", port)

from src.server import mcp


def run():
    """Run the MCP server with SSE transport."""
    mcp.run(transport="sse")


if __name__ == "__main__":
    run()
