"""Run the production Lua bounded-derivation regressions for issue #516."""

from __future__ import annotations

import shutil
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
LUA_TESTS = REPO_ROOT / "tests" / "lua" / "bounded_derivation_tests.lua"


def test_bounded_derivation_production_lua():
    lua = shutil.which("lua5.1")
    if not lua:
        pytest.fail("lua5.1 is required to execute the production bounded-derivation tests")
    result = subprocess.run(
        [lua, str(LUA_TESTS)],
        cwd=REPO_ROOT,
        check=False,
        capture_output=True,
        text=True,
        timeout=300,
    )
    assert result.returncode == 0, result.stdout[-4000:] + result.stderr[-4000:]
