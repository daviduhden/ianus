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

# Security policy

## Report a vulnerability

[Report a vulnerability privately](https://github.com/daviduhden/ianus/security/advisories/new)
through GitHub Private Vulnerability Reporting. From the repository, open
**Security and quality → Advisories → Report a vulnerability**. If the form is unavailable,
ask the maintainer for a private channel without describing the issue.
Keep details and fixes out of public issues, discussions, pull requests,
CI logs and artifacts until disclosure is coordinated. Report incidents
specific to an installation privately to its operator as well.

Include the IANUS commit, platform, storage backend, affected operation,
required privileges, expected behavior, observed impact and minimal steps
using disposable state and private relays. Include the Chat and MQ commit
IDs if known. Omit real identities, addresses, messages, invitation links,
QR codes, credentials, database files, connection strings and raw logs.
Share any proposed mitigation and disclosure constraints privately.

## Scope and coordination

[0.1.0.0 is unreleased](CHANGELOG.md). No supported release series has
been announced. Identify the exact revision even for reports against
`main`. Relevant areas include the controller integration, local patches,
authorization, storage, recovery, packaging and build workflows.

For triage, maintainers should confirm impact privately, identify affected
revisions and deployments, evaluate workarounds and verify a fix on the
affected backends. Coordinate timing and attribution with the reporter.
For upstream defects, use the dependency maintainer's private process
and coordinate any IANUS mitigation before disclosure. Include the exact
upstream revisions and account for local patches.

See [published advisories](https://github.com/daviduhden/ianus/security/advisories)
and the [maintainer procedure](docs/security/github-security.md).

## Deployment limitations

A host administrator or a process running as the service account can read
private state and operate the bot. Group replies can be copied. Expiration
does not recall messages or remove backups. The SimpleX proxy does not
cover PostgreSQL traffic, and a peer can choose its own relay.

Review the [security model](docs/security/security-model.md) for identity,
storage, control access and abuse risks. The [network policy](docs/security/network-policy.md)
covers Tor, outbound downloads and isolation checks. Verify those controls
on the deployed host and test [recovery](docs/administration/recovery.md)
before using a production identity.
