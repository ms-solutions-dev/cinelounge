"""The relay — the stream passes through the server for devices that cannot fetch it.

**Why there is a relay at all.** The obvious design hands the television the
host's address and steps aside. In practice an address the server resolved is
not always one the television can fetch:

- **IPv6.** Some hosts refuse IPv6 requests. The container usually has no IPv6
  and gets through; the television has it, prefers it, and gets a `403` for the
  same address in the same second. It cannot fall back to IPv4 by itself — an
  IP address instead of the name would bring the certificate down.
- **Headers a redirect does not carry.** A host that wants a `Referer` or a
  particular `User-Agent` answers the television's bare request with a refusal.
  A `302` cannot hand those headers along; the relay sends them itself.
- **Addresses only the server can reach.** A stream that exists only inside the
  container, or a playlist kept in memory (`register_scheme`), means nothing to
  the television.

**It holds for all portals**, and not per entry in the `portal.yml`. A list of
exceptions cannot be maintained: it only ever grows once something has already
gone wrong in the living room.

**Why it must not be a guess and cannot be a measurement either:** the server
does not see what the television sees. In the IPv6 case the container gets 200
and the television 403 — same address, same second. A probe from here would
therefore declare healthy exactly the case this module was built for.

What it costs deserves to be said plainly: for hosts the television could
reach directly, the detour is bandwidth spent on the home network.
"""

from __future__ import annotations

import hashlib
import hmac
import ipaddress
import re
import secrets
import socket
import threading
import time
from collections import OrderedDict
from collections.abc import Callable, Iterator
from dataclasses import dataclass, field
from typing import Any, Final
from urllib.parse import quote, urljoin, urlsplit, urlunsplit

import requests

# What the television may send and what has to come back. Everything else stays
# outside: a relay that passes headers on indiscriminately tells the host more
# about the home network than it needs to know.
_HIN = ("range", "accept", "accept-encoding", "icy-metadata")
_ZURUECK = (
    "content-type",
    "content-length",
    "content-range",
    "accept-ranges",
    "cache-control",
    "etag",
    "last-modified",
)


@dataclass(frozen=True, slots=True)
class Way:
    """How a stream is fetched: the headers its host expects and the way out.

    **It belongs to one playback, not to a host** (AP97, 25.12.2026). Until then
    both were keyed by host, and two titles of the same host with different
    headers overwrote each other in the middle of the film.
    """

    headers: dict[str, str] = field(default_factory=dict)
    via: str | None = None

    @property
    def key(self) -> str:
        raw = repr((sorted(self.headers.items()), self.via))
        return hashlib.sha256(raw.encode()).hexdigest()[:16]


#: Signs every address the relay hands out. **Without it `/stream` would be an
#: open forwarder.** Until AP97 a whole host was cleared once and stayed open
#: until the restart, for every path and every device in the network. A player
#: cannot send a device token along, so the address itself has to be the proof:
#: only what this process issued is fetched. It lives as long as the process,
#: exactly like the ways below.
_GEHEIMNIS: Final = secrets.token_bytes(32)

#: Address → its way, for addresses resolved by `/play`; and key → way, for the
#: links inside playlists. Both bounded: a list has thousands of links, but they
#: all share the way of the list.
_ERLAUBT: OrderedDict[str, Way] = OrderedDict()
_WEGE: OrderedDict[str, Way] = OrderedDict()
_HOECHSTENS: Final = 2048

#: A playlist is a few kilobytes; a long film has a few hundred. Whatever is
#: larger is no playlist, and it would be read into memory whole.
LISTE_HOECHSTENS: Final = 8 * 1024 * 1024

_SPERRE = threading.Lock()

_IST_LISTE = re.compile(r"mpegurl|x-mpegURL|vnd\.apple", re.I)
_IST_LISTE_PFAD = re.compile(r"\.m3u8$", re.I)
# In an m3u8 links stand in two places: as a line of their own and as `URI="…"`
# inside a tag. Both have to be rewritten, otherwise the player fetches the
# audio track around the relay.
_URI_MARKE = re.compile(r'(URI=")([^"]+)(")')

