from src.server import mcp
app = mcp.sse_app()
print(f"App type: {type(app)}")
print(f"Has route: {hasattr(app, 'route')}")
print(f"Has add_route: {hasattr(app, 'add_route')}")
print(f"Attributes: {[attr for attr in dir(app) if not attr.startswith('_')]}")
