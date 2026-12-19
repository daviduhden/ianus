# GitHub security for Ianus maintainers

## Handle a private report

1. Follow the [security policy](../SECURITY.md#report-a-vulnerability).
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
   and diagnostics private. Follow the [validation plan](validation.md)
   after authorization in an isolated environment. Check both backends
   against matching source records. Coordinate with affected upstreams.
4. Agree on disclosure timing, credit, mitigations and upgrade steps.
   Check for an existing CVE, including upstream assignments. With explicit
   authorization, use **Request CVE** in the draft for an eligible issue
   without an identifier. Keep the advisory in draft until ready.
5. Treat merging a fix into public history as disclosure. Coordinate the
   merge, availability of the correction, [changelog](../CHANGELOG.md)
   and any release notes. Check the GHSA, CVE if assigned, version ranges,
   fix revision, recovery impact and links against each other. Remove
   sensitive details. Only with explicit approval, use **Publish advisory**
   and verify the [published entry](https://github.com/daviduhden/ianus/security/advisories).
