# Giftunnel — Configuration reference

Two files in `~/.config/giftunnel/` (created with defaults on first launch, D34):

| File | Content | Schema | Examples |
|---|---|---|---|
| `config.json` | general settings: `defaults`, `logs`, `cutOn`, `notifications`, `toggleAutoConnectShortcut` | `docs/config.schema.json` | `docs/examples/config.json` |
| `profiles.json` | `profiles`, `networks` | `docs/profiles.schema.json` | `docs/examples/profiles-*.json` |

The app keeps both readable by their owner only: files `0600`, folder `0700` (looser
permissions are tightened when a file is loaded or saved).

Both have `version` (`1`) and may have `$schema`, the location of their JSON schema for
editors; a file the app creates has it:

- `config.json`: `https://raw.githubusercontent.com/cadeauthom/Giftunnel/main/docs/config.schema.json`
- `profiles.json`: `https://raw.githubusercontent.com/cadeauthom/Giftunnel/main/docs/profiles.schema.json`

VS Code downloads a schema only from a trusted domain ("Location … is untrusted"
otherwise): accept the quick fix of that warning, or add to its `settings.json`:

```json
"json.schemaDownload.trustedDomains": {
  "https://raw.githubusercontent.com/cadeauthom/Giftunnel/": true
}
```

A key of the other file is rejected
(`profiles` / `networks` in `config.json`, `defaults` / `logs` / `cutOn` /
`notifications` / `toggleAutoConnectShortcut` in `profiles.json`) with a message naming the right file.
Each file is validated on its own: a problem in one file does not affect the other.

The app is the main editor (Settings window: Profiles and Networks tabs for `profiles.json`,
General tab for `config.json`; Reload and Save act on the file of the open tab only). The
`giftunnel` command edits the same pending changes (`new`, `update`, `networks`, `config`,
then `save`; README, Command line). Manual edits are allowed. The app keeps working with
what it read at launch (or last reloaded / saved), file by file:

