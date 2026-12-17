import asyncio
import unittest
from unittest.mock import AsyncMock, patch

import httpx
from mcp.shared.memory import create_connected_server_and_client_session
from mcp.types import ElicitResult

import weather
import airports
from airports import Airport, nearest_airports

VIENNA = dict(id=1, name="Vienna", country="Austria", latitude=48.2, longitude=16.3)
VIRGINIA = dict(id=2, name="Vienna", country="United States", admin1="Virginia", latitude=38.9, longitude=-77.2)
CURRENT = dict(time="2026-11-23T12:00", temperature_2m=12, apparent_temperature=10,
               relative_humidity_2m=65, weather_code=3, wind_speed_10m=15, is_day=1)
FORECAST = dict(time=[f"2026-11-{day}" for day in range(23, 28)], weather_code=[3]*5,
                temperature_2m_max=[12]*5, temperature_2m_min=[3]*5,
                precipitation_probability_max=[30]*5, wind_speed_10m_max=[15]*5)
DATA = dict(timezone="Europe/Vienna", current=CURRENT, daily=FORECAST)
AIRPORTS = [
    Airport(code="LOWW", name="Vienna International Airport", latitude=48.1, longitude=16.6),
    Airport(code="LOAN", name="Wiener Neustadt East Airport", latitude=47.84, longitude=16.26),
    Airport(code="LOAV", name="Voslau Airport", latitude=47.96, longitude=16.26),
    Airport(code="EGLL", name="London Heathrow Airport", latitude=51.47, longitude=-0.45),
]


