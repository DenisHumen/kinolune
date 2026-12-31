# SPDX-License-Identifier: MPL-2.0
"""Tests of the Apple release path (PKG-008, PKG-012), without an Apple account.

Run: python3 -B -m unittest tools/release/test_apple_signing.py

The decisions (apple_signing.py) are tested directly; the shell scripts run
against stand-ins for codesign, notarytool, security and xcodebuild that write
down how they were called. What Apple's real tools answer is not tested here.
"""

from __future__ import annotations

import base64
import datetime
import json
import os
import pathlib
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import unittest

import yaml

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import apple_signing as signing  # noqa: E402

REPO = pathlib.Path(__file__).resolve().parents[2]
WORKFLOWS = REPO / ".github/workflows"
TEAM = "ABCDE12345"
SHA1 = "0123456789ABCDEF0123456789ABCDEF01234567"
MACHO = b"\xcf\xfa\xed\xfe rest"
NOW = datetime.datetime(2026, 12, 23)


def write(path: pathlib.Path, data: bytes | str) -> pathlib.Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else data.encode())
    return path


def framework(folder: pathlib.Path, name: str) -> pathlib.Path:
    """A versioned macOS framework with its usual links."""
    root = folder / f"{name}.framework"
    write(root / "Versions/A" / name, MACHO)
    write(root / "Versions/A/Resources/Info.plist", plistlib.dumps({"CFBundleExecutable": name}))
    (root / "Versions/Current").symlink_to("A")
    (root / name).symlink_to(f"Versions/Current/{name}")
    (root / "Resources").symlink_to("Versions/Current/Resources")
    return root


def mac_app(folder: pathlib.Path) -> pathlib.Path:
    app = folder / "Kinolune.app"
    info = {"CFBundleExecutable": "Kinolune", "CFBundleIdentifier": "app.kinolune"}
    write(app / "Contents/Info.plist", plistlib.dumps(info))
    write(app / "Contents/MacOS/Kinolune", MACHO)
    write(app / "Contents/Resources/licenses/README-macos.txt", "This build is not notarized")
    fw = app / "Contents/Frameworks"
    framework(fw, "Mpv")
    framework(fw, "pa_frb")
    write(fw / "libsmb2.7.dylib", MACHO)
    write(fw / "Mpv.framework/Versions/A/Helpers/inner.dylib", MACHO)
    # Only resources: no signature of its own.
    write(app / "Contents/Resources/pkg.bundle/Contents/Info.plist", plistlib.dumps({"CFBundleIdentifier": "x"}))
    return app


def store_app(folder: pathlib.Path, platform: str) -> pathlib.Path:
    app = folder / ("Runner.app" if platform == "ios" else "TVApp.app")
    for code in signing.STORE_CODE[platform]:
        bundle = app / code.path if code.path else app
        info = {"CFBundleExecutable": bundle.stem, "CFBundleIdentifier": code.bundle_id}
        if platform == "tvos":
            info["UIRequiredDeviceCapabilities"] = ["arm64"]
        elif not code.path:
            info |= dict.fromkeys(signing.IOS_PURPOSES, "why")
        write(bundle / "Info.plist", plistlib.dumps(info))
        write(bundle / bundle.stem, MACHO)
    write(app / "Frameworks/Mpv.framework/Mpv", MACHO)
    write(app / "Frameworks/Mpv.framework/Info.plist", plistlib.dumps({"CFBundleExecutable": "Mpv"}))
    return app


def profile(platform: str, bundle_id: str, number: int = 1, **changes) -> dict:
    code = signing.store_code(bundle_id)
    return {
        "Platform": [signing.PROFILE_PLATFORM[platform]],
        "TeamIdentifier": [TEAM],
        "UUID": f"00000000-0000-0000-0000-{number:012d}",
        "ExpirationDate": datetime.datetime(2099, 1, 1),
        "Entitlements": {
            "application-identifier": f"{TEAM}.{bundle_id}",
            "get-task-allow": False,
            "com.apple.security.application-groups": list(code.groups),
            **({signing.APPLE_SIGN_IN: ["Default"]} if code.apple_sign_in else {}),
            **({signing.PUSH: "production"} if code.push else {}),
        },
        **changes,
    }


