#!/usr/bin/env python3
"""Serve a local TVBox JSON source and media over HTTPS for emulator QA."""

from __future__ import annotations

import argparse
import json
import mimetypes
import re
import ssl
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


class FixtureHandler(BaseHTTPRequestHandler):
    server_version = "TVBoxMediaFixture/1.0"

    @property
    def root(self) -> Path:
        return self.server.fixture_root  # type: ignore[attr-defined]

    @property
    def media_origin(self) -> str:
        return self.server.media_origin  # type: ignore[attr-defined]

    def do_GET(self) -> None:
        request = urlsplit(self.path)
        if request.path == "/config.json":
            self._json(
                {
                    "sites": [
                        {
                            "key": "fixture",
                            "name": "Local media fixture",
                            "type": 1,
                            "api": f"{self.media_origin}/api.php",
                            "searchable": 1,
                        }
                    ]
                }
            )
            return
        if request.path == "/api.php":
            action = parse_qs(request.query).get("ac", [""])[0]
            if action == "list":
                self._json(
                    {
                        "class": [{"type_id": "1", "type_name": "Fixture"}],
                        "list": [
                            {
                                "vod_id": "fixture-1",
                                "vod_name": "Generated MP4 and HLS",
                                "vod_content": "Self-generated local test media",
                                "type_id": "1",
                            }
                        ],
                    }
                )
                return
            if action == "detail":
                self._json(
                    {
                        "list": [
                            {
                                "vod_id": "fixture-1",
                                "vod_name": "Generated MP4 and HLS",
                                "vod_content": "Self-generated local test media",
                                "vod_play_url": (
                                    f"MP4${self.media_origin}/media/test.mp4#"
                                    f"HLS${self.media_origin}/hls/index.m3u8"
                                ),
                            }
                        ]
                    }
                )
                return
            self._json({"error": "unsupported fixture API action"}, status=400)
            return
        self._serve_file(request.path)

    def do_HEAD(self) -> None:
        self._serve_file(urlsplit(self.path).path, head_only=True)

    def _json(self, value: object, status: int = 200) -> None:
        body = json.dumps(value, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _serve_file(self, url_path: str, head_only: bool = False) -> None:
        relative = Path(url_path.lstrip("/"))
        target = (self.root / relative).resolve()
        if not target.is_relative_to(self.root) or not target.is_file():
            self.send_error(404)
            return

        size = target.stat().st_size
        start, end, status = 0, size - 1, 200
        requested_range = self.headers.get("Range")
        if requested_range:
            match = re.fullmatch(r"bytes=(\d*)-(\d*)", requested_range)
            if match is None:
                self.send_error(416)
                return
            first, last = match.groups()
            if not first and not last:
                self.send_error(416)
                return
            if first:
                start = int(first)
                end = min(int(last), size - 1) if last else size - 1
            else:
                count = int(last)
                start = max(0, size - count)
            if start >= size or end < start:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{size}")
                self.end_headers()
                return
            status = 206

        length = end - start + 1
        self.send_response(status)
        self.send_header("Content-Type", mimetypes.guess_type(target.name)[0] or "application/octet-stream")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(length))
        if status == 206:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        if not head_only:
            with target.open("rb") as media:
                media.seek(start)
                remaining = length
                while remaining:
                    chunk = media.read(min(64 * 1024, remaining))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    remaining -= len(chunk)

    def log_message(self, format: str, *args: object) -> None:
        line = f"{self.log_date_time_string()} {self.command} {urlsplit(self.path).path} {format % args}"
        print(line, flush=True)
        with (self.root / "requests.log").open("a", encoding="utf-8") as log:
            log.write(line + "\n")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True, help="directory containing media/ and hls/")
    parser.add_argument("--cert", type=Path, required=True, help="HTTPS server certificate")
    parser.add_argument("--key", type=Path, required=True, help="HTTPS server private key")
    parser.add_argument(
        "--host",
        default="127.0.0.1",
        help="listen address (default: loopback; use an external address only on a trusted network)",
    )
    parser.add_argument("--port", type=int, default=8443)
    parser.add_argument("--media-origin", default="https://10.0.2.2:8443")
    args = parser.parse_args()

    server = ThreadingHTTPServer((args.host, args.port), FixtureHandler)
    server.fixture_root = args.root.resolve()
    server.media_origin = args.media_origin.rstrip("/")
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(args.cert, args.key)
    server.socket = context.wrap_socket(server.socket, server_side=True)
    print(f"Serving HTTPS fixture at {server.media_origin} from {server.fixture_root}")
    server.serve_forever()


if __name__ == "__main__":
    main()
