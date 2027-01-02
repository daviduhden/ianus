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
"""Generate a local CycloneDX build inventory or review it against offline OSV data."""

import argparse
import fcntl
import hashlib
import json
import os
import re
import stat
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CURRENT = ROOT / "vendor/current"
SIMPLEX = {"simplex-chat", "simplexmq"}
SNAPSHOT_ARCHIVES = {
    "aeson",
    "direct-sqlcipher",
    "postgresql-simple",
    "text-iso8601",
    "yaml",
}
NATIVE = {"blst", "libbbs", "libntruprime", "libsecp256k1"}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(path):
    result = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(chunk)
    return result.hexdigest()


def properties(values):
    return [
        {"name": "ianus:" + key, "value": str(value)}
        for key, value in sorted(values.items())
    ]


def tree_digest(root):
    """Cover paths, file types, executable bits, link targets and file contents."""
    result = hashlib.sha256()

    def visit(directory):
        for path in sorted(directory.iterdir(), key=lambda p: os.fsencode(p.name)):
            if path == root / "sources.lock":
                continue
            name = path.relative_to(root)
            require(
                not path.name.endswith((".rej", ".orig")), f"Patch residue at {name}"
            )
            mode = path.lstat().st_mode
            if stat.S_ISLNK(mode):
                value = b"link " + os.fsencode(os.readlink(path))
            elif stat.S_ISREG(mode):
                kind = b"exec " if mode & 0o111 else b"file "
                value = kind + digest(path).encode()
            else:
                require(stat.S_ISDIR(mode), f"Unexpected file type at {name}")
                value = b"dir"
            result.update(os.fsencode(name) + b"\0" + value + b"\0")
            if stat.S_ISDIR(mode):
                visit(path)

    visit(root)
    return result.hexdigest()


def read_lock(current=CURRENT):
    if current == CURRENT:
        require(current.is_symlink(), "Missing snapshot symlink")
        require(
            os.readlink(current) == current.resolve().name,
            "Unexpected snapshot redirect",
        )
    require(current.resolve().parent == ROOT / "vendor", "Unexpected snapshot location")
    require(not (current / "sources.lock").is_symlink(), "Unexpected source lock link")
    records = {}
    require(
        current.resolve().name == "snapshot-" + digest(current / "sources.lock"),
        "Source record differs from snapshot name",
    )
    manifest = (current / "sources.lock").read_bytes()
    pins = (ROOT / "simplex.lock").read_bytes()
    require(manifest.startswith(pins), "Source manifest must start with simplex.lock")
    for line in manifest.decode("ascii").splitlines():
        sha, name = line.split()
        require(
            re.fullmatch(r"[a-f0-9]{40}(?:[a-f0-9]{24})?", sha), "Invalid source digest"
        )
        require(name not in records, "Duplicate source name")
        records[name] = sha
    require(
        pins
        == "".join(
            f"{records[name]} {name}\n" for name in ("simplex-chat", "simplexmq")
        ).encode(),
        "Prepared SimpleX revisions differ from simplex.lock",
    )
    for name in SIMPLEX | NATIVE | {"sqlcipher-simple"}:
        require(len(records[name]) == 40, "Expected a git commit for " + name)
    for name in SNAPSHOT_ARCHIVES:
        require(len(records[name]) == 64, "Expected an archive digest for " + name)
    inputs = {
        "simplex.lock",
        "ianus.cabal",
        "cabal.project",
        "cabal.project.postgres",
        "scripts/prepare-sources.sh",
        "scripts/build-record.py",
    }
    inputs.update(str(p.relative_to(ROOT)) for p in (ROOT / "patches").glob("*.patch"))
    expected = (
        inputs | SIMPLEX | NATIVE | SNAPSHOT_ARCHIVES | {"sqlcipher-simple", "tree"}
    )
    require(records.keys() == expected, "Source or patch set differs from preparation")
    # sha256sum emits two spaces for local files. Git, archive and tree
    # records use one. Reject alternate encodings and incomplete last rows.
    canonical = "".join(
        sha + ("  " if name in inputs else " ") + name + "\n"
        for name, sha in records.items()
    )
    require(manifest == canonical.encode(), "Noncanonical source manifest")
    for name in sorted(inputs):
        require(not (ROOT / name).is_symlink(), f"Linked preparation input: {name}")
        require(
            digest(ROOT / name) == records[name], f"Preparation input changed: {name}"
        )
    project = (current / "upstream.project").read_text(encoding="utf-8")
    require(
        re.search(
            r"^  ghc-options: (?:-optP-D[0-9A-Za-z-]+)(?: -optP-D[0-9A-Za-z-]+)*$",
            project,
            re.MULTILINE,
        ),
        "Invalid upstream.project compatibility flags",
    )
    finished = current / "simplexmq/src/Simplex/Messaging/Transport/Finished.hs"
    require(
        finished.is_file() and not finished.is_symlink(),
        "Missing SimpleXMQ Transport.Finished module",
    )
    require(tree_digest(current) == records["tree"], "Prepared source tree changed")
    return records


