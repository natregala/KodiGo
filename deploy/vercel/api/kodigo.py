"""Expose the existing KodiGo API through a Vercel Python function."""

from urllib.parse import parse_qs, urlsplit

from backend.server import Handler


class handler(Handler):
    def _route(self):
        request = urlsplit(self.path)
        if request.path == "/api/kodigo":
            endpoint = parse_qs(request.query).get("endpoint", [""])[0]
            return f"/{endpoint}"
        return request.path

    def do_GET(self):
        if self._route() == "/health":
            self.send_json(200, {"status": "ok"})
        else:
            self.send_json(404, {"error": "unknown_route"})

    def do_POST(self):
        self.path = self._route()
        super().do_POST()
