#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Writes the winget manifests of a release (PKG-006). Sends nothing.

    winget.py --releases signature/releases.json --out winget

`releases.json.minisig` must lie next to it: the version, the address and the
SHA-256 of the installer are taken only from what the release key signed
(config/remote-config.json). Writes the folder of microsoft/winget-pkgs,
`manifests/k/Kinolune/…/<version>/`, and checks it with `winget validate`
where winget is installed (--validate on: an error where it is not).

A pre-release goes under an identifier of its own, `Kinolune.Kinolune.Beta`:
`winget install Kinolune.Kinolune` never brings an alpha.
"""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import shutil
import subprocess
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import minisign  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[2]
TEXTS = ROOT / "packaging/winget/texts.json"
CONFIG = ROOT / "config/remote-config.json"
SETUP = ROOT / "packaging/app/windows/kinolune.iss"
SCHEMA = "1.28.0"
STABLE, BETA = "Kinolune.Kinolune", "Kinolune.Kinolune.Beta"
DEFAULT_LOCALE = "en-US"
REPO = "https://github.com/DenisHumen/kinolune"
VERSION_RE = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?")
# `winget validate`: fine, but with warnings.
WARNINGS = 0x8A150028


class ManifestError(ValueError):
    pass


def product_code(setup: str) -> str:
    """The key of the uninstaller, as Inno Setup makes it of `AppId`."""
    found = re.search(r"^AppId=\{(\{[0-9A-F-]{36}\})$", setup, re.M)
    if not found:
        raise ManifestError("no AppId in kinolune.iss")
    return f"{found.group(1)}_is1"


def installer_of(release: dict) -> dict:
    version = release.get("version", "")
    if release.get("schema") != 1 or release.get("product") != "app" or not VERSION_RE.fullmatch(version):
        raise ManifestError("not a release manifest of the app")
    name = f"kinolune-{version}-windows-x64-setup.exe"
    asset = next((a for a in release["assets"] if a["name"] == name), None)
    if asset is None:
        raise ManifestError(f"the release has no {name}")
    if asset.get("flavor") != "full":
        raise ManifestError(f"{name} is not a full build")
    if not re.fullmatch(r"[0-9a-f]{64}", asset["sha256"]):
        raise ManifestError(f"{name}: bad SHA-256")
    if asset["url"] != f"{REPO}/releases/download/app-v{version}/{name}":
        raise ManifestError(f"{name}: an unexpected address {asset['url']}")
    return asset


def _yaml(value, indent: int = 0) -> str:
    pad = "  " * indent
    out = ""
    for key, item in value.items():
        if isinstance(item, list):
            out += f"{pad}{key}:\n"
            for entry in item:
                if isinstance(entry, dict):
                    body = _yaml(entry, indent + 1)
                    out += f"{pad}- {body[len(pad) + 2:]}"
                else:
                    out += f"{pad}- {_scalar(entry)}\n"
        else:
            out += f"{pad}{key}: {_scalar(item)}\n"
    return out


def _scalar(text: str) -> str:
    # What YAML could read as a number, a date or a mark is quoted; JSON
    # strings are YAML strings.
    plain = re.fullmatch(r"[A-Za-z][A-Za-z0-9 ./:+-]*", text) and ": " not in text and not text.endswith((":", " "))
    return text if plain else json.dumps(text, ensure_ascii=False)


def manifests(release: dict, texts: dict, setup: str) -> dict[str, str]:
    asset = installer_of(release)
    version = release["version"]
    package = BETA if "-" in version else STABLE
    head = {"PackageIdentifier": package, "PackageVersion": version}

    def file(kind: str, body: dict) -> str:
        link = f"# yaml-language-server: $schema=https://aka.ms/winget-manifest.{kind}.{SCHEMA}.schema.json\n\n"
        return link + _yaml({**head, **body, "ManifestType": kind, "ManifestVersion": SCHEMA})

    def locale(name: str) -> dict:
        t = texts[name]
        return {
            "PackageLocale": name,
            "Publisher": "Kinolune",
            "PublisherUrl": t["site"],
            "PublisherSupportUrl": t["support"],
            "PrivacyUrl": t["privacy"],
            "PackageName": "Kinolune Beta" if package == BETA else "Kinolune",
            "PackageUrl": t["site"],
            "License": "MPL-2.0",
            "LicenseUrl": f"{REPO}/blob/app-v{version}/LICENSE",
            "ShortDescription": t["short"],
            "Description": t["description"],
            # One short name can belong to one package only: the stable one.
            **({"Moniker": "kinolune"} if name == DEFAULT_LOCALE and package == STABLE else {}),
            "Tags": t["tags"],
            "ReleaseNotesUrl": release["url"],
        }

    out = {
        f"{package}.yaml": file("version", {"DefaultLocale": DEFAULT_LOCALE}),
        f"{package}.installer.yaml": file("installer", {
            "MinimumOSVersion": "10.0.0.0",
            "InstallerType": "inno",
            "Scope": "user",
            "InstallModes": ["interactive", "silent", "silentWithProgress"],
            "UpgradeBehavior": "install",
            "Protocols": ["kinolune"],
            "ProductCode": product_code(setup),
            "ReleaseDate": release["issued_at"][:10],
            "Installers": [{
                "Architecture": "x64",
                "InstallerUrl": asset["url"],
                "InstallerSha256": asset["sha256"].upper(),
            }],
        }),
    }
    for name in texts:
        kind = "defaultLocale" if name == DEFAULT_LOCALE else "locale"
        out[f"{package}.locale.{name}.yaml"] = file(kind, locale(name))
    return out


def folder(release: dict) -> pathlib.PurePosixPath:
    package = BETA if "-" in release["version"] else STABLE
    return pathlib.PurePosixPath("manifests/k", *package.split("."), release["version"])


def signed_release(path: pathlib.Path, config: pathlib.Path) -> dict:
    data = path.read_bytes()
    key = json.loads(config.read_text(encoding="utf-8"))["updates"]["release_public_key"]
    minisign.verify(key, data, path.with_name(path.name + ".minisig").read_text(encoding="utf-8"), "releases.json")
    return json.loads(data)


def validate(target: pathlib.Path, mode: str) -> str:
    winget = None if mode == "off" else shutil.which("winget")
    if winget is None:
        if mode == "on":
            raise ManifestError("winget is not installed")
        return "::warning::not checked by winget: it is not installed" if mode == "auto" else "not checked by winget"
    told = subprocess.run([winget, "--version"], capture_output=True, text=True, encoding="utf-8").stdout
    numbers = [int(n) for n in re.findall(r"\d+", told)[:2]]
    if numbers < [int(n) for n in SCHEMA.split(".")[:2]]:
        # It knows no manifests newer than itself and would refuse good ones.
        old = f"winget {told.strip()} is older than the manifests ({SCHEMA})"
        if mode == "on":
            raise ManifestError(old)
        return f"::warning::not checked by winget: {old}"
    done = subprocess.run([winget, "validate", "--manifest", str(target), "--disable-interactivity"],
                          capture_output=True, text=True, encoding="utf-8", errors="replace")
    said = (done.stdout + done.stderr).strip()
    if done.returncode & 0xFFFFFFFF not in (0, WARNINGS):
        raise ManifestError(f"winget validate: {said}")
    return said


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--releases", type=pathlib.Path, required=True, help="releases.json with its .minisig")
    parser.add_argument("--out", type=pathlib.Path, required=True)
    parser.add_argument("--validate", choices=("auto", "on", "off"), default="auto")
    args = parser.parse_args()
    try:
        release = signed_release(args.releases, CONFIG)
        texts = json.loads(TEXTS.read_text(encoding="utf-8"))
        files = manifests(release, texts, SETUP.read_text(encoding="utf-8"))
        target = args.out / folder(release)
        # winget reads every file of the folder as a part of the manifest.
        shutil.rmtree(target, ignore_errors=True)
        target.mkdir(parents=True)
        for name, text in files.items():
            (target / name).write_text(text, encoding="utf-8", newline="\n")
        said = validate(target, args.validate)
    except (OSError, KeyError, ValueError) as e:
        print(f"::error::winget: {e}", file=sys.stderr)
        return 1
    print(f"{target.as_posix()}\n{said}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
