"""The relay fetches only what it issued itself, and nothing from outside leads inside.

No test here touches the network: requests go to a server on this machine, and
which names count as inside is decided by the tests.
"""

from __future__ import annotations

import threading
from collections.abc import Iterator
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

import pytest
from test_web import world  # noqa: F401

from cinelounge.stream import buffer, probe, proxy


class _Host(BaseHTTPRequestHandler):
    def do_GET(self) -> None:
        if self.path == "/umleitung":
            self.send_response(302)
            self.send_header("Location", f"http://localhost:{self.server.server_port}/geheim")
            self.end_headers()
            return
        self.server.seen.append((self.path, self.headers.get("Referer")))  # type: ignore[attr-defined]
        if self.path == "/riesig.m3u8":
            body = b"#EXTM3U\n" + b"#" * (proxy.LISTE_HOECHSTENS + 1)
        elif self.path == "/liste.m3u8":
            body = b"#EXTM3U\nteil1.ts\n"
        else:
            body = b"inhalt"
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    do_HEAD = do_GET

    def log_message(self, *_: object) -> None:
        pass


@pytest.fixture
def host(monkeypatch: pytest.MonkeyPatch) -> Iterator[tuple[str, list[tuple[str, str | None]]]]:
    """A host that counts as outside under 127.0.0.1 and as inside under `localhost`."""
    server = ThreadingHTTPServer(("127.0.0.1", 0), _Host)
    server.seen = []  # type: ignore[attr-defined]
    threading.Thread(target=server.serve_forever, daemon=True).start()
    real = proxy.is_inside
    monkeypatch.setattr(
        proxy,
        "is_inside",
        lambda a, via=None: urlsplit(a).hostname != "127.0.0.1" and real(a, via),
    )
    yield f"http://127.0.0.1:{server.server_port}", server.seen  # type: ignore[attr-defined]
    server.shutdown()
    server.server_close()


def _path(address: str) -> str:
    return address.removeprefix("http://testserver")


def test_nur_eigene_adressen_kommen_durch(world, host):  # noqa: F811
    client, _ = world
    base, seen = host
    proxy.allow(f"{base}/film.mp4", {"Referer": "https://a.example/"})
    own = _path(proxy.own_address(f"{base}/film.mp4", "http://testserver", {"portal": "p"}))

    assert client.get(own).content == b"inhalt"
    assert seen == [("/film.mp4", "https://a.example/")]

    # Another path on the same host, no signature, another source: all refused.
    for foreign in (
        own.replace("film.mp4", "geheim"),
        own.split("&sig=")[0],
        own.replace("portal=p", "portal=q"),
        own + "&buffer=0123456789abcdef",
    ):
        answer = client.get(foreign)
        assert answer.status_code == 403, foreign
        assert answer.json()["error"]["code"] == "stream.not_ours"
    assert len(seen) == 1


def test_die_links_einer_liste_tragen_ihren_weg_mit(world, host):  # noqa: F811
    client, _ = world
    base, seen = host
    proxy.allow(f"{base}/liste.m3u8", {"Referer": "https://a.example/"})
    text = client.get(_path(proxy.own_address(f"{base}/liste.m3u8", "http://testserver"))).text
    link = next(z for z in text.splitlines() if z.startswith("http"))
    assert parse_qs(urlsplit(link).query)["address"] == [f"{base}/teil1.ts"]

    # A second title of the same host in between does not change the headers.
    proxy.allow(f"{base}/anderer.mp4", {"Referer": "https://b.example/"})
    assert client.get(_path(link)).content == b"inhalt"
    assert seen[-1] == ("/teil1.ts", "https://a.example/")


def test_ein_link_sieht_bei_jedem_abruf_gleich_aus():
    """Otherwise every refresh of a live list would bring new segments."""
    proxy.allow("https://cdn.example/a.m3u8", {})
    first = proxy.rewrite("#EXTM3U\n1.ts\n", "https://cdn.example/a.m3u8", "http://cl")
    assert first == proxy.rewrite("#EXTM3U\n1.ts\n", "https://cdn.example/a.m3u8", "http://cl")


@pytest.mark.parametrize(
    "target",
    [
        "http://192.0.2.1/",
        "http://127.0.0.1:8096/x",
        "http://[::1]/x",
        "http://[::ffff:10.0.0.1]/x",
        "http://169.254.169.254/x",
        "http://localhost/x",
    ],
)
def test_eine_fremde_liste_fuehrt_nicht_nach_innen(target):
    with pytest.raises(proxy.LeadsInsideError):
        proxy.rewrite(f"#EXTM3U\n{target}\n", "https://8.8.8.8/a.m3u8", "http://cl")


def test_ein_portal_im_heimnetz_bleibt_erlaubt():
    text = proxy.rewrite("#EXTM3U\n1.ts\n", "http://192.0.2.20/a.m3u8", "http://cl")
    assert "192.0.2.20" in text


def test_eine_umleitung_fuehrt_nicht_nach_innen(host):
    base, seen = host
    address = f"{base}/umleitung"
    with pytest.raises(proxy.LeadsInsideError):
        proxy.fetch(address, None, "http://cl")
    with pytest.raises(proxy.LeadsInsideError):
        proxy.head_only(address)
    assert not probe.probe(address, {}, None)
    assert buffer.begin("probe-umleitung", address, {}) is None
    assert seen == [], "the inner address was never asked"


def test_eine_riesige_liste_wird_nicht_ganz_gelesen(host):
    base, _ = host
    with pytest.raises(ValueError, match="too large"):
        proxy.fetch(f"{base}/riesig.m3u8", None, "http://cl")


def test_einloesen_laesst_sich_nicht_durchprobieren(world):  # noqa: F811
    client, _ = world
    for _ in range(10):
        assert client.post("/redeem", json={"token": "ZZZZZZ"}).status_code == 404
    assert client.post("/redeem", json={"token": "ZZZZZZ"}).status_code == 429
