"""Verify InkPaper's local font catalog and, optionally, its download sources."""

import argparse
import gzip
import errno
import hashlib
import http.client
import json
import re
import socket
import sys
import time
from pathlib import Path
from urllib.parse import quote, urljoin, urlsplit


FONTS = Path(__file__).resolve().parents[1] / "fonts"
# Keep the URLs and catalog identifiers aligned with font_pack_service.dart.
SOURCES = {
    "gitee": "https://gitee.com/liudengxing233/ink-paper/raw/main/fonts/",
    "github": "https://raw.githubusercontent.com/liudengxing/InkPaper/main/fonts/",
}
GITHUB_CONTENTS = "https://api.github.com/repos/liudengxing/InkPaper/contents/fonts/"
GITHUB_CONTENTS_HEADERS = {
    "Accept": "application/vnd.github.raw+json",
    "User-Agent": "InkPaper-Release-Check",
}
NETWORK_ERRNOS = {
    getattr(errno, name, None)
    for name in (
        "ENETDOWN", "ENETUNREACH", "EHOSTDOWN", "EHOSTUNREACH",
        "WSAENETDOWN", "WSAENETUNREACH", "WSAEHOSTDOWN", "WSAEHOSTUNREACH",
    )
} - {None}
PACKS = {
    "sourceHanSerif": (
        "InkPaperSourceHanSerif",
        "SourceHanSerif-OFL.txt",
        {"SourceHanSerifCN-Regular.otf", "SourceHanSerifCN-Bold.otf"},
    ),
    "sourceHanSans": (
        "InkPaperSourceHanSans",
        "SourceHanSans-OFL.txt",
        {"SourceHanSansCN-Regular.otf", "SourceHanSansCN-Bold.otf"},
    ),
    "lxgwWenKai": (
        "InkPaperLxgwWenKai",
        "LXGWWenKaiLite-OFL.txt",
        {"LXGWWenKaiLite-Regular.ttf", "LXGWWenKaiLite-Medium.ttf"},
    ),
}
FONT_SIGNATURES = {".otf": b"OTTO", ".ttf": b"\x00\x01\x00\x00"}
CHUNK_SIZE = 64 * 1024
MAX_FONT_BYTES = 32 * 1024 * 1024
SOCKET_TIMEOUT = 25
DOWNLOAD_TIMEOUT = 180
MAX_REDIRECTS = 3


def checked_path(path, *, directory=False):
    """Require an exact on-disk name and reject links and redirected paths."""
    if path.is_symlink() or path.resolve(strict=True) != path:
        raise ValueError(f"Unexpected linked path: {path}")
    matches_type = path.is_dir() if directory else path.is_file()
    if not matches_type or path.name not in {entry.name for entry in path.parent.iterdir()}:
        raise ValueError(f"Unexpected file type or spelling: {path}")
    return path


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"Duplicate catalog key: {key!r}")
        result[key] = value
    return result


def catalog_faces():
    checked_path(FONTS, directory=True)
    catalog = checked_path(FONTS / "catalog.json")
    packs = json.loads(catalog.read_text(encoding="utf-8"), object_pairs_hook=unique_object)
    if not isinstance(packs, list) or len(packs) != len(PACKS):
        raise ValueError("catalog.json must list the three supported font packs")

    files = []
    seen_packs = set()
    for pack in packs:
        pack_id = pack.get("id") if isinstance(pack, dict) else None
        if not isinstance(pack_id, str) or pack_id not in PACKS or pack_id in seen_packs:
            raise ValueError(f"Unexpected or duplicate pack ID: {pack_id!r}")
        seen_packs.add(pack_id)
        family, license_name, expected_names = PACKS[pack_id]
        label = pack.get("label")
        if pack.get("family") != family or not isinstance(label, str) or not label.strip():
            raise ValueError(f"{pack_id}: invalid family or label")
        faces = pack.get("faces")
        if not isinstance(faces, list) or len(faces) != len(expected_names):
            raise ValueError(f"{pack_id}: expected two font weights")

        folder = checked_path(FONTS / pack_id, directory=True)
        license_path = checked_path(folder / license_name)
        license_text = license_path.read_text(encoding="utf-8-sig")
        sections = set(license_text.splitlines())
        if not license_text.startswith("Copyright ") or not {
            "SIL OPEN FONT LICENSE Version 1.1 - 26 February 2007",
            "PREAMBLE", "DEFINITIONS", "PERMISSION & CONDITIONS", "TERMINATION", "DISCLAIMER",
        } <= sections:
            raise ValueError(f"{pack_id}/{license_name}: incomplete SIL OFL 1.1 notice")

        seen_names = set()
        for face in faces:
            name = face.get("name") if isinstance(face, dict) else None
            if not isinstance(name, str) or name not in expected_names or name in seen_names:
                raise ValueError(f"{pack_id}: unexpected or duplicate font path {name!r}")
            seen_names.add(name)
            size, checksum = face.get("bytes"), face.get("sha256")
            if type(size) is not int or not 4 <= size <= MAX_FONT_BYTES:
                raise ValueError(f"{pack_id}/{name}: invalid byte count")
            if not isinstance(checksum, str) or not re.fullmatch(r"[0-9a-f]{64}", checksum):
                raise ValueError(f"{pack_id}/{name}: expected lowercase SHA-256")
            files.append((checked_path(folder / name), size, checksum))
    return files


