# Copilot Instructions

## Architecture

This is a monorepo of independent MCP (Model Context Protocol) server implementations designed for use with **Copilot Studio** and other MCP-compatible clients. Each subdirectory (`mcp-weather/`, `mcp-pdf-tools/`, etc.) is a self-contained Python server with its own dependencies, Dockerfile, and README.

### mcp-weather

- Uses the **low-level `mcp` SDK** with FastAPI for SSE transport and API-key authentication (`x-api-key` header, keys from `API_KEYS` env var).
- Dependency management via **uv** (`pyproject.toml` + `uv.lock`). Python ≥ 3.13.
- Tools: `get_alerts`, `get_forecast`, `geocode_location`, `get_aviation_weather`.
- Deployed to Azure Container Apps.

### mcp-pdf-tools

- Uses the **FastMCP** high-level framework with streamable-HTTP transport (stateless).
- Dependency management via **pip** (`requirements.txt`). Python ≥ 3.12.
- `server.py` defines MCP tools; `main.py` mounts the MCP app alongside a static Starlette UI.
- Tools: `extract_text`, `split_pdf`, `merge_pdfs`, `search_text`.

## Running Locally

### mcp-weather

```bash
cd mcp-weather
uv venv && uv sync
set API_KEYS=test-key        # Windows
uv run fastapi dev main.py
```

### mcp-pdf-tools

```bash
cd mcp-pdf-tools
pip install -r requirements.txt
python main.py               # serves on http://localhost:8000
```

## Docker

Both servers use slim Python base images and expose port 8000:

```bash
docker build -t <name> .
docker run --rm -p 8000:8000 <name>
```

## Conventions

- Each MCP server lives in its own top-level directory prefixed with `mcp-`.
- MCP tool functions are decorated with `@mcp.tool` (or `@mcp.tool()`) and include docstrings that serve as the tool description for clients.
- Transport choice differs per server: SSE for mcp-weather, streamable-HTTP for mcp-pdf-tools. Match the existing pattern when extending a server.
- No shared code between servers — each is independently deployable.
- When adding a new server, include a `Dockerfile`, `README.md`, and appropriate dependency file (`pyproject.toml` for uv or `requirements.txt` for pip).
