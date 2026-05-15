"""
Reltio MCP Server Entry Point

Modified to include a REST-like tool call endpoint for easy integration
with Cloud Functions and other simple HTTP clients.
"""
import os
import json
import yaml
from dotenv import load_dotenv
from starlette.responses import JSONResponse
from starlette.requests import Request

# Only load .env file if it exists (local / docker dev mode).
if os.path.exists(".env"):
    load_dotenv(".env")

# Cloud Run assigns a port via $PORT; forward it to FastMCP via FASTMCP_PORT.
port = os.environ.get("PORT", "8080")
os.environ.setdefault("FASTMCP_HOST", "0.0.0.0")
os.environ.setdefault("FASTMCP_PORT", port)

from src.server import mcp

@mcp.custom_route("/tools/call", methods=["POST"])
async def call_tool_rest(request: Request):
    """
    Direct HTTP POST endpoint for calling MCP tools without SSE overhead.
    Expected payload: {"tool": "tool_name", "arguments": {...}}
    """
    try:
        body = await request.json()
        tool_name = body.get("tool")
        arguments = body.get("arguments", {})
        
        if not tool_name:
            return JSONResponse({"error": "Missing 'tool' in request body"}, status_code=400)
            
        # Call the tool using FastMCP's internal call_tool method
        result = await mcp.call_tool(tool_name, arguments)
        
        # FastMCP tool results are a list of content blocks
        if result and len(result) > 0:
            content = result[0]
            if hasattr(content, 'text'):
                 text_data = content.text
                 try:
                     # 1. Try direct JSON parsing
                     return JSONResponse(json.loads(text_data))
                 except:
                     try:
                         # 2. Try YAML parsing (since many tools return yaml.dump)
                         parsed_yaml = yaml.safe_load(text_data)
                         
                         # Normalize the response for search_entities_tool 
                         # which returns [{uri: {label: ...}}] or similar
                         if tool_name == "search_entities_tool" and isinstance(parsed_yaml, list):
                             # Convert [{uri: {label: '...'}}] -> [{uri: '...', label: '...'}]
                             normalized = []
                             for item in parsed_yaml:
                                 if isinstance(item, dict):
                                     for uri, attrs in item.items():
                                         entry = {"uri": uri}
                                         if isinstance(attrs, dict):
                                             entry.update(attrs)
                                         normalized.append(entry)
                                 elif isinstance(item, str):
                                     normalized.append({"uri": item})
                             return JSONResponse({"entities": normalized})
                             
                         return JSONResponse(parsed_yaml)
                     except:
                         return JSONResponse({"result": text_data})
            return JSONResponse({"result": str(content)})
        
        return JSONResponse({"result": None})
    except Exception as e:
        return JSONResponse({"error": str(e)}, status_code=500)

@mcp.custom_route("/health", methods=["GET"])
async def health_check_rest(request: Request):
    """Simple health check for Cloud Run and external monitoring."""
    return JSONResponse({"status": "ok", "service": "reltio-mcp-server"})

# Get the internal Starlette app from FastMCP (now includes our custom routes)
app = mcp.sse_app()

def run():
    """Run the MCP server using uvicorn to support our custom routes."""
    import uvicorn
    host = os.environ.get("FASTMCP_HOST", "0.0.0.0")
    port_int = int(os.environ.get("FASTMCP_PORT", "8080"))
    uvicorn.run(app, host=host, port=port_int)

if __name__ == "__main__":
    run()