def verify_stream(read, suffix, expected_size, expected_sha, deadline=None):
    digest = hashlib.sha256()
    count = 0
    signature = bytearray()
    while True:
        # Read one byte past the expected size when the response framing permits it.
        chunk = read(min(CHUNK_SIZE, expected_size - count + 1))
        if deadline is not None and time.monotonic() >= deadline:
            raise TimeoutError("Download timed out")
        if not chunk:
            break
        count += len(chunk)
        if count > expected_size:
            raise ValueError(f"Content exceeds {expected_size} bytes")
        if len(signature) < 4:
            signature.extend(chunk[:4 - len(signature)])
            if len(signature) == 4 and signature != FONT_SIGNATURES[suffix]:
                raise ValueError(f"Invalid {suffix} signature (HTML or other non-font content)")
        digest.update(chunk)
    if count != expected_size:
        raise ValueError(f"Expected {expected_size} bytes, got {count}")
    if digest.hexdigest() != expected_sha:
        raise ValueError("SHA-256 mismatch")


def verify_remote(url, suffix, expected_size, expected_sha, *, headers=None):
    original = urlsplit(url)
    compressed = original.path.endswith(".gz")
    hosts = {original.netloc, f"{original.netloc}:443"}
    if original.hostname == "gitee.com":
        hosts.update({"raw.giteeusercontent.com", "raw.giteeusercontent.com:443"})
    deadline = time.monotonic() + DOWNLOAD_TIMEOUT
    for hop in range(MAX_REDIRECTS + 1):
        current = urlsplit(url)
        if (current.scheme != "https"
                or current.netloc.lower() not in hosts
                or current.path != original.path or current.fragment
                or (headers and current.query != original.query)):
            raise ValueError("Unsafe redirect: expected the original HTTPS host and path")

        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError("Download timed out")
        target = current.path + (f"?{current.query}" if current.query else "")
        connection = http.client.HTTPSConnection(
            current.hostname, timeout=min(SOCKET_TIMEOUT, remaining),
        )
        try:
            connection.request(
                "GET", target, headers={"Accept-Encoding": "identity", **(headers or {})},
            )
            with connection.getresponse() as response:
                if response.status in {301, 302, 303, 307, 308}:
                    locations = response.headers.get_all("Location", [])
                    if len(locations) != 1 or hop == MAX_REDIRECTS:
                        raise ValueError("Missing, ambiguous, or excessive redirects")
                    location = locations[0]
                    if (not location or "\\" in location
                            or any(ord(char) < 33 or ord(char) > 126 for char in location)):
                        raise ValueError("Invalid redirect location")
                    url = urljoin(url, location)
                    continue
                if response.status != 200:
                    raise ValueError(f"Unexpected HTTP status {response.status}")
                media_type = response.headers.get_content_type()
                if media_type in {"text/html", "application/xhtml+xml"}:
                    raise ValueError(f"Server returned a web page ({media_type})")
                if response.headers.get("Content-Encoding", "identity").lower() != "identity":
                    raise ValueError("Unexpected Content-Encoding")
                lengths = response.headers.get_all("Content-Length", [])
                if compressed:
                    if lengths and (len(lengths) != 1 or int(lengths[0]) > expected_size):
                        raise ValueError("Invalid gzip length")
                    with gzip.GzipFile(fileobj=response) as stream:
                        verify_stream(stream.read1, suffix, expected_size, expected_sha, deadline)
                    return
                if lengths and lengths != [str(expected_size)]:
                    raise ValueError(f"Unexpected Content-Length: expected {expected_size} bytes")
                verify_stream(response.read1, suffix, expected_size, expected_sha, deadline)
                return
        finally:
            connection.close()


def verify_source(source, path, size, checksum):
    relative = f"{quote(path.parent.name, safe='')}/{quote(path.name, safe='')}"
    if source == "gitee" and size > 10_000_000:
        relative += ".gz"
    url = SOURCES[source] + relative
    try:
        verify_remote(url, path.suffix, size, checksum)
    except OSError as error:
        connection_failed = (
            isinstance(error, (TimeoutError, socket.timeout, ConnectionError, socket.gaierror))
            or error.errno in NETWORK_ERRNOS
            or getattr(error, "winerror", None) in NETWORK_ERRNOS
        )
        if source != "github" or not connection_failed:
            raise

        url = f"{GITHUB_CONTENTS}{relative}?ref=main"
        verify_remote(url, path.suffix, size, checksum, headers=GITHUB_CONTENTS_HEADERS)
        return "GitHub Contents API", url
    return ("GitHub raw" if source == "github" else "Gitee"), url


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--source", choices=(*SOURCES, "both"), help="also verify remote downloads")
    args = parser.parse_args()

    try:
        faces = catalog_faces()
        for path, size, checksum in faces:
            if size > 10_000_000:
                with gzip.open(checked_path(path.with_name(path.name + ".gz")), "rb") as stream:
                    verify_stream(stream.read, path.suffix, size, checksum)
            with path.open("rb") as stream:
                try:
                    verify_stream(stream.read, path.suffix, size, checksum)
                except ValueError as error:
                    raise ValueError(f"{path.relative_to(FONTS).as_posix()}: {error}") from error
    except (OSError, ValueError, RuntimeError) as error:
        print(f"FAIL local: {error}", file=sys.stderr)
        return 1
    print(f"OK local: {len(faces)} fonts and {len(PACKS)} OFL notices")

    sources = ()
    if args.source == "both":
        sources = tuple(SOURCES)
    elif args.source:
        sources = (args.source,)
    failed = False
    for source in sources:
        for path, size, checksum in faces:
            pack_id, name = path.parent.name, path.name
            try:
                endpoint, url = verify_source(source, path, size, checksum)
            except (OSError, ValueError, http.client.HTTPException) as error:
                print(f"FAIL {source} {pack_id}/{name}: {error}", file=sys.stderr)
                failed = True
            else:
                print(f"OK {source} {pack_id}/{name} via {endpoint} ({url})")
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
