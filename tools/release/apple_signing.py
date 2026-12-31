#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Decisions of the Apple release path (PKG-008, PKG-012), without Apple tools.

The shell scripts (packaging/app/apple, packaging/app/macos/sign-release.sh)
and the workflows (release-app.yml, testflight.yml) run codesign, notarytool
and xcodebuild; what to run them on, and whether to run them at all, is
decided here, so that it is tested on any system without an Apple account
(tools/release/test_apple_signing.py).

  mode GROUP                    signed / off from the secrets in the
                                environment; a partly set group is an error
  environment NAME FILE         the GitHub environment (JSON of the REST API)
                                asks for a reviewer
  identity KIND                 the one certificate in `security find-identity`
                                output (stdin): IDENTITY, IDENTITY_NAME, TEAM_ID
  order BUNDLE                  code to sign, nested first, the bundle last;
                                "<path>\\t<entitlements file or ->" per line
  entitlements FILE             the file without comments, for codesign (stdout)
  signature TEAM RUNTIME        `codesign -dvvv` output (stdin): Developer ID,
                                team, hardened runtime, timestamp
  notary FILE                   notarytool JSON: prints the id, fails unless
                                Accepted
  store-order APP               code of an App Store build in the same order;
                                "<path>\\t<bundle id, or - for a library>"
  store-version VERSION         0.1.0-alpha.30 -> 0.1.0 (App Store format)
  component-version PATH        version of a component (release-please)
  store-code PLATFORM           "<bundle id>\\t<path in the app>\\t<profile secret>"
  code PLATFORM APP             the app holds exactly the bundles of
                                STORE_CODE, each with the bundle id it says
  store-entitlements ID TEAM    entitlements plist of a store bundle (stdout)
  profile PLATFORM ID TEAM      decoded provisioning profile (stdin): prints
                                its UUID, fails if it does not fit the bundle
  export-options PLATFORM TEAM ID=UUID...
                                ExportOptions.plist (stdout)
  store-signature ID TEAM       entitlements plist (stdin) of the exported code
  upload FILE                   altool JSON: fails on errors in it