# **Addresses answered from memory.** An extension may produce playlists that
# exist nowhere on the network — assembled, or read from a file inside the
# container, which the television cannot reach. It registers a scheme of its
# own and a reader for it (`register_scheme`); `fetch` and `head_only` then
# answer such an address with the reader's text and rewrite its links like
# those of any other list. The links inside it are ordinary addresses and go
# out as usual, through the way `allow` remembered for the list.
_SCHEMATA: dict[str, Callable[[str], str | None]] = {}

#: Schemes that stay with the network — a reader for them would quietly take
#: over every ordinary address.
_NETZ_SCHEMATA: Final = frozenset({"http", "https", "file", ""})


def register_scheme(scheme: str, reader: Callable[[str], str | None]) -> None:
    """Answer addresses of `scheme` from memory: `reader(address)` returns the
    playlist text, or `None` for an address it does not know.

    Called in an extension's `install`, i.e. in the API process before the
    first fork. A second registration of the same scheme replaces the first —
    an extension that is installed again (tests do that) brings the same
    reader. The reader is called outside every lock of this module and must
    not block.
    """
    scheme = scheme.casefold()
    if scheme in _NETZ_SCHEMATA:
        raise ValueError(f"scheme {scheme!r} belongs to the network")
    _SCHEMATA[scheme] = reader


def is_local(address: str) -> bool:
    """Whether a registered reader answers this address — there is no host to ask."""
    return urlsplit(address).scheme.casefold() in _SCHEMATA


def _local(address: str) -> str | None:
    """The reader's text for this address, `None` if it is no local one or unknown.

    Deliberately outside `_SPERRE`: the reader is an extension's code, and
    whatever lock it takes must never meet ours.
    """
    reader = _SCHEMATA.get(urlsplit(address).scheme.casefold())
    if reader is None:
        return None
    return reader(address)


def allow(address: str, headers: dict[str, str] | None, via: str | None = None) -> None:
    """Note how a resolved address is fetched."""
    if not urlsplit(address).netloc:
        return
    way = Way(dict(headers or {}), via)
    with _SPERRE:
        for table, key in ((_ERLAUBT, address), (_WEGE, way.key)):
            table[key] = way
            table.move_to_end(key)
            while len(table) > _HOECHSTENS:
                table.popitem(last=False)


def way_for(address: str) -> Way:
    with _SPERRE:
        return _ERLAUBT.get(address, Way())


def way_by_key(key: str) -> Way | None:
    """The way of a playlist link — used, so it moves to the end of the queue."""
    with _SPERRE:
        way = _WEGE.get(key)
        if way is not None:
            _WEGE.move_to_end(key)
        return way


def via_for(address: str) -> str | None:
    return way_for(address).via


def _proxies(via: str | None) -> dict[str, str] | None:
    return {"http": via, "https": via} if via else None


def is_allowed(address: str) -> bool:
    with _SPERRE:
        return address in _ERLAUBT


def headers_for(address: str) -> dict[str, str]:
    return dict(way_for(address).headers)


#: What a signature covers — an address with another source or another way would
#: be a different request.
_UNTERSCHRIEBEN: Final = ("address", "portal", "source", "buffer", "way")


def signature(values: dict[str, str]) -> str:
    text = "\n".join(quote(values.get(name, ""), safe="") for name in _UNTERSCHRIEBEN)
    return hmac.new(_GEHEIMNIS, text.encode(), hashlib.sha256).hexdigest()[:32]


def is_ours(sig: str, values: dict[str, str]) -> bool:
    """Whether this process issued exactly this relay address."""
    return hmac.compare_digest(sig.encode(), signature(values).encode())


def own_address(
    address: str, base: str, origin: dict[str, str] | None = None, way: Way | None = None
) -> str:
    """The address under which the television fetches this stream.

    ``origin`` (portal and source) is passed along only where the address can
    expire — with a proxy inside the container. That lets ``/stream`` resolve
    anew instead of knocking on a dead door.

    **No expiry in it.** A live list is fetched again every few seconds, and a
    link that looks different each time is a new segment to the player.

    **Path and parameters are English**, like the whole HTTP surface. They were
    not for one run during the rebuild on 10.09.2026 — `/play` kept returning
    `/strom?adresse=`, and the HEAD request in the browser pass came back
    **404**. On the server everything was green: the address is built here, and
    here nobody had followed through.
    """
    values = {"address": address, **{k: v for k, v in (origin or {}).items() if v}}
    values["way"] = (way or way_for(address)).key
    values["sig"] = signature(values)
    return f"{base}/stream?" + "&".join(f"{k}={quote(v, safe='')}" for k, v in values.items())


