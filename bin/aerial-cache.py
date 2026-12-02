#!/usr/bin/env python3
"""Catalog sync, background prefetch, and bounded LRU cache manager for aerial-omarchy.

All network access uses fixed HTTPS/HTTP endpoints with strict host validation,
size caps, timeouts, and atomic writes.
"""

from __future__ import annotations

import json
import os
import re
import signal
import sys
import tempfile
import urllib.error
import urllib.request
from pathlib import Path

CATALOG_URL = "https://raw.githubusercontent.com/OrangeJedi/Aerial/master/videos.json"
MAX_CATALOG_BYTES = 4 * 1024 * 1024
MAX_SINGLE_VIDEO_BYTES = 2 * 1_000_000_000
CATALOG_TIMEOUT_SEC = 15
DOWNLOAD_TIMEOUT_SEC = 30
VIDEO_EXTS = {".mov", ".mp4", ".mkv", ".webm"}
ALLOWED_HOST_RE = re.compile(r"^https?://(sylvan\.apple\.com/[^\s\"'<>]+)$", re.IGNORECASE)
SAFE_FILENAME_RE = re.compile(r"^[A-Za-z0-9._-]+\.(mov|mp4|mkv|webm)$", re.IGNORECASE)

CACHE_ROOT = Path(os.environ.get("XDG_CACHE_HOME") or (Path.home() / ".cache")) / "aerial-omarchy"
VIDEOS_DIR = CACHE_ROOT / "videos"
CATALOG_PATH = CACHE_ROOT / "catalog.json"


def clean_str(val: object, limit: int = 120) -> str:
    s = re.sub(r"[\r\n\t]+", " ", str(val or ""))
    s = re.sub(r"<[^>]*>", "", s).strip()
    return s[:limit]


def normalize_apple_url(url: object) -> str:
    m = ALLOWED_HOST_RE.match(str(url or "").strip())
    if not m:
        return ""
    return "http://" + m.group(1)


def atomic_write_json(path: Path, data: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, indent=2)
            fh.write("\n")
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def scan_cached_videos() -> tuple[dict[str, str], int]:
    cached: dict[str, str] = {}
    total_bytes = 0
    if not VIDEOS_DIR.is_dir():
        return cached, 0
    for entry in VIDEOS_DIR.iterdir():
        if not entry.is_file():
            continue
        if not SAFE_FILENAME_RE.match(entry.name):
            continue
        try:
            st = entry.stat()
        except OSError:
            continue
        if st.st_size > 0:
            cached[entry.name] = str(entry)
            total_bytes += st.st_size
    return cached, total_bytes


def scan_local_dir(local_dir_str: str) -> list[dict]:
    if not local_dir_str:
        return []
    root = Path(os.path.expanduser(local_dir_str))
    if not root.is_dir():
        return []
    items: list[dict] = []
    for entry in sorted(root.iterdir()):
        if len(items) >= 200:
            break
        if not entry.is_file() or entry.suffix.lower() not in VIDEO_EXTS:
            continue
        items.append(
            {
                "id": f"local:{entry.name}",
                "name": clean_str(entry.stem.replace("_", " ").replace("-", " "), 80),
                "accessibilityLabel": "Local Video",
                "type": "local",
                "timeOfDay": "",
                "localPath": str(entry),
                "src": {},
            }
        )
    return items


def sanitize_catalog(raw: object) -> list[dict]:
    if not isinstance(raw, list):
        return []
    cleaned: list[dict] = []
    for item in raw[:500]:
        if not isinstance(item, dict):
            continue
        src_raw = item.get("src")
        if not isinstance(src_raw, dict):
            continue
        src: dict[str, str] = {}
        for key in ("H2654k", "H2654k240", "H2651080p", "H2641080p"):
            u = normalize_apple_url(src_raw.get(key))
            if u:
                src[key] = u
        if not src:
            continue
        clip_id = clean_str(item.get("id") or "", 64)
        if not clip_id:
            continue
        cleaned.append(
            {
                "id": clip_id,
                "name": clean_str(item.get("name") or "", 80),
                "accessibilityLabel": clean_str(item.get("accessibilityLabel") or "", 80),
                "type": clean_str(item.get("type") or "", 32).lower(),
                "timeOfDay": clean_str(item.get("timeOfDay") or "", 16).lower(),
                "src": src,
            }
        )
    return cleaned


def enforce_lru_cap(max_gb: float, protect_name: str = "") -> int:
    if max_gb <= 0 or not VIDEOS_DIR.is_dir():
        return 0
    cap_bytes = int(max_gb * 1_000_000_000)
    entries: list[tuple[float, int, Path]] = []
    total = 0
    for p in VIDEOS_DIR.iterdir():
        if not p.is_file() or not SAFE_FILENAME_RE.match(p.name):
            continue
        try:
            st = p.stat()
        except OSError:
            continue
        entries.append((st.st_mtime, st.st_size, p))
        total += st.st_size

    if total <= cap_bytes:
        return 0

    entries.sort(key=lambda item: item[0])
    removed = 0
    for _mtime, size, path in entries:
        if total <= cap_bytes:
            break
        if protect_name and path.name == protect_name:
            continue
        try:
            path.unlink()
            total -= size
            removed += 1
        except OSError:
            pass
    return removed


