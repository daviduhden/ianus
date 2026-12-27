# GitHub security for Ianus maintainers

## Handle a private report

1. Follow the [security policy](../../SECURITY.md#report-a-vulnerability).
   Under **Security and quality → Advisories**, inspect the private report.
   Ask for missing information privately. Accept a valid report into a
   draft advisory or use **New draft security advisory** for an internal
   finding. Explain duplicate or out-of-scope decisions privately.
2. Record the impact, prerequisites, affected operation, Ianus commits,
   backend flags, upstream pair and relevant patch hashes. Trace the first
   affected revision and verify the last affected and first fixed revisions.
   Use actual release ranges when available. Describe unreleased commits
   in the narrative. Avoid assigning a Hackage identity to unpublished code.
3. Invite only necessary collaborators. Use **Start a temporary private
   fork** in the advisory to prepare a fix. Keep reproductions, test data
   and diagnostics private. Follow the [validation plan](../development/testing.md)
   in an isolated environment. Check both backends
   against matching source records. Coordinate with affected upstreams.
4. Agree on disclosure timing, credit, mitigations and upgrade steps.
   Check for an existing CVE, including upstream assignments. With explicit
   authorization, use **Request CVE** in the draft for an eligible issue
   without an identifier. Keep the advisory in draft until ready.
5. Treat merging a fix into public history as disclosure. Coordinate the
   merge, availability of the correction, [changelog](../../CHANGELOG.md)
   and any release notes. Check the GHSA, CVE if assigned, version ranges,
   fix revision, recovery impact and links against each other. Remove
   sensitive details. Only with explicit approval, use **Publish advisory**
   and verify the [published entry](https://github.com/daviduhden/ianus/security/advisories).

## Review dependency changes

GitHub reads [Dependabot configuration](../../.github/dependabot.yml) from
the default branch. Version updates check Actions weekly, with two open
version PRs at most. Allow seven days for newly published versions to age
before proposing routine updates. Minor and patch updates can share a PR. Review major
updates separately. Keep the default imperative commit messages and avoid
requiring custom labels. Alerts identify known vulnerable graph entries.
Security updates can propose fixes for eligible alerts independently of
the version schedule and limit.

For each workflow PR, inspect added, changed and removed actions in
**Files changed → Dependency review** and review the YAML diff directly.
The [PR check](../../.github/workflows/dependency-review.yml) reads graph
changes without checking out the contributor's tree. It fails on reported
vulnerabilities at any severity across runtime, development and unknown
scopes. Review transitive changes where reported and inspect licenses and
redistribution terms manually. No license allowlist is defined. Keep this
path-filtered check optional. A skipped or empty comparison gives no
assurance about the proposed dependencies.

To inspect an already merged range, dispatch the same workflow with a
full base commit. The selected revision supplies the head. For example,
after setting BASE to the commit before the changes, run the following.

```sh
gh workflow run dependency-review.yml --ref main -f base="${BASE:?}"
```

Open the run summary and compare the results with the actual diff.
Manual runs have separate concurrency groups from pull requests.

GitHub [does not generate alerts for SHA-pinned actions](https://docs.github.com/en/code-security/reference/supply-chain-security/dependency-graph-supported-package-ecosystems).
Review urgent fixes immediately, independent of the routine cooldown.
Retain full SHAs. Compare each pin and version comment with the publisher's
release commit, inspect the intervening changes, bundled code and runtime
requirements, and check the publisher's advisories. Verify the weekly update
job under **Insights → Dependency graph → Dependabot** and inspect the first
workflow PR's check and job summary after merge of this configuration.

The GitHub SPDX export covers detected workflow dependencies. Cabal plans,
local forks, native libraries and patches require the [private CycloneDX
inventory and offline advisory review](../development/build-record.md) for each build.
Compare both plans against their source locks. A single graph submission
would conflate backend selections and expose build metadata. Keep raw plans
private. Revisit artifact attestations and narrowly scoped OIDC permissions
if a trusted release job starts distributing binaries. Bind provenance to
the distributed digest and verify it before installation.

## Check repository settings

Use **Settings → Advanced Security** to verify or enable private vulnerability
reporting, the dependency graph, Dependabot alerts and security updates,
secret scanning and push protection. Under **CodeQL analysis**, use
**Set up → Default** if unconfigured. Select Python and GitHub Actions,
the default suite and standard runners. Verify both languages under
**Security and quality → Code scanning** after changes. Keep advanced
CodeQL workflows out while default setup is active. Haskell, POSIX shell
and ksh need separate review. Preserve both backend builds with warnings
as errors, ShellCheck for POSIX scripts and native OpenBSD validation.

Keep deployment TOML, relay passwords, keys, QR exports, backup manifests
and dumps outside the checkout and CI. Ignore rules only help with
untracked paths. Review staged names and contents locally. Never rely on
provider patterns to recognize SimpleX capabilities. If exposed, revoke
tokens or links at the issuer and replace credentials through the operator.
Preserve database access for a controlled migration and test recovery
before retiring encryption keys. Report the location privately without
copying values. Generic scanning can help with DSNs and private keys where
available. Review false positives before enabling additional push blocks.

Under **Settings → Actions → General**, select read-only workflow permissions,
leave PR creation and approval disabled, require full commit SHAs and
consider requiring approval for all outside contributors. Inspect workflow
changes before approval. Review any action allowlist against GitHub-managed
CodeQL and Dependabot jobs. Recheck those jobs after policy changes.

Under **Settings → Rules → Rulesets → New ruleset → New branch ruleset**,
target the default branch, select **Restrict deletions** and **Block force
pushes**, set enforcement to **Active** and create the rule. Verify effective
rules on `main`. For one maintainer, avoid requiring another review or
manual checks on every push. Verify signing and recovery for every merge
path before requiring signed commits. Once release tag naming is defined,
use a tag ruleset for that pattern to restrict updates and deletions.
Review protected environments before adding publishing credentials.

### GitHub CLI

Read-only checks for the canonical repository follow. A successful
vulnerability alerts check returns HTTP 204.

```sh
repo=daviduhden/ianus
gh api "repos/$repo" --jq .security_and_analysis
gh api -i "repos/$repo/vulnerability-alerts"
for setting in private-vulnerability-reporting automated-security-fixes \
    code-scanning/default-setup actions/permissions actions/permissions/workflow \
    actions/permissions/fork-pr-contributor-approval rules/branches/main rulesets
do
    gh api "repos/$repo/$setting"
done
```

The following commands **change repository settings**. Use only after
explicit approval and a fresh review of current permissions. The first
command assumes Actions is already enabled. Preserve existing restrictions.

```sh
repo=daviduhden/ianus
gh api --method PUT "repos/$repo/actions/permissions" \
    -F enabled=true -F sha_pinning_required=true
gh api --method PUT "repos/$repo/actions/permissions/fork-pr-contributor-approval" \
    -f approval_policy=all_external_contributors
```
