import logging
import re
from pathlib import Path
from typing import Any
from weakref import WeakKeyDictionary

import anyio
import httpx
from mcp.server.fastmcp import Context, FastMCP
from mcp.server.session import ServerSession
from mcp.types import CallToolResult, TextContent, ToolAnnotations
from pydantic import BaseModel, Field

from airports import Airport, get_airports, nearest_airports

mcp = FastMCP("weather")
logger = logging.getLogger(__name__)
OPEN_METEO_GEOCODING_API = "https://geocoding-api.open-meteo.com/v1/search"
OPEN_METEO_FORECAST_API = "https://api.open-meteo.com/v1/forecast"
AVIATION_WEATHER_API = "https://aviationweather.gov/api/data"
UI_URI = "ui://weather/widget.html"
READ_ONLY = ToolAnnotations(readOnlyHint=True, destructiveHint=False, openWorldHint=True)
_elicitation_locks: WeakKeyDictionary[ServerSession, anyio.Lock] = WeakKeyDictionary()


class Location(BaseModel):
    latitude: float = Field(ge=-90, le=90, allow_inf_nan=False)
    longitude: float = Field(ge=-180, le=180, allow_inf_nan=False)
    name: str


class SearchLocation(Location):
    id: int
    country: str = ""
    admin1: str = ""
    admin2: str = ""

    def label(self) -> str:
        return ", ".join(dict.fromkeys(p for p in (self.name, self.admin2, self.admin1, self.country) if p))


class SearchResults(BaseModel):
    results: list[SearchLocation] = Field(default_factory=list)


class CurrentWeather(BaseModel):
    time: str
    temperature_2m: float | None
    apparent_temperature: float | None
    relative_humidity_2m: float | None
    weather_code: int | None
    wind_speed_10m: float | None
    is_day: int


class DailyWeather(BaseModel):
    time: list[str]
    weather_code: list[int | None]
    temperature_2m_max: list[float | None]
    temperature_2m_min: list[float | None]
    precipitation_probability_max: list[int | None]
    wind_speed_10m_max: list[float | None]


class WeatherResponse(BaseModel):
    timezone: str
    current: CurrentWeather
    daily: DailyWeather | None = None


def result(status: str, message: str, **data: Any) -> CallToolResult:
    return CallToolResult(
        content=[TextContent(type="text", text=message)],
        structuredContent={"status": status, "message": message, **data},
    )


async def request_json(url: str, params: dict[str, Any], attempts: int = 3) -> Any:
    host = httpx.URL(url).host
    for attempt in range(1, attempts + 1):
        try:
            async with httpx.AsyncClient(transport=httpx.AsyncHTTPTransport(retries=1)) as client:
                response = await client.get(url, params=params, timeout=30)
            response.raise_for_status()
            return response.json()
        except httpx.TransportError as error:
            logger.warning("GET %s attempt %d/%d failed: %r", host, attempt, attempts, error)
            # Transport errors are often message-less; retry the idempotent GET and report the type.
            if attempt == attempts:
                raise RuntimeError(
                    f"Could not reach {host} after {attempts} attempts ({type(error).__name__}: {error or 'no details'})."
                ) from error
            await anyio.sleep(0.5 * attempt)
        except httpx.HTTPStatusError as error:
            raise RuntimeError(f"{host} returned HTTP {error.response.status_code}.") from error


def supports_form_elicitation(ctx: Context) -> bool:
    params = ctx.session.client_params
    if params is None or params.capabilities.elicitation is None:
        return False
    capability = params.capabilities.elicitation.model_dump(exclude_none=True)
    return "form" in capability or "url" not in capability


async def ask(ctx: Context, message: str, field: str, choices: list[str] | None = None) -> str | CallToolResult:
    if not supports_form_elicitation(ctx):
        return result(
            "needs_selection" if choices else "needs_input",
            message + " Ask the user and retry with their selected location_id or icao_code, or location/coordinates.",
            choices=choices or [],
        )
    property_schema: dict[str, Any] = {
        "type": "string", "title": field.replace("_", " ").title(), "description": message
    }
    if choices is not None:
        property_schema["enum"] = choices
    # Hosts allow only one pending form per session, including parallel tool calls.
    lock = _elicitation_locks.setdefault(ctx.session, anyio.Lock())
    async with lock:
        response = await ctx.session.elicit(
            message=message,
            requestedSchema={"type": "object", "properties": {field: property_schema}, "required": [field]},
            related_request_id=ctx.request_context.request_id,
        )
    if response.action != "accept":
        return result(response.action, f"Selection {response.action}; no weather was fetched.")
    value = response.content.get(field) if response.content else None
    if not isinstance(value, str) or not value.strip():
        raise ValueError("A non-empty location or selection is required.")
    if choices is not None and value not in choices:
        raise ValueError("The selection is not one of the offered choices.")
    return value.strip()


