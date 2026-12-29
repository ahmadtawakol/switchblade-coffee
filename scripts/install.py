#!/usr/bin/env python3
"""Local, per-user installer for Coffee. Requires Python 3.9+ on Apple silicon."""

import http.client
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import secrets
import socket
import stat
import subprocess
import sys
import tempfile
import time

root = Path(__file__).resolve().parent.parent
switchblade = Path("/Applications/Switchblade.app/Contents/MacOS/switchblade")
home = Path.home()
folder = home / "Library/Application Support/SwitchbladeCoffee"
target = home / ".config/switchblade/extensions/coffee"
label = "local.switchblade.coffee"
agent = home / "Library/LaunchAgents" / (label + ".plist")
domain = "gui/" + str(os.getuid())
marker = ".switchblade-coffee"
sentinel = b"COFFEE_LOCAL_KEY_" + b"X" * 47
endpoint = b"127.0.0.1:56631"
sources = ["Engine.swift", "Menu.swift", "Watch.swift", "Mug.swift", "WidgetClick.swift",
           "Switchblade.swift", "ManualUpdates.swift", "main.swift",
           "../installer/CoffeeInstaller.swift", "../installer/LocalPair.swift", "../installer/ReleaseFeed.swift",
           "../installer/SetupPlan.swift", "../installer/UpdateStore.swift"]
launchctl = "/bin/launchctl"


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def write(path, data, mode=0o600):
    fd, temp = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)
        os.chmod(temp, mode)
        os.replace(temp, path)
    finally:
        Path(temp).unlink(missing_ok=True)


def protect():
    require(os.geteuid() != 0, "Run Coffee as your normal user, without sudo.")
    for directory in (folder, target):
        tag = directory / marker
        require(not directory.is_symlink() and (not directory.exists() or (
            directory.is_dir() and directory.stat().st_uid == os.getuid()
            and tag.is_file() and not tag.is_symlink() and tag.read_text() == label)),
            f"Unrelated installation path left untouched: {directory}")
        if directory.is_dir():
            require(not any(child.is_symlink() for child in directory.iterdir()),
                    f"Unexpected symlink in {directory}. Nothing changed.")
    require(not agent.is_symlink(), "LaunchAgent path is a symlink. Nothing changed.")
    if agent.exists():
        existing = plistlib.loads(agent.read_bytes())
        require(existing.get("Label") == label and
                existing.get("ProgramArguments") == [str(folder / "CoffeeHelper")],
                "LaunchAgent name is already in use. Nothing changed.")


def read_pair():
    port = (folder / "port").read_bytes()
    key = (folder / "local.key").read_bytes()
    require(re.fullmatch(rb"[0-9]{5}", port) and 10000 <= int(port) <= 65535
            and re.fullmatch(rb"[0-9a-f]{64}", key), "Invalid local Coffee pairing.")
    return port, key


def call():
    port, key = read_pair()
    connection = http.client.HTTPConnection("127.0.0.1", int(port), timeout=3)
    try:
        connection.request("GET", "/status", headers={"X-Coffee-Key": key.decode("ascii")})
        response = connection.getresponse()
        if response.status != 200:
            raise ValueError("Coffee rejected the status request.")
        data = json.loads(response.read(8192))
        if not isinstance(data, dict) or data.get("managed") not in ("off", "on") or not data.get("summary"):
            raise ValueError("Invalid Coffee response.")
        return data
    finally:
        connection.close()


def build_helper():
    """Compile the helper on this Mac. Never run a bundled native executable."""
    with tempfile.TemporaryDirectory(prefix="coffee-build-") as tmp:
        out = Path(tmp) / "CoffeeHelper"
        subprocess.run(["/usr/bin/xcrun", "--sdk", "macosx", "swiftc", "-swift-version", "5",
                        "-O", "-target", "arm64-apple-macosx15.0", *sources, "-o", out],
                       cwd=root / "helper", check=True)
        subprocess.run(["/usr/bin/codesign", "--verify", out], check=True)
        return out.read_bytes()


def template():
    path = root / "plugin/plugin.wasm"
    require(path.is_file() and not path.is_symlink(),
            "Missing plugin.wasm. Run bash scripts/build.sh first.")
    wasm = path.read_bytes()
    manifest = (root / "plugin/switchblade.toml").read_bytes()
    require(wasm.startswith(b"\0asm\1\0\0\0") and wasm.count(sentinel) == 1
            and wasm.count(endpoint) == 1 and manifest.count(endpoint) == 1
            and b'http = ["http://127.0.0.1:56631"]' in manifest and b'slug = "coffee"' in manifest,
            "Expected an unconfigured Coffee plugin. Download a clean release.")
    return wasm, manifest