- Both files are watched. An edit on disk is noticed and shown as a warning,
  `⚠ <file> changed on disk — Open Settings…` in the menu (which only opens Settings on
  that file's tab) and at the bottom of the tab. Nothing is loaded from the menu.
- `config.json`, in the General tab: **Reload** reads the file and applies it (the tab's
  unsaved changes are lost); **Overwrite** (Save) replaces the file with the tab.
- `profiles.json`, in the Profiles and Networks tabs: each profile and network shows
  whether it changed in Settings (teal), in the file (yellow), or in both (orange,
  conflict); `giftunnel diff` lists the same. **Save All** writes your changes and takes
  the file's; it is refused while a conflict is left. **Reload All** takes the file as it
  is. **Save Profile** / **Reload Profile** (`giftunnel save <profile>`, `giftunnel
  reload profiles <profile>`) act on one profile only: yours, or the file's; that is how
  a conflict is resolved (ARCHITECTURE §8.3).
- While `profiles.json` is invalid on disk, Save is refused: fix the file and Reload All,
  or Overwrite it with the tab's content (`giftunnel save --overwrite`).

If a reloaded file is invalid, its error is shown and the previous content of that file
stays active.

The app rewrites a file pretty-printed with sorted keys and writes only the values that
differ from their default (plus `version`, and `profiles` in `profiles.json`), so manual
formatting and keys set to their default value are not preserved; the top-level
`$schema` key is kept as read. A config that only relies on defaults therefore follows a default changed by
a later version of the app. Validation is strict: any other unknown key is rejected (see
Validation).

There is no automatic migration from the former single `config.json` holding
`profiles`: move the `profiles` array to `profiles.json` by hand. Nor from the former
`whenSsid` / `whenLan` conditions (now unknown keys): `{ "whenLan": { "name": "home",
"gatewayMac": M } }` becomes `"whenNetwork": "home"` with `"home": { "gatewayMac": M }`
in `networks`; `"whenSsid": "S"` becomes `"whenNetwork": "<name>"` with `{
"gatewayMac": "*", "ssid": "S" }`.

## Top level

| Key | File | Type | Default | Description |
|---|---|---|---|---|
| `$schema` | both | string | — | Optional editor hint (JSON schema location for VS Code, see above); written by the app in a file it creates; tolerated at the top level only; ignored by the app, kept as read when the app rewrites the file. |
| `version` | both | integer | `1` | Format version. Must be `1`. |
| `defaults` | `config.json` | object | see below | Global SSH and relaunch settings. |
| `logs` | `config.json` | object | see below | Log folder and retention. |
| `cutOn` | `config.json` | object | see below | Global system events that cut tunnels. |
| `notifications` | `config.json` | object | see below | macOS notifications about tunnels. |
| `toggleAutoConnectShortcut` | `config.json` | string or `null` | `null` (none) | Global keyboard shortcut of "Start all ⏻ / Stop all ⏻" (every profile with `autoConnect`), e.g. `"ctrl+opt+cmd+g"`: modifiers among `ctrl`, `opt`, `shift`, `cmd` (at least one of `ctrl`, `opt`, `cmd`), then one key: `a`–`z`, `0`–`9`, `f1`–`f12`, `space`; lowercase, joined by `+`, in that order. Set from Settings › General (Record…). A shortcut of macOS (screenshots, Spotlight…, Keyboard settings) cannot be recorded (macOS acts on it first); written here by hand, it is not activated (see Validation). |
| `profiles` | `profiles.json` | array | `[]` | Ordered list of profiles. Order matters (menu order). |
| `networks` | `profiles.json` | object | `{}` | Named networks used by the candidates' `whenNetwork`: name → network (below). Written only when not empty. |

## `defaults`

| Key | Type | Default | Description |
|---|---|---|---|
| `sshPath` | string | `"/usr/bin/ssh"` | Absolute path of the ssh binary. `~` is expanded. |
| `serverAliveInterval` | integer 1–999 | `30` | `ServerAliveInterval` of the `-F` file (seconds, ARCHITECTURE §5): with `serverAliveCountMax` 3, a dead connection is seen in 90 s (a network change or a wake is seen at once: ARCHITECTURE §6). |
| `serverAliveCountMax` | integer 1–99 | `3` | `ServerAliveCountMax` of the `-F` file. |
| `connectTimeoutSeconds` | integer 1–999 | `10` | `-o ConnectTimeout`, unless overridden per candidate. |
| `restartDelaySeconds` | integer 0–999 | `2` | Wait before relaunching a tunnel that died on its own. |
| `maxRestarts` | integer 1–99 | `5` | Restart-loop guard: max relaunches… |
| `restartWindowMinutes` | integer 1–999 | `5` | …within this window, else `failed("restart loop")`. |
| `stopGraceSeconds` | integer 1–999 | `3` | SIGTERM → SIGKILL delay when stopping ssh. |

## `logs`

| Key | Type | Default | Description |
|---|---|---|---|
| `maxLines` | integer 100–999999 | `2000` | Max lines of each log file. |
| `directory` | string | `"~/Library/Logs/Giftunnel"` | Folder of the log files. Absolute after `~` expansion. Created if missing. |

Two files at most: `giftunnel.log` (current) and `giftunnel.log.1` (previous); their names
are fixed. When the current file reaches `maxLines` lines, it becomes the previous file
(the old previous file is deleted) and a new current file starts. There is no age limit.

Changing `directory` (Save or Reload of `config.json`) moves both files to the new
folder and logging goes on there. If the new folder already holds log files, or a move
fails, the old files stay in the old folder: the app never deletes them. Saving (Settings
or `giftunnel save`) is refused if the folder cannot be created or is not writable, or if
it holds a symbolic link named `giftunnel.log` / `giftunnel.log.1`; nothing is created
before the file is saved. At launch, an unusable folder is replaced by the default one,
with a warning in the log.

The log files are readable by their owner only (`0600`; older `0644` files are
tightened), folders created by the app are `0700` (the default folder, if an older version made it `0755`, is tightened at launch; a folder you chose is left as it is), and a symbolic link in place of a log
file is never followed (in a shared folder, another user could point it at one of your
files).
Any folder is accepted; Settings notes when it is outside `~/Library/Logs` (where macOS
keeps app logs, shown by the Console app).

## `cutOn`

Global for all profiles. A cut kills the tunnel; it is not relaunched until the user starts it,
unless its profile has `autoConnect`. Not a setting: when ssh dies while there is no network,
a profile with `autoRestart` is cut (`network lost`) and relaunched when the network is back
(ARCHITECTURE §4.2).

| Key | Type | Default | Description |
|---|---|---|---|
| `sleepLongerThanMinutes` | integer 0–9999 or `null` | `15` | Cut on wake if the sleep lasted longer. `0` = any sleep. `null` = never. |
| `screenLock` | boolean | `false` | Cut when the screen is locked. |
| `screensaver` | boolean | `false` | Cut when the screensaver starts. |
| `userSwitch` | boolean | `true` | Cut when switching to another macOS user. |
| `networkChange` | boolean | `true` | Cut when the primary interface or its IPv4 address changes. |

## `notifications`

macOS notifications for what happens to a tunnel without the user: a relaunch, an auto
connect, a cut (ARCHITECTURE §8.4). Not for the outcome of what the user starts or stops.

| Key | Type | Default | Description |
|---|---|---|---|
| `enabled` | boolean | `false` | Show notifications. macOS asks for the permission when it is saved on. |
| `connected` | boolean | `true` | A tunnel connects (🟢). |
| `failed` | boolean | `true` | A tunnel fails (🔴). |
| `cut` | boolean | `true` | A tunnel is cut (🟠). |

## `profiles[]`

| Key | Type | Required | Default | Description |
|---|---|---|---|---|
| `name` | string | yes | | Unique, non-empty, only ASCII letters, digits, `.`, `_` and `-`, not starting with `-` (no space: usable in a terminal without quotes, never read as an option), at most 24 characters (keeps the menu narrow). Rejected, never corrected; the Settings field and the command line refuse other characters; a longer name is reported and cannot be saved. Shown in the menu and logs. |
| `port` | integer 1024–65535 | yes | | Local SOCKS port, bound to `127.0.0.1`. Several profiles may share a port. System ports (below 1024) are refused. |
| `autoRestart` | boolean | no | `false` | Relaunch when ssh dies on its own. Also adds `PreferredAuthentications=publickey`. |
| `autoConnect` | boolean | no | `false` | Starts when the app launches, at login or by hand (unless the user stopped it last; a Quit is not a stop; network awaited first), and while in alert (failed or cut, port free), retries once on each reconnection: network back or changed, end of a wake, screen unlocked, switch back to this user; and every 10 min (not asleep, screen locked, screensaver or other user active). A failed retry waits for the next one. Requires `autoRestart: true` and `interactive: false`. Several profiles of a port may have it: at launch, the one started by hand last on that port starts (else the first in order), not if the user stopped it. |
| `interactive` | boolean | no | `false` | `false` adds `BatchMode=yes` (no password/passphrase prompt at all: keys from `ssh-agent` or `~/.ssh/config`, e.g. `IdentityFile`). `true` allows ssh's password / passphrase prompts: in the terminal of a waiting `giftunnel start` / `restart`, else in a dialog. |
| `candidates` | array | yes | | At least one. Tried in order. |

## `networks`

An object: each key is a network name, each value one test (ARCHITECTURE §7). The
name follows the Wi-Fi name rule (1 to 32 bytes in UTF-8, any character, so a Wi-Fi
name can be used as it is) and is what candidates refer to. Set from Settings (Networks tab, or the "Only on"
menu of a host) or `giftunnel networks`; a MAC is read, never typed.

```json
"networks": {
  "home":    { "gatewayMac": "00:00:5e:00:53:01" },
  "eduroam": { "gatewayMac": "*", "ssid": "eduroam" }
}
```

| Key | Type | Required | Description |
|---|---|---|---|
| `gatewayMac` | string | yes | A MAC, `xx:xx:xx:xx:xx:xx`, hexadecimal (upper or lower case, kept in lowercase): a **router**, matched while the gateway of the default route has this MAC (the same box over Ethernet or Wi-Fi). Or `*`: a **Wi-Fi**, any router, matched by `ssid`. Behind a VPN that takes the default route, the router is not identified: the candidate is skipped. |
| `ssid` | string | with `*` only | Wi-Fi name, required with `gatewayMac` `*` and refused with a MAC. Exact, case-sensitive comparison of the bytes, no trimming. Non-empty, at most 32 bytes in UTF-8 (a Wi-Fi name that is not UTF-8 cannot be written). Needs Location access (macOS hides the Wi-Fi name without it): refused → the candidate is skipped. |

A MAC is used by one network at most, and so is a Wi-Fi name with `*`.

## `profiles[].candidates[]`

| Key | Type | Required | Description |
|---|---|---|---|
| `configFile` | string | no | ssh config file read instead of `~/.ssh/config` and `/etc/ssh/ssh_config`, as with `ssh -F` (ARCHITECTURE §5). Absolute path, `~` expanded; no `"`, control character or wildcard (`*` `?` `[`). Chosen before `host`: it declares the host's alias. Not a readable file at start → the candidate fails. |
| `host` | string | yes | Alias from `~/.ssh/config`, or from `configFile` when set (or any ssh destination). No whitespace, must not start with `-`. |
| `whenNetwork` | string | no | Name of a network of `networks`: the candidate is tried only on that network. |
| `connectTimeoutSeconds` | integer 1–999 | no | Overrides `defaults.connectTimeoutSeconds` (useful: short timeout for a candidate on the home router). |

A `configFile` is included at the end of the app's `-F` file, so the same `ssh_config`
rules apply to it: the first value read wins, and an `Include` placed after a `Host`
block belongs to that block. To keep the standard files as a fallback, end the file
with `Host *` before including them:

```
Host lab
    HostName lab.example.org
    ProxyJump gw

Host *
Include ~/.ssh/config
Include /etc/ssh/ssh_config
```

## Validation

The whole file is rejected (last valid config kept, error shown) if:
- JSON is invalid or `version` is not `1`;
- a top-level key belongs to the other file;
- a required key is missing or has the wrong type;
- a value is out of range;
- a key is unknown, at any level (the only exception is `$schema` at the top level);
- two profiles have the same `name`;
- a profile `name` uses a character other than `A–Z a–z 0–9 . _ -`, starts with `-`, or
  is longer than 24 characters;
- a profile has no candidate;
- a `host` is empty, contains whitespace or control characters (U+0000–U+001F, U+007F), or starts with `-`;
- a `whenNetwork` names no network of `networks`;
- a `configFile` is not absolute after `~` expansion, or contains `"`, a control
  character, `*`, `?` or `[`;
- a network name is empty or longer than 32 bytes in UTF-8;
- a `gatewayMac` is neither a MAC nor `*`; `*` without `ssid`, or a MAC with `ssid`;
- an `ssid` is empty or longer than 32 bytes in UTF-8;
- two networks have the same MAC, or `*` with the same `ssid`;
- a profile has `autoConnect` without `autoRestart`, or with `interactive` true;
- `sshPath` is not absolute after `~` expansion;
- `toggleAutoConnectShortcut` is not in the format above.

A `toggleAutoConnectShortcut` that is also a shortcut of macOS (as enabled at that
time) does not make the file invalid: at launch the shortcut is not activated (warning
in the log), and saving it (Settings or `giftunnel save`) is refused.

Missing optional keys take their default.

