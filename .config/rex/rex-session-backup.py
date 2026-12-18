#!/usr/bin/env python3
"""Save Rex sessions to JSON and rebuild them later.

Rex's own snapshot is usually restored after a server restart. This tool keeps an
independent copy (session/window labels, pane layout, cwd, resume commands, and
scrollback text) so sessions can be rebuilt even if a server update drops the
snapshot.

  rex-session-backup.py save [-S SERVER]
  rex-session-backup.py restore [FILE] [-S SERVER] [--dry-run] [--force]
"""

import argparse
import datetime
import json
import os
import shlex
import subprocess
import sys
from pathlib import Path
from urllib.parse import unquote, urlparse

BACKUP_DIR = Path.home() / ".local/state/rex-session-backup"


def rex(server, *args, input_json=None, check=True):
    cmd = ["rex"] + (["-S", server] if server else []) + list(args)
    if input_json is not None:
        cmd.append(json.dumps(input_json, ensure_ascii=False))
    res = subprocess.run(cmd, capture_output=True, text=True)
    if check and res.returncode != 0:
        raise RuntimeError(f"{' '.join(cmd)}: {res.stderr.strip()}")
    return res.stdout


def rex_json(server, *args, input_json=None, check=True):
    out = rex(server, *args, input_json=input_json, check=check)
    return json.loads(out) if out.strip() else {}


def block_call(server, sid, bid, method, payload=None):
    try:
        return rex_json(server, "block", "call", "-s", sid, "-b", bid, method,
                        input_json=payload if payload is not None else {})
    except (RuntimeError, json.JSONDecodeError):
        return {}


def pwd_of(server, sid, bid):
    url = block_call(server, sid, bid, "pwd").get("pwd")
    if url:
        return unquote(urlparse(url).path) or None
    fg = block_call(server, sid, bid, "process").get("foreground") or {}
    return fg.get("cwd")


def resume_of(server, sid, bid):
    for rec in block_call(server, sid, bid, "program_resume_records").get("records", []):
        if rec.get("chosen") and rec.get("trusted") and rec.get("command"):
            return {"program": rec.get("program"), "cwd": rec.get("cwd"), "command": rec["command"]}
    return None


def describe_block(server, sid, bid, scroll_dir):
    proc = block_call(server, sid, bid, "process")
    fg = proc.get("foreground") or {}
    info = {
        "block_id": bid,
        "cwd": pwd_of(server, sid, bid),
        "resume": resume_of(server, sid, bid),
        "foreground": fg.get("name"),
    }
    text = block_call(server, sid, bid, "format", {"trim": True, "unwrap": True}).get("content")
    if text:
        path = scroll_dir / f"{bid.split(':')[-1]}.txt"
        path.write_text(text)
        os.chmod(path, 0o600)
        info["scrollback_file"] = str(path)
    return info


def save(args):
    server = args.server
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    out_dir = BACKUP_DIR / f"{server or 'local'}-{stamp}"
    scroll_dir = out_dir / "scrollback"
    scroll_dir.mkdir(parents=True, mode=0o700)
    os.chmod(BACKUP_DIR, 0o700)
    os.chmod(out_dir, 0o700)

    sessions = []
    for s in rex_json(server, "api", "call", "session.list", input_json={}).get("sessions", []):
        sid = s["session_id"]
        view = rex_json(server, "api", "call", "-s", sid, "session.view", input_json={})
        windows = []
        for w in view.get("windows", []):
            tiled = [layer for layer in w.get("layers", []) if layer.get("kind") == "tiled"]
            if not tiled or not tiled[0].get("layout"):
                continue
            blocks = {b["block_id"]: describe_block(server, sid, b["block_id"], scroll_dir)
                      for b in tiled[0].get("blocks", [])}
            windows.append({
                "label": w.get("label"),
                "active": w.get("window_id") == view.get("active_window_id"),
                "layout": tiled[0]["layout"],
                "blocks": blocks,
            })
        sessions.append({"session_id": sid, "label": view.get("label") or s.get("label"), "windows": windows})

    data = {"saved_at": stamp, "server": server, "sessions": sessions}
    path = out_dir / "sessions.json"
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2))
    os.chmod(path, 0o600)
    latest = BACKUP_DIR / f"{server or 'local'}-latest"
    if latest.is_symlink() or latest.exists():
        latest.unlink()
    latest.symlink_to(out_dir)
    total = sum(len(w["blocks"]) for s in sessions for w in s["windows"])
    print(f"saved {len(sessions)} sessions / {sum(len(s['windows']) for s in sessions)} tabs / {total} panes -> {path}")


def first_leaf(node):
    while node.get("split"):
        node = node["split"]["before"]
    return node["block_id"]


