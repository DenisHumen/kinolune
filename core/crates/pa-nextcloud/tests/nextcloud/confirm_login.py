#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Plays the user's browser in a Login Flow v2 sign-in (contract tests only).

    confirm_login.py <login-url> <user> <password>

Opens the login page the app got, signs in with the form and presses
"Grant access", as a person would in the browser. Standard library only.
"""

import html
import http.cookiejar
import re
import sys
import urllib.parse
import urllib.request


def main() -> int:
    login_url, user, password = sys.argv[1:4]
    jar = http.cookiejar.CookieJar()
    web = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))
    web.addheaders = [("User-Agent", "Mozilla/5.0 (contract test)")]

    def get(url: str) -> tuple[str, str]:
        with web.open(url, timeout=30) as r:
            return r.geturl(), r.read().decode("utf-8", "replace")

    def post(url: str, fields: dict[str, str]) -> tuple[str, str]:
        data = urllib.parse.urlencode(fields).encode()
        parts = urllib.parse.urlparse(url)
        req = urllib.request.Request(url, data=data)
        # What a browser sends with a form: the page's origin and token.
        req.add_header("Origin", f"{parts.scheme}://{parts.netloc}")
        req.add_header("requesttoken", fields.get("requesttoken", ""))
        with web.open(req, timeout=30) as r:
            return r.geturl(), r.read().decode("utf-8", "replace")

    def token(page: str) -> str:
        m = re.search(r'data-requesttoken="([^"]+)"', page)
        if not m:
            raise SystemExit("no request token on the page")
        return html.unescape(m.group(1))

    # 1. The page the app opened: "Connect to your account" → "Log in".
    _, page = get(login_url)
    m = re.search(r'action="([^"]*/login/v2/grant[^"]*)"', page)
    if not m:
        raise SystemExit("no grant link on the login page")
    grant = html.unescape(m.group(1))

    # 2. Sign in with the login form, coming back to the grant page.
    parsed = urllib.parse.urlparse(grant)
    origin = f"{parsed.scheme}://{parsed.netloc}"
    back = parsed.path + ("?" + parsed.query if parsed.query else "")
    _, page = get(origin + "/login?" + urllib.parse.urlencode({"redirect_url": back}))
    at, page = post(
        origin + "/login",
        {
            "user": user,
            "password": password,
            "timezone": "UTC",
            "timezone_offset": "0",
            "requesttoken": token(page),
            "redirect_url": back,
        },
    )
    if "/login/v2/grant" not in urllib.parse.urlparse(at).path:
        at, page = get(grant)

    # 3. "Grant access".
    m = re.search(r'name="stateToken" value="([^"]+)"', page)
    if not m:
        raise SystemExit(f"no grant form at {at}")
    origin = "{0.scheme}://{0.netloc}".format(urllib.parse.urlparse(at))
    at, page = post(
        origin + "/login/v2/grant",
        {"stateToken": html.unescape(m.group(1)), "requesttoken": token(page)},
    )
    if "Account connected" not in page and "account connected" not in page.lower():
        # Newer releases word it differently; the poll tells for sure.
        print(f"granted (page at {at})", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