def cmd_sync_catalog(local_dir: str = "") -> int:
    clips: list[dict] = []
    source = "cache"
    error = ""

    try:
        req = urllib.request.Request(
            CATALOG_URL,
            headers={"User-Agent": "aerial-omarchy/1.0"},
        )
        with urllib.request.urlopen(req, timeout=CATALOG_TIMEOUT_SEC) as resp:
            data = resp.read(MAX_CATALOG_BYTES + 1)
            if len(data) > MAX_CATALOG_BYTES:
                raise ValueError("catalog exceeds size limit")
            parsed = json.loads(data.decode("utf-8"))
            clips = sanitize_catalog(parsed)
            if clips:
                atomic_write_json(CATALOG_PATH, clips)
                source = "network"
    except Exception as exc:
        error = str(exc)
        if CATALOG_PATH.is_file():
            try:
                clips = sanitize_catalog(json.loads(CATALOG_PATH.read_text(encoding="utf-8")))
            except Exception:
                clips = []

    local_clips = scan_local_dir(local_dir)
    cached, total_bytes = scan_cached_videos()

    print(
        json.dumps(
            {
                "ok": len(clips) > 0 or len(local_clips) > 0,
                "source": source,
                "error": error,
                "catalogCount": len(clips),
                "localCount": len(local_clips),
                "cachedCount": len(cached),
                "cachedBytes": total_bytes,
                "cachedFiles": cached,
                "clips": clips + local_clips,
            }
        )
    )
    return 0


def cmd_status(local_dir: str = "") -> int:
    clips: list[dict] = []
    if CATALOG_PATH.is_file():
        try:
            clips = sanitize_catalog(json.loads(CATALOG_PATH.read_text(encoding="utf-8")))
        except Exception:
            clips = []
    local_clips = scan_local_dir(local_dir)
    cached, total_bytes = scan_cached_videos()
    print(
        json.dumps(
            {
                "ok": True,
                "catalogCount": len(clips),
                "localCount": len(local_clips),
                "cachedCount": len(cached),
                "cachedBytes": total_bytes,
                "cachedFiles": cached,
                "clips": clips + local_clips,
            }
        )
    )
    return 0


