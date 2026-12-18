# Settings sync through iCloud

Settings › General › iCloud › **Sync settings with iCloud**, off by default. With it on, the
settings that are a matter of taste follow you to every Mac signed in to the same iCloud
account. This page says what is true of the code today: what travels, how a change is decided,
what it cost in signing, and how to check it. Bastion made the same trade first
(`bastion/docs/icloud-sync.md`, `bastion/docs/keychain.md`); where Drakar differs, this page says
why.

## What travels and what stays

`SyncedPreferences` in [`SettingsSync.swift`](../apps/apple/Drakar/Services/SettingsSync.swift)
is a list, not every `drakar.` key, so a setting added later stays on its Mac until somebody
decides it should travel.

| Travels                                                                                  | Stays on this Mac                                                                    |
| ---------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------ |
| the default agent; each agent's default model, mode and effort; legacy models; the title model | projects, open windows, sessions, archived sessions, per-session compaction picks |
| the reviewer agent, and whether a review goes back by itself                             | the `claude` path, the new-session account, each folder's account and agent         |
| composer shortcuts and the toolbar's pinned ones                                          | Allow Bypass permissions, and the MCP server's switches, port and token             |
| the accent, the agent colours and whether the composer takes them                         | keep the Mac awake, the runner, the linked `drakar` command                          |
| the editor's side, the pinned last prompt, the timeline                                   | pane sizes and collapsed sections, the licence, Sparkle's, What's New's             |
| ask recognition, turn-end notifications, Attention's grid                                 | sync's own switch and record                                                         |
| idle compaction and the command it runs first; which folders Drakar is the editor for     |                                                                                      |
| the terminal's font size, scrollback and bell                                             |                                                                                      |

Paths stay because another Mac's folders are not here. Bypass and the MCP server stay because a
yes on one Mac must not arm another: a default mode of Bypass that arrives on a Mac where Bypass
is off shows as "Bypass permissions, not allowed", as it would after switching Bypass off there.
Keep-awake stays because a desktop and a laptop want different answers.

## How a change is decided

Each setting is its own key in iCloud's key-value store, under its defaults name, holding the
plain value. [`SettingsSyncPlan`](../apps/apple/Packages/DrakarKit/Sources/DrakarKit/SettingsSync.swift)
decides each key against `drakar.sync.agreed`, the values this Mac and iCloud last held in
common:

- **Changed here** since then: goes up, set or removed. Putting a setting back to its default
  forgets its key, and that removal travels too.
- **Changed in iCloud** since then: comes down.
- **Changed on both**: this Mac's goes up. The store keeps one write per key, and the Mac whose
  write lost hears the winner as an external change, finds its own value is the agreed one, and
  takes the winner. Two Macs never keep different values.
- **Applying never echoes.** What comes down is recorded as agreed before it is written, so the
  defaults change it causes sends nothing back.
- **The first pass** (switching on for the first time, or a different iCloud account) has
  nothing agreed: what iCloud holds wins and this Mac's own fill in the rest, and nothing is
  removed from either side. When iCloud looks empty, the first pass waits up to ten seconds for
  the store to bring down what another Mac put there, so a second Mac does not overwrite the
  first one's settings with its defaults.

A pass runs when sync is switched on, at launch, half a second after this Mac's defaults change
(so a slider sends its last value once), and when the store says another Mac's change arrived.
Switching sync off keeps the agreed record, so switching it on again still tells apart a change
made on either side meanwhile. Keys a newer Drakar sends that this build does not list are left
alone in the store.

Settings › General shows "Up to date", with how many settings last arrived from another Mac and
when; "iCloud has no room left" when the store refuses a write (1 MB and 1,024 keys per app,
far beyond these); and "This build of Drakar cannot reach iCloud" on any build without the
entitlement.

## What it cost: three entitlements

Drakar shipped with no entitlements at all, and said so in SECURITY.md, `make sign` and
`scripts/audit-network.sh`. The key-value store needs
`com.apple.developer.ubiquity-kvstore-identifier`, which is restricted: the system validates
it at every launch against a provisioning profile embedded in the app, and kills an app that
carries it without one. So settings sync added exactly three to the Release app, in
[`apps/apple/Drakar.entitlements`](../apps/apple/Drakar.entitlements):

- `com.apple.application-identifier` `75QE9PRT3V.io.mgcrea.Drakar`
- `com.apple.developer.team-identifier` `75QE9PRT3V`
- `com.apple.developer.ubiquity-kvstore-identifier` `75QE9PRT3V.io.mgcrea.Drakar`