class Mode(unittest.TestCase):
    def test_no_secret_is_off_and_all_are_signed(self) -> None:
        for group, names in signing.GROUPS.items():
            self.assertEqual(signing.mode(group, {}), "off")
            # GitHub gives an empty string for a secret that is not set.
            self.assertEqual(signing.mode(group, dict.fromkeys(names, "")), "off")
            self.assertEqual(signing.mode(group, dict.fromkeys(names, "x")), "signed")

    def test_a_part_of_the_secrets_names_the_missing_ones_and_no_value(self) -> None:
        for group, names in signing.GROUPS.items():
            for missing in names:
                env = {n: f"value-{n.lower()}" for n in names if n != missing}
                with self.assertRaises(signing.SigningError) as caught:
                    signing.mode(group, env)
                self.assertIn(missing, str(caught.exception))
                self.assertNotIn("value-", str(caught.exception))

    def test_one_platform_does_not_ask_for_the_profiles_of_the_other(self) -> None:
        self.assertFalse([n for n in signing.GROUPS["ios"] if "TVOS" in n])
        self.assertFalse([n for n in signing.GROUPS["tvos"] if "IOS" in n])

    def test_environment_needs_a_reviewer(self) -> None:
        signing.check_environment("release", {"protection_rules": [{"type": "required_reviewers", "reviewers": [{}]}]})
        for rules in ([], None, [{"type": "wait_timer"}], [{"type": "required_reviewers", "reviewers": []}]):
            with self.assertRaises(signing.SigningError):
                signing.check_environment("release", {"protection_rules": rules})


class Identity(unittest.TestCase):
    LINE = f'  1) {SHA1} "Developer ID Application: A. Person ({TEAM})"\n     1 valid identities found\n'

    def test_picks_the_certificate_and_the_team(self) -> None:
        found = signing.pick_identity("Developer ID Application", self.LINE)
        self.assertEqual((found["IDENTITY"], found["TEAM_ID"]), (SHA1, TEAM))

    def test_wrong_kind_none_and_two_fail(self) -> None:
        second = self.LINE.replace("  1) 0", "  2) F")
        for listing in ("0 valid identities found", self.LINE.replace("Developer ID Application", "Apple Development"), self.LINE + second):
            with self.assertRaises(signing.SigningError):
                signing.pick_identity("Developer ID Application", listing)


