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
"""Lint IANUS Markdown and compare its reference tables with local sources.

Python 3.11+. This checks the repository's Markdown conventions (ATX headings,
fenced examples, pipe tables and inline links), without rendering Markdown,
executing examples, calling the network or loading deployment credentials.
"""

import os
import re
import subprocess
import sys
import tomllib
from pathlib import Path
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[1]
GUIDES = {"AGENTS.md", "SKILLS.md"}
CHAT = "docs/user-guide/chat-commands.md"
CLI = "docs/reference/cli.md"
CONFIG = "docs/administration/configuration.md"
INLINE = re.compile(r"`([^`\n]+)`")
LINK = re.compile(r"\[([^\]]*)\]\((<[^>]+>|[^)\s]+)(?:\s+\"[^\"]*\")?\)")
REPO_PATH = re.compile(
    r"(?:docs|src|app|scripts|man|test|config|contrib|patches|\.github)/[\w./-]+"
)
# Match guide names or instructions addressed to coding tools, never
# "agent", "controller" or "prompt" in SimpleX protocol descriptions.
AGENT_INSTRUCTION = re.compile(
    r"\b(?:AGENTS|SKILLS?)\.md\b|(?:^|/)\.codex/|"
    r"\b(?:coding agents?|subagents?|codex)\s+(?:must|shall|should)\b",
    re.IGNORECASE,
)


def internal(path):
    return path in GUIDES or path.startswith(".agents/")


def read(path):
    source = ROOT / path
    if source.resolve() != source:
        raise ValueError(f"{path}: refusing to follow a symbolic link")
    return source.read_text(encoding="utf-8")


def inventory():
    data = subprocess.check_output(
        ["git", "ls-files", "-co", "--exclude-standard", "-z"], cwd=ROOT
    )
    paths = set()
    for entry in data.split(b"\0"):
        if not entry:
            continue
        name = os.fsdecode(entry)
        path = ROOT / name
        if path.is_file() and path.resolve() == path:
            paths.add(name)
    return paths


def markdown(path, text, errors):
    """Mask examples and comments while preserving diagnostics' line numbers."""
    text = re.sub(
        r"<!--.*?-->", lambda m: "\n" * m[0].count("\n"), text, flags=re.DOTALL
    )
    prose, anchors = [], set()
    fence = None
    width = rows = titles = 0
    for n, line in enumerate(text.splitlines(), 1):
        where = f"{path}:{n}"
        if line != line.rstrip():
            errors.append(f"{where}: trailing whitespace")
        prose.append("")
        if fence:
            if line.strip().startswith(fence) and set(line.strip()) == {fence[0]}:
                fence = None
            continue
        if match := re.match(r" {0,3}(`{3,}|~{3,})", line):
            fence = match[1]
            continue
        if line.startswith("    "):
            continue
        prose[-1] = line
        if not internal(path) and AGENT_INSTRUCTION.search(line):
            errors.append(
                f"{where}: keep coding instructions in the maintenance guides"
            )
        if heading := re.match(r"^(#{1,6})\s+(.+)", line):
            titles += heading[1] == "#"
            title = LINK.sub(r"\1", heading[2]).strip()
            base = re.sub(r"[^\w -]", "", title.lower()).replace(" ", "-")
            slug, suffix = base, 0
            while slug in anchors:
                suffix += 1
                slug = f"{base}-{suffix}"
            anchors.add(slug)
        elif re.match(r"^#+\w", line):
            errors.append(f"{where}: missing space after heading marker")
        if line.startswith("|"):
            cells = re.split(r"(?<!\\)\|", line)[1:-1]
            if not rows:
                width = len(cells)
            if not line.endswith("|") or len(cells) != width:
                errors.append(f"{where}: inconsistent table width")
            if rows == 1 and not all(re.fullmatch(r":?-+:?", c.strip()) for c in cells):
                errors.append(f"{where}: invalid table separator")
            rows += 1
        else:
            rows = 0
    if fence:
        errors.append(f"{path}: unclosed code fence")
    if titles != 1:
        errors.append(f"{path}: expected one top-level heading")
    return "\n".join(prose), anchors


def present(path, files):
    return path in files or any(f.startswith(path.rstrip("/") + "/") for f in files)


def references(path, prose, files, documents, errors):
    links = set()
    for raw in INLINE.findall(prose):
        if REPO_PATH.fullmatch(raw) and not present(raw, files):
            errors.append(f"{path}: missing repository path {raw}")
    body = INLINE.sub("code", prose)
    if "](" in LINK.sub("", body):
        errors.append(f"{path}: review malformed inline link")
    targets = [m[2].strip("<>") for m in LINK.finditer(body)]
    targets.extend(re.findall(r"^\[[^\]]+\]:\s+(\S+)", body, flags=re.MULTILINE))
    for target in targets:
        url = urlsplit(target)
        if url.scheme or url.netloc:
            continue
        dest = (
            os.path.normpath(os.path.join(os.path.dirname(path), unquote(url.path)))
            if url.path
            else path
        )
        if not present(dest, files):
            errors.append(f"{path}: missing link target {target}")
        elif dest in documents:
            if not internal(path) and internal(dest):
                errors.append(f"{path}: internal maintenance link {target}")
            links.add(dest)
            if url.fragment and unquote(url.fragment) not in documents[dest][1]:
                errors.append(f"{path}: missing heading {target}")
    return links


