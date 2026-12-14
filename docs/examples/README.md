# Config examples

| File | Content |
|---|---|
| `config.json` | General settings file: every key with its default value. |
| `profiles-minimal.json` | Profiles file: one profile, one candidate, all defaults. |
| `profiles-full.json` | Profiles file: a candidate on the router `home` (`whenNetwork`, `networks`) then a public one for `frontdoor` read from its own ssh config file (`configFile`), auto restart and auto connect. |
| `profiles-shared-port.json` | Profiles file: two profiles on port 8080 (one with a candidate on a Wi-Fi network, any router: `gatewayMac` `*`), an interactive profile, a `BatchMode` profile. |

## Invalid examples (`invalid/`)

Every file must be rejected by the app. Files named `config-*.json` are read as
`config.json`, the others as `profiles.json`. Some of them pass the JSON Schema: the app
is stricter than the schema.

| File | Problem | Passes the JSON Schema? |
|---|---|---|
| `auto-connect-interactive.json` | `autoConnect` with `interactive` true | no |
| `auto-connect-without-auto-restart.json` | `autoConnect` without `autoRestart` | no |
| `bad-port.json` | `port` out of range (70000) | no |
| `bad-version.json` | `version` is 2 | no |
| `duplicate-name.json` | two profiles named `a` | **yes**: name uniqueness is checked by the app only |
| `network-bad-mac.json` | `gatewayMac` has 5 bytes | no |
| `network-same-mac.json` | one `gatewayMac` in `home` and `office` | **yes**: checked by the app only |
| `network-same-ssid.json` | `*` with the same `ssid` in `home` and `office` | **yes**: checked by the app only |
| `network-any-without-ssid.json` | `gatewayMac` `*` without `ssid` | no |
| `network-mac-with-ssid.json` | a MAC with `ssid` | no |
| `network-unknown.json` | `whenNetwork` names no network | **yes**: checked by the app only |
| `network-name-too-long.json` | network name of 41 bytes (at most 32, as a Wi-Fi name) | **yes**: checked by the app only |
| `host-injection.json` | `host` starts with `-` | no |
| `host-whitespace.json` | `host` contains a space (`frontdoor lan`) | no |
| `candidate-config-file-relative.json` | `configFile` is relative (`tunnels.conf`) | no |
| `candidate-config-file-wildcard.json` | `configFile` has a wildcard (`~/.ssh/conf.d/*`) | no |
| `name-whitespace.json` | `name` has leading/trailing spaces (`" frontdoor "`) | no: `pattern` |
| `name-characters.json` | `name` has a space and parentheses (`"lab (old)"`) | no: `pattern` |
| `no-candidate.json` | empty `candidates` | no |
| `config-bad-shortcut.json` | `toggleAutoConnectShortcut` without ⌃, ⌥ or ⌘ (`g`) | **yes**: checked by the app only |
| `config-relative-ssh-path.json` | `sshPath` is relative (`bin/ssh`) | no |
| `config-relative-log-directory.json` | `logs.directory` is relative (`logs`) | no |
| `config-with-profiles.json` | `profiles` in `config.json` (belongs in `profiles.json`) | no |
| `profiles-with-defaults.json` | `defaults` in `profiles.json` (belongs in `config.json`) | no |
| `ssid-empty.json` | empty `ssid` | no |
| `ssid-too-long.json` | `ssid` of 38 bytes (at most 32) | **yes**: checked by the app only |
| `when-ssid.json` | `whenSsid`, replaced by `whenNetwork` (unknown key) | no |
| `when-lan.json` | `whenLan`, replaced by `whenNetwork` (unknown key) | no |
| `when-ip.json` | `whenIp`, removed (unknown key) | no |
| `unknown-key.json` | unknown key `autorestart` in a profile | no |
| `wrong-type.json` | `port` is a string | no |

The `$schema` key only helps editors (VS Code completes and checks the file); it points
to the schemas of the repository, so a copied example keeps it. The app tolerates it at
the top level, ignores it and keeps it as read when it rewrites the file. Any other
unknown key is rejected.

The unit tests read these files directly from `docs/examples` (no copy): the repository
root is computed from `#filePath` in the test sources.