class Order(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = pathlib.Path(tmp.name)

    def names(self, app: pathlib.Path) -> list[str]:
        return [p.relative_to(app).as_posix() for p in signing.signing_order(app)]

    def test_inside_out_every_file_once_app_last(self) -> None:
        app = mac_app(self.tmp)
        names = self.names(app)
        self.assertEqual(names[-1], ".")
        self.assertEqual(sorted(names[:-1]), [
            "Contents/Frameworks/Mpv.framework",
            "Contents/Frameworks/Mpv.framework/Versions/A/Helpers/inner.dylib",
            "Contents/Frameworks/libsmb2.7.dylib",
            "Contents/Frameworks/pa_frb.framework",
        ])
        for i, outer in enumerate(names):
            for inner in names[i + 1 :]:
                self.assertFalse(inner.startswith(f"{outer}/"), f"{outer} is signed before {inner}")

    def test_extension_before_the_app(self) -> None:
        names = self.names(store_app(self.tmp, "ios"))
        self.assertEqual(names[-1], ".")
        self.assertIn("PlugIns/RemoteActivity.appex", names[:-1])
        self.assertIn("Frameworks/Mpv.framework", names[:-1])

    def test_two_versions_in_a_framework_fail(self) -> None:
        app = mac_app(self.tmp)
        write(app / "Contents/Frameworks/Mpv.framework/Versions/B/Mpv", MACHO)
        with self.assertRaises(signing.SigningError):
            signing.signing_order(app)

    def test_only_processes_have_entitlements_and_a_new_one_needs_a_file(self) -> None:
        app = mac_app(self.tmp)
        self.assertIsNone(signing.entitlements_for(app / "Contents/Frameworks/Mpv.framework"))
        self.assertEqual(signing.entitlements_for(app).name, "app.kinolune.plist")
        appex = app / "Contents/PlugIns/New.appex"
        write(appex / "Contents/Info.plist", plistlib.dumps({"CFBundleIdentifier": "app.kinolune.New", "CFBundleExecutable": "New"}))
        write(appex / "Contents/MacOS/New", MACHO)
        with self.assertRaisesRegex(signing.SigningError, "app.kinolune.New"):
            signing.entitlements_for(appex)

    def test_runtime_exceptions_are_refused(self) -> None:
        for file in signing.MAC_ENTITLEMENTS.glob("*.plist"):
            signing.check_entitlements(file)
        for right in signing.FORBIDDEN_ENTITLEMENTS:
            file = write(self.tmp / "x.plist", plistlib.dumps({right: True}))
            with self.assertRaises(signing.SigningError):
                signing.check_entitlements(file)


GOOD_SIGNATURE = f"""Executable=/x
CodeDirectory v=20500 size=1 flags=0x10000(runtime) hashes=1+7 location=embedded
Authority=Developer ID Application: A. Person ({TEAM})
Timestamp=23 Dec 2026 at 12:00:00
TeamIdentifier={TEAM}
"""


class Answers(unittest.TestCase):
    def test_signature(self) -> None:
        signing.check_signature(GOOD_SIGNATURE, TEAM, True)
        for bad in ("(runtime)", "Timestamp=", "Developer ID Application", f"TeamIdentifier={TEAM}"):
            with self.assertRaises(signing.SigningError):
                signing.check_signature(GOOD_SIGNATURE.replace(bad, "none"), TEAM, True)
        # A disk image has no hardened runtime.
        signing.check_signature(GOOD_SIGNATURE.replace("0x10000(runtime)", "0x0(none)"), TEAM, False)

    def test_only_accepted_is_notarized(self) -> None:
        self.assertEqual(signing.notary_id({"id": "7", "status": "Accepted"}), "7")
        for doc in ({}, {"id": "7", "status": "Invalid"}, {"id": "7", "status": "In Progress"}):
            with self.assertRaises(signing.SigningError):
                signing.notary_id(doc)

    def test_no_answer_is_an_error_without_a_traceback(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            for text in ("", "Error: HTTP status code: 401", "[]"):
                file = write(pathlib.Path(tmp) / "answer.json", text)
                for command in ("notary", "upload"):
                    with self.assertRaisesRegex(signing.SigningError, "no JSON answer"):
                        signing.run([command, str(file)])

    def test_upload_errors(self) -> None:
        signing.check_upload({"success-message": "No errors"})
        with self.assertRaisesRegex(signing.SigningError, "too old"):
            signing.check_upload({"product-errors": [{"message": "SDK too old"}]})


class Store(unittest.TestCase):
    def test_versions(self) -> None:
        self.assertEqual(signing.store_version("0.1.0-alpha.30"), "0.1.0")
        self.assertEqual(signing.store_version("1.2.3"), "1.2.3")
        for bad in ("1.2", "v1.2.3", ""):
            with self.assertRaises(signing.SigningError):
                signing.store_version(bad)
        for path in ("clients/flutter/app", "clients/apple/TVApp"):
            signing.store_version(signing.component_version(path))

    def test_profile_that_fits(self) -> None:
        for platform, codes in signing.STORE_CODE.items():
            for code in codes:
                signing.check_profile(platform, code.bundle_id, TEAM, profile(platform, code.bundle_id), NOW)

    def test_profile_that_does_not(self) -> None:
        bundle = "app.kinolune.tv"
        good = profile("tvos", bundle)
        rights = good["Entitlements"]
        cases = {
            "expired": {"ExpirationDate": datetime.datetime(2026, 1, 1)},
            "another team": {"TeamIdentifier": ["ZZZZZ99999"]},
            "not an App Store": {"ProvisionedDevices": ["x"]},
            "not for tvOS": {"Platform": ["iOS"]},
            "another App ID": {"Entitlements": {**rights, "application-identifier": f"{TEAM}.app.kinolune.tv.topshelf"}},
            "App Group": {"Entitlements": {**rights, "com.apple.security.application-groups": []}},
        }
        for message, change in cases.items():
            with self.assertRaisesRegex(signing.SigningError, message):
                signing.check_profile("tvos", bundle, TEAM, {**good, **change}, NOW)

    def test_the_app_needs_its_capabilities(self) -> None:
        """SUB-046: App Review wants Sign in with Apple beside Google (guideline
        4.8). SUB-048: Kinolune+ promises notifications."""
        bundle = "app.kinolune"
        good = profile("ios", bundle)
        for right, message in ((signing.APPLE_SIGN_IN, "Sign in with Apple"), (signing.PUSH, "Push Notifications")):
            rights = {k: v for k, v in good["Entitlements"].items() if k != right}
            with self.assertRaisesRegex(signing.SigningError, message):
                signing.check_profile("ios", bundle, TEAM, {**good, "Entitlements": rights}, NOW)
            signed = signing.store_entitlements(bundle, TEAM)
            signing.check_store_signature(bundle, TEAM, signed)
            del signed[right]
            with self.assertRaisesRegex(signing.SigningError, message):
                signing.check_store_signature(bundle, TEAM, signed)

    def test_export_options(self) -> None:
        profiles = {c.bundle_id: "u" for c in signing.STORE_CODE["ios"]}
        options = signing.export_options("ios", TEAM, profiles)
        self.assertEqual((options["method"], options["destination"], options["signingStyle"]), ("app-store-connect", "export", "manual"))
        profiles.popitem()
        with self.assertRaises(signing.SigningError):
            signing.export_options("ios", TEAM, profiles)

    def test_app_and_list_must_agree(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            app = store_app(pathlib.Path(tmp), "ios")
            signing.check_store_code("ios", app)
            watch = {"CFBundleIdentifier": "app.kinolune.watchkitapp"}
            write(app / "Watch/WatchApp.app/Info.plist", plistlib.dumps(watch))
            with self.assertRaisesRegex(signing.SigningError, "watchkitapp"):
                signing.check_store_code("ios", app)

    def test_apple_tv_bundles_name_their_processor(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            app = store_app(pathlib.Path(tmp), "tvos")
            signing.check_store_code("tvos", app)
            extension = next(c for c in signing.STORE_CODE["tvos"] if c.path)
            write(app / extension.path / "Info.plist", plistlib.dumps({"CFBundleIdentifier": extension.bundle_id}))
            with self.assertRaisesRegex(signing.SigningError, "topshelf.*arm64"):
                signing.check_store_code("tvos", app)

    def test_iphone_app_says_why_it_needs_the_photos(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            app = store_app(pathlib.Path(tmp), "ios")
            info = signing.bundle_info(app)
            del info["NSPhotoLibraryUsageDescription"]
            write(app / "Info.plist", plistlib.dumps(info))
            with self.assertRaisesRegex(signing.SigningError, "NSPhotoLibraryUsageDescription"):
                signing.check_store_code("ios", app)
        source = REPO / "clients/flutter/app"
        for key in signing.IOS_PURPOSES:
            self.assertIn(key, (source / "ios/Runner/Info.plist").read_text(encoding="utf-8"))
            for language in ("ru", "uk"):
                strings = source / f"darwin/SystemIndex/{language}.lproj/InfoPlist.strings"
                self.assertIn(key, strings.read_text(encoding="utf-8"))

    def test_exported_rights(self) -> None:
        bundle = "app.kinolune.tv"
        good = signing.store_entitlements(bundle, TEAM)
        signing.check_store_signature(bundle, TEAM, {**good, "beta-reports-active": True})
        for change in ({"get-task-allow": True}, {"com.apple.security.application-groups": []}, {"application-identifier": "x"}):
            with self.assertRaises(signing.SigningError):
                signing.check_store_signature(bundle, TEAM, {**good, **change})

    def test_list_follows_the_xcode_projects(self) -> None:
        """A failure here: change STORE_CODE together with the project."""
        targets = yaml.safe_load((REPO / "clients/apple/TVApp/project.yml").read_text(encoding="utf-8"))["targets"]
        projects = {}
        for target in targets.values():
            if target["type"] in ("application", "app-extension"):
                groups = target.get("entitlements", {}).get("properties", {}).get("com.apple.security.application-groups", [])
                projects[target["settings"]["base"]["PRODUCT_BUNDLE_IDENTIFIER"]] = tuple(groups)
        self.assertEqual(projects, {c.bundle_id: c.groups for c in signing.STORE_CODE["tvos"]})

        runner = (REPO / "clients/flutter/app/ios/Runner.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
        ids = set(re.findall(r"PRODUCT_BUNDLE_IDENTIFIER = ([^;]+);", runner)) - {"app.kinolune.RunnerTests"}
        self.assertEqual(ids, {c.bundle_id for c in signing.STORE_CODE["ios"]})
        # Every target with entitlements shares one file, whatever the SDK.
        blocks = re.findall(r"buildSettings = \{(.*?)\n\t\t\t\};", runner, re.S)
        rights: dict[str, set[str | None]] = {}
        for block in blocks:
            if bundle := re.search(r"PRODUCT_BUNDLE_IDENTIFIER = ([^;]+);", block):
                file = re.search(r'"?CODE_SIGN_ENTITLEMENTS(?:\[[^\]]*\])?"? = "?([^;"]+)"?;', block)
                rights.setdefault(bundle[1], set()).add(file and file[1])
        for code in signing.STORE_CODE["ios"]:
            files = rights[code.bundle_id]
            self.assertEqual(len(files), 1, f"{code.bundle_id}: configurations differ: {files}")
            file = files.pop()
            wanted = plistlib.loads((REPO / "clients/flutter/app/ios" / file).read_bytes()) if file else {}
            store = {"com.apple.security.application-groups": list(code.groups)} if code.groups else {}
            if code.apple_sign_in:
                store[signing.APPLE_SIGN_IN] = ["Default"]
            if code.push:
                # Apple gives the simulator and debug builds the other gateway.
                store[signing.PUSH] = "development"
            waiting = signing.SIMULATOR_ONLY.get(code.bundle_id, {})
            self.assertEqual(wanted, {**store, **waiting})


# A stand-in for Apple's tools: writes down its arguments (and, for `security`,
# its standard input to another file) and answers like the tool on a good day.
FAKE_TOOL = r'''#!/usr/bin/env python3
import json, os, pathlib, plistlib, shutil, sys
name, args = pathlib.Path(sys.argv[0]).name, sys.argv[1:]
root = pathlib.Path(os.environ["FAKE"])
with (root / "calls").open("a") as f:
    f.write(json.dumps([name, *args]) + "\n")
fail = os.environ.get("FAKE_FAIL", "")
if name == "codesign":
    if "-dvvv" in args:
        sys.stderr.write((root / "signature").read_text())
    elif "-d" in args:
        info = plistlib.loads((pathlib.Path(args[-1]) / "Info.plist").read_bytes())
        sys.stdout.buffer.write((root / "rights" / info["CFBundleIdentifier"]).read_bytes())
    elif fail == "codesign":
        sys.exit(1)
    elif "--entitlements" in args:
        rights = pathlib.Path(args[args.index("--entitlements") + 1])
        info = pathlib.Path(args[-1]) / "Info.plist"
        if not info.is_file():
            info = pathlib.Path(args[-1]) / "Contents/Info.plist"
        if info.is_file():
            (root / "rights").mkdir(exist_ok=True)
            shutil.copy(rights, root / "rights" / plistlib.loads(info.read_bytes())["CFBundleIdentifier"])
elif name == "hdiutil":
    if args[0] == "attach":
        shutil.copytree(root / "image", args[args.index("-mountpoint") + 1], symlinks=True, dirs_exist_ok=True)
    elif args[0] == "detach":
        shutil.rmtree(args[-1]); os.mkdir(args[-1])
    elif args[0] == "create":
        stage = pathlib.Path(args[args.index("-srcfolder") + 1])
        pathlib.Path(args[-1]).write_text("\n".join(sorted(p.name for p in stage.iterdir())))
elif name == "ditto":
    if args[0] == "-c":
        pathlib.Path(args[-1]).write_text("zip")
    elif args[0] == "-x":
        shutil.copytree(root / "archived", pathlib.Path(args[-1]) / "Payload", symlinks=True)
    else:
        shutil.copytree(args[0], args[1], symlinks=True)
elif name == "spctl":
    sys.stderr.write("accepted\nsource=" + ("No Matching Rule" if fail == "spctl" else "Notarized Developer ID") + "\n")
elif name == "xcrun":
    if args[:2] == ["notarytool", "submit"]:
        print(json.dumps({"id": "42", "status": "Invalid" if fail == "notary" else "Accepted"}))
    elif args[0] == "altool":
        key = pathlib.Path(os.environ["API_PRIVATE_KEYS_DIR"]) / f"AuthKey_{args[args.index('--apiKey') + 1]}.p8"
        assert key.is_file()
        print(json.dumps({"product-errors": [{"message": "refused"}]} if fail == "altool" else {"success-message": "ok"}))
elif name == "xcodebuild":
    out = pathlib.Path(args[args.index("-exportPath") + 1]); out.mkdir()
    (out / "App.ipa").write_text("ipa")
elif name == "security":
    if args[0] == "-i":
        text = sys.stdin.read()
        with (root / "security-input").open("a") as f:
            f.write(text)
        for line in text.splitlines():
            if line.startswith("create-keychain"):
                pathlib.Path(line.split()[-1]).write_text("keychain")
            if fail and line.startswith(fail):
                sys.stderr.write("refused\n"); sys.exit(1)
    elif args[0] == "list-keychains" and "-s" not in args:
        if fail == "list-keychains":
            sys.exit(1)
        print('    "/Users/x/Library/Keychains/login.keychain-db"')
    elif args[0] == "find-identity":
        print((root / "identities").read_text())
    elif args[0] == "delete-keychain":
        os.unlink(args[1])
    elif args[0] == "cms":
        sys.stdout.buffer.write(pathlib.Path(args[-1]).read_bytes())
'''


class Scripts(unittest.TestCase):
    PASSWORD = "owner's \"pass\" $1"
    API_KEY = "-----BEGIN " + "PRIVATE KEY-----\nSECRETKEYTEXT"

    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = pathlib.Path(tmp.name).resolve()
        self.fake = self.tmp / "fake"
        tools = self.tmp / "bin"
        for name in ("codesign", "hdiutil", "ditto", "spctl", "xcrun", "xcodebuild", "security"):
            write(tools / name, FAKE_TOOL).chmod(0o755)
        write(self.fake / "signature", GOOD_SIGNATURE)
        write(self.fake / "calls", "")
        write(self.fake / "security-input", "")
        self.signing = self.tmp / "runner" / "apple-signing"
        self.signing.parent.mkdir()
        # No GITHUB_*: the scripts must not write to the run that tests them.
        self.env = {
            "PATH": f"{tools}{os.pathsep}{os.environ['PATH']}", "HOME": str(self.tmp / "home"), "TMPDIR": str(self.tmp),
            "FAKE": str(self.fake), "PA_RETRY_DELAY": "0",
            "APPLE_API_KEY_ID": "KEY123", "APPLE_API_ISSUER_ID": "11111111-2222-3333-4444-555555555555",
        }

    def run_script(self, script: str, *args: object, **env: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [str(REPO / "packaging/app" / script), *map(str, args)],
            env={**self.env, **env}, capture_output=True, text=True, check=False,
        )

    def calls(self, name: str) -> list[list[str]]:
        lines = (self.fake / "calls").read_text().splitlines()
        return [c[1:] for c in map(json.loads, lines) if c[0] == name]

    # keychain.sh

    def p12(self) -> str:
        """A throw-away certificate, the way the owner exports one."""
        key, cert, out = (self.tmp / n for n in ("k.pem", "c.pem", "c.p12"))
        openssl = "/usr/bin/openssl"
        quiet = {"check": True, "capture_output": True}
        subprocess.run([openssl, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert, "-days", "2", "-subj", "/CN=test"], **quiet)
        subprocess.run([openssl, "pkcs12", "-export", "-inkey", key, "-in", cert, "-passout", "env:P", "-out", out], env={"P": self.PASSWORD}, **quiet)
        return base64.encodebytes(out.read_bytes()).decode()

    def create(self, **env: str) -> subprocess.CompletedProcess:
        write(self.fake / "identities", Identity.LINE)
        secrets = {"APPLE_P12": self.p12(), "APPLE_P12_PASSWORD": self.PASSWORD, "APPLE_API_KEY": self.API_KEY}
        return self.run_script("apple/keychain.sh", "create", self.signing, "Developer ID Application", **{**secrets, **env})

    def test_keychain_is_made_without_secrets_in_arguments_and_removed(self) -> None:
        done = self.create()
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn(f"TEAM_ID={TEAM}", (self.signing / "identity.env").read_text())
        key = self.signing / "AuthKey_KEY123.p8"
        self.assertEqual(stat.S_IMODE(key.stat().st_mode), 0o600)
        self.assertFalse(list(self.signing.glob("*.p12")))

        typed = (self.fake / "security-input").read_text()
        passwords = re.findall(r"-[pPk] ([0-9a-f]{48})\b", typed)
        self.assertGreaterEqual(len(set(passwords)), 2)
        self.assertRegex(typed, r"(?m)^import .* -x ")
        said = (self.fake / "calls").read_text() + done.stdout + done.stderr
        for secret in (*passwords, self.PASSWORD, "SECRETKEYTEXT"):
            self.assertNotIn(secret, said)

        for _ in range(2):  # the trap and the `always()` step
            gone = self.run_script("apple/keychain.sh", "delete", self.signing)
            self.assertEqual(gone.returncode, 0, gone.stderr)
            self.assertFalse(self.signing.exists())
        restored = [c for c in self.calls("security") if c[0] == "list-keychains" and "-s" in c]
        self.assertEqual(restored[-1][-1], "/Users/x/Library/Keychains/login.keychain-db")
        self.assertNotIn(str(self.signing), " ".join(restored[-1]))

    def test_a_create_that_fails_half_way_can_be_removed(self) -> None:
        for command in ("create-keychain", "import", "set-key-partition-list"):
            done = self.create(FAKE_FAIL=command)
            self.assertNotEqual(done.returncode, 0, command)
            self.run_script("apple/keychain.sh", "delete", self.signing)
            self.assertFalse(self.signing.exists())

    def test_a_search_list_that_was_not_read_is_not_overwritten(self) -> None:
        done = self.create(FAKE_FAIL="list-keychains")
        self.assertIn("search list", done.stderr)
        self.run_script("apple/keychain.sh", "delete", self.signing)
        self.assertFalse(self.signing.exists())
        self.assertEqual([c for c in self.calls("security") if "-s" in c], [])

    def test_bad_secrets_have_a_clear_message(self) -> None:
        for env, message in (
            ({"APPLE_P12": "%%%"}, "not base64"),
            ({"APPLE_P12_PASSWORD": "wrong"}, "does not open"),
            ({"APPLE_API_KEY": "abc"}, "not the text of the .p8"),
        ):
            done = self.create(**env)
            self.assertNotEqual(done.returncode, 0)
            self.assertIn(message, done.stderr)
            self.run_script("apple/keychain.sh", "delete", self.signing)

    def test_delete_takes_only_a_signing_folder(self) -> None:
        victim = write(self.tmp / "runner/other/file", "x")
        for folder in (victim.parent, "/", "relative/apple-signing", ""):
            self.assertNotEqual(self.run_script("apple/keychain.sh", "delete", folder).returncode, 0)
        self.assertTrue(victim.exists())

    # sign-release.sh

    def ready(self) -> None:
        write(self.signing / "identity.env", f"IDENTITY={SHA1}\nIDENTITY_NAME=x\nTEAM_ID={TEAM}\n")
        write(self.signing / "AuthKey_KEY123.p8", "key")

    def sign_release(self, **env: str) -> tuple[subprocess.CompletedProcess, pathlib.Path]:
        self.ready()
        if not (self.fake / "image").exists():
            mac_app(self.fake / "image")
        write(self.fake / "image/Установка — Install.txt", "xattr")
        images = [write(self.tmp / f"in/kinolune-1.0.0-macos-{a}.dmg", "ad hoc") for a in ("arm64", "x86_64")]
        out = self.tmp / "out"
        return self.run_script("macos/sign-release.sh", self.signing, "1.0.0", out, *images, **env), out

    def test_release_is_signed_inside_out_notarized_and_stapled(self) -> None:
        done, out = self.sign_release()
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(sorted(p.name for p in out.iterdir()), ["kinolune-1.0.0-macos-arm64.dmg", "kinolune-1.0.0-macos-x86_64.dmg"])
        # Without the notes for unsigned builds.
        self.assertEqual((out / "kinolune-1.0.0-macos-arm64.dmg").read_text(), "Applications\nKinolune.app")

        signed = [c for c in self.calls("codesign") if "--sign" in c]
        names = [pathlib.Path(c[-1]).name for c in signed]
        one = ["inner.dylib", "Mpv.framework", "libsmb2.7.dylib", "pa_frb.framework", "Kinolune.app"]
        self.assertEqual(names, [*one, "kinolune-1.0.0-macos-arm64.dmg", *one, "kinolune-1.0.0-macos-x86_64.dmg"])
        for call, name in zip(signed, names):
            self.assertIn("--timestamp", call)
            self.assertEqual(call[call.index("--sign") + 1], SHA1)
            self.assertNotIn("--preserve-metadata=entitlements", call)
            self.assertEqual("runtime" in call, not name.endswith(".dmg"))
            self.assertEqual("--entitlements" in call, name == "Kinolune.app")
        rights = (self.fake / "rights/app.kinolune").read_bytes()
        self.assertEqual(plistlib.loads(rights), {})
        self.assertNotIn(b"<!--", rights)

        steps = [" ".join([c[0], c[1], pathlib.Path(c[2] if c[0] == "notarytool" else c[-1]).suffix]) for c in self.calls("xcrun")]
        self.assertEqual(steps[:6], [
            "notarytool submit .zip", "stapler staple .app", "stapler validate .app",
            "notarytool submit .dmg", "stapler staple .dmg", "stapler validate .dmg",
        ])
        self.assertEqual(len(self.calls("spctl")), 4)

    def test_any_refusal_leaves_no_image(self) -> None:
        for tool, message in (("codesign", "codesign failed"), ("notary", "not notarized"), ("spctl", "does not see the notarization")):
            done, out = self.sign_release(FAKE_FAIL=tool)
            self.assertNotEqual(done.returncode, 0, tool)
            self.assertIn(message, done.stderr)
            self.assertEqual(list(out.iterdir()), [], tool)
        self.assertIn(["notarytool", "log", "42"], [c[:3] for c in self.calls("xcrun")])

    # testflight.sh

    def run_testflight(self, command: str, platform: str, **env: str) -> subprocess.CompletedProcess:
        self.ready()
        archive = self.tmp / "App.xcarchive"
        if not archive.exists():
            store_app(archive / "Products/Applications", platform)
            store_app(self.fake / "archived", platform)
        secrets = {
            c.profile_secret: base64.b64encode(plistlib.dumps(profile(platform, c.bundle_id, i))).decode()
            for i, c in enumerate(signing.STORE_CODE[platform])
        }
        args = [archive] if command == "upload" else []
        return self.run_script("apple/testflight.sh", command, self.signing, platform, *args, **{**secrets, **env})

    def test_upload(self) -> None:
        for platform, kind in (("ios", "ios"), ("tvos", "appletvos")):
            with self.subTest(platform):
                self.setUp()
                done = self.run_testflight("upload", platform)
                self.assertEqual(done.returncode, 0, done.stderr)
                upload = self.calls("xcrun")[-1]
                self.assertEqual((upload[0], upload[upload.index("-t") + 1]), ("altool", kind))
                # The key file stays out of the command (a folder may be called tmply60p81j).
                self.assertNotIn(".p8", " ".join(upload))
                # The profiles do not stay on the machine.
                self.assertFalse(list((self.tmp / "home").rglob("*.mobileprovision")))

    def test_profiles_are_checked_before_the_build(self) -> None:
        self.assertEqual(self.run_testflight("profiles", "tvos").returncode, 0)
        done = self.run_testflight("profiles", "tvos", APPLE_PROFILE_TVOS_TOPSHELF=base64.b64encode(plistlib.dumps(profile("tvos", "app.kinolune.tv"))).decode())
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("APPLE_PROFILE_TVOS_TOPSHELF", done.stderr)
        self.assertEqual(self.calls("xcodebuild"), [])

    def test_refused_upload_fails_although_altool_ends_with_zero(self) -> None:
        done = self.run_testflight("upload", "ios", FAKE_FAIL="altool")
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("refused", done.stderr)


class Workflows(unittest.TestCase):
    """What must stay true of the two workflows that read Apple keys."""

    def load(self, name: str) -> dict:
        return yaml.safe_load((WORKFLOWS / name).read_text(encoding="utf-8"))

    def test_testflight_is_started_only_by_hand(self) -> None:
        self.assertEqual(set(self.load("testflight.yml")[True]), {"workflow_dispatch"})

    def test_store_builds_have_the_clip_of_the_demo(self) -> None:
        # BUG-434: without it a reviewer has nothing to play.
        jobs = self.load("testflight.yml")["jobs"]
        for name, build in (("ios", "flutter build ipa"), ("tvos", "xcodegen\" generate")):
            self.assertIn("demo", jobs[name]["needs"])
            runs = [s.get("run", "") for s in jobs[name]["steps"]]
            check = next(i for i, run in enumerate(runs) if "clips.py check --require" in run)
            self.assertLess(check, next(i for i, run in enumerate(runs) if build in run), name)

    def test_builds_of_testflight_do_not_see_the_keys(self) -> None:
        apple = set().union(*signing.GROUPS.values())
        for name, job in self.load("testflight.yml")["jobs"].items():
            text = yaml.safe_dump(job)
            sees = {s for s in apple if re.search(rf"secrets\.{s}\b", text)}
            self.assertEqual(bool(sees), name in ("preflight", "upload"), name)
            self.assertEqual(job.get("environment"), "store" if sees else None, name)

    def test_every_secret_of_a_group_reaches_its_workflow(self) -> None:
        for name, group in (("testflight.yml", "all"), ("release-app.yml", "macos")):
            text = (WORKFLOWS / name).read_text(encoding="utf-8")
            for secret in signing.GROUPS[group]:
                self.assertIn(f"secrets.{secret} ", text)

    def test_a_skipped_signature_does_not_skip_the_release(self) -> None:
        # GitHub: a job after a skipped one is skipped too, at any distance,
        # unless its condition has a status function.
        jobs = self.load("release-app.yml")["jobs"]
        for name in ("assemble", "sign", "publish", "linux-repo"):
            self.assertIn("!cancelled()", jobs[name]["if"], name)
        for need in jobs["assemble"]["needs"]:
            self.assertIn(f"needs.{need}.result == 'success'", jobs["assemble"]["if"], need)
        self.assertIn("needs.sign.result == 'success'", jobs["publish"]["if"])
        self.assertIn("needs.publish.result == 'success'", jobs["linux-repo"]["if"])

    def test_apple_keys_of_the_release_only_for_a_tag(self) -> None:
        jobs = self.load("release-app.yml")["jobs"]
        for name in ("apple-preflight", "macos-sign"):
            self.assertIn("dry_run == 'false'", jobs[name]["if"])
            self.assertEqual(jobs[name]["environment"], "release")

    def test_keychain_is_removed_after_a_failure(self) -> None:
        for name in ("testflight.yml", "release-app.yml"):
            for job_name, job in self.load(name)["jobs"].items():
                steps = job.get("steps", [])
                creates = [s for s in steps if "keychain.sh create" in s.get("run", "")]
                for step in creates:
                    self.assertLess(step["run"].index("trap "), step["run"].index("keychain.sh create"))
                removes = [s for s in steps if s.get("if") == "always()" and "keychain.sh delete" in s.get("run", "")]
                self.assertEqual(bool(creates), bool(removes), f"{name}: {job_name}")


if __name__ == "__main__":
    unittest.main()
