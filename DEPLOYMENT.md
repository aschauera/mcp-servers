# Deployment standard

Every MCP server in this repo is **containerized** and **deployed to Azure Container
Apps (ACA)** through one shared deployment module. This document is the mandatory
standard for existing and new servers.

## Rules

1. **One directory per server.** Each MCP server lives in `servers/<name>/` and is
   independently buildable and deployable. Servers do not share code.
2. **Always containerized.** Each server folder contains a `Dockerfile` that runs the
   server over HTTP (Streamable HTTP at `/mcp`; SSE at `/sse` is optional) and binds
   to `0.0.0.0`.
3. **Always deployed to Azure Container Apps.** Images are built in Azure Container
   Registry with `az acr build` (no local Docker needed) and run as a Container App
   with external HTTPS ingress.
4. **Thin `deploy.ps1` per server.** Each server folder contains a `deploy.ps1` that
   only describes the server (port, resources, env vars, secrets, endpoints) and calls
   `Invoke-McpDeployment` from [`deploy/AcaDeploy.psm1`](deploy/AcaDeploy.psm1). Do not
   write custom deployment logic in a server folder; extend the shared module instead.
5. **Always prompt for existing or new resources.** Interactive deployments must ask,
   for every Azure resource (subscription, resource group, Container Apps environment,
   container registry and container app), whether to **use an existing resource or
   create a new one**. Values passed as parameters only pre-select a choice; they never
   skip the prompt. `-NonInteractive` exists for CI and automated testing only.
6. **Good terminal UX.** Deployment scripts use the shared module's terminal helpers:
   colored output (respecting `NO_COLOR` and redirected output), a banner, numbered
   sections, ✔ / ℹ / ⚠ / ✖ status lines, arrow-key menus with type-to-filter, spinners
   with elapsed time for long Azure calls, a review panel with a confirmation before
   any change, and a summary with endpoints and a sample MCP client config.
7. **Secrets are Container Apps secrets.** Keys and other secrets are never passed as
   plain environment variables or committed to the repo. The module stores them as ACA
   secrets and references them with `secretref:`. Generated secrets are shown once.
8. **Authentication.** Servers reachable from the internet should require an API key
   (for example the `x-api-key` header used by `servers/weather`).

## Prerequisites

- [PowerShell 7.2+](https://aka.ms/powershell) (`pwsh`) on Windows, macOS or Linux
- [Azure CLI](https://aka.ms/azcli) with the `containerapp` extension
  (`az extension add -n containerapp --upgrade`)
- Permission to create or update resources in the target subscription

## Deploying a server

```powershell
cd servers/weather
./deploy.ps1
```

The script walks through seven steps:

| Step | What happens |
| --- | --- |
| 1 Prerequisites | Checks `az`, the `Dockerfile` and the Azure login (runs `az login` if needed). |
| 2 Subscription | Pick the subscription. |
| 3 Resources | For each resource: use an existing one or create a new one (with region picker). Choosing an existing container app means *update*. |
| 4 Configuration | CPU, memory and replicas (current values when updating) and each secret: keep, generate or enter. |
| 5 Review | Shows the full plan and asks for confirmation. |
| 6 Deploy | Creates new resources, builds the image in ACR (tag `<timestamp>-<git sha>` and `latest`) and creates or updates the app. |
| 7 Verify | Polls the probe endpoint until it answers, then prints endpoints, generated secrets and a client config. |

### Parameters

All server `deploy.ps1` scripts accept the same parameters:

| Parameter | Purpose |
| --- | --- |
| `-SubscriptionId` | Pre-select the subscription. |
| `-Location` | Region for new resources (required for new resources with `-NonInteractive`). |
| `-ResourceGroup` | Pre-select or name the resource group. |
| `-Environment` | Pre-select or name the Container Apps environment. |
| `-Registry` | Pre-select or name the container registry. |
| `-AppName` | Pre-select or name the container app (defaults to the server's default name). |
| `-NonInteractive` | No prompts, for CI and testing. Named resources that don't exist are created. Secrets come from environment variables with the same name, otherwise the current value is kept (or generated if allowed). |

Example (CI redeploy of the weather server):

```powershell
./servers/weather/deploy.ps1 -NonInteractive -ResourceGroup mcpservers -Environment mcp `
    -Registry ca87684bab02acr -AppName aschi-weather-mcp
```

## Adding a new server

1. Create `servers/<name>/` with the server code, a `Dockerfile` and a `README.md`
   (dependencies in `pyproject.toml` + `uv.lock` or `requirements.txt` for Python,
   `package.json` for Node).
2. Expose Streamable HTTP at `/mcp` (and optionally SSE at `/sse`) on a fixed port.
3. Copy `servers/weather/deploy.ps1` and adjust the `$config` hashtable:

   ```powershell
   $config = @{
       Name           = 'My MCP'                # banner title
       SourcePath     = $PSScriptRoot           # folder with the Dockerfile
       DefaultAppName = 'mcp-my-server'         # default app and image name
       Port           = 8000                    # container port
       Cpu            = 0.5                     # defaults for new apps
       Memory         = '1Gi'
       MinReplicas    = 0
       MaxReplicas    = 3
       EnvVars        = @{ LOG_LEVEL = 'info' } # plain settings only
       Secrets        = @(                      # stored as ACA secrets
           @{ Name = 'API_KEYS'; Description = 'accepted API keys'; Generate = $true }
       )
       AuthHeader     = 'x-api-key'             # optional, used in the client config
       Endpoints      = @(
           @{ Label = 'Streamable HTTP'; Path = '/mcp'; Probe = $true }
       )
   }
   ```

   The endpoint marked `Probe` must answer with a status below 500 (a 401/403 without
   a key is fine).
4. Add the server to the table in the root [README.md](README.md).

## Current deployments

| Server | Container app | Notes |
| --- | --- | --- |
| `servers/weather` | `aschi-weather-mcp` (resource group `mcpservers`, environment `mcp`) | API-key protected |
| `servers/pdf-tools` | not deployed | no authentication |
| `servers/fetcher` | not deployed | no authentication; needs 1 vCPU / 2Gi |
