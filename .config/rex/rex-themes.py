#!/usr/bin/env python3
"""Sync Rex custom themes between the app preferences and themes.json.

Rex stores custom themes as binary JSON in the Workspace.customThemes
preference, which mise's macOS defaults cannot express.

  rex-themes.py export   write the current themes to themes.json
  rex-themes.py apply    write themes.json to the preferences if they differ
"""

import json
import plistlib
import subprocess
import sys
from pathlib import Path

DOMAIN = "com.superlogical.rex"
KEY = "Workspace.customThemes"
THEMES_FILE = Path(__file__).resolve().parent / "themes.json"


def read_current():
    out = subprocess.run(
        ["defaults", "export", DOMAIN, "-"], capture_output=True, check=True
    ).stdout
    raw = plistlib.loads(out).get(KEY)
    return json.loads(raw) if raw else None


def by_id(themes):
    return sorted(themes or [], key=lambda t: t["id"])


def export():
    themes = read_current()
    if themes is None:
        sys.exit(f"{KEY} is not set")
    THEMES_FILE.write_text(json.dumps(by_id(themes), indent=2, sort_keys=True) + "\n")
    print(f"exported {len(themes)} themes to {THEMES_FILE}")


def apply():
    themes = json.loads(THEMES_FILE.read_text())
    if by_id(read_current()) == by_id(themes):
        print("rex themes: up to date")
        return
    data = json.dumps(themes, separators=(",", ":")).encode()
    subprocess.run(["defaults", "write", DOMAIN, KEY, "-data", data.hex()], check=True)
    print(f"rex themes: wrote {len(themes)} themes (restart Rex to load them)")


if __name__ == "__main__":
    commands = {"export": export, "apply": apply}
    if len(sys.argv) != 2 or sys.argv[1] not in commands:
        sys.exit(__doc__)
    commands[sys.argv[1]]()