def commands(documents, errors):
    # Compare literal dispatcher names, without treating Haskell as executable
    # or duplicating argument parsers and authorization rules here.
    cli = read("src/Ianus/CLI.hs")
    chat = read("src/Ianus/Public/Command.hs")
    verbs = set(re.findall(r'"!([a-z]+)\b', chat))
    verbs.update(re.findall(r'"([a-z]+)" -> "[a-z]+"', chat))
    # New remote privileges require a deliberate operator reference update.
    catalog = read("src/Ianus/Public/Catalog.hs")
    permissions = set(
        re.findall(r'^\s+\w+ -> "([a-z]+\.[a-z]+)"$', catalog, re.MULTILINE)
    )
    rows = set(
        re.findall(
            r"^\| `([a-z]+\.[a-z]+)` \|",
            documents[CONFIG][0].partition("## Operator commands")[2],
            re.MULTILINE,
        )
    )
    if not permissions or rows != permissions:
        errors.append(
            f"{CONFIG}: review operator permissions {sorted(permissions ^ rows)}"
        )

    for path in (CHAT, CLI, "README.md"):
        count = 0
        for n, line in enumerate(documents[path][0].splitlines(), 1):
            if not line.startswith("| `"):
                continue
            for sample in INLINE.findall(line.split("|")[1]):
                if sample.startswith(("--", "@")):
                    continue
                count += 1
                words = sample.split()
                if not words:
                    valid = False
                elif path != CLI:
                    name = words[0][1:]
                    valid = sample[0] in "/!" and name in verbs
                    if len(words) > 1 and name in {
                        "channel",
                        "group",
                        "invite",
                        "invitation",
                        "admin",
                    }:
                        valid = valid and (
                            f'"!{name} {words[1]}' in chat
                            or f'"{name}", ["{words[1]}"]' in chat
                        )
                else:
                    name = words[0]
                    valid = f'["{name}"' in cli or f'("{name}" :' in cli
                    if len(words) > 1 and words[1][0].islower():
                        sub = words[1]
                        valid = valid and (
                            f'"{name}", "{sub}"' in cli
                            or f'"{name}" : "{sub}"' in cli
                            or (name == "profile" and f'("{sub}",' in cli)
                        )
                if not valid:
                    errors.append(
                        f"{path}:{n}: review command {sample!r} against its dispatcher"
                    )

        if not count:
            errors.append(f"{path}: missing command table")


def configuration(errors):
    template = tomllib.loads(read("config/ianus.toml"))
    guide = read(CONFIG)
    # Profile fields have a dedicated reference.
    sections = {
        "profile": "docs/administration/profile.md",
    }

    def compare(table, settings):
        path = sections.get(table, CONFIG)
        text = read(path) if path != CONFIG else guide
        for key, value in settings.items():
            qualified = f"{table}.{key}"
            if isinstance(value, dict):
                compare(qualified, value)
                continue
            label = (
                qualified
                if table in {"network", "proxy", "contact", "group", "servers"}
                else key
            )
            if not re.search(rf"\b{re.escape(label)}\b", text):
                errors.append(f"{path}: missing template setting {qualified}")
            elif isinstance(value, (bool, int)):
                # Compare unambiguous single-setting rows only. Multi-key
                # descriptions and examples with overrides need human review.
                row = re.search(
                    rf"^\| `(?:{re.escape(table)}\.)?{key}` \| `?(true|false|[0-9,]+)`? \|",
                    text,
                    re.MULTILINE,
                )
                if row and row[1].replace(",", "") != str(value).lower():
                    errors.append(f"{path}: check template value for {qualified}")

    for table, settings in template.items():
        compare(table, settings)
    for block in re.findall(r"^```toml\n(.*?)^```", guide, re.MULTILINE | re.DOTALL):
        for name, defaults in tomllib.loads(block).items():
            if name == "group" and "commands" in defaults:
                switches = defaults["commands"].copy()
                switches.pop("overrides", None)
                if switches and switches != template["group"]["commands"]:
                    errors.append(
                        f"{CONFIG}: group command defaults differ from the template"
                    )
            if name == "personality" and defaults != template[name]:
                errors.append(
                    f"{CONFIG}: personality defaults differ from the template"
                )


def main():
    files = inventory()
    errors = []
    docs = {p: markdown(p, read(p), errors) for p in sorted(files) if p.endswith(".md")}
    graph = {
        p: references(p, text, files, docs, errors) for p, (text, _) in docs.items()
    }
    # An internal maintenance link cannot make a human guide discoverable.
    for root in ("README.md", "AGENTS.md"):
        todo, seen = [root], set()
        if root not in graph:
            errors.append(f"{root}: missing entry point")
        while todo:
            path = todo.pop()
            if path not in seen and internal(path) == internal(root):
                seen.add(path)
                todo.extend(graph.get(path, set()))
        for path in sorted(docs.keys() - seen):
            if internal(path) == internal(root):
                errors.append(f"{path}: unreachable from {root}")
    missing = {CHAT, CLI, CONFIG, "README.md"} - docs.keys()
    if missing:
        errors.append("Missing reference pages: " + ", ".join(sorted(missing)))
    else:
        commands(docs, errors)
        configuration(errors)
    for error in errors:
        print(error, file=sys.stderr)
    print(f"Checked {len(docs)} Markdown documents, {len(errors)} findings.")
    return int(bool(errors))


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as exc:
        sys.exit(f"Documentation input error: {exc}")
