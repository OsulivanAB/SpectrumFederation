"""PR validation must run every test, not a hand-maintained allowlist."""

from __future__ import annotations

import re
from pathlib import Path

import pytest
from conftest import SLOWEST_TESTS

REPO_ROOT = Path(__file__).resolve().parents[1]
TESTS_DIR = REPO_ROOT / "tests"
WORKFLOWS = (
    "pr-beta-validation.yml",
    "pr-main-validation.yml",
)
# Options that would let pytest drop tests while the job stays green.
SELECTION_OPTIONS = re.compile(
    r"(^|\s)(-k|-m|-x|--ignore\S*|--deselect\S*|--last-failed|--lf|--maxfail\S*)(\s|=|$)"
)


def _pytest_commands(workflow: str) -> list[str]:
    text = (REPO_ROOT / ".github" / "workflows" / workflow).read_text(encoding="utf-8")
    return re.findall(r"^\s*run:\s*python -m pytest(.*)$", text, flags=re.MULTILINE)


@pytest.mark.parametrize("workflow", WORKFLOWS)
def test_workflow_runs_the_whole_tests_directory(workflow):
    commands = _pytest_commands(workflow)
    assert len(commands) == 1, f"{workflow} should have exactly one pytest step"
    arguments = commands[0].split()
    assert arguments[0] == "tests", f"{workflow} must collect the tests directory"
    assert not [arg for arg in arguments[1:] if arg.startswith("tests")]
    assert not SELECTION_OPTIONS.search(commands[0])


def test_every_lua_suite_is_run_by_a_python_test():
    """A Lua file that no pytest wrapper names would never run in CI."""
    wrappers = "".join(
        path.read_text(encoding="utf-8") for path in TESTS_DIR.glob("test_*.py")
    )
    orphans = [
        path.name
        for path in sorted((TESTS_DIR / "lua").glob("*.lua"))
        if f'"{path.name}"' not in wrappers and f"/{path.name}" not in wrappers
    ]
    assert orphans == []


def test_slow_test_ordering_names_still_exist():
    """A rename would silently let the slow suites queue on one worker again."""
    wrapper = (TESTS_DIR / "test_guild_supplies.py").read_text(encoding="utf-8")
    for name in SLOWEST_TESTS:
        assert f"def {name}(" in wrapper


def test_python_tests_follow_the_discovery_pattern():
    """pytest only collects test_*.py, so a misnamed test file would be skipped."""
    misnamed = [
        str(path.relative_to(REPO_ROOT))
        for path in sorted(TESTS_DIR.rglob("*.py"))
        if not path.name.startswith("test_")
        and re.search(r"^def test_", path.read_text(encoding="utf-8"), flags=re.MULTILINE)
    ]
    assert misnamed == []
