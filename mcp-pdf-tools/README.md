# pdf-tool-mcp

Minimal FastMCP PDF server with a static React widget, sample PDF, and HTTP-friendly deployment setup.

## Run locally

1. Install dependencies:
   `pip install -r requirements.txt`
2. Start the HTTP app:
   `python main.py`
3. Open `http://localhost:8000/` for the widget.

The sample PDF is served from `/assets/sample.pdf` and the MCP endpoint is mounted at `/mcp` using stateless streamable HTTP.

## Docker

```
docker build -t pdf-tool-mcp .
docker run --rm -p 8000:8000 -e PORT=8000 pdf-tool-mcp
```