def cmd_prefetch(raw_url: str, max_gb_str: str, fill_mode: bool = False) -> int:
    url = normalize_apple_url(raw_url)
    if not url:
        print(json.dumps({"ok": False, "error": "invalid url"}))
        return 1

    filename = url.rsplit("/", 1)[-1].split("?")[0]
    if not SAFE_FILENAME_RE.match(filename):
        print(json.dumps({"ok": False, "error": "invalid filename"}))
        return 1

    try:
        max_gb = max(0.0, min(100.0, float(max_gb_str)))
    except ValueError:
        max_gb = 5.0

    cap_bytes = int(max_gb * 1_000_000_000)
    VIDEOS_DIR.mkdir(parents=True, exist_ok=True)
    target = VIDEOS_DIR / filename

    if target.is_file() and target.stat().st_size > 0:
        os.utime(target, None)
        evicted = 0 if fill_mode else enforce_lru_cap(max_gb, protect_name=filename)
        cached, total_bytes = scan_cached_videos()
        print(
            json.dumps(
                {
                    "ok": True,
                    "downloaded": False,
                    "filename": filename,
                    "path": str(target),
                    "evicted": evicted,
                    "cacheFull": cap_bytes > 0 and total_bytes >= cap_bytes,
                    "cachedCount": len(cached),
                    "cachedBytes": total_bytes,
                    "cachedFiles": cached,
                }
            )
        )
        return 0

    existing_cached, existing_bytes = scan_cached_videos()
    if cap_bytes <= 0:
        if fill_mode:
            print(
                json.dumps(
                    {
                        "ok": True,
                        "downloaded": False,
                        "filename": filename,
                        "evicted": 0,
                        "cacheFull": True,
                        "cachedCount": len(existing_cached),
                        "cachedBytes": existing_bytes,
                        "cachedFiles": existing_cached,
                    }
                )
            )
            return 0
        print(json.dumps({"ok": False, "error": "cache limit is 0"}))
        return 1

    if fill_mode and existing_bytes >= cap_bytes:
        print(
            json.dumps(
                {
                    "ok": True,
                    "downloaded": False,
                    "filename": filename,
                    "evicted": 0,
                    "cacheFull": True,
                    "cachedCount": len(existing_cached),
                    "cachedBytes": existing_bytes,
                    "cachedFiles": existing_cached,
                }
            )
        )
        return 0

    transfer_budget = (
        min(max(0, cap_bytes - existing_bytes), MAX_SINGLE_VIDEO_BYTES)
        if fill_mode
        else min(cap_bytes, MAX_SINGLE_VIDEO_BYTES)
    )
    if transfer_budget <= 0:
        print(
            json.dumps(
                {
                    "ok": True,
                    "downloaded": False,
                    "filename": filename,
                    "evicted": 0,
                    "cacheFull": True,
                    "cachedCount": len(existing_cached),
                    "cachedBytes": existing_bytes,
                    "cachedFiles": existing_cached,
                }
            )
        )
        return 0

    part = VIDEOS_DIR / f".{filename}.{os.getpid()}.part"

    def _cleanup_part() -> None:
        try:
            part.unlink()
        except OSError:
            pass

    def _handle_term(_signum: int, _frame: object) -> None:
        _cleanup_part()
        raise SystemExit(143)

    def _reject_oversized(content_length: int = 0) -> int:
        _cleanup_part()
        if fill_mode:
            print(
                json.dumps(
                    {
                        "ok": True,
                        "downloaded": False,
                        "skippedTooLarge": True,
                        "contentLength": content_length,
                        "filename": filename,
                        "evicted": 0,
                        "cacheFull": False,
                        "cachedCount": len(existing_cached),
                        "cachedBytes": existing_bytes,
                        "cachedFiles": existing_cached,
                    }
                )
            )
            return 0
        print(json.dumps({"ok": False, "error": "video exceeds cache byte budget"}))
        return 1

    prev_sigterm = signal.signal(signal.SIGTERM, _handle_term)
    prev_sigint = signal.signal(signal.SIGINT, _handle_term)

    try:
        req = urllib.request.Request(url, headers={"User-Agent": "aerial-omarchy/1.0"})
        with urllib.request.urlopen(req, timeout=DOWNLOAD_TIMEOUT_SEC) as resp:
            cl_raw = resp.headers.get("Content-Length") if resp.headers else None
            try:
                content_length = int(cl_raw) if cl_raw else 0
            except ValueError:
                content_length = 0
            if content_length > transfer_budget:
                return _reject_oversized(content_length)

            bytes_written = 0
            oversized = False
            with part.open("wb") as fh:
                while True:
                    read_size = min(256 * 1024, (transfer_budget - bytes_written) + 1)
                    chunk = resp.read(read_size)
                    if not chunk:
                        break
                    if bytes_written + len(chunk) > transfer_budget:
                        oversized = True
                        break
                    fh.write(chunk)
                    bytes_written += len(chunk)

            if oversized:
                return _reject_oversized(bytes_written + len(chunk))
            if bytes_written <= 0:
                _cleanup_part()
                print(json.dumps({"ok": False, "error": "empty download"}))
                return 1
        os.replace(part, target)
    except Exception as exc:
        _cleanup_part()
        print(json.dumps({"ok": False, "error": str(exc)}))
        return 1
    finally:
        signal.signal(signal.SIGTERM, prev_sigterm)
        signal.signal(signal.SIGINT, prev_sigint)

    evicted = enforce_lru_cap(max_gb, protect_name=filename)
    cached, total_bytes = scan_cached_videos()
    print(
        json.dumps(
            {
                "ok": True,
                "downloaded": True,
                "filename": filename,
                "path": str(target),
                "evicted": evicted,
                "cacheFull": cap_bytes > 0 and total_bytes >= cap_bytes,
                "cachedCount": len(cached),
                "cachedBytes": total_bytes,
                "cachedFiles": cached,
            }
        )
    )
    return 0


def cmd_touch(filename: str) -> int:
    if SAFE_FILENAME_RE.match(filename):
        target = VIDEOS_DIR / filename
        if target.is_file():
            try:
                os.utime(target, None)
            except OSError:
                pass
    print(json.dumps({"ok": True}))
    return 0


def cmd_clear() -> int:
    removed = 0
    if VIDEOS_DIR.is_dir():
        for entry in VIDEOS_DIR.iterdir():
            if entry.is_file() and (SAFE_FILENAME_RE.match(entry.name) or entry.name.endswith(".part")):
                try:
                    entry.unlink()
                    removed += 1
                except OSError:
                    pass
    cached, total_bytes = scan_cached_videos()
    print(
        json.dumps(
            {
                "ok": True,
                "removed": removed,
                "cachedCount": len(cached),
                "cachedBytes": total_bytes,
                "cachedFiles": cached,
            }
        )
    )
    return 0


def main() -> int:
    if len(sys.argv) < 2:
        print(json.dumps({"ok": False, "error": "missing command"}))
        return 1

    cmd = sys.argv[1]
    if cmd == "sync-catalog":
        return cmd_sync_catalog(sys.argv[2] if len(sys.argv) > 2 else "")
    if cmd == "status":
        return cmd_status(sys.argv[2] if len(sys.argv) > 2 else "")
    if cmd == "prefetch":
        if len(sys.argv) < 4:
            print(json.dumps({"ok": False, "error": "usage: prefetch <url> <max_gb> [--fill]"}))
            return 1
        fill_mode = "--fill" in sys.argv[4:]
        return cmd_prefetch(sys.argv[2], sys.argv[3], fill_mode=fill_mode)
    if cmd == "touch":
        return cmd_touch(sys.argv[2] if len(sys.argv) > 2 else "")
    if cmd == "clear":
        return cmd_clear()

    print(json.dumps({"ok": False, "error": f"unknown command: {cmd}"}))
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
