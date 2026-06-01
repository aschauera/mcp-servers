import os
from pathlib import Path

import uvicorn
from starlette.responses import HTMLResponse
from starlette.routing import Mount, Route
from starlette.staticfiles import StaticFiles

from server import mcp

BASE_DIR = Path(__file__).resolve().parent
UI_DIR = BASE_DIR / "ui"
ASSETS_DIR = UI_DIR / "assets"


async def homepage(_request):
    return HTMLResponse((UI_DIR / "index.html").read_text(encoding="utf-8"))


app = mcp.http_app(transport="streamable-http", stateless_http=True)
app.router.routes.append(Route("/", homepage))
app.router.routes.append(Mount("/assets", app=StaticFiles(directory=str(ASSETS_DIR)), name="assets"))


if __name__ == "__main__":
    port = int(os.getenv("PORT", "8000"))
    uvicorn.run("main:app", host="0.0.0.0", port=port, log_level="info")
