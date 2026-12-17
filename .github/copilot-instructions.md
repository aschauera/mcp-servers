# Copilot Instructions

## Architecture

This is a monorepo of independent MCP (Model Context Protocol) servers for **Copilot Studio** and other MCP-compatible clients.

- `servers/<name>/` — one self-contained MCP server per directory, each with its own dependencies, `Dockerfile`, `README.md` and `deploy.ps1`.
- `deploy/AcaDeploy.psm1` — the shared Azure Container Apps deployment module used by every server's `deploy.ps1`.
- `tools/` — helper scripts that are not MCP servers (e.g. `tools/a365` for Agent 365 registration).
- `DEPLOYMENT.md` — the mandatory deployment standard.

### servers/weather

- **Low-level `mcp` SDK** with FastAPI. Serves stateful **Streamable HTTP** at `/mcp` and **SSE** at `/sse`; both require the `x-api-key` header (keys from the `API_KEYS` env var). `weather.py` also runs over stdio for local clients.
- Dependency management via **uv** (`pyproject.toml` + `uv.lock`). Python ≥ 3.13.
- Tools: `get_current_weather`, `get_forecast` (Open-Meteo, worldwide) and `get_aviation_weather` (METAR/TAF). Missing or ambiguous locations are resolved with elicitation forms; current weather and forecast attach an MCP Apps widget (`weather-widget.html`).
- Tests: `uv run python -m unittest -q test_weather` from `servers/weather`.

### servers/pdf-tools

- **FastMCP** with stateless Streamable HTTP at `/mcp`. Dependencies via **pip** (`requirements.txt`). Python ≥ 3.12.
- `server.py` defines the tools (`extract_text`, `split_pdf`, `merge_pdfs`, `search_text`); `main.py` mounts the MCP app alongside a static Starlette UI.

### servers/fetcher

- Node.js/TypeScript server using Playwright to fetch web pages; Streamable HTTP at `/mcp` and SSE at `/sse` on port 3000.

## Running locally

```bash
cd servers/weather
uv sync
set API_KEYS=test-key        # Windows (export on Linux/macOS)
uv run fastapi dev main.py

cd servers/pdf-tools
pip install -r requirements.txt
python main.py               # http://localhost:8000
```

## Deployment (mandatory standard, see DEPLOYMENT.md)

- Every MCP server is containerized and deployed to **Azure Container Apps**. Images are built with `az acr build`.
- Each server's `deploy.ps1` is a thin wrapper: a `$config` hashtable plus `Invoke-McpDeployment`. Put shared logic in `deploy/AcaDeploy.psm1`, never in a server folder.
- Deployment scripts must **always prompt to use an existing resource or create a new one** (subscription, resource group, environment, registry, app) and use the module's colored terminal UX (sections, status lines, arrow-key menus, spinners, review panel). `-NonInteractive` is for CI/testing only.
- Secrets are stored as Container Apps secrets (`secretref:`), never as plain env vars or in the repo.

## Conventions

- New servers go in `servers/<name>/` with a `Dockerfile`, `README.md`, `deploy.ps1` and a dependency file (`pyproject.toml` + `uv.lock` or `requirements.txt` for Python, `package.json` for Node).
- Expose Streamable HTTP at `/mcp`; SSE at `/sse` is optional. Match a server's existing transport setup when extending it.
- MCP tool functions are decorated with `@mcp.tool` (or `@mcp.tool()`) and include docstrings that serve as the tool description for clients.
- No shared code between servers — each is independently deployable.
