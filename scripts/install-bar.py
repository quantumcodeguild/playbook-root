#!/usr/bin/env python3
"""Install an unsigned .bar on a rooted PlayBook via appInstaller.cgi.

BlackBerry's blackberry-deploy fails against the PlayBook's legacy TLS
("peer not authenticated"). This helper talks to the Development Mode web
installer directly with the cipher/version settings the tablet needs.

It imports the downloaded PlayBook-root-setup-V3.py for its login and CGI
constants, so run root-playbook.sh download (or root) first.
"""

import argparse
import getpass
import http.client
import importlib.util
import os
import ssl
import sys

REPO_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ROOT_DIR = os.environ.get("PLAYBOOK_ROOT_DIR") or os.path.join(
    REPO_DIR, "build", "playbook-root"
)
DEFAULT_SETUP = os.path.join(
    ROOT_DIR, "psyden", "PlayBook-root-setup-V3.py"
)
DEFAULT_BAR = os.environ.get("PLAYBOOK_BAR", "")


def load_setup(path):
    if not os.path.isfile(path):
        sys.exit(
            "Root setup script not found: {}\n"
            "Run ./scripts/root-playbook.sh download first, or pass --setup-script.".format(path)
        )
    spec = importlib.util.spec_from_file_location("playbook_root_setup", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def tls_context():
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    ctx.set_ciphers("ALL:@SECLEVEL=0")
    ctx.minimum_version = ssl.TLSVersion.TLSv1
    return ctx


def install(rs, ip, password, bar_path):
    cookie = rs.perform_cgi_action(ip, password, "Is Running")
    if not cookie:
        sys.exit(
            "Login failed. Check the password and make sure Development Mode is on.\n"
            "The tablet may also be showing a password prompt that must be accepted."
        )

    with open(bar_path, "rb") as handle:
        data = handle.read()

    boundary = rs.BOUNDARY.encode()
    crlf = b"\r\n"
    filename = os.path.basename(bar_path).encode()
    parts = [
        b"--" + boundary,
        b'Content-Disposition: form-data; name="password"',
        b"",
        password.encode(),
        b"--" + boundary,
        b'Content-Disposition: form-data; name="command"',
        b"",
        b"Install",
        b"--" + boundary,
        b'Content-Disposition: form-data; name="file"; filename="' + filename + b'"',
        b"Content-Type: application/zip",
        b"",
        data,
        b"--" + boundary + b"--",
        b"",
    ]

    conn = http.client.HTTPSConnection(ip, 443, context=tls_context(), timeout=300)
    try:
        conn.request(
            "POST",
            rs.CMD_ENDPOINT,
            body=crlf.join(parts),
            headers={
                "User-Agent": rs.USER_AGENT,
                "Content-Type": "multipart/form-data; boundary=" + rs.BOUNDARY,
                "Cookie": cookie,
            },
        )
        response = conn.getresponse()
        body = response.read().decode("utf-8", "ignore")
        return response.status, body
    finally:
        conn.close()


def main():
    parser = argparse.ArgumentParser(
        description="Install an unsigned .bar on a rooted PlayBook."
    )
    parser.add_argument(
        "--bar",
        default=DEFAULT_BAR,
        help="BAR file to install (or set PLAYBOOK_BAR)",
    )
    parser.add_argument(
        "--device", default="169.254.0.1", help="PlayBook IP (default: 169.254.0.1)"
    )
    parser.add_argument("--password", help="Device password (prompted if omitted)")
    parser.add_argument(
        "--setup-script",
        default=DEFAULT_SETUP,
        help="Path to PlayBook-root-setup-V3.py",
    )
    args = parser.parse_args()

    if not args.bar:
        parser.error("--bar is required (or set PLAYBOOK_BAR)")
    if not os.path.isfile(args.bar):
        sys.exit("BAR not found: {}".format(args.bar))

    password = args.password
    if password is None:
        password = getpass.getpass("PlayBook password: ")

    rs = load_setup(args.setup_script)
    status, body = install(rs, args.device, password, args.bar)

    print(body.strip())
    lowered = body.lower()
    if status >= 400 or "failure" in lowered or "invalid" in lowered or "error" in lowered:
        sys.exit("Install may have failed (HTTP {}).".format(status))

    print("Installed {} on {}.".format(os.path.basename(args.bar), args.device))


if __name__ == "__main__":
    main()
