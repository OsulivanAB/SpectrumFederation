"""Multi-peer Lua 5.1 tests for catch-up of external counter-0 loot rows."""

import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
LUA_TESTS = ROOT / "tests" / "lua" / "external_row_sync_tests.lua"


def test_external_row_sync_lua():
    lua = shutil.which("lua5.1") or shutil.which("lua")
    if not lua:
        pytest.skip("Lua 5.1 is not installed")

    result = subprocess.run(
        [lua, str(LUA_TESTS)],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=300,
        check=False,
    )
    output = result.stdout + result.stderr
    assert result.returncode == 0, output
    assert "0 failed" in result.stdout, output
