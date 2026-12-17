# MCP servers

MCP (Model Context Protocol) server implementations for Copilot Studio, GitHub Copilot
and other MCP clients. Every server lives in its own directory, is containerized and is
deployed to Azure Container Apps using the shared deployment standard.

## Repository layout

| Path | Contents |
| --- | --- |
| [`servers/weather`](servers/weather) | Worldwide weather (current, forecast, METAR/TAF) with location forms and an MCP Apps widget. Python, Streamable HTTP + SSE, API key. |
| [`servers/pdf-tools`](servers/pdf-tools) | Extract, split, merge and search PDFs. Python FastMCP, Streamable HTTP, web UI. |
| [`servers/fetcher`](servers/fetcher) | Fetch web pages with Playwright and return clean content. Node.js, Streamable HTTP + SSE. |
| [`deploy`](deploy) | Shared Azure Container Apps deployment module (`AcaDeploy.psm1`). |
| [`tools/a365`](tools/a365) | Script to register an MCP server with Microsoft Agent 365. |

## Deploying

Every server is deployed the same way (PowerShell 7.2+ and Azure CLI required):

```powershell
cd servers/<name>
./deploy.ps1
```

The script prompts for each Azure resource (use existing or create new), builds the
image in Azure Container Registry and deploys it to a Container App. See
[DEPLOYMENT.md](DEPLOYMENT.md) for the mandatory standard and how to add a new server.

## Running locally

See the README in each server directory.
