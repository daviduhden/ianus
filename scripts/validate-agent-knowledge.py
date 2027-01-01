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
"""Check the IANUS maintenance guides in a worktree or committed range."""

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

GUIDES = {
    "AGENTS.md": ("Working on IANUS", "Maintaining agent knowledge"),
    "SKILLS.md": (
        "Maintenance playbook",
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
    guides = {name: read(end, name) for name in GUIDES}
    for name, headings in GUIDES.items():
        document = guides[name]
        visible = re.sub(r"<!--.*?-->", "", document, flags=re.DOTALL)
        titles = {
            line.lstrip("#").strip()
            for line in visible.splitlines()
            if re.match(r"^#{1,6} ", line)
        }
        for heading in headings:
            if heading not in titles:
                errors.append(f"{name}: missing heading '{heading}'")
        other = "SKILLS.md" if name == "AGENTS.md" else "AGENTS.md"
        if f"]({other})" not in visible:
            errors.append(f"{name}: link to {other}")

    # The catalog is authoritative even when the diff only changes code.
    # An unchanged guide can still cover the change under review.
    prefix = ".agents/skills/"
    listing = (
        git(*args, "ls-tree", "-r", "--name-only", "-z", end, "--", prefix)
        if end
        else git(*args, "ls-files", "-co", "--exclude-standard", "-z", "--", prefix)
    )
    candidates = {p.decode() for p in listing.split(b"\0") if p.endswith(b"/SKILL.md")}
    actual = {p for p in candidates if end or (root / p).exists()}
    index = re.sub(r"<!--.*?-->", "", guides["SKILLS.md"], flags=re.DOTALL)
    entries = re.findall(r"\]\((\.agents/skills/[a-z0-9-]+/SKILL\.md)\)", index)
    registered = set(entries)
    if not registered or len(entries) != len(registered):
        errors.append("SKILLS.md: expected a nonempty index with one link per skill")
    for path in sorted(registered - actual):
        errors.append(f"SKILLS.md: missing skill {path}")
    for path in sorted(actual - registered):
        errors.append(f"SKILLS.md: register {path}")
    for path in sorted(actual & registered):
        name = Path(path).parent.name
        document = read(end, path)
        front, sep, body = document.partition("\n---\n")
        if (
            not sep
            or not front.startswith("---\n")
            or f"name: {name}" not in front.splitlines()
        ):
            errors.append(f"{path}: expected front matter with name {name}")
        if not re.search(r"^description: \S", front, re.MULTILINE):
            errors.append(f"{path}: missing description")
        if not re.search(r"^# \S", body, re.MULTILINE):
            errors.append(f"{path}: missing skill title")
    # Retiring a skill requires removing its old references in both guides.
    for path in sorted(paths - actual):
        if path.startswith(prefix) and path.endswith("/SKILL.md"):
            for name, guide in guides.items():
                if path in guide:
                    errors.append(f"{name}: stale reference to {path}")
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