def verify_snapshot():
    """Keep the selected directory stable during an offline integrity check."""
    fd = os.open(ROOT / "vendor", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
        records = read_lock()
        for name in ("simplex-chat", "simplexmq", "tree"):
            print(f"Verified {name} at {records[name]}")
        print("Verified sources.lock SHA-256", digest(CURRENT / "sources.lock"))
    finally:
        os.close(fd)


def select_snapshot(link):
    """Validate the published directory under the same lock used by guarded builds."""
    fd = os.open(ROOT / "vendor", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        target = os.readlink(link)
        require(re.fullmatch("snapshot-[0-9a-f]{64}", target), "Invalid selection")
        # A relative link will resolve from vendor only after the rename.
        directory = CURRENT.parent / target
        require(not directory.is_symlink(), "Unexpected snapshot redirect")
        read_lock(directory)
        # Reproducing the same verified snapshot must not age out its plan.
        if CURRENT.is_symlink() and os.readlink(CURRENT) == target:
            return
        os.replace(link, CURRENT)
    finally:
        os.close(fd)


def validate_local(unit):
    name = unit["pkg-name"]
    source = unit["pkg-src"]
    if name == "attoparsec-aeson":
        parent = CURRENT / "aeson"
    else:
        parent = CURRENT
    directory = ROOT if name == "ianus" else parent / name
    require(
        source["type"] == "local"
        and (ROOT / source["path"]).resolve() == directory.resolve(),
        "Unexpected local source for " + name,
    )
    manifest = (directory / (name + ".cabal")).read_text()
    version = re.search(
        r"^version\s*:\s*([0-9.]+)\b", manifest, re.IGNORECASE | re.MULTILINE
    )
    require(
        version and version[1] == unit["pkg-version"], "Unexpected version of " + name
    )
    if name in SIMPLEX:
        require(unit["flags"]["client_library"] is True, "Missing client_library flag")
    if name == "direct-sqlcipher":
        require(
            unit["flags"]["openssl"] and not unit["flags"]["systemlib"],
            "Expected bundled SQLCipher with OpenSSL",
        )


def check_backend(plan, expected=None):
    """Check all components, including the libraries linked into the bot."""
    required = SIMPLEX | {"ianus"}
    selected = {}
    for unit in plan["install-plan"]:
        name = unit["pkg-name"]
        if name not in required:
            continue
        flags = unit["flags"]
        value = flags.get("client_postgres")
        require(isinstance(value, bool), f"{name}: missing client_postgres flag")
        if name in SIMPLEX:
            require(
                flags.get("client_library") is True, f"{name}: expected client_library"
            )
        backend = "postgresql" if value else "sqlite"
        require(
            selected.setdefault(name, backend) == backend, f"{name}: mixed backends"
        )
    missing = required - selected.keys()
    require(not missing, "Missing packages: " + ", ".join(sorted(missing)))
    backend = expected or selected["ianus"]
    for name, actual in selected.items():
        require(actual == backend, f"{name}: expected {backend}, got {actual}")
    # Project packages can appear in the plan even when unused. Inspect
    # actual library dependencies, not just the presence of a driver.
    packages = {u["id"]: u["pkg-name"] for u in plan["install-plan"]}
    driver = "postgresql-simple" if backend == "postgresql" else "sqlcipher-simple"
    libraries = set()
    for unit in plan["install-plan"]:
        name = unit["pkg-name"]
        if name not in required:
            continue
        lib = (
            unit
            if unit.get("component-name") == "lib"
            else unit.get("components", {}).get("lib")
        )
        if lib is None:
            continue
        libraries.add(name)
        deps = {packages[dep] for dep in lib["depends"]}
        require(
            deps & {"postgresql-simple", "sqlcipher-simple"} == {driver},
            f"{name}: expected only {driver} as store driver",
        )
        if backend == "postgresql":
            require(
                "direct-sqlcipher" not in deps,
                f"{name}: unexpected SQLCipher dependency",
            )
    require(libraries == required, "Incomplete library plan")
    return backend


def read_plan(path):
    # Reusing a snapshot can leave its directory older than the plan.
    # Check the symlink timestamp to catch a more recent selection.
    require(
        path.stat().st_mtime_ns >= CURRENT.lstat().st_mtime_ns,
        "Cabal plan predates source selection",
    )
    plan = json.loads(path.read_bytes())
    require(
        plan["compiler-id"] == "ghc-9.14.2" and plan["cabal-version"] == "3.16.1.0",
        "Unexpected toolchain in Cabal plan",
    )
    return plan


def inventory(args):
    plan = read_plan(args.plan)
    require(re.fullmatch("[a-f0-9]{40}", args.revision), "Expected a full IANUS commit")
    lock = read_lock()
    meta = {
        key: plan[key]
        for key in ("compiler-id", "cabal-version", "cabal-lib-version", "arch", "os")
    }
    meta.update(
        {
            "revision": args.revision,
            "environment": args.environment,
            "binary-sha256": digest(args.binary),
            "project-sha256": digest(ROOT / "cabal.project"),
            "sqlcipher-c-sha256": digest(CURRENT / "direct-sqlcipher/cbits/sqlite3.c"),
            "sqlcipher-wrapper-sha256": digest(
                CURRENT / "direct-sqlcipher/cbits/direct-sqlcipher.c"
            ),
        }
    )
    # The Hackage index timestamp and repository pins live in the project
    # files. Record the independently resolved SimpleX commits alongside them.
    meta.update({"source:" + name: sha for name, sha in lock.items()})
    components, edges = {}, []
    local = SIMPLEX | {"ianus", "aeson", "attoparsec-aeson", "text-iso8601", "yaml"}
    local.update(
        u["pkg-name"]
        for u in plan["install-plan"]
        if u["pkg-name"] in {"direct-sqlcipher", "sqlcipher-simple"}
    )
    meta["identity-backend"] = check_backend(plan)
    if meta["identity-backend"] == "postgresql":
        local.add("postgresql-simple")
        meta["postgres-project-sha256"] = digest(ROOT / "cabal.project.postgres")
    else:
        local.update({"direct-sqlcipher", "sqlcipher-simple"})
    seen = set()
    for unit in plan["install-plan"]:
        name, version, ref = unit["pkg-name"], unit["pkg-version"], unit["id"]
        require(ref not in components, "Duplicate unit ID")
        if name in local:
            validate_local(unit)
            seen.add(name)
        details = {"flags": json.dumps(unit.get("flags", {}), sort_keys=True)}
        for key in ("component-name", "pkg-cabal-sha256", "pkg-src-sha256"):
            if key in unit:
                details[key] = unit[key]
        source = unit.get("pkg-src", {})
        details["origin"] = source.get("type", "pre-existing")
        if "source-repo" in source:
            details["git"] = source["source-repo"]["tag"]
        component = {
            "type": "application"
            if unit.get("component-name") == "exe:ianus"
            else "library",
            "name": name,
            "version": version,
            "bom-ref": ref,
            "group": "Cabal",
            "properties": properties(details),
        }
        if details["origin"] == "repo-tar":
            component["purl"] = f"pkg:hackage/{name}@{version}"
        components[ref] = component
        targets = {
            dep
            for item in [unit, *unit.get("components", {}).values()]
            for key in ("depends", "exe-depends")
            for dep in item.get(key, [])
        }
        edges.append({"ref": ref, "dependsOn": sorted(targets)})
    require(seen == local, "Incomplete plan for local dependencies")
    require(
        any(c["type"] == "application" for c in components.values()),
        "Missing IANUS executable",
    )
    require(
        all(dep in components for edge in edges for dep in edge["dependsOn"]),
        "Incomplete Cabal dependency graph",
    )
    # Cabal does not describe the native gitlinks or host package inventory.
    # Include them separately without inferring linkage from their presence.
    for name in NATIVE:
        components["git:" + name] = {
            "type": "library",
            "group": "MQ native",
            "name": name,
            "version": lock[name],
        }
    native = args.native.read_text().splitlines()
    require(native, "Empty native package inventory")
    for line in native:
        name, version = line.split()
        ref = "native:" + name
        require(ref not in components, "Duplicate native component")
        components[ref] = {
            "type": "library",
            "group": "Build environment",
            "name": name,
            "version": version,
        }
    return {
        "bomFormat": "CycloneDX",
        "specVersion": "1.5",
        "version": 1,
        "metadata": {"properties": properties(meta)},
        "components": [components[k] for k in sorted(components)],
        "dependencies": sorted(edges, key=lambda edge: edge["ref"]),
    }


def review(args):
    record = json.loads(args.record.read_bytes())
    packages = {
        (c["name"], c["version"])
        for c in record["components"]
        if c.get("group") == "Cabal"
    }
    require(packages, "No Cabal components to review")
    checked = 0
    findings = set()
    for path in args.advisories.rglob("*.json"):
        advisory = json.loads(path.read_bytes())
        if advisory.get("withdrawn"):
            continue
        for scope in advisory["affected"]:
            package = scope.get("package", {})
            if package.get("ecosystem") != "Hackage":
                continue
            checked += 1
            for name, version in packages:
                if package["name"] != name:
                    continue
                # A fork can contain backports. An OSV export can omit versions.
                # Report even name-only matches for review of ranges and patches.
                match = (
                    "version-listed"
                    if version in scope.get("versions", [])
                    else "check-range"
                )
                findings.add((advisory["id"], name, version, match))
    require(checked, "No active Hackage entries in this OSV snapshot")
    print(
        f"Reviewed {checked} affected-package records against {len(packages)} package versions."
    )
    for finding in sorted(findings):
        print(*finding)
    return int(bool(findings))


def guarded(command):
    require(command, "Supply a build command")
    fd = os.open(ROOT / "vendor", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        lock = CURRENT / "sources.lock"
        before = (CURRENT.resolve(), digest(lock), read_lock())
        result = subprocess.run(command, cwd=ROOT, check=False)
        require(
            before == (CURRENT.resolve(), digest(lock), read_lock()),
            "Source selection changed during build",
        )
        return result.returncode
    finally:
        os.close(fd)


def evidence(args):
    plan = read_plan(args.plan)
    backend = check_backend(plan, args.backend)
    sources = read_lock()
    print(
        "IANUS_EVIDENCE",
        backend,
        plan["compiler-id"],
        plan["cabal-version"],
        sources["simplex-chat"],
        sources["simplexmq"],
        digest(CURRENT / "sources.lock"),
    )


def run_evidence(run):
    require(run.isdecimal() and run.isascii(), "Expected a numeric run ID")

    def gh(*args):
        return subprocess.check_output(["gh", "run", "view", run, *args], text=True)

    metadata = json.loads(gh("--json", "headSha,conclusion,event,workflowName"))
    require(metadata["event"] == "workflow_dispatch", "Expected manual dispatch")
    pattern = (
        r"\bIANUS_EVIDENCE (sqlite|postgresql) (ghc-[0-9.]+) ([0-9.]+) "
        r"([a-f0-9]{40}) ([a-f0-9]{40}) ([a-f0-9]{64})\s*$"
    )
    matches = re.findall(pattern, gh("--log"), re.MULTILINE)
    require(len(matches) == 1, "Expected exactly one build record")
    backend, *inputs = matches[0]
    names = {
        "sqlite": "Build and test IANUS (SQLite3/SQLCipher)",
        "postgresql": "Build and test IANUS (PostgreSQL)",
    }
    require(metadata["workflowName"] == names[backend], "Unexpected workflow")
    print(run, metadata["conclusion"], metadata["headSha"], backend, *inputs)
    return backend, (metadata["headSha"], *inputs), metadata["conclusion"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("verify")
    select = commands.add_parser("select")
    select.add_argument("link", type=Path)
    tree = commands.add_parser("tree")
    tree.add_argument("directory", type=Path)
    guard = commands.add_parser("guarded")
    guard.add_argument("argv", nargs=argparse.REMAINDER)
    compare = commands.add_parser("compare-runs")
    compare.add_argument("runs", nargs=2)
    report = commands.add_parser("evidence")
    report.add_argument("backend", choices=("sqlite", "postgresql"))
    report.add_argument(
        "--plan", type=Path, default=ROOT / "dist-newstyle/cache/plan.json"
    )
    check = commands.add_parser("check-backend")
    check.add_argument("backend", choices=("sqlite", "postgresql"))
    check.add_argument(
        "--plan", type=Path, default=ROOT / "dist-newstyle/cache/plan.json"
    )
    build = commands.add_parser("inventory")
    build.add_argument(
        "--plan", type=Path, default=ROOT / "dist-newstyle/cache/plan.json"
    )
    build.add_argument("--revision", required=True)
    build.add_argument("--environment", required=True)
    build.add_argument("--native", type=Path, required=True)
    build.add_argument("--binary", type=Path, required=True)
    build.add_argument("--compare", type=Path)
    audit = commands.add_parser("review")
    audit.add_argument("record", type=Path)
    audit.add_argument("advisories", type=Path)
    args = parser.parse_args()
    if args.command == "verify":
        verify_snapshot()
        return 0
    if args.command == "select":
        select_snapshot(args.link)
        return 0
    if args.command == "tree":
        print(tree_digest(args.directory), "tree")
        return 0
    if args.command == "guarded":
        return guarded(args.argv)
    if args.command == "evidence":
        evidence(args)
        return 0
    if args.command == "compare-runs":
        left, right = map(run_evidence, args.runs)
        require(left[0] != right[0], "Expected both backends")
        require(left[1] == right[1], "Incomparable revisions, source locks or tools")
        require(left[2] == right[2] == "success", "Unsuccessful run")
        print("Both checks passed with matching inputs.")
        return 0
    if args.command == "check-backend":
        plan = read_plan(args.plan)
        read_lock()
        backend = check_backend(plan, args.backend)
        local_names = SIMPLEX | {
            "ianus",
            "postgresql-simple",
            "sqlcipher-simple",
            "direct-sqlcipher",
            "aeson",
            "attoparsec-aeson",
            "text-iso8601",
            "yaml",
        }
        seen = set()
        for unit in plan["install-plan"]:
            if unit["pkg-name"] in local_names:
                validate_local(unit)
                seen.add(unit["pkg-name"])
        expected = set(SIMPLEX) | {"ianus", "aeson", "attoparsec-aeson", "text-iso8601", "yaml"}
        if backend == "postgresql":
            expected.add("postgresql-simple")
        else:
            expected.update({"direct-sqlcipher", "sqlcipher-simple"})
        require(
            expected <= seen,
            "Missing local packages: " + ", ".join(sorted(expected - seen)),
        )
        print(f"Verified {backend} for ianus, simplex-chat and simplexmq")
        return 0
    if args.command == "review":
        return review(args)
    record = inventory(args)
    changed = args.compare and json.loads(args.compare.read_bytes()) != record
    print(json.dumps(record, sort_keys=True, indent=2))
    if changed:
        print("Build record differs from baseline.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (
        OSError,
        RuntimeError,
        RecursionError,
        subprocess.SubprocessError,
        KeyError,
        ValueError,
        TypeError,
        AttributeError,
    ) as error:
        print(f"Build record input error: {error}", file=sys.stderr)
        sys.exit(2)
