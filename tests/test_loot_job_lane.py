"""Lua 5.1 tests for the loot job lane and the background profile import."""

import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
LUA_TESTS = ROOT / "tests" / "lua" / "loot_job_lane_tests.lua"


def test_loot_job_lane_lua():
    lua = shutil.which("lua5.1")
    if not lua:
        pytest.fail("lua5.1 is required to execute the loot job lane tests")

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
