#!/bin/sh

set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH= cd -- "$script_dir/../.." && pwd)
scan_root=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/codex-public-tree-scan.XXXXXX")
file_list=$scan_root/files

cleanup() {
    /bin/rm -rf "$scan_root"
}
trap cleanup 0 1 2 15

cd "$repo_root"

if command -v git > /dev/null 2>&1 \
    && git rev-parse --is-inside-work-tree > /dev/null 2>&1; then
    git ls-files --cached --others --exclude-standard -z > "$file_list"
else
    find . \
        \( \
            -path './.git' \
            -o -path './.build' \
            -o -path './.swiftpm' \
            -o -path './.phase-0' \
            -o -path './DerivedData' \
        \) -prune \
        -o \( -type f -o -type l \) -print0 \
        > "$file_list"
fi

/usr/bin/python3 - "$repo_root" "$file_list" <<'PY'
from __future__ import annotations

import os
from pathlib import Path
import re
import sys

repo_root = Path(sys.argv[1]).resolve()
file_list = Path(sys.argv[2]).read_bytes().split(b"\0")

forbidden_directories = {
    ".build",
    ".phase-0",
    ".swiftpm",
    "__pycache__",
    "deriveddata",
    "node_modules",
}
forbidden_basenames = {
    ".ds_store",
    ".env",
}
forbidden_suffixes = {
    ".a",
    ".app",
    ".bz2",
    ".db",
    ".dmg",
    ".dylib",
    ".gif",
    ".gz",
    ".heic",
    ".jpeg",
    ".jpg",
    ".log",
    ".m4a",
    ".mov",
    ".mp3",
    ".mp4",
    ".o",
    ".pdf",
    ".pkg",
    ".png",
    ".sqlite",
    ".sqlite3",
    ".tar",
    ".tgz",
    ".rar",
    ".wav",
    ".webp",
    ".xcresult",
    ".xz",
    ".7z",
    ".zip",
}
forbidden_multi_suffixes = {
    ".app/",
    ".dSYM/",
    ".tar.gz",
    ".xcresult/",
}
allowed_fixture_users = {
    "example",
    "fictional",
    "test",
}

secret_patterns = (
    (
        "Telegram Bot Token",
        re.compile(r"(?<![0-9])[0-9]{8,12}:[A-Za-z0-9_-]{25,}"),
    ),
    (
        "Telegram chat target",
        re.compile(r"(?<![0-9])-100[0-9]{7,15}(?![0-9])"),
    ),
    (
        "credential-bearing Telegram URL",
        re.compile(
            r"api[.]telegram[.]org/bot[0-9]{8,12}:"
            r"[A-Za-z0-9_-]{25,}"
        ),
    ),
    (
        "private key",
        re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----"),
    ),
    (
        "AWS access key",
        re.compile(r"(?<![A-Z0-9])AKIA[A-Z0-9]{16}(?![A-Z0-9])"),
    ),
    (
        "GitHub token",
        re.compile(r"(?<![A-Za-z0-9_])gh[pousr]_[A-Za-z0-9_]{30,}"),
    ),
    (
        "OpenAI-style secret",
        re.compile(r"(?<![A-Za-z0-9_-])sk-[A-Za-z0-9_-]{20,}"),
    ),
    (
        "Slack token",
        re.compile(r"(?<![A-Za-z0-9-])xox[baprs]-[A-Za-z0-9-]{10,}"),
    ),
    (
        "Authorization bearer value",
        re.compile(
            r"(?i)authorization[ \t]*[:=][ \t]*bearer[ \t]+"
            r"[A-Za-z0-9._~+/-]{16,}"
        ),
    ),
)
private_user_path = re.compile(r"/Users/([A-Za-z0-9._-]+)(?:/|$)")
forbidden_codex_fields = re.compile(
    r"transcript_path|last_assistant_message|tool_input|tool_response"
)
forbidden_antigravity_fields = re.compile(
    r"lastUserInput|transcriptPath|artifactDirectoryPath"
)

errors = []
scanned = 0


def report(path: str, message: str, line=None) -> None:
    location = f"{path}:{line}" if line is not None else path
    errors.append(f"{location}: {message}")


for raw_path in file_list:
    if not raw_path:
        continue
    path = os.fsdecode(raw_path)
    if path.startswith("./"):
        path = path[2:]
    if not path or path.startswith("../") or os.path.isabs(path):
        report(path or "<empty>", "unsafe file-list entry")
        continue

    full_path = repo_root / path
    if full_path.is_symlink():
        report(path, "symbolic links are not allowed in the public source tree")
        continue
    if not full_path.is_file():
        report(path, "listed path is not a regular file")
        continue

    lowered_path = path.lower()
    parts = {part.lower() for part in Path(path).parts}
    basename = Path(path).name.lower()
    suffix = Path(path).suffix.lower()

    if parts & forbidden_directories:
        report(path, "generated or private-state directory is not publishable")
    if basename in forbidden_basenames or basename.startswith(".env."):
        report(path, "environment or machine-state file is not publishable")
    if ".db-" in basename:
        report(path, "database sidecar file is not publishable")
    if suffix in forbidden_suffixes or any(
        marker.lower() in lowered_path for marker in forbidden_multi_suffixes
    ):
        report(path, "binary, archive, database, log, or media artifact is not publishable")

    size = full_path.stat().st_size
    if size > 1_000_000:
        report(path, f"file is unexpectedly large ({size} bytes)")

    data = full_path.read_bytes()
    if b"\0" in data:
        report(path, "binary content is not allowed")
        continue
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        report(path, "file is not valid UTF-8 text")
        continue

    scanned += 1
    checks_trailing_whitespace = (
        suffix in {".json", ".sh", ".swift"}
        or basename in {".gitignore", "package.swift"}
    )
    if checks_trailing_whitespace:
        for line_number, line in enumerate(text.splitlines(), 1):
            if line.rstrip(" \t") != line:
                report(path, "trailing whitespace", line_number)

    for match in private_user_path.finditer(text):
        if match.group(1).lower() not in allowed_fixture_users:
            line_number = text.count("\n", 0, match.start()) + 1
            report(path, "machine-specific /Users path", line_number)

    for label, pattern in secret_patterns:
        for match in pattern.finditer(text):
            line_number = text.count("\n", 0, match.start()) + 1
            report(path, f"possible {label}", line_number)

    is_production_path = (
        path.startswith("Sources/")
        or path
        in {
            "scripts/v0-personal/manage.sh",
            "scripts/v0-personal/run-personal-notifier.sh",
            "scripts/v0-personal/upgrade-here.sh",
            "scripts/v0-antigravity/manage.sh",
            "scripts/v0-antigravity/run-antigravity-notifier.sh",
        }
    )
    if is_production_path:
        for match in forbidden_codex_fields.finditer(text):
            line_number = text.count("\n", 0, match.start()) + 1
            report(path, "production path names a forbidden Codex content field", line_number)
        for match in forbidden_antigravity_fields.finditer(text):
            line_number = text.count("\n", 0, match.start()) + 1
            report(path, "production path names a forbidden Antigravity content field", line_number)

if scanned == 0:
    errors.append("No intended public files were found.")

if errors:
    for error in errors:
        print(error, file=sys.stderr)
    raise SystemExit(
        f"Public-tree safety scan failed with {len(errors)} finding(s)."
    )

print(f"Public-tree safety scan passed for {scanned} intended file(s).")
PY
