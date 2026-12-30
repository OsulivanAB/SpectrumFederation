"""Lua 5.1 tests for the developer performance probe and the synthetic baseline."""

import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]


def _run(*args: str) -> str:
    lua = shutil.which("lua5.1")
    if not lua:
        pytest.fail("lua5.1 is required to execute the performance probe tests")

    result = subprocess.run(
        [lua, *args],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=600,
        check=False,
    )
    output = result.stdout + result.stderr
    assert result.returncode == 0, output
    return result.stdout


def test_perf_probe_lua():
    assert "0 failed" in _run("tests/lua/perf_probe_tests.lua")


def test_baseline_runs_every_scenario():
    """A tiny dataset, so the harness does not stop working unnoticed."""
    output = _run("tests/perf/baseline.lua", "120")
    for scenario in (
        "login",
        "first UI data",
        "publish (first)",
        "heartbeat (first)",
        "live awards x5",
        "first-time import",
        "import + live",
        "catch-up into profile",
        "BiS backfill",
    ):
        assert f"\n{scenario}" in output, output
