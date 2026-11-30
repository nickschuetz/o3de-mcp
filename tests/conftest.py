# Copyright (c) Contributors to the Open 3D Engine Project.
# For complete copyright and license terms please see the LICENSE at the root of this distribution.
#
# SPDX-License-Identifier: Apache-2.0 OR MIT

"""Shared pytest configuration and fixtures for live editor tests."""

from __future__ import annotations

import os

import pytest


def _enabled(name: str) -> bool:
    return os.environ.get(name, "0") in ("1", "true")


def pytest_configure(config: pytest.Config) -> None:
    config.addinivalue_line(
        "markers",
        "live_editor: mark a test as requiring a running O3DE Editor instance. "
        "Skipped unless O3DE_LIVE_EDITOR_TEST=1 is set.",
    )
    config.addinivalue_line(
        "markers",
        "secure_mode: a live test for an editor started with AI_COMPANION_SECURE_MODE=1. "
        "Runs only when O3DE_LIVE_SECURE=1 is set, and then the other live tests do not.",
    )


def pytest_collection_modifyitems(config: pytest.Config, items: list[pytest.Item]) -> None:
    if not _enabled("O3DE_LIVE_EDITOR_TEST"):
        skip_live = pytest.mark.skip(reason="Live editor tests require O3DE_LIVE_EDITOR_TEST=1")
        for item in items:
            if "live_editor" in item.keywords:
                item.add_marker(skip_live)
        return

    # A secure-mode editor refuses editor Python, so the two kinds of live test need
    # different editors: run the kind this editor was started for and drop the other.
    secure_run = _enabled("O3DE_LIVE_SECURE")
    kept: list[pytest.Item] = []
    dropped: list[pytest.Item] = []
    for item in items:
        is_live = "live_editor" in item.keywords
        is_secure = "secure_mode" in item.keywords
        (dropped if is_live and is_secure != secure_run else kept).append(item)
    if dropped:
        config.hook.pytest_deselected(items=dropped)
        items[:] = kept
