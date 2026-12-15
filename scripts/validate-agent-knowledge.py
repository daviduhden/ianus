#!/usr/bin/env python3
# Copyright (c) 2026, David Uhden Collado <david@uhden.dev>
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License
# as published by the Free Software Foundation, version 3.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
# See the GNU Affero General Public License for more details.
#
# You should have received a copy of the
# GNU Affero General Public License along with this program.
# If not, see <https://www.gnu.org/licenses/>.
"""Check the Ianus maintenance guides in a worktree or committed range."""

import argparse
import json
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path

GUIDES = {
    "AGENTS.md": ("Working on Ianus", "Maintaining agent knowledge"),
    "SKILLS.md": (
        "Maintenance playbook",
        "Controller and schema review",
        "Transport review",
        "Group reconciliation",
        "Reviewing knowledge changes",
    ),
}


def git(*args):
    return subprocess.check_output(["git", *args])


def revision(ref):
    return (
        git("rev-parse", "--verify", "--end-of-options", ref + "^{commit}")
        .decode()
        .strip()
    )


def prose(document):
    # Compare counts of normalized lines so reordering or reindenting them
    # cannot count as new guidance. Relevance still requires human review.
    document = re.sub(r"<!--.*?-->", "", document, flags=re.DOTALL)
    return Counter(
        " ".join(line.split()).casefold()
        for line in document.splitlines()
        if line.strip() and not line.lstrip().startswith("#")
    )


def check(base, head):
    root = Path(git("rev-parse", "--show-toplevel").decode().rstrip("\n"))
    args = ["-C", str(root)]
    # A range compares committed objects on both sides, even in a dirty
    # checkout. Worktree mode includes unstaged and untracked paths as well.
    end = revision(head) if head else None
    start = (
        git("merge-base", revision(base), end).decode().strip()
        if end
        else revision("HEAD")
    )
    changes = git(
        *args,
        "diff",
        "--no-renames",
        "--name-only",
        "-z",
        start,
        *([end] if end else []),
        "--",
    )
    if not end:
        changes += git(*args, "ls-files", "--others", "--exclude-standard", "-z")
    paths = {p.decode() for p in changes.split(b"\0") if p}

    def read(ref, name):
        if ref:
            if not git(*args, "ls-tree", ref, "--", name).startswith(b"100"):
                return ""
            return git(*args, "show", f"{ref}:{name}").decode()
        path = root / name
        return (
            path.read_text(encoding="utf-8")
            if path.is_file() and not path.is_symlink()
            else ""
        )

    errors = []
    updated = False
    for name, headings in GUIDES.items():
        document = read(end, name)
        visible = re.sub(r"<!--.*?-->", "", document, flags=re.DOTALL)
        titles = {
            line.lstrip("#").strip()
            for line in visible.splitlines()
            if re.match(r"^#{1,6} ", line)
        }
        for heading in headings:
            if heading not in titles:
                errors.append(f"{name}: missing heading '{heading}'")
        if name in paths:
            additions = prose(document) - prose(read(start, name))
            if any(sum(c.isalnum() for c in line) >= 24 for line in additions):
                updated = True
    if paths and not updated:
        errors.append(
            "Include a substantive guidance update in AGENTS.md or SKILLS.md."
        )
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scope", choices=("worktree", "range"), default="worktree")
    parser.add_argument("--base")
    parser.add_argument("--head")
    parser.add_argument("--format", choices=("text", "json"), default="text")
    args = parser.parse_args()
    if args.scope == "range" and not (args.base and args.head):
        parser.error("range requires --base and --head")
    if args.scope == "worktree" and (args.base or args.head):
        parser.error("--base and --head require range")
    try:
        errors = check(args.base, args.head)
        status = int(bool(errors))
    except (OSError, UnicodeError, subprocess.CalledProcessError) as exc:
        errors, status = [str(exc)], 2
    if args.format == "json":
        print(json.dumps({"exit_code": status, "errors": errors}))
    else:
        print("\n".join(errors) if errors else "Agent knowledge checks passed.")
    return status


if __name__ == "__main__":
    sys.exit(main())
