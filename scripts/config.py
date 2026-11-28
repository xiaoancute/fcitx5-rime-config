#!/usr/bin/env python3
"""Capture, verify and restore the explicit personal Rime overlay."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from datetime import datetime

REPO = Path(__file__).resolve().parent.parent


def read_json(name):
    return json.loads((REPO / name).read_text())


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def rime_dir(home):
    return home / ".local/share/fcitx5/rime"


def destination(name, home):
    if name.startswith("rime/"):
        return rime_dir(home) / name.removeprefix("rime/")
    if name.startswith("fcitx5/"):
        return home / ".config" / name
    if name.startswith("optional/environment.d/"):
        return home / ".config/environment.d" / Path(name).name
    if name.startswith("systemd/user/"):
        return home / ".config" / name
    if name.startswith("bin/"):
        return home / ".local" / name
    return None


def verified_snapshot():
    snapshot = read_json("snapshot.json")
    for name, info in snapshot["files"].items():
        path = REPO / name
        if not path.resolve().is_relative_to(REPO) or path.is_symlink():
            raise ValueError(f"Unsafe snapshot path: {name}")
        if not path.is_file() or path.stat().st_size != info["bytes"]:
            raise ValueError(f"Missing file or size mismatch: {name}")
        if digest(path) != info["sha256"]:
            raise ValueError(f"Checksum mismatch: {name}")
    return snapshot


def verify_model(path, model):
    if path.stat().st_size != model["bytes"] or digest(path) != model["sha256"]:
        raise ValueError("Model size/SHA-256 mismatch; file was not installed")
    with path.open("rb") as stream:
        if not stream.read(32).startswith(model["format_header"].encode() + b"\0"):
            raise ValueError("Unexpected model format")


def download_model(home):
    model = read_json("model.json")
    if Path(model["filename"]).name != model["filename"]:
        raise ValueError("Model filename must be a plain filename")
    cache = home / ".cache/fcitx5-rime-config" / model["sha256"]
    cache.mkdir(parents=True, exist_ok=True)
    path = cache / model["filename"]
    if path.is_file():
        verify_model(path, model)
        print(f"Verified cached model: {path}")
        return path
    fd, temp = tempfile.mkstemp(dir=cache, suffix=".download")
    os.close(fd)
    temp = Path(temp)
    try:
        subprocess.run([
            "curl", "--fail", "--location", "--retry", "2", "--connect-timeout", "15",
            "--max-time", "600", "--output", str(temp), model["url"],
        ], check=True)
        verify_model(temp, model)
        os.replace(temp, path)
    finally:
        temp.unlink(missing_ok=True)
    print(f"Downloaded and verified: {path}")
    return path


def capture(home):
    snapshot = read_json("snapshot.json")
    root = rime_dir(home)
    # Read and validate every source before changing repository files.
    sources = []
    for name in snapshot["files"]:
        target = REPO / name
        if not target.resolve().is_relative_to(REPO) or target.is_symlink():
            raise ValueError(f"Unsafe snapshot path: {name}")
        source = destination(name, home)
        if name == "licenses/rime-frost-GPL-3.0.txt":
            source = root / "LICENSE"
        if source is None or not source.is_file():
            raise ValueError(f"Snapshot source missing: {name}")
        sources.append((source, target, name))
    model = read_json("model.json")
    model_path = root / model["filename"]
    with model_path.open("rb") as stream:
        if not stream.read(32).startswith(model["format_header"].encode() + b"\0"):
            raise ValueError("Installed model has an unexpected format")
    model["bytes"] = model_path.stat().st_size
    model["sha256"] = digest(model_path)
    snapshot["upstream"]["commit"] = run("git", "-C", str(root), "rev-parse", "HEAD")
    snapshot["captured_at"] = datetime.now().astimezone().isoformat(timespec="seconds")
    for source, target, name in sources:
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)
        snapshot["files"][name] = {"bytes": target.stat().st_size, "sha256": digest(target)}
    for name, value in [("snapshot.json", snapshot), ("model.json", model)]:
        (REPO / name).write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n")
    print(f"Captured {len(sources)} files; inspect git diff before committing")


def restore(args):
    snapshot = verified_snapshot()
    home = args.home
    root = rime_dir(home)
    selected = []
    for name in snapshot["files"]:
        if name.startswith(("bin/", "systemd/")) and not args.with_timer:
            continue
        if name.startswith("optional/") and not args.with_environment:
            continue
        target = destination(name, home)
        if target is not None:
            selected.append((REPO / name, target))
    print(f"Rime target: {root}")
    print(f"Pinned upstream: {snapshot['upstream']['commit']}")
    for _, target in selected:
        print(f"  restore {target}")
    print("  restore verified language model; back up existing files")
    if not args.apply:
        print("Preview only. Use --apply to write. No download or clone was performed.")
        return
    if root.exists() and any(root.iterdir()):
        if not (root / ".git").exists():
            raise ValueError("Nonempty Rime directory is not an upstream checkout; stopped")
        commit = run("git", "-C", str(root), "rev-parse", "HEAD")
        remote = run("git", "-C", str(root), "remote", "get-url", "origin")
        if commit != snapshot["upstream"]["commit"]:
            raise ValueError("Existing upstream commit differs; review it manually before restoring")
        if remote.removesuffix(".git") != snapshot["upstream"]["repository"].removesuffix(".git"):
            raise ValueError("Existing upstream remote differs; stopped")
    # Finish network download before touching the active input method.
    model = download_model(home)
    if not root.exists() or not any(root.iterdir()):
        root.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["git", "clone", "--no-checkout", snapshot["upstream"]["repository"], str(root)], check=True)
        subprocess.run(["git", "-C", str(root), "checkout", "-B", "master", snapshot["upstream"]["commit"]], check=True)
        subprocess.run(["git", "-C", str(root), "branch", "--set-upstream-to=origin/master", "master"], check=True)
    selected.append((model, root / read_json("model.json")["filename"]))
    backup = home / ".local/state/fcitx5-rime-config/backups" / datetime.now().strftime("%Y%m%d-%H%M%S-%f")
    backup.mkdir(parents=True, mode=0o700)
    manifest = []
    # Take every backup before the first replacement.
    for _, target in selected:
        if target.is_symlink():
            raise ValueError(f"Refusing to replace symlink: {target}")
        entry = {"target": str(target), "existed": target.exists()}
        if target.exists():
            saved = backup / target.relative_to(home)
            saved.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(target, saved)
            entry["backup"] = str(saved)
        manifest.append(entry)
    (backup / "restore.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n")
    for source, target in selected:
        target.parent.mkdir(parents=True, exist_ok=True)
        fd, temp = tempfile.mkstemp(dir=target.parent, suffix=".tmp")
        os.close(fd)
        try:
            shutil.copy2(source, temp)
            os.replace(temp, target)
        finally:
            Path(temp).unlink(missing_ok=True)
    subprocess.run(["git", "-C", str(root), "update-index", "--assume-unchanged", "rime_frost.dict.yaml"], check=True)
    print(f"Restored {len(selected)} files. Backups: {backup}")
    print("Next: choose Rime > Deploy, then select 白霜小鹤双拼 in the schema menu.")
    if args.with_timer:
        print("To enable scheduled updates: systemctl --user daemon-reload && systemctl --user enable --now rime-frost-update.timer")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["verify", "capture", "download-model", "restore"])
    parser.add_argument("--home", type=Path, default=Path.home())
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--with-timer", action="store_true")
    parser.add_argument("--with-environment", action="store_true")
    args = parser.parse_args()
    args.home = args.home.expanduser().resolve()
    try:
        if args.command == "verify":
            snapshot = verified_snapshot()
            print(f"Verified {len(snapshot['files'])} snapshot files")
        elif args.command == "capture":
            capture(args.home)
        elif args.command == "download-model":
            download_model(args.home)
        else:
            restore(args)
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Error: {error}\n")


if __name__ == "__main__":
    main()
