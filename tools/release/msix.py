#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Builds the package of Kinolune for the Microsoft Store (PKG-007).

    msix.py --zip dist/kinolune-<version>-windows-x64.zip --version <version> --out store

The zip is what packaging/app/windows/package.sh made of a STORE build, so the
package holds files that passed its checks. Writes an unsigned .msix: the Store
signs it. Nothing is installed, registered or signed here. Needs makepri.exe and
makeappx.exe of the Windows SDK (found in its usual place, or KINOLUNE_SDK_BIN).

The identity is not secret, but it exists only in Partner Center (Product
management > Product identity). All three or none:

    KINOLUNE_MSIX_NAME            Package/Identity/Name
    KINOLUNE_MSIX_PUBLISHER       Package/Identity/Publisher (CN=…)
    KINOLUNE_MSIX_PUBLISHER_NAME  Package/Properties/PublisherDisplayName

With none of them the package is a check build: its name and its file say
NOT-FOR-STORE, and the Store refuses it. --require-identity makes that an error.
"""

from __future__ import annotations

import argparse
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
import zipfile
from xml.sax.saxutils import escape

ROOT = pathlib.Path(__file__).resolve().parents[2]
SOURCE = ROOT / "packaging/app/windows/msix"
ASSETS = ROOT / "design/brand/export/windows/msix/Assets"
RULES = ROOT / "core/crates/pa-scanner/src/rules.rs"
IDENTITY = ("KINOLUNE_MSIX_NAME", "KINOLUNE_MSIX_PUBLISHER", "KINOLUNE_MSIX_PUBLISHER_NAME")
PLACEHOLDER = ("NOT-FOR-STORE.Kinolune", "CN=NOT-FOR-STORE", "NOT FOR STORE")
# Lists of other media, not media: nothing to open on a double click.
NOT_OPENED = {"strm"}
NEEDED = ("Kinolune.exe", "pa_frb.dll", "libmpv-2.dll", "data/app.so", "licenses/LICENSE")
# What the scanner of full-only code looks for (tools/flavor/full-only-patterns.txt).
FULL_MARK = b"kinolune-full-only:"
NS = {
    "f": "http://schemas.microsoft.com/appx/manifest/foundation/windows10",
    "uap": "http://schemas.microsoft.com/appx/manifest/uap/windows10",
    "rescap": "http://schemas.microsoft.com/appx/manifest/foundation/windows10/restrictedcapabilities",
}
CAPABILITIES = {"internetClient", "privateNetworkClientServer", "runFullTrust"}


class PackageError(ValueError):
    pass


def store_version(version: str) -> str:
    """The version of the package for a version of the app.

    The Store takes four numbers, the last always 0 and the first never 0, and
    gives people the highest. So 0.1.0-alpha.34 < 0.1.0-beta.1 < 0.1.0 < 0.1.1
    must stay in order: the major number is one more, and the third holds the
    patch and the step to it: 1.1.34.0, 1.1.301.0, 1.1.999.0, 1.1.1999.0.
    """
    found = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)(?:-(alpha|beta|rc)\.(\d+))?", version)
    if not found:
        raise PackageError(f"{version}: not x.y.z or x.y.z-alpha|beta|rc.N")
    major, minor, patch = (int(n) for n in found.group(1, 2, 3))
    step = 999
    if found.group(4):
        number = int(found.group(5))
        if not 1 <= number < 300:
            raise PackageError(f"{version}: the number of a pre-release is 1 to 299")
        step = {"alpha": 0, "beta": 300, "rc": 600}[found.group(4)] + number
    if patch > 64 or major > 65534 or minor > 65535:
        raise PackageError(f"{version}: too large for a package")
    return f"{major + 1}.{minor}.{patch * 1000 + step}.0"


def identity(env) -> tuple[str, str, str] | None:
    """Name, publisher and its display name from Partner Center; None: not set."""
    values = tuple(env.get(name, "").strip() for name in IDENTITY)
    if not any(values):
        return None
    missing = [name for name, value in zip(IDENTITY, values) if not value]
    if missing:
        raise PackageError(f"only a part of the identity is set, no {', '.join(missing)}")
    if not re.fullmatch(r"[A-Za-z0-9.-]{3,50}", values[0]):
        raise PackageError(f"{IDENTITY[0]}: 3 to 50 letters, digits, dots and dashes")
    if not re.fullmatch(r"CN=.+", values[1]):
        raise PackageError(f"{IDENTITY[1]} starts with CN=, copy it from Partner Center as it is")
    return values


def extensions(rules: str, name: str) -> list[str]:
    """What the library takes, so that «Open with» never differs from it."""
    found = re.search(rf"pub const {name}: &\[&str\] = &\[(.*?)\];", rules, re.S)
    if not found:
        raise PackageError(f"no {name} in {RULES.name}")
    return [e for e in re.findall(r'"([a-z0-9]+)"', found.group(1)) if e not in NOT_OPENED]


def manifest(template: str, version: str, who: tuple[str, str, str], rules: str) -> str:
    def types(name: str) -> str:
        return "\n".join(f"              <uap:FileType>.{e}</uap:FileType>" for e in extensions(rules, name))

    values = {
        "NAME": who[0], "PUBLISHER": who[1], "PUBLISHER_NAME": who[2], "VERSION": store_version(version),
    }
    text = template
    for key, value in values.items():
        text = text.replace(f"@{key}@", escape(value, {'"': "&quot;"}))
    text = text.replace("@VIDEO@", types("VIDEO_EXTENSIONS")).replace("@AUDIO@", types("AUDIO_EXTENSIONS"))
    # The head of the template speaks about the template.
    text = re.sub(r"<!-- Kinolune for the Microsoft Store.*?-->\n", "", text, flags=re.S)
    if left := re.findall(r"@[A-Z_]+@", text):
        raise PackageError(f"unknown placeholders: {', '.join(left)}")
    return text


def unpack(archive: pathlib.Path, version: str, to: pathlib.Path) -> None:
    """The files of the app, without its folder, to `to`."""
    top = f"kinolune-{version}-windows-x64/"
    with zipfile.ZipFile(archive) as z:
        for info in z.infolist():
            if not info.filename.startswith(top) or ".." in info.filename.split("/"):
                raise PackageError(f"{info.filename} is not in {top}")
            name = info.filename[len(top):]
            # About the zip: where to unpack it, SmartScreen, its updates.
            if info.is_dir() or name == "README-windows.txt":
                continue
            target = to / name
            target.parent.mkdir(parents=True, exist_ok=True)
            with z.open(info) as source, target.open("wb") as out:
                shutil.copyfileobj(source, out)
    for name in NEEDED:
        if not (to / name).is_file():
            raise PackageError(f"{archive.name} has no {name}")
    for name in ("pa_frb.dll", "data/app.so"):
        if FULL_MARK in (to / name).read_bytes():
            raise PackageError(f"{name} is of a full build: the Store takes KINOLUNE_FLAVOR=store only")


def logos(to: pathlib.Path) -> None:
    """Our own logo in every size, drawn by design/scripts/brand-build-v3.mjs."""
    to.mkdir()
    for image in sorted(ASSETS.glob("*.png")):
        shutil.copyfile(image, to / image.name)
        # On a light taskbar Windows looks for a picture of its own before it
        # puts the icon on a plate; ours is the same on both.
        if "_altform-unplated" in image.name:
            shutil.copyfile(image, to / image.name.replace("_altform-unplated", "_altform-lightunplated"))


def sdk_bin(env) -> pathlib.Path:
    if given := env.get("KINOLUNE_SDK_BIN"):
        found = [pathlib.Path(given)]
    else:
        kits = pathlib.Path(env.get("ProgramFiles(x86)", r"C:\Program Files (x86)")) / "Windows Kits/10/bin"
        found = sorted(kits.glob("10.*/x64"), key=lambda p: [int(n) for n in p.parent.name.split(".")], reverse=True)
    for folder in found:
        if (folder / "makeappx.exe").is_file() and (folder / "makepri.exe").is_file():
            return folder
    raise PackageError("no makeappx.exe and makepri.exe: install the Windows SDK or set KINOLUNE_SDK_BIN")


def run(*command: str | pathlib.Path, cwd: pathlib.Path | None = None) -> None:
    done = subprocess.run([str(c) for c in command], capture_output=True, cwd=cwd)
    if done.returncode:
        said = (done.stdout + done.stderr).decode("utf-8", "replace")
        raise PackageError(f"{pathlib.Path(command[0]).name} failed:\n{said[-3000:]}")


def resources(sdk: pathlib.Path, who: str, work: pathlib.Path, stage: pathlib.Path) -> None:
    """resources.pri: which picture is for which scale, which words for which language."""
    project = work / "pri"
    shutil.copytree(SOURCE / "Strings", project / "Strings")
    logos(project / "Assets")
    config = work / "priconfig.xml"
    run(sdk / "makepri.exe", "createconfig", "/cf", config, "/dq", "en-US", "/pv", "10.0.0", "/o")
    # By default the languages and scales go to files for packages of their
    # own, which a single .msix does not have.
    text = config.read_text(encoding="utf-8-sig")
    text = re.sub(r"<packaging>.*?</packaging>", "", text, flags=re.S)
    config.write_text(text, encoding="utf-8")
    run(sdk / "makepri.exe", "new", "/pr", project, "/cf", config, "/in", who, "/of", stage / "resources.pri", "/o")
    shutil.copytree(project / "Assets", stage / "Assets")


def check(package: pathlib.Path, version: str, who: tuple[str, str, str]) -> None:
    """Reads the finished package back: what the Store would refuse, and what must not get in."""
    with zipfile.ZipFile(package) as z:
        names = set(z.namelist())
        root = ET.fromstring(z.read("AppxManifest.xml"))
        blocks = z.read("AppxBlockMap.xml")
    if "AppxSignature.p7x" in names:
        raise PackageError("the package is signed: the Store signs it, nobody else")
    for name in ("resources.pri", *NEEDED):
        if name not in names:
            raise PackageError(f"{name} did not get into the package")
    if b"http://www.w3.org/2001/04/xmlenc#sha256" not in blocks:
        raise PackageError("the block map is not SHA-256")
    tag = root.find("f:Identity", NS)
    got = (tag.get("Name"), tag.get("Publisher"), root.findtext("f:Properties/f:PublisherDisplayName", None, NS))
    if got != who or tag.get("Version") != store_version(version) or tag.get("ProcessorArchitecture") != "x64":
        raise PackageError(f"another identity in the package: {tag.attrib}")
    asked = {c.get("Name") for c in root.find("f:Capabilities", NS)}
    if asked != CAPABILITIES:
        raise PackageError(f"other capabilities than agreed: {sorted(asked ^ CAPABILITIES)}")
    # makeappx does not look for the pictures: a wrong name would be an empty tile.
    look = root.find(".//uap:VisualElements", NS)
    tile = look.find("uap:DefaultTile", NS)
    for logo in (root.findtext("f:Properties/f:Logo", None, NS), look.get("Square150x150Logo"),
                 look.get("Square44x44Logo"), tile.get("Wide310x150Logo")):
        stem = logo.replace("\\", "/").removesuffix(".png")
        for scale in (100, 125, 150, 200, 400):
            if f"{stem}.scale-{scale}.png" not in names:
                raise PackageError(f"no {stem}.scale-{scale}.png")


def build(archive: pathlib.Path, version: str, out: pathlib.Path, env, need_identity: bool = False) -> pathlib.Path:
    who = identity(env)
    if who is None and need_identity:
        raise PackageError(f"no identity of the Store: set {', '.join(IDENTITY)} (docs/dev/microsoft-store.md)")
    mark = "" if who else "-NOT-FOR-STORE"
    who = who or PLACEHOLDER
    sdk = sdk_bin(env)
    template = (SOURCE / "AppxManifest.xml.in").read_text(encoding="utf-8")
    text = manifest(template, version, who, RULES.read_text(encoding="utf-8"))
    out.mkdir(parents=True, exist_ok=True)
    package = out.resolve() / f"kinolune-{version}-windows-x64-store{mark}.msix"
    with tempfile.TemporaryDirectory(prefix="kinolune-msix-") as tmp:
        work = pathlib.Path(tmp)
        stage = work / "stage"
        unpack(archive, version, stage)
        resources(sdk, who[0], work, stage)
        (stage / "AppxManifest.xml").write_text(text, encoding="utf-8", newline="\n")
        # makeappx checks the manifest against the schema and its own rules.
        run(sdk / "makeappx.exe", "pack", "/d", stage, "/p", package, "/h", "SHA256", "/o")
        check(package, version, who)
    return package


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--zip", type=pathlib.Path, required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--out", type=pathlib.Path, required=True)
    parser.add_argument("--require-identity", action="store_true", help="refuse to make a check build")
    args = parser.parse_args()
    try:
        package = build(args.zip, args.version, args.out, os.environ, args.require_identity)
    except (OSError, ValueError, zipfile.BadZipFile) as e:
        print(f"::error::msix: {e}", file=sys.stderr)
        return 1
    print(f"{package} ({package.stat().st_size >> 20} MB, version {store_version(args.version)})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