class WeatherTests(unittest.IsolatedAsyncioTestCase):
    async def test_missing_input_and_ambiguous_location_elicit(self):
        forms = []

        async def elicit(context, params):
            schema = params.requestedSchema["properties"]["location"]
            forms.append(schema)
            choice = schema["enum"][1] if "enum" in schema else "Vienna"
            return ElicitResult(action="accept", content={"location": choice})

        no_country = dict(id=3, name="Vienna", admin2="Spitsbergen", latitude=78.0, longitude=15.0)
        request = AsyncMock(side_effect=[{"results": [VIENNA, VIRGINIA, no_country]}, DATA])
        with patch.object(weather, "request_json", request):
            async with create_connected_server_and_client_session(weather.mcp._mcp_server, elicitation_callback=elicit) as client:
                result = await client.call_tool("get_current_weather", {})
        self.assertFalse(result.isError)
        self.assertNotIn("enum", forms[0])
        self.assertEqual(len(forms[1]["enum"]), 3)
        self.assertEqual(result.structuredContent["location"]["longitude"], -77.2)
        self.assertEqual(request.await_args_list[1].args[1]["latitude"], 38.9)

    async def test_coordinates_and_five_day_forecast(self):
        with patch.object(weather, "request_json", AsyncMock(return_value=DATA)) as request:
            async with create_connected_server_and_client_session(weather.mcp._mcp_server) as client:
                result = await client.call_tool("get_forecast", {"latitude": 48.2, "longitude": 16.3})
        self.assertFalse(result.isError)
        self.assertEqual(len(result.structuredContent["days"]), 5)
        self.assertIn("current", result.structuredContent)
        self.assertEqual(request.await_args.args[0], weather.OPEN_METEO_FORECAST_API)

    async def test_cancel_and_invalid_selection_do_not_fetch_weather(self):
        for action in ("decline", "cancel", "invalid"):
            async def elicit(context, params):
                return ElicitResult(action="accept", content={"location": "invented"}) if action == "invalid" else ElicitResult(action=action)
            request = AsyncMock(return_value={"results": [VIENNA, VIRGINIA]})
            with self.subTest(action=action), patch.object(weather, "request_json", request):
                async with create_connected_server_and_client_session(weather.mcp._mcp_server, elicitation_callback=elicit) as client:
                    result = await client.call_tool("get_forecast", {"location": "Vienna"})
                self.assertEqual(result.isError, action == "invalid")
                self.assertEqual(request.await_count, 1)

    async def test_invalid_coordinates_rejected_before_network(self):
        with patch.object(weather, "request_json", AsyncMock()) as request:
            async with create_connected_server_and_client_session(weather.mcp._mcp_server) as client:
                for arguments in ({"latitude": 90}, {"latitude": 91, "longitude": 1},
                                  {"latitude": 1, "longitude": 2, "location": "Vienna"}):
                    result = await client.call_tool("get_forecast", arguments)
                    self.assertTrue(result.isError)
        request.assert_not_awaited()

    async def test_fallback_validated_location_retry(self):
        request = AsyncMock(side_effect=[{"results": [VIENNA, VIRGINIA]}, {"results": [VIENNA, VIRGINIA]}, DATA])
        with patch.object(weather, "request_json", request):
            async with create_connected_server_and_client_session(weather.mcp._mcp_server) as client:
                first = await client.call_tool("get_forecast", {"location": "Vienna"})
                second = await client.call_tool("get_forecast", {"location": "Vienna", "location_id": 2})
        self.assertEqual(first.structuredContent["status"], "needs_selection")
        self.assertEqual(len(first.structuredContent["choices"]), 2)
        self.assertFalse(second.isError)

    async def test_nearest_three_airport_form_and_reports(self):
        forms = []
        requests = []
        raw = {
            "metar": "LOAV 231200Z 09005KT CAVOK\n",
            "taf": "TAF LOAV 231100Z 2312/2412 CAVOK\n  BECMG 2316/2318 30008KT\n",
        }

        async def elicit(context, params):
            self.assertEqual(requests, [])
            options = params.requestedSchema["properties"]["airport"]["enum"]
            forms.append(options)
            return ElicitResult(action="accept", content={"airport": options[1]})

        def response(request):
            product = request.url.path.rsplit("/", 1)[-1]
            requests.append(product)
            self.assertEqual(request.url.params["ids"], "LOAV")
            self.assertEqual(request.url.params["format"], "raw")
            return httpx.Response(200, text=raw[product])

        client = httpx.AsyncClient(transport=httpx.MockTransport(response))
        with patch.object(weather, "get_airports", AsyncMock(return_value=AIRPORTS)), patch.object(weather.httpx, "AsyncClient", return_value=client):
            async with create_connected_server_and_client_session(weather.mcp._mcp_server, elicitation_callback=elicit) as session:
                result = await session.call_tool("get_aviation_weather", {"latitude": 48.2, "longitude": 16.3})
        self.assertFalse(result.isError)
        self.assertEqual(len(forms), 1)
        expected = nearest_airports(48.2, 16.3, AIRPORTS)
        self.assertEqual(len(forms[0]), 3)
        for option, (airport, _) in zip(forms[0], expected, strict=True):
            self.assertIn(f"{airport.code} - {airport.name}", option)
        self.assertEqual(requests, ["metar", "taf"])
        for product, report in raw.items():
            self.assertEqual(result.structuredContent[product], report)
            self.assertIn(report, result.content[0].text)

    async def test_aviation_reports_cannot_bypass_airport_form(self):
        async def decline(context, params):
            options = params.requestedSchema["properties"]["airport"]["enum"]
            self.assertEqual(len(options), 3)
            self.assertTrue(options[0].startswith("LOWW - Vienna International Airport"))
            return ElicitResult(action="decline")

        airports_mock = AsyncMock(return_value=AIRPORTS)
        with patch.object(weather, "get_airports", airports_mock), patch.object(weather.httpx, "AsyncClient") as http:
            async with create_connected_server_and_client_session(weather.mcp._mcp_server, elicitation_callback=decline) as client:
                for args in ({"icao_code": "LOWW"}, {"location": "LOWW"}):
                    with self.subTest(args=args):
                        result = await client.call_tool("get_aviation_weather", args)
                        self.assertEqual(result.structuredContent["status"], "decline")
            http.assert_not_called()

    async def test_airport_map_fallback_fetches_only_after_valid_selection(self):
        requests = []

        def respond(request):
            requests.append(request.url.params["ids"])
            return httpx.Response(200, text="LOAV RAW")

        http = httpx.AsyncClient(transport=httpx.MockTransport(respond))
        with patch.object(weather, "get_airports", AsyncMock(return_value=AIRPORTS)), patch.object(weather.httpx, "AsyncClient", return_value=http):
            async with create_connected_server_and_client_session(weather.mcp._mcp_server) as client:
                first = await client.call_tool("get_aviation_weather", {"icao_code": "LOWW"})
                data = first.structuredContent
                self.assertEqual(data["status"], "select_airport")
                self.assertEqual([airport["code"] for airport in data["airports"]], ["LOWW", "LOAV", "LOAN"])
                self.assertEqual(data["airports"][1]["longitude"], 16.26)
                invalid = await client.call_tool("select_aviation_airport", {"icao_code": "EGLL", "origin": data["origin"]})
                self.assertTrue(invalid.isError)
                self.assertEqual(requests, [])
                selected = await client.call_tool("select_aviation_airport", {"icao_code": "LOAV", "origin": data["origin"]})
                self.assertEqual(selected.structuredContent["metar"], "LOAV RAW")
                self.assertEqual(requests, ["LOAV", "LOAV"])

    async def test_airport_name_and_missing_input(self):
        forms = []

        async def elicit(context, params):
            field = next(iter(params.requestedSchema["properties"]))
            prop = params.requestedSchema["properties"][field]
            forms.append(prop)
            return ElicitResult(action="accept", content={field: prop["enum"][0] if "enum" in prop else "London Heathrow Airport"})

        client = httpx.AsyncClient(transport=httpx.MockTransport(lambda req: httpx.Response(204, request=req)))
        with patch.object(weather, "get_airports", AsyncMock(return_value=AIRPORTS)), patch.object(weather.httpx, "AsyncClient", return_value=client):
            async with create_connected_server_and_client_session(weather.mcp._mcp_server, elicitation_callback=elicit) as session:
                result = await session.call_tool("get_aviation_weather", {})
        self.assertNotIn("enum", forms[0])
        self.assertEqual(len(forms[1]["enum"]), 3)
        self.assertEqual(result.structuredContent["airport"]["code"], "EGLL")
        self.assertIsNone(result.structuredContent["metar"])

    async def test_airport_directory_filters_and_coordinate_order(self):
        csv = (
            "icao_code,type,name,latitude_deg,longitude_deg\n"
            "LOWW,large_airport,Vienna,48.1,16.6\n"
            "ABCD,closed,Closed,1,2\n"
            "1234,small_airport,Invalid,1,2\n"
        )
        client = httpx.AsyncClient(transport=httpx.MockTransport(lambda req: httpx.Response(200, text=csv, request=req)))
        with patch.object(airports, "_airports", []), patch.object(airports.httpx, "AsyncClient", return_value=client):
            data = await airports.get_airports()
        self.assertEqual(len(data), 1)
        self.assertEqual((data[0].latitude, data[0].longitude), (48.1, 16.6))

    async def test_widget_discovery_and_resource(self):
        async with create_connected_server_and_client_session(weather.mcp._mcp_server) as client:
            tools = (await client.list_tools()).tools
            aviation_tools = {"get_aviation_weather", "select_aviation_airport"}
            self.assertEqual({t.name for t in tools}, {"get_current_weather", "get_forecast"} | aviation_tools)
            for tool in tools:
                uri = weather.AVIATION_UI_URI if tool.name in aviation_tools else weather.UI_URI
                self.assertEqual(tool.meta["ui"]["resourceUri"], uri)
                if tool.name == "select_aviation_airport":
                    self.assertEqual(tool.meta["ui"]["visibility"], ["app"])
            aviation = (await client.read_resource(weather.AVIATION_UI_URI)).contents[0]
            self.assertEqual(aviation.mimeType, "text/html;profile=mcp-app")
            self.assertIn("ui/notifications/tool-result", aviation.text)
            resource = await client.read_resource(weather.UI_URI)
            self.assertEqual(resource.contents[0].mimeType, "text/html;profile=mcp-app")
            self.assertIn("ui/notifications/host-context-changed", resource.contents[0].text)

    async def test_parallel_tools_serialize_forms_per_session(self):
        active = 0
        peak = 0

        async def elicit(context, params):
            nonlocal active, peak
            active += 1
            peak = max(peak, active)
            await asyncio.sleep(0.01)
            active -= 1
            return ElicitResult(action="accept", content={"location": params.requestedSchema["properties"]["location"]["enum"][0]})

        async def request(url, params):
            return {"results": [VIENNA, VIRGINIA]} if url == weather.OPEN_METEO_GEOCODING_API else DATA

        with patch.object(weather, "request_json", side_effect=request):
            async with create_connected_server_and_client_session(weather.mcp._mcp_server, elicitation_callback=elicit) as client:
                results = await asyncio.gather(
                    client.call_tool("get_current_weather", {"location": "Vienna"}),
                    client.call_tool("get_forecast", {"location": "Vienna"}),
                )
        self.assertEqual(peak, 1)
        self.assertTrue(all(not result.isError for result in results))

    async def test_aviation_city_ambiguity_is_resolved_before_airport_selection(self):
        fields = []

        async def elicit(context, params):
            field = next(iter(params.requestedSchema["properties"]))
            fields.append(field)
            options = params.requestedSchema["properties"][field]["enum"]
            return ElicitResult(action="accept", content={field: options[0]})

        client = httpx.AsyncClient(transport=httpx.MockTransport(lambda req: httpx.Response(204, request=req)))
        with patch.object(weather, "get_airports", AsyncMock(return_value=AIRPORTS)), patch.object(weather, "request_json", AsyncMock(return_value={"results": [VIENNA, VIRGINIA]})), patch.object(weather.httpx, "AsyncClient", return_value=client):
            async with create_connected_server_and_client_session(weather.mcp._mcp_server, elicitation_callback=elicit) as session:
                result = await session.call_tool("get_aviation_weather", {"location": "Vienna"})
        self.assertFalse(result.isError)
        self.assertEqual(fields, ["location", "airport"])

    def test_nearest_airports_handles_date_line(self):
        near = Airport(code="AAAA", name="Near", latitude=0, longitude=-179.9)
        far = Airport(code="BBBB", name="Far", latitude=0, longitude=170)
        nearest = nearest_airports(0, 179.9, [far, near])
        self.assertEqual(nearest[0][0].code, "AAAA")
        self.assertLess(nearest[0][1], 23)

    async def test_request_json_retries_transport_errors_and_reports_them(self):
        calls = []

        def flaky(request):
            calls.append(request)
            if len(calls) == 1:
                raise httpx.ReadError("")
            return httpx.Response(200, json={"ok": True})

        sleep = AsyncMock()
        with patch.object(weather.httpx, "AsyncHTTPTransport", return_value=httpx.MockTransport(flaky)), patch.object(weather.anyio, "sleep", sleep):
            self.assertEqual(await weather.request_json(weather.OPEN_METEO_GEOCODING_API, {}), {"ok": True})
            self.assertEqual(len(calls), 2)

            def down(request):
                raise httpx.ConnectError("")

            with patch.object(weather.httpx, "AsyncHTTPTransport", return_value=httpx.MockTransport(down)):
                with self.assertRaisesRegex(RuntimeError, "geocoding-api.open-meteo.com.*ConnectError"):
                    await weather.request_json(weather.OPEN_METEO_GEOCODING_API, {})


if __name__ == "__main__":
    unittest.main()
