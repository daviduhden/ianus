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

# Public profile

The default SimpleX display name is `IANUS`. To customize it, set
`profile.display_name` in the TOML configuration. When the key is omitted,
new profiles use `IANUS`. IANUS maps the public
profile to the SimpleX Chat fields below. See the [profile adapter](../../src/Ianus/Profile.hs) for the mapping and update checks.
Existing configurations and stored profiles keep their configured display names;
changing the default does not migrate or recreate an identity.

| Setting | SimpleX field | IANUS input limit |
| --- | --- | --- |
| `display_name` | `Profile.displayName` | 1–50 characters and upstream display-name rules |
| `full_name` | `Profile.fullName` | 128 characters, single line |
| `description` | `Profile.shortDescr` | 160 characters |
| `biography` | `Profile.description` | 2048 characters |
| `image` | `Profile.image` | Local JPEG or PNG, at most 3 MiB and 2048 pixels per side |

The template uses `IANUS SimpleX Gateway` as the full name. All profile
keys except `display_name` and `biography` are required. Set `image = ""` to omit the avatar.
The installer supplies a 1254 × 1254 PNG avatar at `/etc/ianus/profile.png`
and preserves existing configuration and avatar files on upgrades. The default
short description is “A self-hosted gateway for SimpleX Chat group invitations, with one configured SMP relay and one XFTP server.”
The default public biography is `Source code: https://github.com/daviduhden/ianus`.
For manual installations, copy `config/profile.png` to the configured path.

Both description fields accept Unicode and line feeds. Empty strings clear the
corresponding optional field. Older configurations omit `biography`. In that
case IANUS keeps the original mapping of `description` to the long field and
leaves the short field empty. When migrating such a configuration, move the
existing long text to `biography` and supply the desired short description.
The bot peer type and disabled file preference come from gateway policy.
Before starting subscriptions IANUS clears the public profile contact
link and its domain claim, including on imported accounts. This step leaves the
private address and group listeners intact. TOML reload preserves badges
and unrelated
preferences. IANUS rejects SimpleX connection links detected in public
profile text. Review avatar contents separately. Remove embedded addresses from
imported profile text before migration. Revoke exposed links separately.

## Updating a running instance

Edit the trusted configuration and run `ianus profile update --yes` for durable
changes. This command reloads the public profile from the configuration used
to start the daemon and validates the whole configuration. A CLI-side
`--config` cannot redirect the running daemon. Other settings take effect
on restart. The individual `set-*` and `remove-*` commands apply to the active profile in the official
store. Their effects last until startup or an explicit declarative reload
reconciles the profile again. The daemon owns all database operations.

```sh
ianus profile show
ianus profile set-name "IANUS" --yes
ianus profile set-full-name "IANUS SimpleX Gateway" --yes
ianus profile set-description "Private communications" --yes
ianus profile set-biography --file biography.txt --yes
ianus profile set-image /etc/ianus/profile.png --yes
```

To clear individual fields use `ianus profile remove-full-name --yes`,
`ianus profile remove-description --yes`, `ianus profile remove-biography --yes`
or `ianus profile remove-image --yes`. Keep file inputs in trusted private
directories. The CLI reads biography files and the daemon reads images.

The service account needs read access to the selected avatar, including
through its confinement policy. IANUS reads one checked descriptor and
examines the dimensions before decoding pixels. The official image pipeline
crops to a square and re-encodes to its profile data URI limit of 12,500
characters. Input EXIF, location and text metadata are discarded. The encoder
may include a stock Display P3 profile for matching input. The limit of
4,194,304 input pixels bounds one decoded plane. Codec workspaces, ancillary
chunks and intermediate copies consume additional memory. The pinned PNG
binding separately caps a chunk at 1 MiB and its chunk cache at 64 MiB.
Its pixel-buffer limit alone does not bound the whole process. See the
[pinned native binding](https://github.com/simplex-chat/hs-jpeg-turbo/blob/d0a4d954038ee5bcb5c4dc9372a6fb0b05fed77c/JuicyPixels-spng/src/Codec/Picture/Spng.hsc). The configured
profile must also fit upstream's 14,694-byte encoded connection-info envelope.

A profile change uses the same user, agent identity, profile row and full
contact address. SimpleX may refresh short-link metadata before saving the
new profile. After local persistence it submits changes to eligible contacts,
skipping incognito connections. A success count records submissions. The
protocol supplies no receipt here that proves every contact now displays the
change. Repeating an unchanged profile is a no-op, including after a partial
fan-out failure. Inspect `ianus profile show` after an interrupted command
and inspect the submission counts of the original response when available.
The gateway has no durable per-contact delivery ledger.
