# SPDX-License-Identifier: MPL-2.0
"""Privacy manifests of the Apple apps against the code (PKG-013).

    check                 reads every PrivacyInfo source of the repository:
                          valid keys and reason codes, no tracking; the
                          required-reason APIs of the Swift sources of a
                          target are declared, and none is declared that
                          neither the sources nor the listed native code use.
    check-binary BUNDLE   looks into a built .app or .framework: every Mach-O
                          file that imports a required-reason symbol must be
                          covered by the manifest of its own bundle or of the
                          app around it. Needs `nm` (Xcode).

The list of APIs and reasons is Apple's «Describing use of required reason
API», read 2026-12-23. Standard library only (Python >= 3.11). Exit code 1
when something does not agree.
"""

from __future__ import annotations

import argparse
import plistlib
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PREFIX = "NSPrivacyAccessedAPICategory"

#: Apple's reasons by category.
REASONS = {
    "FileTimestamp": {"DDA9.1", "C617.1", "3B52.1", "0A2A.1"},
    "SystemBootTime": {"35F9.1", "8FFB.1", "3D61.1"},
    "DiskSpace": {"85F4.1", "E174.1", "7D9E.1", "B728.1"},
    "ActiveKeyboards": {"3EC4.1", "54BD.1"},
    "UserDefaults": {"CA92.1", "1C8F.1", "C56D.1", "AC6B.1"},
}

#: What the Swift and Objective-C sources call.
SOURCE = {
    "FileTimestamp": r"\b(?:creationDate|modificationDate|fileModificationDate|contentModificationDateKey"
    r"|creationDateKey|getattrlist(?:bulk|at)?|fgetattrlist|f?stat(?:at)?\(|lstat\()",
    "SystemBootTime": r"\b(?:systemUptime|mach_absolute_time)\b",
    "DiskSpace": r"\b(?:volumeAvailableCapacity\w*|volumeTotalCapacityKey|systemFreeSize|systemSize"
    r"|f?statv?fs\()",
    "ActiveKeyboards": r"\bactiveInputModes\b",
    "UserDefaults": r"\b(?:NS)?UserDefaults\b|@AppStorage\b",
}

#: Imported symbols of a Mach-O file.
SYMBOLS = {
    "_stat": "FileTimestamp",
    "_fstat": "FileTimestamp",
    "_lstat": "FileTimestamp",
    "_fstatat": "FileTimestamp",
    "_getattrlist": "FileTimestamp",
    "_fgetattrlist": "FileTimestamp",
    "_getattrlistat": "FileTimestamp",
    "_getattrlistbulk": "FileTimestamp",
    "_statfs": "DiskSpace",
    "_fstatfs": "DiskSpace",
    "_statvfs": "DiskSpace",
    "_fstatvfs": "DiskSpace",
    "_mach_absolute_time": "SystemBootTime",
    "_OBJC_CLASS_$_NSUserDefaults": "UserDefaults",
}


@dataclass(frozen=True)
class Target:
    """A manifest, the sources it speaks for and what native code adds."""

    manifest: str
    sources: tuple[str, ...] = ()
    native: frozenset[str] = frozenset()


FLUTTER = "clients/flutter/app"
TV = "clients/apple/TVApp"
#: The Rust core of the Flutter apps: file times and the free space (fs4).
CORE = frozenset({"FileTimestamp", "DiskSpace"})
TARGETS = (
    Target(f"{FLUTTER}/ios/Runner/PrivacyInfo.xcprivacy", (f"{FLUTTER}/ios/Runner",), CORE),
    Target(f"{FLUTTER}/ios/RemoteActivity/PrivacyInfo.xcprivacy", (f"{FLUTTER}/ios/RemoteActivity",)),
    Target(f"{FLUTTER}/ios/PushText/PrivacyInfo.xcprivacy", (f"{FLUTTER}/ios/PushText",)),
    Target(f"{FLUTTER}/macos/Runner/PrivacyInfo.xcprivacy", (f"{FLUTTER}/macos/Runner",), CORE),
    # The static core and the Swift packages are part of the app's binary.
    Target(
        f"{TV}/Privacy/PrivacyInfo.xcprivacy",
        (
            f"{TV}/Sources",
            f"{TV}/Shared",
            "clients/apple/AlphaPlayerKit/Sources",
            "clients/apple/AudioKit/Sources",
            "tools/bindings/PACore/Sources",
        ),
        CORE,
    ),
    Target(f"{TV}/Privacy/TopShelf/PrivacyInfo.xcprivacy", (f"{TV}/TopShelf", f"{TV}/Shared")),
    Target("clients/apple/MPVLGPL/privacy/Libmpv.xcprivacy", native=CORE | {"SystemBootTime"}),
    Target("clients/apple/MPVLGPL/privacy/FFmpeg.xcprivacy", native=frozenset({"FileTimestamp"})),
    Target("packaging/app/apple/smb2.xcprivacy"),
)


