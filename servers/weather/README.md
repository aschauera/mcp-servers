# Weather MCP server

This MCP server supports Streamable HTTP (`/mcp`) and SSE (`/sse`) transports
with an API key, or stdio for local MCP clients. The weather tools call external APIs and require internet access.
## Tools

Only these three tools are exposed (the former US-only tools and standalone
geocoder have been removed):

| Tool | Inputs | Output |
| --- | --- | --- |
| `get_current_weather` | `location` or `latitude` + `longitude` | Current modelled conditions |
| `get_forecast` | `location` or `latitude` + `longitude` | Current conditions and five daily forecasts |
| `get_aviation_weather` | `icao_code`, airport/city `location`, or `latitude` + `longitude` | Latest available METAR and TAF |

All inputs are optional: with no input the tool requests a text elicitation
form. Enter a city/airport name or `latitude, longitude`; the aviation form also
accepts an ICAO code. Ambiguous city searches show a closed list of validated
locations. Airport/city names and coordinates show the nearest three airports,
with ICAO codes, names, and distances. An explicitly supplied ICAO code is
validated against the airport directory without a picker. Decline/cancel stops
the operation without fetching weather.

City searches use
[Open-Meteo's geocoding API](https://open-meteo.com/en/docs/geocoding-api)
(location data from [GeoNames](https://www.geonames.org/)). Weather comes from
[Open-Meteo](https://open-meteo.com/). Searches return up to 20 matches.
Temperatures are Celsius and winds are km/h. Current conditions are weather
model estimates, not necessarily station observations.

Airports come from the [OurAirports worldwide directory](https://ourairports.com/data/),
cached in memory for 24 hours. Closed facilities and entries without ICAO codes
are excluded. Nearest means great-circle distance, not suitability for flight.
METAR/TAF come from [AviationWeather.gov](https://aviationweather.gov/data/api/);
not all airports publish both reports. Missing reports are identified explicitly.
These tools are for demos/information, not flight planning.

On clients without form elicitation, tools return `needs_input` or
`needs_selection` and choices for a conversational question. Retry city
selection with the original `location` plus `location_id`; retry airport
selection with `icao_code` only.

Current weather and forecast tools declare an
[MCP Apps](https://modelcontextprotocol.io/extensions/apps/overview) resource:
`ui://weather/widget.html`. Supporting hosts show a condensed current-weather
card with weather icons and a five-day strip for forecasts. The widget honors
the host's initial light/dark theme and live theme changes, and uses the OS
theme if none is provided. No external scripts or widget network access are
required. Clients without MCP Apps still receive text and structured results.

The free Open-Meteo API is for non-commercial use and is subject to rate limits
and attribution requirements; see its [terms](https://open-meteo.com/en/terms)
and [licence](https://open-meteo.com/en/licence) before use.

Run the forecast tests from `servers/weather` with:

```bash
uv run python -m unittest -v test_weather
```

## Running locally

Prerequisites:
* Python 3.13 or later (uv can install it)
* [uv](https://docs.astral.sh/uv/getting-started/installation/)

From the `servers/weather` directory, install dependencies:

```bash
uv sync
```

### HTTP server (Streamable HTTP and SSE)

Set a local API key and start the server:

```powershell
# Windows PowerShell
$env:API_KEYS = "local-demo-key"
uv run python main.py
```

```bash
# Linux/macOS
export API_KEYS=local-demo-key
uv run python main.py
```

The server listens on `http://127.0.0.1:8000/mcp` (Streamable HTTP, stateful
so elicitation forms work) and `http://127.0.0.1:8000/sse` (SSE). Both require
the `x-api-key` header. It does not reload, so
breakpoints remain usable. Use a demo key only locally. For hot reload instead,
run `uv run fastapi dev main.py`.

VS Code MCP configuration (`.vscode/mcp.json`):

```json
{
    "inputs": [
        {
            "type": "promptString",
            "id": "weather-api-key",
            "description": "Weather API Key",
            "password": true
        }
    ],
    "servers": {
        "weather-http": {
            "type": "http",
            "url": "http://127.0.0.1:8000/mcp",
            "headers": {
                "x-api-key": "${input:weather-api-key}"
            }
        },
        "weather-sse": {
            "type": "sse",
            "url": "http://127.0.0.1:8000/sse",
            "headers": {
                "x-api-key": "${input:weather-api-key}"
            }
        }
    }
}
```

Enter the same key when VS Code prompts for it.

To debug the SSE server, install the VS Code Python Debugger extension, select
the Python interpreter in `servers/weather/.venv`, and use this launch
configuration (assuming the repository root is the workspace):

```json
{
    "version": "0.2.0",
    "configurations": [
        {
            "name": "Weather MCP (SSE)",
            "type": "debugpy",
            "request": "launch",
            "program": "${workspaceFolder}/servers/weather/main.py",
            "cwd": "${workspaceFolder}/servers/weather",
            "env": {
                "API_KEYS": "local-demo-key"
            },
            "console": "integratedTerminal"
        }
    ]
}
```

Start the debugger, then connect the SSE client with the configured key.

### Stdio server

For a local MCP client, stdio does not need an HTTP server or API key. Replace
the placeholder with the absolute path to the `servers/weather` directory:

```json
{
    "servers": {
        "weather-stdio": {
            "type": "stdio",
            "command": "uv",
            "args": ["run", "--directory", "<absolute-path-to-servers/weather>", "python", "weather.py"]
        }
    }
}
```

The client starts and stops the server. In JSON, escape backslashes in Windows
paths (for example, `C:\\repos\\mcp-servers\\servers\\weather`).

## Deploy to Azure Container Apps

Deployment follows the repo standard in [DEPLOYMENT.md](../../DEPLOYMENT.md). From this directory run:

```powershell
./deploy.ps1
```

The script prompts for the subscription, resource group, Container Apps environment,
container registry and container app (each existing or new), builds the image in ACR,
stores `API_KEYS` as a Container Apps secret (keep, generate or enter) and verifies
`/mcp`. It prints the Streamable HTTP (`/mcp`) and SSE (`/sse`) URLs and a client config.

Redeploy the existing demo app without prompts (CI):

```powershell
./deploy.ps1 -NonInteractive -ResourceGroup mcpservers -Environment mcp -Registry ca87684bab02acr -AppName aschi-weather-mcp
```