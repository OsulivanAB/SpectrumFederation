"""Shared pytest configuration."""

from __future__ import annotations

# The two Lua suites that take far longer than everything else combined. CI runs
# with pytest-xdist, which hands each worker consecutive tests, so left in file
# order these can queue on one worker and run back to back.
SLOWEST_TESTS = (
    "test_guild_supplies_soft_delete_465",
    "test_guild_supplies_contributor_corrections_459",
)


def pytest_collection_modifyitems(items):
    """Start the slowest tests first, each on its own worker.

    With ``--maxschedchunk 1`` xdist first gives every worker two consecutive
    tests, so each slow test is paired with one quick test. Order only: nothing
    is skipped or deselected.
    """
    slow = [item for name in SLOWEST_TESTS for item in items if item.name == name]
    quick = [item for item in items if item not in slow]
    ordered = []
    for item in slow:
        ordered.append(item)
        if quick:
            ordered.append(quick.pop(0))
    items[:] = ordered + quick
