# Contributing to Ianus

Contributions to the software, documentation and tests are welcome.
You may use development tools without disclosing
their use. You are responsible for testing and verifying your submission.
Follow the [code of conduct](CODE_OF_CONDUCT.md).

## Security reports

Use [GitHub private reporting](https://github.com/daviduhden/ianus/security/advisories/new)
for suspected vulnerabilities, including proposed fixes. Follow the
[security policy](SECURITY.md#report-a-vulnerability). Use public issues for
ordinary bugs with sanitized examples.

## Plan the change

See the [architecture decisions](docs/development/architecture.md)
for the boundaries between the controller, operator socket and public commands.
Describe the existing behavior, the intended result and any compatibility
or recovery implications. Keep unrelated changes separate.

Write documentation, code comments and commit messages in US English.
Keep translations in the chat catalog. Update the [appropriate guide](docs/README.md)
with behavior changes. Check local links and examples from the checkout
with `python3 scripts/validate-docs.py` (Python 3.11 or later).
The checker covers relative links, heading anchors, navigation and selected
command forms and TOML defaults. Review examples and permissions by hand.
Run Fourmolu on Haskell, Ruff on Python, shfmt and ShellCheck on shell
scripts, and yamllint and zizmor on workflows as applicable.

## Choose regression coverage

| Change | Review and verification |
|---|---|
| Configuration or credentials | Compare both TOML examples, CLI validation, daemon startup checks and the installed service profile. Include refused inputs and permission failures. |
| Socket or CLI | Check UTF-8 byte lengths, wrong versions, truncated requests, stale IDs, lost acknowledgments and text and JSON output. Update the manual. |
| Contact, group or public command | Exercise admission limits, delayed or invalidated messages, the selected chat, loss of role and an uncertain send after reservation. Review the integration fixture and read-only SQL against the prepared schemas. |
| Persistence | Check both stores together, registry and markers, interrupted operations and stopped-service restore. Document any migration, permission or backup change. |
| Transport or dependencies | Review both selected master commits, native gitlinks and patches. Test issuance and peer-selected relays independently. Recheck network behavior under proxy loss. |
| Packaging | Run the staged install test and review the service, AppArmor, nftables and OpenBSD paths on their targets. |

Use the [build instructions](INSTALL.md) and [manual validation matrix](docs/development/testing.md)
for backend and platform checks. Retain the source record with the solver plan.
Both hosted builds accept manual dispatch for the recorded revisions.
The [daily updater](docs/development/dependencies.md#daily-updates) tests new candidates
with the same workflows.
A hosted integration build still requires a separate private-relay run.

## Prepare review evidence

Summarize affected components, risks, rollback limits, exact platforms,
checks performed and outstanding failures. Keep all test identities disposable
and all relays private. Public example URIs are invalid fixtures. Exclude
credentials, messages, live databases, invitation URIs and raw upstream
diagnostics from review material. Report suspected security problems
privately as described in [SECURITY.md](SECURITY.md).
