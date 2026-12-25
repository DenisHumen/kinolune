#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Puts the R2 key of the downloads bucket into its place without showing it (DIST-044).

  python tools/release/r2-key.py --to github --bucket kinolune-downloads --expires 2027-06-30
  python tools/release/r2-key.py --to FILE   --bucket kinolune-downloads --expires 2027-06-30

Asks for the endpoint, the Access Key ID and the Secret Access Key with hidden input (paste,
Enter), tries the key with one tiny object which it deletes again, and stores it: as secrets
of a GitHub environment through `gh` (on its standard input), or in a file outside every
repository that only this user may read. Prints neither the key nor its parts, writes no log.

A key that sees more than the one bucket is refused: make it in the Cloudflare dashboard with
Object Read & Write, "Apply to specific buckets only", and an end date.
"""
import argparse, datetime, getpass, importlib.util, os, pathlib, re, secrets, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("publish_iso", ROOT / "distro/scripts/publish-iso.py")
publish_iso = importlib.util.module_from_spec(spec)
spec.loader.exec_module(publish_iso)
S3, S3Error = publish_iso.S3, publish_iso.S3Error


def check(s3):
    """Write, read, delete one object; the list of all buckets must stay closed."""
    try:
        s3.call("GET", bucket=False, tries=2)
        sys.exit("This key sees the list of all buckets: too wide. Make one with Object Read & Write for the one bucket.")
    except S3Error as e:
        if e.status != 403:
            sys.exit(f"The check of the key's limits failed: {e}. Nothing was stored.")
    key, body = f"key-check/{secrets.token_hex(8)}", secrets.token_bytes(16)
    try:
        s3.call("PUT", key, body=body, tries=2)
        try:
            if s3.call("GET", key, tries=2)[0] != body:
                sys.exit("The test object came back different. Nothing was stored.")
        finally:
            s3.call("DELETE", key, tries=3)
        if s3.head(key) is not None:
            sys.exit(f"The test object {key} is still there after deleting. Nothing was stored.")
    except S3Error as e:
        sys.exit(f"The key does not work with this bucket: {e}. Nothing was stored.")


def safe_file(path):
    p = pathlib.Path(path).expanduser().resolve()
    if any((d / ".git").exists() for d in p.parents):
        sys.exit(f"{p} is inside a git repository. Choose a place outside.")
    return p


def to_file(path, values):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".new")
    tmp.unlink(missing_ok=True)
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        if os.name == "nt":  # the mode means nothing here: only this user, nothing inherited
            subprocess.run(["icacls", str(tmp), "/inheritance:r", "/grant:r", f"{getpass.getuser()}:F"],
                           check=True, stdout=subprocess.DEVNULL)
        with os.fdopen(fd, "w", newline="\n") as f:
            fd = None
            f.writelines(f"{k}={v}\n" for k, v in values.items())
        os.replace(tmp, path)
    finally:
        if fd is not None:
            os.close(fd)
        tmp.unlink(missing_ok=True)


def to_github(repo, env, values, variables):
    for k, v in values.items():
        subprocess.run(["gh", "secret", "set", k, "-R", repo, "--env", env], input=v.encode(), check=True, stdout=subprocess.DEVNULL)
    for k, v in variables.items():
        subprocess.run(["gh", "variable", "set", k, "-R", repo, "--env", env], input=v.encode(), check=True, stdout=subprocess.DEVNULL)


def main(argv=None, ask=getpass.getpass):
    ap = argparse.ArgumentParser(description="Store the R2 key of the downloads bucket")
    ap.add_argument("--to", required=True, help="github, or a file outside every repository")
    ap.add_argument("--bucket", required=True)
    ap.add_argument("--expires", required=True, help="the end date set in the dashboard, YYYY-MM-DD")
    ap.add_argument("--repo", default="DenisHumen/kinolune")
    ap.add_argument("--env", default="os-release")
    a = ap.parse_args(argv)
    end = datetime.date.fromisoformat(a.expires)
    if not datetime.date.today() < end <= datetime.date.today() + datetime.timedelta(days=366):
        sys.exit("The end date must be in the future and within a year.")
    path = None if a.to == "github" else safe_file(a.to)
    if ask is getpass.getpass and not sys.stdin.isatty():
        sys.exit("Run it in a terminal: hidden input needs one.")
    endpoint = ask("Endpoint (https://….r2.cloudflarestorage.com), hidden: ").strip().rstrip("/")
    if not re.fullmatch(r"https://[0-9a-f]{32}(\.eu)?\.r2\.cloudflarestorage\.com", endpoint):
        sys.exit("This is not an R2 endpoint. Copy it without the bucket name.")
    key_id, secret = (ask(f"{n}, hidden: ").strip() for n in ("Access Key ID", "Secret Access Key"))
    if not re.fullmatch(r"[0-9a-f]{32}", key_id) or not re.fullmatch(r"[0-9a-f]{64}", secret):
        sys.exit("The key does not look like an R2 key (32 and 64 characters). Were the two fields swapped?")
    check(S3(endpoint, a.bucket, key_id, secret))
    values = {"R2_ENDPOINT": endpoint, "R2_ACCESS_KEY_ID": key_id, "R2_SECRET_ACCESS_KEY": secret}
    if path:
        to_file(path, values | {"R2_BUCKET": a.bucket, "R2_KEY_EXPIRES": a.expires})
    else:
        to_github(a.repo, a.env, values, {"R2_BUCKET": a.bucket, "R2_KEY_EXPIRES": a.expires})
    print(f"The key works, the test object is deleted, the key is stored ({path or 'GitHub, environment ' + a.env}). "
          f"It ends on {a.expires}. Clear the clipboard now.")


if __name__ == "__main__":
    main()
