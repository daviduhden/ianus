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
`profile.display_name` in the TOML configuration. Ianus maps the public
profile to the SimpleX Chat fields below. The upstream links on this page
document an earlier code review. Compare the selected Chat commit in
`vendor/current/sources.lock` before relying on upstream behavior or limits.

| Setting | SimpleX field | Ianus input limit |
| --- | --- | --- |
| `display_name` | `Profile.displayName` | 50 characters and upstream display-name rules |
| `full_name` | `Profile.fullName` | 128 characters, single line |
| `description` | `Profile.shortDescr` | 160 characters |
| `biography` | `Profile.description` | 2048 characters |
| `image` | `Profile.image` | Local JPEG or PNG, at most 3 MiB and 2048 pixels per side |

The installer supplies a 1254 × 1254 PNG avatar at `/etc/ianus/profile.png`
and preserves existing configuration and avatar files on upgrades. The default
short description is “A self-hosted gateway for SimpleX Chat group invitations, with one configured SMP relay and one XFTP server.”
The default public biography is `Source code: https://github.com/daviduhden/ianus`.
For manual installations, copy `config/profile.png` to the configured path.

Both description fields accept Unicode and line feeds. Empty strings clear the
corresponding optional field. Older configurations omit `biography`. In that
case Ianus keeps the original mapping of `description` to the long field and
leaves the short field empty. When migrating such a configuration, move the
existing long text to `biography` and supply the desired short description.
The bot peer type and disabled file preference come from gateway policy.
Before starting subscriptions Ianus clears the public profile contact
link and its domain claim, including on imported accounts. The address
listener remains available. TOML reload preserves badges and unrelated
preferences. Ianus rejects SimpleX connection links detected in public
profile text. Review avatar contents separately. See the [reviewed profile type and conversion](https://github.com/simplex-chat/simplex-chat/blob/8a2524bc8fd621ac9ee3912b566a596ecadb1470/src/Simplex/Chat/Types.hs).

## Updating a running instance

Edit the trusted configuration and run `ianus profile update --yes` for durable
changes. This command reloads the public profile from the configuration used
to start the daemon. Other settings take effect on restart. The individual
`set-*` and `remove-*` commands apply to the active profile in the official
store. Their effects last until startup or an explicit declarative reload
reconciles the profile again. The daemon owns all database operations.

```sh
ianus profile show
ianus profile set-name "Ianus" --yes
ianus profile set-full-name "Ianus SimpleX Gateway" --yes
ianus profile set-description "Private communications" --yes
ianus profile set-biography --file biography.txt --yes
ianus profile set-image /etc/ianus/profile.png --yes
ianus profile update --yes
```

The service account needs read access to the selected avatar, including
through its confinement policy. Ianus reads one checked descriptor and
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
See the [reviewed image pipeline](https://github.com/simplex-chat/simplex-chat/blob/8a2524bc8fd621ac9ee3912b566a596ecadb1470/src/Simplex/Chat/Image.hs).

A profile change uses the same user, agent identity, profile row and full
contact address. SimpleX may refresh short-link metadata before saving the
new profile. After local persistence it submits changes to eligible contacts,
skipping incognito connections. A success count records submissions. The
protocol supplies no receipt here that proves every contact now displays the
change. Repeating an unchanged profile is a no-op, including after a partial
fan-out failure. Inspect `ianus profile show` after an interrupted command
and inspect the submission counts of the original response when available.
The gateway has no durable per-contact delivery ledger. See the
[reviewed update implementation](https://github.com/simplex-chat/simplex-chat/blob/8a2524bc8fd621ac9ee3912b566a596ecadb1470/src/Simplex/Chat/Library/Commands.hs).
