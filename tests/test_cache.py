#!/usr/bin/env python3
"""Unit tests for bin/aerial-cache.py sanitization and LRU cache eviction."""

import importlib.util
import os
import tempfile
import time
from pathlib import Path

MODULE_PATH = Path(__file__).resolve().parent.parent / "bin" / "aerial-cache.py"
spec = importlib.util.spec_from_file_location("aerial_cache", MODULE_PATH)
mod = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(mod)


def test_sanitize_catalog():
    raw = [
        {
            "id": "abc",
            "name": "<img src=x>Mountains\n",
            "accessibilityLabel": "China",
            "type": "Landscape",
            "timeOfDay": "DAY",
            "src": {
                "H2654k": "https://sylvan.apple.com/Aerials/2x/Videos/a.mov",
                "H2651080p": "https://evil.example/a.mov",
            },
        },
        {"id": "bad", "src": {"H2654k": "https://evil.example/b.mov"}},
    ]
    out = mod.sanitize_catalog(raw)
    assert len(out) == 1
    assert out[0]["name"] == "Mountains"
    assert out[0]["type"] == "landscape"
    assert out[0]["timeOfDay"] == "day"
    assert out[0]["src"] == {"H2654k": "http://sylvan.apple.com/Aerials/2x/Videos/a.mov"}


def test_lru_eviction():
    with tempfile.TemporaryDirectory() as tmp:
        vids = Path(tmp) / "videos"
        vids.mkdir()
        mod.VIDEOS_DIR = vids

        old_f = vids / "old.mov"
        mid_f = vids / "mid.mov"
        new_f = vids / "new.mov"

        # 3 files of 600 bytes each = 1800 bytes; cap at 0.0000012 GB = 1200 bytes
        for idx, f in enumerate((old_f, mid_f, new_f)):
            f.write_bytes(b"x" * 600)
            os.utime(f, (time.time() - (30 - idx * 10), time.time() - (30 - idx * 10)))

        evicted = mod.enforce_lru_cap(0.0000012, protect_name="new.mov")
        assert evicted == 1
        assert not old_f.exists()
        assert mid_f.exists()
        assert new_f.exists()


def test_fill_mode_respects_cap():
    import io
    import json
    from contextlib import redirect_stdout

    with tempfile.TemporaryDirectory() as tmp:
        vids = Path(tmp) / "videos"
        vids.mkdir()
        mod.VIDEOS_DIR = vids

        # Pre-populate 1200 bytes when cap is 1000 bytes (0.000001 GB)
        (vids / "existing.mov").write_bytes(b"x" * 1200)
        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = mod.cmd_prefetch(
                "http://sylvan.apple.com/Aerials/2x/Videos/new_clip.mov",
                "0.000001",
                fill_mode=True,
            )
        assert rc == 0
        payload = json.loads(buf.getvalue())
        assert payload["ok"] is True
        assert payload["downloaded"] is False
        assert payload["cacheFull"] is True
        assert (vids / "existing.mov").exists()


def test_prefetch_byte_budget_enforced():
    import io
    import json
    from contextlib import redirect_stdout

    class _FakeResp:
        def __init__(self, chunks, headers=None):
            self._chunks = list(chunks)
            self.headers = headers or {}

        def read(self, _n=-1):
            return self._chunks.pop(0) if self._chunks else b""

        def __enter__(self):
            return self

        def __exit__(self, *_exc):
            return False

    orig_urlopen = mod.urllib.request.urlopen
    try:
        with tempfile.TemporaryDirectory() as tmp:
            vids = Path(tmp) / "videos"
            vids.mkdir()
            mod.VIDEOS_DIR = vids

            # 1. Oversized stream without Content-Length in normal mode is aborted & .part deleted
            mod.urllib.request.urlopen = lambda _req, timeout=30: _FakeResp([b"a" * 600, b"b" * 600])
            buf = io.StringIO()
            with redirect_stdout(buf):
                rc = mod.cmd_prefetch(
                    "http://sylvan.apple.com/Aerials/2x/Videos/huge_clip.mov",
                    "0.000001",  # 1000-byte cap
                    fill_mode=False,
                )
            assert rc == 1
            payload = json.loads(buf.getvalue())
            assert payload["ok"] is False
            assert not (vids / "huge_clip.mov").exists()
            assert list(vids.iterdir()) == []

            # 2. Oversized Content-Length rejected before writing anything (even when cache is empty)
            mod.urllib.request.urlopen = lambda _req, timeout=30: _FakeResp(
                [b"a" * 2000], headers={"Content-Length": "2000"}
            )
            buf = io.StringIO()
            with redirect_stdout(buf):
                rc = mod.cmd_prefetch(
                    "http://sylvan.apple.com/Aerials/2x/Videos/cl_huge.mov",
                    "0.000001",
                    fill_mode=False,
                )
            assert rc == 1
            assert list(vids.iterdir()) == []

            # 3. Fill mode enforces remaining budget (existing 600B + 500B > 1000B) without Content-Length
            (vids / "existing.mov").write_bytes(b"e" * 600)
            mod.urllib.request.urlopen = lambda _req, timeout=30: _FakeResp([b"c" * 300, b"d" * 200])
            buf = io.StringIO()
            with redirect_stdout(buf):
                rc = mod.cmd_prefetch(
                    "http://sylvan.apple.com/Aerials/2x/Videos/too_big_for_remaining.mov",
                    "0.000001",
                    fill_mode=True,
                )
            assert rc == 0
            payload = json.loads(buf.getvalue())
            assert payload["ok"] is True
            assert payload["downloaded"] is False
            assert payload["skippedTooLarge"] is True
            assert not (vids / "too_big_for_remaining.mov").exists()
            assert sorted(p.name for p in vids.iterdir()) == ["existing.mov"]

            # 4. Download within remaining budget succeeds cleanly
            mod.urllib.request.urlopen = lambda _req, timeout=30: _FakeResp([b"ok" * 150])
            buf = io.StringIO()
            with redirect_stdout(buf):
                rc = mod.cmd_prefetch(
                    "http://sylvan.apple.com/Aerials/2x/Videos/fits.mov",
                    "0.000001",
                    fill_mode=True,
                )
            assert rc == 0
            payload = json.loads(buf.getvalue())
            assert payload["ok"] is True
            assert payload["downloaded"] is True
            assert (vids / "fits.mov").stat().st_size == 300
            assert sorted(p.name for p in vids.iterdir()) == ["existing.mov", "fits.mov"]
    finally:
        mod.urllib.request.urlopen = orig_urlopen


if __name__ == "__main__":
    test_sanitize_catalog()
    test_lru_eviction()
    test_fill_mode_respects_cap()
    test_prefetch_byte_budget_enforced()
    print("test_cache.py: all assertions passed")