# ── Nothing from outside leads inside ────────────────────────────────────────


class LeadsInsideError(Exception):
    """A public host pointed at an address in the home network."""


#: Host → (private?, valid until). A list has a thousand segments on one host.
_INNEN: dict[str, tuple[bool, float]] = {}
_INNEN_S: Final = 60.0


def _literal(host: str) -> bool | None:
    try:
        ip = ipaddress.ip_address(host.split("%", 1)[0])
    except ValueError:
        return None
    mapped = getattr(ip, "ipv4_mapped", None)
    return not (mapped or ip).is_global


def is_inside(address: str, via: str | None = None) -> bool:
    """Whether an address lies in the home network, the container or this machine.

    With a way out (`via`) the name is resolved over there, not here; then only
    a literal IP address can be judged. A name nobody can resolve is not inside
    — the request fails by itself.

    A host that changes its DNS answer between this check and the request still
    slips through. Closing that would mean connecting to the checked IP by hand,
    certificate check included.
    """
    host = (urlsplit(address).hostname or "").rstrip(".").casefold()
    if not host:
        return False
    literal = _literal(host)
    if literal is not None:
        return literal
    if host == "localhost" or host.endswith(".localhost"):
        return True
    if via:
        return False
    now = time.time()
    with _SPERRE:
        known = _INNEN.get(host)
    if known and known[1] > now:
        return known[0]
    try:
        found = {str(entry[4][0]) for entry in socket.getaddrinfo(host, None)}
    except (OSError, UnicodeError):
        return False
    inside = any(_literal(ip) for ip in found)
    with _SPERRE:
        if len(_INNEN) > _HOECHSTENS:
            _INNEN.clear()
        _INNEN[host] = (inside, now + _INNEN_S)
    return inside


def leads_inside(from_: str, to: str, via: str | None = None) -> bool:
    """**The step from outside to inside is refused, not the inside itself.** A
    portal in the home network is something the admin set up; a public host
    that names an address in here is not."""
    return is_inside(to, via) and not is_inside(from_, via)


def guard(via: str | None = None) -> dict[str, Callable[..., None]]:
    """`hooks=` for `requests`: look at every redirect before it is followed."""

    def check(answer: requests.Response, *_: Any, **__: Any) -> None:
        if answer.is_redirect:
            target = urljoin(answer.url, answer.headers["location"])
            if leads_inside(answer.url, target, via):
                answer.close()
                raise LeadsInsideError(urlsplit(target).hostname)

    return {"response": check}


def rewrite(text: str, address: str, base: str, way: Way | None = None) -> str:
    """Bend every link in a playlist onto the relay.

    **Without this the relay is worth nothing.** Many playlists point at their
    segments with root-relative paths (`/hls/…`).
    If the television fetches the list from the server, it resolves `/hls/…`
    against the **server** — which does not know the path. Without rewriting,
    the list would arrive and not a single segment.
    """
    way = way or way_for(address)
    parts = urlsplit(address)
    root = urlunsplit((parts.scheme, parts.netloc, "", "", ""))
    folder = root + parts.path.rsplit("/", 1)[0] + "/"

    def full(link: str) -> str:
        link = link.strip()
        if link.startswith(("http://", "https://")):
            target = link
        elif link.startswith("//"):
            target = parts.scheme + ":" + link
        elif link.startswith("/"):
            target = root + link
        else:
            target = folder + link
        # A list read from memory was put together by an extension, not by a host.
        if not is_local(address) and leads_inside(address, target, way.via):
            raise LeadsInsideError(urlsplit(target).hostname)
        return own_address(target, base, way=way)

    rows = []
    for line in text.splitlines():
        trimmed = line.strip()
        if not trimmed:
            rows.append(line)
        elif trimmed.startswith("#"):
            rows.append(_URI_MARKE.sub(lambda m: m.group(1) + full(m.group(2)) + m.group(3), line))
        else:
            rows.append(full(trimmed))
    return "\n".join(rows) + "\n"


