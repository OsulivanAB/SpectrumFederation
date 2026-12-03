"""Run production Lua Loot Helper startup deferral tests and benchmark."""

from __future__ import annotations

import shutil
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
DEFERRAL_TESTS = REPO_ROOT / "tests" / "lua" / "loot_helper_startup_deferral_tests.lua"
STARTUP_BENCHMARK = REPO_ROOT / "tests" / "lua" / "loot_helper_startup_benchmark.lua"


def _lua51() -> str:
    path = shutil.which("lua5.1")
    if path:
        return path
    pytest.fail("lua5.1 is required to execute production Loot Helper startup tests")


def _run_lua(script: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [_lua51(), str(script)],
        cwd=REPO_ROOT,
        check=False,
        capture_output=True,
        text=True,
    )


def test_loot_helper_startup_deferral_production_lua():
    result = _run_lua(DEFERRAL_TESTS)
    if result.returncode != 0:
        pytest.fail(
            "lua5.1 Loot Helper startup deferral tests failed\n"
            f"stdout:\n{result.stdout}\n"
            f"stderr:\n{result.stderr}"
        )
    assert "0 failed" in result.stdout


def test_loot_helper_startup_benchmark_production_lua():
    result = _run_lua(STARTUP_BENCHMARK)
    if result.returncode != 0:
        pytest.fail(
            "lua5.1 Loot Helper startup benchmark failed\n"
            f"stdout:\n{result.stdout}\n"
            f"stderr:\n{result.stderr}"
        )
    assert "large-valid profiles=5" in result.stdout
    assert "large-legacy-bonus" in result.stdout
