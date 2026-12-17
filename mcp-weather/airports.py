import csv
import io
import math
import time

import anyio
import httpx
from pydantic import BaseModel, Field


class Airport(BaseModel):
    code: str
    name: str
    latitude: float = Field(ge=-90, le=90)
    longitude: float = Field(ge=-180, le=180)


AIRPORTS_URL = "https://raw.githubusercontent.com/davidmegginson/ourairports-data/main/airports.csv"
_airports: list[Airport] = []
_loaded_at = 0.0
_lock = anyio.Lock()


async def get_airports() -> list[Airport]:
    global _airports, _loaded_at
    async with _lock:
        if _airports and time.monotonic() - _loaded_at < 86400:
            return _airports
        async with httpx.AsyncClient() as client:
            response = await client.get(AIRPORTS_URL, timeout=60)
            response.raise_for_status()
        airports = {}
        for row in csv.DictReader(io.StringIO(response.text)):
            code = row["icao_code"].strip().upper()
            if row["type"] not in {"small_airport", "medium_airport", "large_airport"}:
                continue
            if len(code) != 4 or not code.isascii() or not code.isalpha():
                continue
            airports[code] = Airport(
                code=code, name=row["name"],
                latitude=float(row["latitude_deg"]), longitude=float(row["longitude_deg"]),
            )
        if not airports:
            raise ValueError("The airport directory returned no valid airports.")
        _airports = list(airports.values())
        _loaded_at = time.monotonic()
        return _airports


def distance_km(latitude: float, longitude: float, airport: Airport) -> float:
    lat1, lat2 = map(math.radians, (latitude, airport.latitude))
    dlat = lat2 - lat1
    dlon = math.radians(airport.longitude - longitude)
    a = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2
    return 6371.0088 * 2 * math.asin(math.sqrt(min(1.0, a)))


def nearest_airports(latitude: float, longitude: float, airports: list[Airport]) -> list[tuple[Airport, float]]:
    distances = [(airport, distance_km(latitude, longitude, airport)) for airport in airports]
    return sorted(distances, key=lambda item: (item[1], item[0].code))[:3]
