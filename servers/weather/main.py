import contextlib
import os

from fastapi import FastAPI, Request, Depends
from mcp.server.sse import SseServerTransport
from mcp.server.streamable_http_manager import StreamableHTTPSessionManager
from starlette.responses import JSONResponse
from starlette.routing import Mount, Route
from weather import mcp
from api_key_auth import ensure_valid_api_key
import uvicorn


# Stateful sessions are required so the server can send elicitation requests to the client.
session_manager = StreamableHTTPSessionManager(app=mcp._mcp_server, stateless=False)


@contextlib.asynccontextmanager
async def lifespan(_app: FastAPI):
    async with session_manager.run():
        yield


app = FastAPI(
    docs_url=None,
    redoc_url=None,
    lifespan=lifespan,
    dependencies=[Depends(ensure_valid_api_key)],
)


class StreamableHTTPEndpoint:
    """Raw ASGI endpoint; FastAPI dependencies don't apply here, so check the API key manually."""

    async def __call__(self, scope, receive, send):
        headers = dict(scope.get("headers") or [])
        key = headers.get(b"x-api-key", b"").decode()
        valid_keys = [k for k in os.environ.get("API_KEYS", "").split(",") if k]
        if key not in valid_keys:
            await JSONResponse({"detail": "Invalid API key"}, status_code=403)(scope, receive, send)
            return
        await session_manager.handle_request(scope, receive, send)


app.router.routes.append(Route("/mcp", endpoint=StreamableHTTPEndpoint(), methods=["GET", "POST", "DELETE"]))

sse = SseServerTransport("/messages/")
app.router.routes.append(Mount("/messages", app=sse.handle_post_message))

@app.get("/sse", tags=["MCP"])
async def handle_sse(request: Request):
    
    async with sse.connect_sse(request.scope, request.receive, request._send) as (
        read_stream,
        write_stream,
    ):
        init_options = mcp._mcp_server.create_initialization_options()

        await mcp._mcp_server.run(
            read_stream,
            write_stream,
            init_options,
        )


if __name__ == "__main__":
    uvicorn.run(app, host="127.0.0.1", port=8000)