def is_default_label(label):
    return not label or label.startswith("Window ")


def view_blocks(server, sid):
    view = rex_json(server, "api", "call", "-s", sid, "session.view", input_json={})
    return view


def type_resume(server, sid, new_bid, info, dry):
    res = info.get("resume")
    if not res:
        return
    line = shlex.join(res["command"])
    if res.get("cwd") and res["cwd"] != info.get("cwd"):
        line = f"cd {shlex.quote(res['cwd'])} && {line}"
    print(f"      resume: {line}")
    if not dry:
        rex(server, "block", "call", "-s", sid, "-b", new_bid, "write", input_json={"data": line + "\r"})


def build(server, sid, node, anchor, blocks, dry):
    """Split `anchor` to match `node`, then fill each leaf."""
    split = node.get("split")
    if not split:
        info = blocks.get(node["block_id"], {})
        type_resume(server, sid, anchor, info, dry)
        return
    direction = "right" if split["direction"] == "horizontal" else "below"
    ratio = max(5, min(95, round((1 - split["ratio"]) * 100)))
    after_info = blocks.get(first_leaf(split["after"]), {})
    print(f"      split {direction} {ratio}% cwd={after_info.get('cwd')}")
    new_bid = "dry-run"
    if not dry:
        cmd = ["split", "-s", sid, "-b", anchor, "--split", direction, "--ratio", str(ratio), "--focus=false", "--json"]
        if after_info.get("cwd"):
            cmd += ["--cwd", after_info["cwd"]]
        new_bid = json.loads(rex(server, *cmd)).get("block_id")
    build(server, sid, split["before"], anchor, blocks, dry)
    build(server, sid, split["after"], new_bid, blocks, dry)


def window_block(server, sid, window_id):
    for w in view_blocks(server, sid).get("windows", []):
        if w["window_id"] == window_id:
            return w["focused_block_id"]
    raise RuntimeError(f"window {window_id} not found")


def restore(args):
    server = args.server
    path = Path(args.file) if args.file else BACKUP_DIR / f"{server or 'local'}-latest" / "sessions.json"
    data = json.loads(path.read_text())
    existing = rex_json(server, "api", "call", "session.list", input_json={}).get("sessions", [])
    existing_ids = {s["session_id"] for s in existing}
    existing_labels = {s.get("label") for s in existing}
    dry = args.dry_run

    for s in data["sessions"]:
        if args.only and s["label"] not in args.only:
            continue
        if not args.force and (s["session_id"] in existing_ids or s["label"] in existing_labels):
            print(f"skip session '{s['label']}' (already exists; Rex restored it)")
            continue
        if not s["windows"]:
            continue
        print(f"session '{s['label']}'")
        sid = "dry-run"
        active_window = None
        for i, w in enumerate(s["windows"]):
            root_info = w["blocks"].get(first_leaf(w["layout"]), {})
            label = None if is_default_label(w["label"]) else w["label"]
            print(f"  tab '{w['label']}' cwd={root_info.get('cwd')}")
            if dry:
                build(server, sid, w["layout"], "dry-run", w["blocks"], dry)
                continue
            cwd = ["--cwd", root_info["cwd"]] if root_info.get("cwd") else []
            if i == 0:
                created = json.loads(rex(server, "new", s["label"], *cwd, *(["--window", label] if label else []), "--json"))
                sid = created.get("session_id") or created.get("id")
                win = rex_json(server, "api", "call", "-s", sid, "session.view", input_json={})["windows"][0]
            else:
                created = json.loads(rex(server, "window", "new", "-s", sid, *([label] if label else []), *cwd, "--focus=false", "--json"))
                win = {"window_id": created.get("window_id") or created.get("id")}
            if w.get("active"):
                active_window = win["window_id"]
            build(server, sid, w["layout"], window_block(server, sid, win["window_id"]), w["blocks"], dry)
        if active_window and not dry:
            rex(server, "window", "focus", "-s", sid, active_window, check=False)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    for name in ("save", "restore"):
        sp = sub.add_parser(name)
        sp.add_argument("-S", "--server", help="Rex host label, such as mac-mini")
        if name == "restore":
            sp.add_argument("file", nargs="?", help="sessions.json (default: latest backup)")
            sp.add_argument("--dry-run", action="store_true", help="print what would be created")
            sp.add_argument("--only", action="append", metavar="LABEL", help="restore only this session (repeatable)")
            sp.add_argument("--force", action="store_true", help="restore even if a session with the same label exists")
    args = p.parse_args()
    try:
        save(args) if args.cmd == "save" else restore(args)
    except RuntimeError as e:
        sys.exit(f"error: {e}")


if __name__ == "__main__":
    main()