def declared(data: bytes) -> tuple[dict[str, set[str]], list[str]]:
    """The categories of a manifest with their reasons, and what is wrong."""
    try:
        manifest = plistlib.loads(data)
    except Exception as error:  # plistlib raises several types
        return {}, [f"not a property list: {error}"]
    wrong = []
    if manifest.get("NSPrivacyTracking") is not False:
        wrong.append("NSPrivacyTracking must be false")
    if manifest.get("NSPrivacyTrackingDomains") != []:
        wrong.append("NSPrivacyTrackingDomains must be empty")
    if not isinstance(manifest.get("NSPrivacyCollectedDataTypes"), list):
        wrong.append("no NSPrivacyCollectedDataTypes")
    found: dict[str, set[str]] = {}
    for entry in manifest.get("NSPrivacyAccessedAPITypes", []):
        category = entry.get("NSPrivacyAccessedAPIType", "").removeprefix(PREFIX)
        reasons = set(entry.get("NSPrivacyAccessedAPITypeReasons", []))
        if category not in REASONS:
            wrong.append(f"unknown category {category!r}")
            continue
        if category in found:
            wrong.append(f"{category} is listed twice")
        if not reasons:
            wrong.append(f"{category} has no reason")
        for reason in sorted(reasons - REASONS[category]):
            wrong.append(f"{reason} is no reason of {category}")
        found[category] = reasons
    return found, wrong


def strip_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"(?m)(?<!:)//.*$", "", text)


def used(folders: list[Path]) -> dict[str, Path]:
    """The categories the sources use, each with a file that does."""
    found: dict[str, Path] = {}
    for folder in folders:
        for path in sorted(folder.rglob("*")):
            if path.suffix not in {".swift", ".m", ".mm", ".h", ".c"} or not path.is_file():
                continue
            text = strip_comments(path.read_text(encoding="utf-8", errors="replace"))
            for category, pattern in SOURCE.items():
                if category not in found and re.search(pattern, text):
                    found[category] = path
    return found


def check_target(target: Target, root: Path = ROOT) -> list[str]:
    path = root / target.manifest
    if not path.is_file():
        return [f"{target.manifest}: missing"]
    found, wrong = declared(path.read_bytes())
    uses = used([root / s for s in target.sources])
    for category, where in uses.items():
        if category not in found:
            wrong.append(f"{category} is used in {where.relative_to(root)} but not declared")
    for category in sorted(target.native - found.keys()):
        wrong.append(f"{category} is used by native code but not declared")
    for category in sorted(found.keys() - uses.keys() - target.native):
        wrong.append(f"{category} is declared but nothing uses it")
    return [f"{target.manifest}: {w}" for w in wrong]


def symbols_of(binary: Path) -> set[str]:
    out = subprocess.run(["nm", "-u", str(binary)], capture_output=True, text=True, check=False).stdout
    return categories(out)


def categories(nm_output: str) -> set[str]:
    """The categories of the undefined symbols `nm -u` printed."""
    found = set()
    for line in nm_output.splitlines():
        name = line.split()[-1] if line.split() else ""
        # `_stat$INODE64` on Intel.
        base = name if name.startswith("_OBJC_CLASS") else name.split("$")[0]
        if base in SYMBOLS:
            found.add(SYMBOLS[base])
    return found


def is_mach_o(path: Path) -> bool:
    if path.is_symlink() or not path.is_file():
        return False
    with path.open("rb") as f:
        return f.read(4) in {b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"}


def manifest_of(folder: Path) -> set[str]:
    """What the manifest right in this bundle declares."""
    for inside in ("PrivacyInfo.xcprivacy", "Resources/PrivacyInfo.xcprivacy", "Contents/Resources/PrivacyInfo.xcprivacy"):
        path = folder / inside
        if path.is_file():
            return set(declared(path.read_bytes())[0])
    return set()


# Flutter's engine for macOS declares nothing. Apple asks for these reasons on
# its other systems only, and the framework is not ours to change.
NOT_OURS = "FlutterMacOS.framework"


def check_bundle(bundle: Path, symbols=symbols_of) -> list[str]:
    wrong = []
    for path in sorted(bundle.rglob("*")):
        if not is_mach_o(path) or NOT_OURS in path.parts:
            continue
        covered = set()
        for folder in path.parents:
            covered |= manifest_of(folder)
            if folder == bundle:
                break
        for category in sorted(symbols(path) - covered):
            wrong.append(f"{path.relative_to(bundle)}: {category} is not declared")
    return wrong


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("check")
    sub.add_parser("check-binary").add_argument("bundle", type=Path)
    args = parser.parse_args(argv)
    if args.command == "check":
        wrong = [w for t in TARGETS for w in check_target(t)]
    elif not args.bundle.is_dir():
        wrong = [f"{args.bundle}: no such bundle"]
    else:
        wrong = check_bundle(args.bundle.resolve())
    for line in wrong:
        print(line, file=sys.stderr)
    if not wrong:
        print("privacy manifests: ok")
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main())
