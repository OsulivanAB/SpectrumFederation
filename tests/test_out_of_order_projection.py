"""Lua 5.1 tests for incremental projection of out-of-order RC/outcome pairs."""

import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
LUA_TESTS = ROOT / "tests" / "lua" / "out_of_order_projection_tests.lua"


def test_out_of_order_projection_lua():
    lua = shutil.which("lua5.1") or shutil.which("lua")
    if not lua:
        pytest.skip("Lua 5.1 is not installed")

    result = subprocess.run(
        [lua, str(LUA_TESTS)],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=600,
        check=False,
    )
    output = result.stdout + result.stderr
    assert result.returncode == 0, output
    assert "0 failed" in result.stdout, output