def head_only(address: str, way: Way | None = None) -> tuple[int, dict[str, str]]:
    """What a HEAD request has to answer — length, kind, and whether seeking is allowed.

    **Why this function exists** (measured 29.08.): `/stream` only knew GET, and
    a HEAD request got a 405. The per-portal pass therefore failed for **all**
    portals, including those that carried before — and a player begins with
    exactly that request. A relay without HEAD is no relay.

    Two ways, because not every host answers HEAD: HEAD first, and if that is
    refused, a one-byte grab. In its `Content-Range` the total length stands in
    the last field — that is the piece of information at stake.
    """
    if _local(address) is not None:
        return 200, {"Content-Type": "application/vnd.apple.mpegurl"}
    way = way or way_for(address)
    head = dict(way.headers)
    answer = requests.head(
        address,
        headers=head,
        timeout=_geduld(address),
        allow_redirects=True,
        proxies=_proxies(way.via),
        hooks=guard(way.via),
    )
    if answer.status_code < 400:
        back = {name: value for name, value in answer.headers.items() if name.lower() in _ZURUECK}
        return answer.status_code, back

    answer = requests.get(
        address,
        headers=dict(head, Range="bytes=0-0"),
        stream=True,
        timeout=_geduld(address),
        proxies=_proxies(way.via),
        hooks=guard(way.via),
    )
    back = {name: value for name, value in answer.headers.items() if name.lower() in _ZURUECK}
    range_ = back.pop("Content-Range", None) or back.pop("content-range", None)
    if range_ and "/" in range_:
        whole = range_.rsplit("/", 1)[1].strip()
        if whole.isdigit():
            back["Content-Length"] = whole
    else:
        back.pop("Content-Length", None)
    answer.close()
    progress = 200 if answer.status_code in (200, 206) else answer.status_code
    return progress, back


# How long the first byte is waited for. **Two values, and the reason is
# measured:** a proxy inside the container answers in milliseconds or not at all
# — it runs on the same machine. When it hangs, waiting never helped; on 29.08.
# that is why 21.1 s of timeout stood in the diagnosis, and the viewer called it
# "forever". A host out on the network may take longer.
_GEDULD_HIER = 4
_GEDULD_DRAUSSEN = 20


def _geduld(address: str) -> int:
    here = urlsplit(address).hostname in ("127.0.0.1", "localhost", "::1")
    return _GEDULD_HIER if here else _GEDULD_DRAUSSEN


def _list_text(answer: requests.Response) -> str:
    """The playlist's text — up to a limit, see `LISTE_HOECHSTENS`."""
    raw = bytearray()
    try:
        for chunk in answer.iter_content(chunk_size=64 * 1024):
            raw += chunk
            if len(raw) > LISTE_HOECHSTENS:
                raise ValueError("playlist too large")
    finally:
        answer.close()
    return raw.decode(answer.encoding or "utf-8", errors="replace")


def fetch(
    address: str, range_: str | None, base: str, way: Way | None = None
) -> tuple[int, dict[str, str], bytes | Iterator[bytes], bool]:
    """Fetch the stream and pass it on.

    A playlist is read whole and rewritten — it is a few kilobytes. Everything
    else flows through in chunks, so that neither the container's memory nor the
    player's patience is strained; `Range` travels in both directions, otherwise
    seeking would be impossible.
    """
    way = way or way_for(address)
    local = _local(address)
    if local is not None:
        text = rewrite(local, address, base, way)
        return 200, {"Content-Type": "application/vnd.apple.mpegurl"}, text.encode("utf-8"), True

    head = dict(way.headers)
    if range_:
        head["Range"] = range_

    answer = requests.get(
        address,
        headers=head,
        stream=True,
        timeout=_geduld(address),
        proxies=_proxies(way.via),
        hooks=guard(way.via),
    )
    back = {name: value for name, value in answer.headers.items() if name.lower() in _ZURUECK}

    # By content type — or by the path, for hosts that call everything
    # `application/octet-stream`. A list
    # that slips through here unrewritten reaches the player with relative
    # segment paths, and those resolve against this server: 404.
    if _IST_LISTE.search(answer.headers.get("Content-Type", "")) or _IST_LISTE_PFAD.search(
        urlsplit(address).path
    ):
        text = rewrite(_list_text(answer), address, base, way)
        back.pop("Content-Length", None)
        return answer.status_code, back, text.encode("utf-8"), True

    def chunks() -> Iterator[bytes]:
        try:
            for chunk in answer.iter_content(chunk_size=64 * 1024):
                if chunk:
                    yield chunk
        finally:
            answer.close()

    return answer.status_code, back, chunks(), False