Voice added two more to the same file on 2026-12-18 ([voice.md](voice.md)), so the app now
carries five:

- `com.apple.security.application-groups` `[group.io.mgcrea.audio-models]`, the folder of
  speech models shared with the person's other apps. Validated against the same profile; one
  the profile does not grant leaves the app running but makes macOS 15 and later ask before
  every use of the folder.
- `com.apple.security.device.audio-input` `true`, the microphone: a hardened-runtime
  capability, which no profile grants.

No sandbox, no keychain group, no iCloud Drive. The session host and the voice framework carry
none. The project names one entitlements file for the Mac, `Drakar-Debug.entitlements`, on the
Debug configuration alone, holding the microphone and nothing else: Xcode's own builds (Debug,
tests) carry none of the sync keys and cannot reach the store. `make sign` applies
`Drakar.entitlements` to the app alone.

Still checkable, as an exact set: `make sign` refuses while any `.entitlements` file but this
one, the Debug one and the iPhone's exists, or this one holds other keys, runs
[`scripts/profile-check.sh`](../scripts/profile-check.sh) (Bastion's) to refuse a profile that
is expired, does not list the signing certificate or does not grant the four profile-backed
values (the three above and the app group; the microphone is not looked for in a profile),
embeds the profile, and asserts after that the app carries exactly these five and the host and
the voice framework none. `scripts/audit-network.sh` asserts the file's keys and values from
the sources, and on a built bundle that Drakar's executable carries exactly these five (none
when no profile is embedded) and every other Mach-O none.

The network claim gains one sentence, not a connection: Drakar writes into the store and macOS's
own daemon does the syncing. `NSUbiquitousKeyValueStore` is not touched until sync is switched
on.

### The provisioning profile

`apps/apple/Drakar.provisionprofile`, "Drakar Developer ID", is a Developer ID profile for the
App ID `io.mgcrea.Drakar` with iCloud (key-value storage) enabled, and, from the first release
with voice, App Groups with `group.io.mgcrea.audio-models`. The committed profile, made for
sync, predates voice and does not grant the group (checked 2026-12-18), so `profile-check.sh`
refuses a Developer ID signature until it is regenerated with it. It is committed, as Bastion's
is: CI's release job signs with it. A profile is evaluated at install and at every launch, and
an app whose profile has expired no longer launches, so its expiry is a deadline for shipping a
build with a renewed one. Profiles made since 2017 last 18 years. A renewed Developer ID
certificate needs a regenerated profile too: the profile lists the certificates it accepts, and
`profile-check.sh` refuses to sign otherwise.

To make or renew it: developer.apple.com › Certificates, Identifiers & Profiles › Profiles › +,
Distribution › Developer ID, App ID `io.mgcrea.Drakar`, the Developer ID Application
certificate, named "Drakar Developer ID". The App ID needs the iCloud and App Groups
capabilities, the group `group.io.mgcrea.audio-models` assigned to it (Identifiers › the App
ID › App Groups › Configure), before the profile is generated, or the profile will not list
the group. Download it over `apps/apple/Drakar.provisionprofile`; CI takes it from the
checkout.

## Checking it

- `swift test --package-path apps/apple/Packages/DrakarKit --filter SettingsSync`: the merge.
- `make -C apps/apple test-app XCARGS="-only-testing:DrakarTests/SettingsSyncEngineTests"`: two
  engines, each on its own defaults suite, through one store that tells the other of each write;
  and the keys that must never travel.
- A Debug build pointed at a property list standing in for iCloud:
  `Drakar.app/Contents/MacOS/Drakar -syncCloudFile /tmp/drakar-cloud.plist`. The file is read
  again every second, so two Debug copies with the same file sync. Debug and Release share a
  bundle id, so a Debug copy reads and writes the installed Drakar's own settings: point it at a
  scratch user, not at the Mac you work on.
- Whether a signed build launches with its profile, without starting a second Drakar beside
  the one in use: `Drakar.app/Contents/MacOS/Drakar --relay --defaults-suite <an unused name>`.
  The relay branches off before AppKit, finds the empty suite does not take sessions, prints
  so and exits 64; the system validates the restricted entitlements at exec, so a profile it
  rejects kills the process (137) before that line. Delete
  `~/Library/Preferences/<name>.plist` after. Passed on the first signed build, 2026-11-28.
- The signed build on two Macs on one iCloud account, the only check of the real store and
  its notifications. Not done yet (2026-11-28).