Nothing here prints the value of a secret.
"""

from __future__ import annotations

import datetime
import json
import os
import pathlib
import plistlib
import re
import sys
from dataclasses import dataclass, field

REPO = pathlib.Path(__file__).resolve().parents[2]
MANIFEST = REPO / ".github/release-please-manifest.json"
MAC_ENTITLEMENTS = REPO / "packaging/app/macos/entitlements"


class SigningError(Exception):
    """A reason to stop, worded for the owner who reads the CI log."""


# --- what the App Store builds consist of -----------------------------------


@dataclass(frozen=True)
class StoreCode:
    """One signed bundle of a store app: the app itself or an extension."""

    bundle_id: str
    path: str  # inside the .app; "" is the app
    profile_secret: str
    groups: tuple[str, ...] = field(default=())  # App Groups
    apple_sign_in: bool = False  # the system window of Sign in with Apple (SUB-046)
    push: bool = False  # Push Notifications (SUB-048)


# The one list of what is signed for the App Store. A new extension joins here
# (and gets a profile secret in testflight.yml); `code` stops the build when
# the app and this list differ.
#
# The Apple Watch app (EXT-002, not on main yet) joins the "ios" list:
#   StoreCode("app.kinolune.watchkitapp", "Watch/WatchApp.app", "APPLE_PROFILE_WATCH_APP")
# and is put into the archive by the step marked "EXT-002" in testflight.yml.
STORE_CODE: dict[str, tuple[StoreCode, ...]] = {
    "ios": (
        # The group of the "Continue" widget (UI-040). In the project it is only
        # for the simulator; a store build gets its rights from here.
        StoreCode("app.kinolune", "", "APPLE_PROFILE_IOS_APP", ("group.app.kinolune",), apple_sign_in=True, push=True),
        StoreCode("app.kinolune.RemoteActivity", "PlugIns/RemoteActivity.appex", "APPLE_PROFILE_IOS_REMOTE_ACTIVITY", ("group.app.kinolune",)),
        # The real text of a push while the app is closed (SUB-048).
        StoreCode("app.kinolune.PushText", "PlugIns/PushText.appex", "APPLE_PROFILE_IOS_PUSH_TEXT", ("group.app.kinolune",)),
    ),
    "tvos": (
        StoreCode("app.kinolune.tv", "", "APPLE_PROFILE_TVOS_APP", ("group.app.kinolune.tv",)),
        StoreCode("app.kinolune.tv.topshelf", "PlugIns/TopShelf.appex", "APPLE_PROFILE_TVOS_TOPSHELF", ("group.app.kinolune.tv",)),
    ),
}

# Rights the project has only in the simulator: Apple grants CarPlay audio per
# app (PKG-012), and a profile without it would fail the store build. Once it is
# granted, the right moves to the store entitlements and leaves this list.
SIMULATOR_ONLY: dict[str, dict[str, bool]] = {
    "app.kinolune": {"com.apple.developer.carplay-audio": True},  # MUS-014
}

STORE_COMMON = (
    "APPLE_DISTRIBUTION_P12",
    "APPLE_DISTRIBUTION_P12_PASSWORD",
    "APP_STORE_CONNECT_KEY",
    "APP_STORE_CONNECT_KEY_ID",
    "APP_STORE_CONNECT_ISSUER_ID",
)


def _profiles(platform: str) -> tuple[str, ...]:
    return tuple(c.profile_secret for c in STORE_CODE[platform])


GROUPS: dict[str, tuple[str, ...]] = {
    "macos": (
        "APPLE_DEVELOPER_ID_P12",
        "APPLE_DEVELOPER_ID_P12_PASSWORD",
        "APPLE_NOTARY_KEY",
        "APPLE_NOTARY_KEY_ID",
        "APPLE_NOTARY_ISSUER_ID",
    ),
    "ios": STORE_COMMON + _profiles("ios"),
    "tvos": STORE_COMMON + _profiles("tvos"),
    "all": STORE_COMMON + _profiles("ios") + _profiles("tvos"),
}


def mode(group: str, env: dict[str, str]) -> str:
    """`signed` when every secret of the group is set, `off` when none is."""
    names = GROUPS[group]
    missing = [n for n in names if not env.get(n, "").strip()]
    if len(missing) == len(names):
        return "off"
    if missing:
        raise SigningError(
            f"only a part of the Apple secrets is set, missing: {', '.join(missing)}. "
            "Set them all or remove them all (docs/dev/apple-release.md)"
        )
    return "signed"


def check_environment(name: str, doc: dict) -> None:
    """Secrets may live only where the owner approves every use of them."""
    for rule in doc.get("protection_rules") or []:
        if rule.get("type") == "required_reviewers" and rule.get("reviewers"):
            return
    raise SigningError(
        f"the GitHub environment '{name}' holds Apple secrets but asks nobody for approval. "
        f"Settings > Environments > {name} > Required reviewers (docs/dev/apple-release.md)"
    )


# --- certificates -----------------------------------------------------------

IDENTITY_RE = re.compile(r'^\s*\d+\)\s+([0-9A-F]{40})\s+"(.*)"\s*$')
TEAM_RE = re.compile(r"\(([A-Z0-9]{10})\)$")


def pick_identity(kind: str, listing: str) -> dict[str, str]:
    """The only valid certificate of `kind`; an expired one is not listed."""
    found: dict[str, str] = {}
    for line in listing.splitlines():
        m = IDENTITY_RE.match(line)
        if m and m.group(2).startswith(f"{kind}: "):
            found[m.group(1)] = m.group(2)
    if not found:
        raise SigningError(
            f"no valid '{kind}' certificate with its private key in the .p12: another type, expired, "
            "exported without the key, or Apple's intermediate certificate is missing (docs/dev/apple-release.md)"
        )
    if len(found) > 1:
        raise SigningError(f"{len(found)} '{kind}' certificates in the .p12, expected one")
    sha1, name = next(iter(found.items()))
    team = TEAM_RE.search(name)
    if not team:
        raise SigningError("the certificate name has no Team ID in brackets")
    return {"IDENTITY": sha1, "IDENTITY_NAME": name, "TEAM_ID": team.group(1)}


# --- signing order ----------------------------------------------------------

MACHO_MAGICS = {
    b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe",  # 32 bit
    b"\xfe\xed\xfa\xcf", b"\xcf\xfa\xed\xfe",  # 64 bit
    b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf",  # universal
}
CODE_BUNDLES = {".app", ".appex", ".xpc", ".framework", ".bundle", ".plugin", ".systemextension"}
# Bundles that run as their own process and so have their own entitlements.
PROCESS_BUNDLES = {".app", ".appex", ".xpc", ".systemextension"}


def is_macho(path: pathlib.Path) -> bool:
    try:
        with path.open("rb") as f:
            return f.read(4) in MACHO_MAGICS
    except OSError:
        return False


def bundle_info(bundle: pathlib.Path) -> dict:
    """Info.plist of a macOS (Contents), framework or flat iOS bundle."""
    for rel in ("Contents/Info.plist", "Resources/Info.plist", "Versions/Current/Resources/Info.plist", "Info.plist"):
        path = bundle / rel
        if path.is_file():
            with path.open("rb") as f:
                return plistlib.load(f)
    return {}


def main_executable(bundle: pathlib.Path) -> pathlib.Path | None:
    """The file sealed together with the bundle; None for resources only."""
    name = bundle_info(bundle).get("CFBundleExecutable") or bundle.stem
    for rel in (f"Contents/MacOS/{name}", name):
        path = bundle / rel
        if path.is_file():
            return path.resolve()
    return None


def signing_order(root: pathlib.Path) -> list[pathlib.Path]:
    """Everything that needs its own signature: nested code first, root last.

    A seal covers the signatures inside it, so an outer bundle signed before
    its contents would be broken by them. Symbolic links are not followed:
    a framework is signed once, through its real files.
    """
    bundles: list[pathlib.Path] = []
    files: list[pathlib.Path] = []
    sealed: set[pathlib.Path] = set()
    for folder, dirs, names in os.walk(root, followlinks=False):
        here = pathlib.Path(folder)
        if here != root and here.suffix in CODE_BUNDLES:
            main = main_executable(here)
            if main:
                bundles.append(here)
                sealed.add(main)
            if here.suffix == ".framework" and (here / "Versions").is_dir():
                real = [d for d in (here / "Versions").iterdir() if d.is_dir() and not d.is_symlink()]
                if len(real) != 1:
                    raise SigningError(f"{here.relative_to(root)} has {len(real)} versions, expected one")
        files += [here / n for n in names if not (here / n).is_symlink() and is_macho(here / n)]
        dirs.sort()
    main = main_executable(root)
    if not main:
        raise SigningError(f"{root.name} has no executable")
    sealed.add(main)
    loose = [f for f in files if f.resolve() not in sealed]
    nested = sorted(bundles + loose, key=lambda p: (-len(p.relative_to(root).parts), str(p)))
    return [*nested, root]


def entitlements_for(path: pathlib.Path, folder: pathlib.Path = MAC_ENTITLEMENTS) -> pathlib.Path | None:
    """Entitlements file of a macOS bundle; libraries never have any.

    A bundle that is a process of its own and has no file stops the release:
    an extension must not ship with rights nobody chose.
    """
    if path.suffix not in PROCESS_BUNDLES:
        return None
    bundle_id = bundle_info(path).get("CFBundleIdentifier", "")
    file = folder / f"{bundle_id}.plist"
    if not bundle_id or not file.is_file():
        raise SigningError(
            f"{path.name} ({bundle_id or 'no bundle id'}) has no entitlements file in "
            "packaging/app/macos/entitlements: add one, an empty <dict/> if it needs no rights"
        )
    check_entitlements(file)
    return file


# Rights that switch protections of the hardened runtime off, or that Apple's
# notary service refuses. An exception needs a decision (ADR), not an edit.
FORBIDDEN_ENTITLEMENTS = {
    "com.apple.security.get-task-allow",
    "com.apple.security.cs.allow-jit",
    "com.apple.security.cs.allow-unsigned-executable-memory",
    "com.apple.security.cs.allow-dyld-environment-variables",
    "com.apple.security.cs.disable-library-validation",
    "com.apple.security.cs.disable-executable-page-protection",
    "com.apple.security.cs.debugger",
}


def check_entitlements(file: pathlib.Path) -> dict:
    with file.open("rb") as f:
        rights = plistlib.load(f)
    bad = sorted(k for k in FORBIDDEN_ENTITLEMENTS if rights.get(k))
    if bad:
        raise SigningError(f"{file.name} asks for {', '.join(bad)}: not allowed in a Developer ID build")
    return rights


# --- results of Apple's tools -----------------------------------------------


def check_signature(text: str, team: str, runtime: bool) -> None:
    """`codesign -dvvv` output of one signed file of a Developer ID build."""
    problems = []
    if f"TeamIdentifier={team}" not in text.splitlines():
        problems.append("another team")
    if "Authority=Developer ID Application: " not in text:
        problems.append("not Developer ID")
    if not re.search(r"^Timestamp=", text, re.M):
        problems.append("no secure timestamp")
    flags = re.search(r"\bflags=0x[0-9a-f]+\(([^)]*)\)", text)
    if runtime and "runtime" not in (flags.group(1).split(",") if flags else []):
        problems.append("no hardened runtime")
    if problems:
        raise SigningError(f"signature check: {', '.join(problems)}")


def notary_id(doc: dict) -> str:
    """notarytool may exit with 0 on a refused file: only the status counts."""
    if doc.get("status") != "Accepted":
        raise SigningError(f"Apple's notary service answered '{doc.get('status') or 'nothing'}', not Accepted")
    return str(doc.get("id", ""))


def check_upload(doc: dict) -> None:
    errors = doc.get("product-errors") or doc.get("product_errors") or []
    if errors:
        raise SigningError("App Store Connect refused the build: " + "; ".join(str(e.get("message", e)) for e in errors))


# --- App Store builds -------------------------------------------------------


def store_version(version: str) -> str:
    """CFBundleShortVersionString takes three numbers and no suffix."""
    m = re.fullmatch(r"(\d+\.\d+\.\d+)(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?", version)
    if not m:
        raise SigningError(f"not a semver version: {version}")
    return m.group(1)


def component_version(path: str, manifest: pathlib.Path = MANIFEST) -> str:
    versions = json.loads(manifest.read_text(encoding="utf-8"))
    if path not in versions:
        raise SigningError(f"{path} is not in {manifest.name}")
    return versions[path]


def store_code(bundle_id: str) -> StoreCode:
    for codes in STORE_CODE.values():
        for code in codes:
            if code.bundle_id == bundle_id:
                return code
    raise SigningError(f"{bundle_id} is not in STORE_CODE (tools/release/apple_signing.py)")


IOS_PURPOSES = ("NSCameraUsageDescription", "NSLocalNetworkUsageDescription", "NSPhotoLibraryUsageDescription")


def check_store_code(platform: str, app: pathlib.Path) -> None:
    """The app holds exactly the processes that STORE_CODE has profiles for."""
    expected = {c.path: c.bundle_id for c in STORE_CODE[platform]}
    actual = {"": bundle_info(app).get("CFBundleIdentifier")}
    for folder, dirs, _ in os.walk(app, followlinks=False):
        for d in dirs:
            path = pathlib.Path(folder) / d
            if path.suffix in PROCESS_BUNDLES:
                actual[path.relative_to(app).as_posix()] = bundle_info(path).get("CFBundleIdentifier")
    if actual != expected:
        raise SigningError(
            f"the {platform} app and STORE_CODE (tools/release/apple_signing.py) differ: "
            f"in the app {actual}, in the list {expected}"
        )
    # App Store Connect refuses an Apple TV build whose app or extension does
    # not name it; Xcode adds it to an iPhone app by itself (BUG-483).
    if platform == "tvos":
        for path, bundle_id in expected.items():
            if "arm64" not in bundle_info(app / path).get("UIRequiredDeviceCapabilities", []):
                raise SigningError(f"{bundle_id}: UIRequiredDeviceCapabilities of its Info.plist has no arm64")
    # Without the words for the user it takes the upload and then fails the
    # build: a library that only names the photos API is enough (BUG-485).
    if platform == "ios":
        absent = [key for key in IOS_PURPOSES if not bundle_info(app).get(key)]
        if absent:
            raise SigningError(f"the Info.plist of the iPhone app does not say why it needs: {', '.join(absent)}")


APPLE_SIGN_IN = "com.apple.developer.applesignin"
PUSH = "aps-environment"


def store_entitlements(bundle_id: str, team: str) -> dict:
    code = store_code(bundle_id)
    rights: dict = {
        "application-identifier": f"{team}.{bundle_id}",
        "com.apple.developer.team-identifier": team,
        "get-task-allow": False,
    }
    if code.groups:
        rights["com.apple.security.application-groups"] = list(code.groups)
    if code.apple_sign_in:
        rights[APPLE_SIGN_IN] = ["Default"]
    if code.push:
        rights[PUSH] = "production"
    return rights


PROFILE_PLATFORM = {"ios": "iOS", "tvos": "tvOS"}


def check_profile(platform: str, bundle_id: str, team: str, profile: dict, now: datetime.datetime) -> str:
    """A provisioning profile that fits the bundle; returns its UUID."""
    rights = profile.get("Entitlements") or {}
    problems = []
    if PROFILE_PLATFORM[platform] not in (profile.get("Platform") or []):
        problems.append(f"not for {PROFILE_PLATFORM[platform]}")
    if team not in (profile.get("TeamIdentifier") or []):
        problems.append("another team than the certificate")
    if not str(rights.get("application-identifier", "")).endswith(f".{bundle_id}"):
        problems.append(f"another App ID than {bundle_id}")
    if rights.get("get-task-allow") or profile.get("ProvisionedDevices") or profile.get("ProvisionsAllDevices"):
        problems.append("not an App Store profile")
    expires = profile.get("ExpirationDate")
    if not expires or expires <= now:
        problems.append("expired")
    absent = set(store_code(bundle_id).groups) - set(rights.get("com.apple.security.application-groups") or [])
    if absent:
        problems.append(f"without the App Group {', '.join(sorted(absent))}")
    if store_code(bundle_id).apple_sign_in and not rights.get(APPLE_SIGN_IN):
        problems.append("without Sign in with Apple (turn it on for the App ID, then make the profile anew)")
    if store_code(bundle_id).push and rights.get(PUSH) != "production":
        problems.append("without Push Notifications (turn them on for the App ID, then make the profile anew)")
    uuid = str(profile.get("UUID", ""))
    if not re.fullmatch(r"[0-9A-Fa-f-]{36}", uuid):
        problems.append("no UUID")
    if problems:
        raise SigningError(f"provisioning profile {store_code(bundle_id).profile_secret}: {', '.join(problems)}")
    return uuid


def export_options(platform: str, team: str, profiles: dict[str, str]) -> dict:
    expected = {c.bundle_id for c in STORE_CODE[platform]}
    if set(profiles) != expected:
        raise SigningError(f"profiles for {sorted(profiles)}, expected {sorted(expected)}")
    return {
        "method": "app-store-connect",
        # The .ipa stays on disk: it is checked and then uploaded as it is.
        "destination": "export",
        "teamID": team,
        "signingStyle": "manual",
        "signingCertificate": "Apple Distribution",
        "provisioningProfiles": dict(profiles),
        # The build number is ours (the workflow run), not Xcode's choice.
        "manageAppVersionAndBuildNumber": False,
        "uploadSymbols": True,
    }


def check_store_signature(bundle_id: str, team: str, rights: dict) -> None:
    """What the export signed: the rights of STORE_CODE and no debugging."""
    wanted = store_entitlements(bundle_id, team)
    problems = []
    for key in ("application-identifier", "com.apple.developer.team-identifier"):
        if rights.get(key) != wanted[key]:
            problems.append(f"{key} is wrong")
    if rights.get("get-task-allow"):
        problems.append("get-task-allow is on")
    groups = "com.apple.security.application-groups"
    if sorted(rights.get(groups) or []) != sorted(wanted.get(groups) or []):
        problems.append("App Groups differ")
    if rights.get(APPLE_SIGN_IN) != wanted.get(APPLE_SIGN_IN):
        problems.append("Sign in with Apple differs")
    if rights.get(PUSH) != wanted.get(PUSH):
        problems.append("Push Notifications differ")
    if problems:
        raise SigningError(f"{bundle_id} in the exported app: {', '.join(problems)}")


# --- command line -----------------------------------------------------------


def _plist_out(doc: dict) -> str:
    return plistlib.dumps(doc).decode("utf-8")


def _json(file: str) -> dict:
    """The answer of a tool; none at all when it could not sign in or connect."""
    try:
        doc = json.loads(pathlib.Path(file).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        doc = None
    if not isinstance(doc, dict):
        raise SigningError("no JSON answer from the tool: its own message is above")
    return doc


def _one_of(value: str, known: dict) -> str:
    if value not in known:
        raise SigningError(f"'{value}' is not one of {', '.join(known)}")
    return value


def _order(bundle: str) -> str:
    return "\n".join(f"{p}\t{entitlements_for(p) or '-'}" for p in signing_order(pathlib.Path(bundle)))


def _store_order(app: str) -> str:
    lines = []
    for path in signing_order(pathlib.Path(app)):
        process = path.suffix in PROCESS_BUNDLES
        lines.append(f"{path}\t{bundle_info(path).get('CFBundleIdentifier', '') if process else '-'}")
    return "\n".join(lines)


def _store_code(platform: str) -> str:
    _one_of(platform, STORE_CODE)
    return "\n".join(f"{c.bundle_id}\t{c.path or '.'}\t{c.profile_secret}" for c in STORE_CODE[platform])


def _profile(platform: str, bundle_id: str, team: str) -> str:
    now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    profile = plistlib.loads(sys.stdin.buffer.read())
    return check_profile(_one_of(platform, STORE_CODE), bundle_id, team, profile, now)


def _export_options(platform: str, team: str, *pairs: str) -> str:
    profiles = dict(p.split("=", 1) for p in pairs)
    return _plist_out(export_options(_one_of(platform, STORE_CODE), team, profiles))


# No `match`: /usr/bin/python3 of macOS is 3.9.
COMMANDS = {
    "mode": lambda group: mode(_one_of(group, GROUPS), dict(os.environ)),
    "environment": lambda name, file: check_environment(name, _json(file)),
    "identity": lambda kind: "\n".join(f"{k}={v}" for k, v in pick_identity(kind, sys.stdin.read()).items()),
    "order": _order,
    "entitlements": lambda file: _plist_out(check_entitlements(pathlib.Path(file))),
    "signature": lambda team, runtime: check_signature(sys.stdin.read(), team, runtime == "runtime"),
    "notary": lambda file: notary_id(_json(file)),
    "store-order": _store_order,
    "store-version": store_version,
    "component-version": lambda path: component_version(path),
    "store-code": _store_code,
    "code": lambda platform, app: check_store_code(_one_of(platform, STORE_CODE), pathlib.Path(app)),
    "store-entitlements": lambda bundle_id, team: _plist_out(store_entitlements(bundle_id, team)),
    "profile": _profile,
    "export-options": _export_options,
    "store-signature": lambda bundle_id, team: check_store_signature(bundle_id, team, plistlib.loads(sys.stdin.buffer.read())),
    "upload": lambda file: check_upload(_json(file)),
}


def run(argv: list[str]) -> str:
    if not argv or argv[0] not in COMMANDS:
        raise SigningError(f"unknown command {argv[:1]}, one of: {', '.join(COMMANDS)}")
    return COMMANDS[argv[0]](*argv[1:]) or ""


def main() -> int:
    try:
        out = run(sys.argv[1:])
    except SigningError as e:
        print(f"::error::{e}", file=sys.stderr)
        return 1
    if out:
        print(out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
