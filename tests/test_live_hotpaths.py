"""Run the production Lua live hot-path regressions for issue #515."""

from __future__ import annotations

import shutil
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
LUA_TESTS = REPO_ROOT / "tests" / "lua" / "live_hotpath_tests.lua"


def test_live_hotpaths_production_lua():
    lua = shutil.which("lua5.1")
    if not lua:
        pytest.fail("lua5.1 is required to execute the production live hot-path tests")
    result = subprocess.run(
        [lua, str(LUA_TESTS)],
        cwd=REPO_ROOT,
        check=False,
        capture_output=True,
        text=True,
        timeout=300,
    )
    assert result.returncode == 0, result.stdout[-4000:] + result.stderr[-4000:]
