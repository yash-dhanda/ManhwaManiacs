"""Errors the apps hit on a device, appended to a file next to the database.

The app replaces a widget that throws with "Something broke", and the cause
used to stay on the phone. A flat JSONL file, not a table: it is read by hand,
needs no migration, and must keep working when the database does not.
"""

from __future__ import annotations

import json
import threading
from pathlib import Path
from typing import Any

from core.config import get_settings
from core.time_utils import utcnow

FILE_NAME = "client-errors.jsonl"
#: One rotation is kept, so the pair never exceeds twice this.
MAX_BYTES = 5 * 1024 * 1024

_lock = threading.Lock()


def log_path() -> Path:
    return Path(get_settings().db_path).parent / FILE_NAME


def append(user_id: int, report: dict[str, Any]) -> None:
    path = log_path()
    line = json.dumps(
        {"at": utcnow().isoformat(), "user": user_id, **report}, ensure_ascii=False
    )
    with _lock:
        if path.exists() and path.stat().st_size > MAX_BYTES:
            path.replace(path.with_suffix(".1.jsonl"))
        with path.open("a", encoding="utf-8") as handle:
            handle.write(line + "\n")
