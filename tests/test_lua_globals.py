"""Addon code must not write the global `_`, a known source of UI taint."""

from __future__ import annotations

import re
import shutil
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
ADDON_DIRS = (
    "SpectrumFederation/modules",
    "SpectrumFederation/locale",
    "SpectrumFederation_CursedSurgeTracker",
    "SpectrumFederation_RCLootCouncilIntegration",
)
# luac listing: "  12  [34]  SETGLOBAL  0 -1  ; _"
GLOBAL_UNDERSCORE_WRITE = re.compile(r"\[(\d+)\]\s+SETGLOBAL\s.*;\s_$", re.MULTILINE)


def _luac51() -> str:
    path = shutil.which("luac5.1")
    if path:
        return path
    pytest.fail("luac5.1 is required to check global writes")


def test_no_global_underscore_writes():
    offenders = []
    for directory in ADDON_DIRS:
        for source in sorted((REPO_ROOT / directory).rglob("*.lua")):
            listing = subprocess.run(
                [_luac51(), "-l", "-p", str(source)],
                check=True,
                capture_output=True,
                text=True,
            ).stdout
            offenders += [
                f"{source.relative_to(REPO_ROOT)}:{line}"
                for line in GLOBAL_UNDERSCORE_WRITE.findall(listing)
            ]
    assert offenders == []
