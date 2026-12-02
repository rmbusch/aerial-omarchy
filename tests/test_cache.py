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


if __name__ == "__main__":
    test_sanitize_catalog()
    test_lru_eviction()
    test_fill_mode_respects_cap()
    print("test_cache.py: all assertions passed")
