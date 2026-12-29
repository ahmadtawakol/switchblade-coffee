#!/usr/bin/env python3
"""Build a deterministic release from a clean source checkout and an unpaired module."""
import hashlib
from pathlib import Path
import re
from subprocess import check_output
import zipfile

root = Path(__file__).resolve().parent.parent
dest = root / "dist"
manifest = (root / "plugin/switchblade.toml").read_bytes()
version = re.search(rb'^version = "([0-9]+\.[0-9]+\.[0-9]+)\+off"$', manifest, re.M)
if not version:
    raise SystemExit("Expected the source manifest.")
name = "Coffee-" + version[1].decode("ascii") + "-macOS-arm64"
# Only these files go in the archive. No helper binary, local keys, settings or logs.
files = """
ANOMALY-LICENSE.txt LICENSE UNICODE-LICENSE.txt THIRD_PARTY.md
README.md PRIVACY.md DEVELOPMENT.md docs/widget.svg
Engine.swift Menu.swift Mug.swift Switchblade.swift Watch.swift WidgetClick.swift main.swift
install.py build.sh test.sh scripts/package.py
plugin/package.blood plugin/plugin.blood plugin/panel.blood plugin/switchblade.toml
tests/test_install.py tests/engine/main.swift tests/mug/main.swift tests/power/main.swift
tests/widget/main.swift tests/plugin/abi.mjs tests/plugin/test.mjs
""".split()
if (root / ".git").exists():
    def git(*args):
        return check_output(["git", *args], cwd=root)
    if git("status", "--porcelain", "--untracked-files=no"):
        raise SystemExit("Commit or restore tracked changes before packaging.")
    if set(files) - set(git("ls-files").decode().splitlines()):
        raise SystemExit("The source manifest lists untracked files.")
files.append("plugin/plugin.wasm")
wasm = (root / files[-1]).read_bytes()
if (wasm.count(b"COFFEE_LOCAL_KEY_" + b"X"*47) != 1 or
        wasm.count(b"127.0.0.1:56631") != 1 or manifest.count(b"127.0.0.1:56631") != 1):
    raise SystemExit("Build fresh, unpaired plugin files first.")

dest.mkdir(exist_ok=True)
archive = dest / (name + ".zip")
with zipfile.ZipFile(archive, "w") as output:
    for path in sorted(files):
        source = root / path
        if source.is_symlink() or source.resolve() != source:
            raise SystemExit(f"Unexpected link: {path}")
        data = source.read_bytes()
        if b"/Users" + b"/" in data or b"-----BEGIN " + b"PRIVATE KEY-----" in data:
            raise SystemExit(f"Unexpected private data: {path}")
        entry = zipfile.ZipInfo(name + "/" + path, date_time=(2026, 1, 1, 0, 0, 0))
        entry.create_system = 3
        entry.external_attr = (0o100755 if path.endswith(".sh") else 0o100644) << 16
        output.writestr(entry, data, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
digest = hashlib.sha256(archive.read_bytes()).hexdigest()
checksum = archive.with_suffix(".zip.sha256")
checksum.write_text(f"{digest}  {archive.name}\n")
print(checksum.read_text(), end="")
