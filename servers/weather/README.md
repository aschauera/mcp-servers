# Weather MCP server

This server uses live weather data to demonstrate two MCP features in one
workflow: **elicitation forms** collect missing information before the lookup,
and **MCP Apps** render the result as a weather widget inside the host.

## Try the demo

1. Connect a host that supports form elicitation and MCP Apps for the full demo
   (see [Running locally](#running-locally)).
2. Call `get_forecast` without arguments (`{}`). When the host shows a location
   form, enter `Salzburg`. If there are multiple matches, choose Salzburg,
   Austria from the list before the server fetches the forecast.
3. Look for an inline weather card with current conditions and a five-day
   forecast. To demonstrate cancellation, repeat the call and dismiss the form;
   the server stops without fetching weather.
4. For the aviation demo, call `get_aviation_weather` with the city or its
   coordinates. Select one of the three closest airports (name, ICAO code and
   distance) to see the raw METAR and TAF on a green-on-black MCDU-style display.
   The side keys are decorative; both reports are visible without pressing them.

**Elicitation forms:** The server sends an `elicitation/create` request with a
JSON Schema for either a text field or a list of choices. The host decides how
to present it and returns the user's response so the tool can continue.
See [how elicitation works](https://modelcontextprotocol.io/docs/2025-11-25/learn/client-concepts#elicitation)
and the [MCP elicitation specification](https://modelcontextprotocol.io/specification/2025-11-25/client/elicitation).

**MCP Apps:** The weather and aviation tools use HTML resources that
supporting hosts render inline. Form elicitation and widget rendering are
separate capabilities: a host can support one without the other.
See the [MCP Apps overview](https://modelcontextprotocol.io/extensions/apps/overview)
and the [MCP Apps specification (SEP-1865)](https://github.com/modelcontextprotocol/ext-apps/blob/main/specification/2026-01-26/apps.mdx).

## Tools

This MCP server supports Streamable HTTP (`/mcp`) and SSE (`/sse`) transports
with an API key, or stdio for local MCP clients. The weather tools call external APIs and require internet access.

Only these three tools are exposed (the former US-only tools and standalone
geocoder have been removed):

| Tool | Inputs | Output |
| --- | --- | --- |
| `get_current_weather` | `location` or `latitude` + `longitude` | Current modelled conditions |
| `get_forecast` | `location` or `latitude` + `longitude` | Current conditions and five daily forecasts |
| `get_aviation_weather` | Airport/city `location`, `latitude` + `longitude`, or reference airport `icao_code` | Raw METAR and TAF for the airport selected in the form or map |

All inputs are optional: with no input the tool requests a text elicitation
form. Enter a city/airport name or `latitude, longitude`; the aviation form also
accepts an ICAO code. Ambiguous city searches show a closed list of validated
locations. Aviation calls always require selection from the nearest three
airports before fetching reports. An ICAO code sets the search origin; it
does not skip selection. Decline/cancel stops the operation without fetching weather.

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

On clients without form elicitation, the non-aviation tools return `needs_input`
or `needs_selection` and choices for a conversational question. Retry city
selection with the original `location` plus `location_id`. The aviation tool
prefers elicitation. Without it, the aviation MCP App displays a schematic
map with ICAO codes and a selectable airport list. Choosing an airport loads
the raw reports in the same widget. The map uses no external tiles or scripts.
If the search origin is missing or ambiguous, supply coordinates or a reference
ICAO code to bring up the map. A client with neither capability can see the
airport options as text but cannot complete the selection.

Current weather and forecast tools declare the MCP Apps resource
`ui://weather/widget.html`. Supporting hosts show a condensed current-weather
card with weather icons and a five-day strip for forecasts. The widget honors
the host's initial light/dark theme and live theme changes, and uses the OS
theme if none is provided. No external scripts or widget network access are
required. Aviation weather uses `ui://weather/aviation-widget.html` to present
the unparsed reports, including any line breaks, with separate METAR and TAF
sections. Clients without MCP Apps still receive text and structured results
after selection.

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