def prepare(reuse):
    require(switchblade.is_file(), "Install Switchblade in /Applications first.")
    wasm, manifest = template()
    if reuse and ((folder / "port").exists() or (folder / "local.key").exists()):
        port, key = read_pair()
    else:
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = str(sock.getsockname()[1]).encode("ascii")
        require(len(port) == 5, "Coffee requires an available five-digit local port.")
        key = secrets.token_hex(32).encode("ascii")
    address = b"127.0.0.1:" + port
    wasm = wasm.replace(sentinel, key).replace(endpoint, address)
    manifest = manifest.replace(endpoint, address)
    with tempfile.TemporaryDirectory(prefix="coffee-validate-") as tmp:
        bundle = Path(tmp) / "coffee"
        bundle.mkdir(mode=0o700)
        write(bundle / "plugin.wasm", wasm)
        write(bundle / "switchblade.toml", manifest)
        subprocess.run([switchblade, "ext", "validate", bundle], check=True)
    return build_helper(), wasm, manifest, port, key


def is_loaded():
    return subprocess.run([launchctl, "print", domain + "/" + label],
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0


def unload():
    if is_loaded():
        require(agent.is_file(), "Found an unmanaged Coffee service. Nothing changed.")
        subprocess.run([launchctl, "bootout", domain, agent], check=True)


def start():
    subprocess.run([launchctl, "bootstrap", domain, agent], check=True)
    for _ in range(50):
        try:
            return call()
        except (OSError, ValueError, http.client.HTTPException):
            time.sleep(0.15)
    raise SystemExit("The Coffee helper did not start. Check System Settings > Login Items & Extensions.")


def check_idle():
    if not is_loaded():
        return False
    require(agent.is_file(), "Found an unmanaged Coffee service. Nothing changed.")
    try:
        current = call()
    except (OSError, ValueError, http.client.HTTPException) as error:
        raise SystemExit("Could not verify Coffee's state. Existing session left untouched.") from error
    require(current.get("managed") == "off", "End your active Coffee session before updating.")
    return True


def install():
    protect()
    check_idle()
    helper, wasm, manifest, port, key = prepare(reuse=True)
    plist = plistlib.dumps(dict(Label=label, ProgramArguments=[str(folder / "CoffeeHelper")],
                                RunAtLoad=True, KeepAlive=True, ThrottleInterval=10,
                                LimitLoadToSessionType="Aqua", Umask=0o077,
                                StandardErrorPath=str(folder / "helper.log")))
    # Recheck after compilation in case a scheduled session just started.
    protect()
    loaded = check_idle()
    payload = {
        folder / marker: label.encode(), target / marker: label.encode(), folder / "port": port,
        folder / "local.key": key, folder / "CoffeeHelper": helper, agent: plist,
        target / "plugin.wasm": wasm, target / "switchblade.toml": manifest,
    }
    saved = {p: (p.read_bytes(), stat.S_IMODE(p.stat().st_mode)) if p.exists() else None
             for p in payload}
    new_dirs = [p for p in (target, folder) if not p.exists()]
    if loaded:
        unload()
    try:
        for directory in (folder, target, agent.parent):
            directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        for path, data in payload.items():
            write(path, data, 0o700 if path == folder / "CoffeeHelper" else 0o600)
        status = start()
    except BaseException:
        # Revert only Coffee-owned files. Never remove settings or unrelated files.
        unload()
        for path, original in saved.items():
            if original is None:
                path.unlink(missing_ok=True)
            else:
                write(path, *original)
        if loaded:
            start()
        for directory in new_dirs:
            if directory.is_dir() and not any(directory.iterdir()):
                directory.rmdir()
        raise
    print("Coffee installed. Open Switchblade and search for Coffee.")
    print(status["summary"])


def uninstall():
    protect()
    unload()
    agent.unlink(missing_ok=True)
    for directory, names in [(target, ("switchblade.toml", "plugin.wasm")),
                             (folder, ("CoffeeHelper", "local.key", "port", "menu-enabled", "helper.log"))]:
        for name in names:
            (directory / name).unlink(missing_ok=True)
        if directory.is_dir() and not any(f.name != marker for f in directory.iterdir()):
            (directory / marker).unlink(missing_ok=True)
            directory.rmdir()
    print("Coffee removed. Saved schedules and settings, if any, remain in", folder)


def main():
    os.umask(0o077)
    require(sys.version_info >= (3, 9), "Python 3.9 or later is required.")
    require(sys.platform == "darwin" and platform.machine() == "arm64" and
            int(platform.mac_ver()[0].split(".")[0]) >= 15,
            "Use a native Apple silicon terminal on macOS 15 or later.")
    require(os.geteuid() != 0, "Run Coffee as your normal user, without sudo.")
    if sys.argv[1:] == ["install"]:
        install()
    elif sys.argv[1:] == ["check"]:
        prepare(reuse=False)
        print("Coffee validated and helper compiled. No installation changes made.")
    elif sys.argv[1:] == ["status"]:
        protect()
        print(call()["summary"])
    elif sys.argv[1:] == ["remove"]:
        uninstall()
    else:
        sys.exit("Usage: python3 scripts/install.py check | install | status | remove")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, plistlib.InvalidFileException,
            subprocess.CalledProcessError, http.client.HTTPException) as error:
        sys.exit(f"Coffee setup failed. {error}")