def coordinates(latitude: float | None, longitude: float | None, location: str | None) -> Location | None:
    if latitude is None and longitude is None:
        return None
    if latitude is None or longitude is None:
        raise ValueError("Provide both latitude and longitude.")
    if location:
        raise ValueError("Provide coordinates or a location name, not both.")
    return Location(latitude=latitude, longitude=longitude, name=f"{latitude}, {longitude}")


async def resolve_location(
    ctx: Context, location: str | None, latitude: float | None, longitude: float | None,
    location_id: int | None = None,
) -> Location | CallToolResult:
    point = coordinates(latitude, longitude, location)
    if point:
        if location_id is not None:
            raise ValueError("location_id applies only to a location search.")
        return point
    if not location or not location.strip():
        location = await ask(ctx, "Enter a city/location name or latitude, longitude.", "location")
        if isinstance(location, CallToolResult):
            return location
    if re.fullmatch(r"\s*[+-]?\d+(?:\.\d+)?\s*,\s*[+-]?\d+(?:\.\d+)?\s*", location):
        lat, lon = map(float, location.split(","))
        return Location(latitude=lat, longitude=lon, name=location)
    data = await request_json(
        OPEN_METEO_GEOCODING_API, {"name": location.strip(), "count": 20, "language": "en", "format": "json"}
    )
    matches = SearchResults.model_validate(data).results
    if not matches:
        return result("not_found", f"No locations found for '{location}'. Try a more specific name.")
    choices = {f"{item.label()} (ID: {item.id})": item for item in matches}
    if location_id is not None:
        selected = next((item for item in matches if item.id == location_id), None)
        if selected is None:
            raise ValueError("location_id is not in the validated search results.")
    elif len(choices) == 1:
        selected = next(iter(choices.values()))
    else:
        choice = await ask(ctx, f"Multiple locations match '{location}'. Choose one.", "location", list(choices))
        if isinstance(choice, CallToolResult):
            return choice
        selected = choices[choice]
    return Location(latitude=selected.latitude, longitude=selected.longitude, name=selected.label())


async def weather_result(point: Location, forecast: bool) -> CallToolResult:
    params: dict[str, Any] = {
        "latitude": point.latitude, "longitude": point.longitude, "timezone": "auto",
        "temperature_unit": "celsius", "wind_speed_unit": "kmh",
        "current": "temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,wind_speed_10m,is_day",
    }
    if forecast:
        params.update(
            daily="weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,wind_speed_10m_max",
            forecast_days=5,
        )
    weather = WeatherResponse.model_validate(await request_json(OPEN_METEO_FORECAST_API, params))
    days = []
    if forecast:
        if weather.daily is None:
            raise ValueError("The provider returned no daily forecast.")
        daily = weather.daily
        for date, code, high, low, rain, wind in zip(
            daily.time, daily.weather_code, daily.temperature_2m_max, daily.temperature_2m_min,
            daily.precipitation_probability_max, daily.wind_speed_10m_max, strict=True,
        ):
            days.append(dict(date=date, weather_code=code, high=high, low=low, rain=rain, wind=wind))
        if len(days) != 5:
            raise ValueError("The provider did not return the requested five-day forecast.")
    current = weather.current
    message = (
        f"Weather for {point.name} ({weather.timezone}) at {current.time}: "
        f"{current.temperature_2m if current.temperature_2m is not None else 'unavailable'} C; "
        f"wind {current.wind_speed_10m if current.wind_speed_10m is not None else 'unavailable'} km/h. "
        "Source: Open-Meteo (modelled current conditions)."
    )
    for day in days:
        message += f"\n{day['date']}: high {day['high']} C, low {day['low']} C; rain {day['rain']}%; wind {day['wind']} km/h."
    return result(
        "ok", message, location=point.model_dump(), timezone=weather.timezone,
        current=current.model_dump(), days=days, units={"temperature": "C", "wind": "km/h"},
    )


@mcp.tool(annotations=READ_ONLY, meta={"ui": {"resourceUri": UI_URI}})
async def get_current_weather(
    ctx: Context, location: str | None = None, latitude: float | None = None,
    longitude: float | None = None, location_id: int | None = None,
) -> CallToolResult:
    """Get current modelled weather worldwide by coordinates or city name.

    Missing input and ambiguous names are resolved with user elicitation.
    location_id is only for retrying a user-selected validated location.
    """
    point = await resolve_location(ctx, location, latitude, longitude, location_id)
    return point if isinstance(point, CallToolResult) else await weather_result(point, False)


