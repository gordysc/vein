"""Generate a V1 profile and its mirror without using the current writer."""

from datetime import datetime, timedelta
import plistlib
from uuid import uuid4


def install(home, origin):
    directory = home / "Library/Application Support/Vein"
    directory.mkdir(parents=True, mode=0o700)
    records = {
        "bookmarks.items.v1": [
            {"title": "Zürich", "url": origin + "city"},
            {"title": "A map", "url": origin + "map#north"},
        ],
        "history.visits": [
            {"id": str(uuid4()).upper(), "title": f"Visit {i}", "url": origin + str(i),
             "time": datetime(2025, 1, 1) + timedelta(seconds=i)}
            for i in range(1000)
        ],
        "session.restoreOnStartup": True,
        "search.provider": "off",
        "permissions.media": {"https://example.test": {"camera": False, "microphone": True}},
        "session.snapshot": {"version": 1, "clean": False, "selected": 1,
                             "tabs": [origin + "city", origin + "map"]},
        "test.opaque": b"profile-sentinel",
    }
    profile = {"version": 1, "store": str(uuid4()).upper(), "records": records}
    data = plistlib.dumps(profile, fmt=plistlib.FMT_BINARY)
    for name in ("profile.plist", "recovery.plist"):
        (directory / name).write_bytes(data)
    return directory
