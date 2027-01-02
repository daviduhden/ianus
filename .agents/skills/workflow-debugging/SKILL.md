---
name: workflow-debugging
description: Diagnose GitHub Actions, verify candidate builds and collect release evidence when changing CI, dependencies or packaging.
---

<!--
Copyright (c) 2026, David Uhden Collado <david@uhden.dev>

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU Affero General Public License
as published by the Free Software Foundation, version 3.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
See the GNU Affero General Public License for more details.

You should have received a copy of the
GNU Affero General Public License along with this program.
If not, see <https://www.gnu.org/licenses/>.
-->

# Workflow debugging

Start with `.github/workflows`, `.github/build.sh`, `.github/check.sh`, `scripts/build-record.py`.
Use `gh run list` by workflow and event. Compare `gh run view ID --log-failed` with full logs, jobs, attempts and manifests for the last success and first failure.

## Review procedure and regression risks

Resolve master once per upstream in the daily job. Check that the two
reusable workflows use the same candidate pair and distinct concurrency
groups. Compare both source lock digests before allowing publication.
Keep the writer isolated from checkout, build code and artifacts. Require
the tested main head for the atomic update and validate the GraphQL commit
response. Check that unchanged revisions still run both builds and skip the
commit. Compare upstream manifests, constructors, migrations and gitlinks
when reviewing an automated update. Inspect the preparation diagnostic
artifact and step summary for the failing backend, revisions, patch and
upstream file; preparation prints the selected API generation, rejects
incompatible Chat/MQ pairs and checks that patch-added modules exist. The
failure summary distinguishes the recorded lock from the candidate pair.
Keep standalone dispatch for both builds and the manual knowledge check.
Review workflow
dependency changes with read-only graph access and no PR checkout. Verify each
action SHA against its publisher's release and check advisories manually.
GitHub does not generate Dependabot alerts for SHA references. Check the
[repository security settings](../../../docs/security/github-security.md) before adding any
CodeQL workflow to avoid conflicting with default setup.

## Hosted checks

Use check.yml for SQLite3
with SQLCipher and check-postgres.yml for PostgreSQL. Review the shared
`.github/prepare.sh`, `.github/check.sh` and `.github/build.sh` with both callers.
Check GHCup metadata and its digest against the selected tool releases.
For hosted PostgreSQL tests, verify pgcrypto availability and restrict
IANUS_CI_PG_SOCKET to the fresh cluster in the private job directory.
Verify that every Cabal step uses the selected project and that the binary reports the
expected backend before running unit tests. Check that the solved plan is
captured before `cabal list-bin` and that inventory uses the captured plan,
and that SQLite jobs unset PostgreSQL test socket variables. A prepared
snapshot must include `upstream.project` matching the selected APIs, and
Cabal project parsing warnings must fail the build so compatibility flags
are not silently ignored.

## Compare both builds

When collecting warnings across both backend builds, compare the SimpleX
revisions in their source locks. Group shared diagnostics by file and
location and check backend-specific CPP paths separately. Keep
`--ghc-options=-Werror` in `.github/build.sh`.
Require both backends to pass on the same IANUS commit. Check the two
backend verification lines in each log and the final unit suite result.
The hosted runner compiles the private relay fixture without running it.

Compare the hosted inventory with the final solver plan before unit tests
replace it. Keep the report and OSV matches in the private staging directory.
Check feed revisions separately from source lock equality. Treat advisory
warnings as a request for private range and backport review. When dispatching
dependency review, compare the pre-change commit with the selected head.
Verify that PR runs still use both SHAs from the event.

Treat GHC warnings as errors in both backend builds. Compare diagnostics
by backend, package and source location. Run ShellCheck on the shared
script, yamllint --strict and zizmor on all workflows, and actionlint on
the callers. Keep the tool path and project selection local to the script.

For formatting checks, keep CPP branches at declaration boundaries so
Fourmolu can parse shared Haskell blocks. Check OpenBSD scripts with
`shfmt -ln mksh` and ShellCheck in ksh mode. For reusable jobs on GitHub.com,
`$/.github/workflows/...` keeps the caller's commit. Actionlint 1.7.12
does not recognize that spelling. Check the GitHub workflow syntax and
the individual caller diagnostics before changing a same-commit reference.

## Acceptance

Tie evidence to the exact commit, tools and source pair. Check version, license, changelog, source distribution and recovery notes before an authorized release. Report untested targets explicitly.

Consult the [technical guide](../../../docs/development/dependencies.md) and
[validation policy](../../../AGENTS.md#execution-and-publication).