@mcp.tool(annotations=READ_ONLY, meta={"ui": {"resourceUri": UI_URI}})
async def get_forecast(
    ctx: Context, location: str | None = None, latitude: float | None = None,
    longitude: float | None = None, location_id: int | None = None,
) -> CallToolResult:
    """Get current conditions and a five-day forecast worldwide by coordinates or city name.

    Missing input and ambiguous names are resolved with user elicitation.
    location_id is only for retrying a user-selected validated location.
    """
    point = await resolve_location(ctx, location, latitude, longitude, location_id)
    return point if isinstance(point, CallToolResult) else await weather_result(point, True)


async def choose_airport(
    ctx: Context, location: str | None, latitude: float | None, longitude: float | None,
    icao_code: str | None, location_id: int | None,
) -> Airport | CallToolResult:
    if icao_code is not None and (location or latitude is not None or longitude is not None or location_id is not None):
        raise ValueError("Provide an ICAO code or location/coordinates, not both.")
    coordinates(latitude, longitude, location)
    if icao_code is None and not location and latitude is None and longitude is None:
        location = await ask(ctx, "Enter an ICAO code, airport/city name, or latitude, longitude.", "location")
        if isinstance(location, CallToolResult):
            return location
    airports = await get_airports()
    if icao_code is not None:
        code = icao_code.strip().upper()
        selected = next((airport for airport in airports if airport.code == code), None)
        if selected is None:
            raise ValueError("ICAO code is not in the validated airport directory.")
        return selected
    # A directory match distinguishes codes from four-letter city names.
    code_match = next((a for a in airports if location and a.code == location.strip().upper()), None)
    if code_match:
        return code_match
    named = [a for a in airports if location and location.casefold().strip() in a.name.casefold()]
    exact = [a for a in named if a.name.casefold() == location.casefold().strip()] if location else []
    airport_query = bool(location and re.search(r"\b(airport|airfield|aerodrome)\b", location, re.I))
    point = None
    if not exact and not airport_query:
        point = await resolve_location(ctx, location, latitude, longitude, location_id)
        if isinstance(point, CallToolResult) and (
            point.structuredContent is None or point.structuredContent["status"] != "not_found"
        ):
            return point
    if named and (point is None or isinstance(point, CallToolResult)):
        matches = exact or named
        if len(matches) == 1:
            airport = matches[0]
        else:
            choices = {f"{a.code} - {a.name}": a for a in matches}
            choice = await ask(ctx, "Choose the matching airport.", "airport", list(choices))
            if isinstance(choice, CallToolResult):
                return choice
            airport = choices[choice]
        point = Location(latitude=airport.latitude, longitude=airport.longitude, name=airport.name)
    elif point is None:
        point = await resolve_location(ctx, location, latitude, longitude, location_id)
    if isinstance(point, CallToolResult):
        return point
    nearest = nearest_airports(point.latitude, point.longitude, airports)
    choices = {f"{a.code} - {a.name} ({distance:.1f} km)": a for a, distance in nearest}
    choice = await ask(ctx, f"Choose one of the three nearest airports to {point.name}.", "airport", list(choices))
    return choice if isinstance(choice, CallToolResult) else choices[choice]


@mcp.tool(annotations=READ_ONLY)
async def get_aviation_weather(
    ctx: Context, icao_code: str | None = None, location: str | None = None,
    latitude: float | None = None, longitude: float | None = None, location_id: int | None = None,
) -> CallToolResult:
    """Get the latest available METAR and TAF by ICAO code, airport/city name, or coordinates.

    Names and coordinates prompt with the three nearest validated airports.
    Reporting coverage varies; a valid airport may not publish METAR or TAF.
    On clients without forms ask the user to choose and retry using icao_code only.
    """
    airport = await choose_airport(ctx, location, latitude, longitude, icao_code, location_id)
    if isinstance(airport, CallToolResult):
        return airport
    reports = {}
    async with httpx.AsyncClient() as client:
        for product in ("metar", "taf"):
            response = await client.get(
                f"{AVIATION_WEATHER_API}/{product}", params={"ids": airport.code, "format": "raw"}, timeout=30
            )
            response.raise_for_status()
            reports[product] = response.text.strip() or None
    message = f"{airport.code} - {airport.name}"
    for product, report in reports.items():
        message += f"\n{product.upper()}: {report or 'No report currently available.'}"
    return result("ok", message, airport=airport.model_dump(), **reports)


@mcp.resource(UI_URI, mime_type="text/html;profile=mcp-app", meta={"ui": {"prefersBorder": True}})
def weather_widget() -> str:
    """Condensed, theme-aware current weather and forecast widget."""
    return Path(__file__).with_name("weather-widget.html").read_text(encoding="utf-8")


if __name__ == "__main__":
    mcp.run(transport="stdio")
