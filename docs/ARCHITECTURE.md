# Giftunnel — Architecture

## 1. Goal

Manage local SOCKS proxies opened with `ssh -D` from a macOS menu bar app:
start/stop tunnels, pick the right SSH host automatically (LAN vs public),
relaunch a tunnel that dies on its own, and cut tunnels on selected system
events (long sleep, user switch, network change). Everything is configurable
from the app; the config file is JSON.

## 2. Decisions

| # | Decision | Why |
|---|---|---|
| D1 | Menu bar app (SwiftUI `MenuBarExtra`), no Dock icon (`LSUIElement`) | GUI session gives password dialogs and sleep/lock events |
| D2 | The app launches `ssh` itself as a child process (no `-f`) | Direct exit notification, no `lsof`/pid tracking |
| D3 | Tunnels start only on explicit user action (exception: `autoConnect` profiles, D32) | Requirement |
| D4 | Unit = **profile** (name, port, candidates, flags). Several profiles per port, one running per port | Requirement |
| D5 | Switching profile on a port = Stop then Start | Requirement |
| D6 | No default profile per port: the menu has one line per profile (D29) | Requirement |
| D7 | Hosts are aliases of `~/.ssh/config`; user/IP/key stay in the SSH config | Requirement |
| D8 | Candidates are tried in order; a candidate may have one network condition, `whenNetwork`: a **named network** of the `networks` table of `profiles.json`, either a **router** (gateway MAC of the default route, Wi-Fi or cable) or a **Wi-Fi** (its name, any router: `gatewayMac` `*`); not on that network → skipped | LAN (`gw`) vs public (`frontdoor`), set without network skills |
| D9 | All candidates failed = **failure**, no retry (at start and at auto-restart) | Requirement |
| D10 | `autoRestart`: relaunch when ssh dies on its own, until stopped or cut | Requirement |
| D11 | `cutOn` is **global**; a cut **kills** the tunnel and disables relaunch; the user restarts manually (except a cut by a lost network, §4.2) | Requirement |
| D12 | Default `cutOn`: sleep > 15 min, user switch, network change. Not: screen lock, screensaver | Requirement |
| D13 | Network change = the gateway MAC of the default route changed (identified ↔ not identified counts; Ethernet ↔ Wi-Fi on the same box does not) | Requirement |
| D14 | Passwords/passphrases via an askpass GUI helper (or the terminal of the `giftunnel start` / `restart` waiting for the tunnel, §5.1), only for profiles with `interactive: true`; `interactive` is false by default and adds `BatchMode=yes`. Keys come from `ssh-agent` and `~/.ssh/config` (`IdentityFile`): no key field in Giftunnel | No terminal in a GUI app (except the one of a waiting `giftunnel start`, §5.1); most tunnels use keys, a password dialog is the exception |
| D15 | `autoRestart` profiles add `PreferredAuthentications=publickey` | No unexpected password prompt on relaunch |
| D16 | Quitting the app (menu Quit or SIGTERM) stops all tunnels (SIGTERM, SIGKILL after `stopGraceSeconds`); the app quits at the latest 3 s after the SIGKILL, logging any ssh still alive | No orphan ssh, Quit never hangs |
| D17 | Launch at login (`SMAppService.mainApp`), toggle in Settings › General (applies at once, shows the system status, incl. waiting for approval in Login Items) AND the same toggle in the menu (checkmark, under Settings…; status read again when a menu opens). At every launch of the app (at login or by hand), only the profiles with `autoConnect` start (D32, §6.5); nothing else starts on its own | Requirement |
| D18 | Config = JSON, edited mainly through the app | Native `Codable`, ordered arrays, no comment loss on rewrite |
| D19 | Logs = own files, 2 at most (current + previous), each limited to `maxLines` lines; no age limit | `os_log` retention is not controllable; no third-party rotation library |
| D20 | macOS notifications, off by default, only for what happens without the user (§8.4) | Requirement |
| D21 | English everywhere in the repo and the app | Requirement |
| D22 | VS Code + Swift Package Manager + build script; no Xcode project, no asset catalog | `actool` is not in the Command Line Tools |
| D23 | macOS 15+, no third-party dependency | macOS 15 needed for the Option-key alternate menu items (D29) |
| D24 | Restart-loop guard: more than `maxRestarts` relaunches within `restartWindowMinutes` → failure | Avoids endless relaunch loops |
| D25 | Wait `restartDelaySeconds` (default 2) before a relaunch | Lets the network settle before relaunching |
| D26 | Persistent alert: the alert icon stays until the user acts on that port (Start/Stop/Dismiss) | A failure or cut is not missed |
| D27 | Strict config validation: any unknown key is rejected at every level, except `$schema` at the top level (tolerated, kept on rewrite) | Requirement |
| D28 | A profile `name` with leading/trailing whitespace is rejected by validation; the UI trims input instead | Requirement |
| D29 | Menu: one line per profile with a status dot (🟢 active, 🟡 connecting, ⚪ off, 🟠 cut, 🔴 failed); a click starts, stops or dismisses depending on the state; ⌥ turns it into Restart (for an alert: Retry, or Force start if the port is in use); details in the tooltip; ports aligned in a column | Compact menu, one click per action |
| D30 | ssh processes launched by the app are recorded in `state.json`; at launch, recorded ones still alive with the same command line get SIGTERM (§9) | A crash or kill of the app leaves no tunnel behind |
| D31 | Force start: SIGTERM (never SIGKILL) to every process that listens on `127.0.0.1:<port>` (or on all addresses), wait up to `stopGraceSeconds` for the port to be free, then start; else `failed` | Recover a port held by an orphan ssh or another program |
| D32 | Profile option `autoConnect` (off by default; requires `autoRestart` and `interactive: false`; several per port, one starts): the tunnel starts when the app launches, at login or by hand (§6.5), and a tunnel of that profile in alert is retried once on each reconnection and every 10 min (§6.4). An explicit Stop is remembered: no start at the next launch; a Quit is not a Stop. One symbol after the name in the menu: ↻ auto restart, ⏻ auto restart + auto connect | Come back by itself after a login, a Quit or a network drop, without looping on a failure or a password dialog |
| D33 | The app works on the config read at launch; an edit of a file on disk is only flagged (menu warning), and loaded in Settings: Reload or Overwrite; for profiles, a status per profile and network, Save All / Reload All, Save and Reload of one profile | No surprise change while tunnels run; an invalid edit never replaces a working config |
| D34 | Two config files: `config.json` (general settings) and `profiles.json` (profiles). Edits on disk of both files are flagged; a changed file is replaced only by an explicit Overwrite, except that Save All and Save Profile of `profiles.json` keep the file's own changes (§8.3). The log folder is a setting (`logs.directory`); changing it moves the log files | Profiles and settings edited apart; logs where the user wants them |
| D35 | Command line `giftunnel`: the app's own executable, called through a symlink, is a client of the running app over a Unix socket; it never runs ssh. Profile edits (`new`, `update`) go to the pending changes of the Settings window (`save` / `reload`); no separate draft | Scripts and terminal use without a second owner of the tunnels |
| D36 | "Start all ⏻ / Stop all ⏻": one action on every `autoConnect` profile (start the ones not active if any is not active, else stop all, stop remembered), from the menu and an optional global shortcut (Carbon `RegisterEventHotKey`, no permission); on the command line, explicit `giftunnel auto on` / `auto off`. macOS keeps its own shortcuts (`CopySymbolicHotKeys`): the recorder never receives them, and one written in `config.json` is not activated; another app's global shortcut cannot be detected, so Settings records the shortcut by pressing it, then tests it (pressed again → "received by Giftunnel") | Bring back or cut all the usual tunnels at once, from any app |

### Rejected alternatives

- launchd daemon with socket activation (start ssh on first incoming connection):
  tunnels start on an explicit action (D3).
- A shell script around `ssh -D`: the app owns ssh directly (D2).
- TOML/YAML config: needs a third-party parser and loses comments on rewrite (D18).
- Temporary "change host" on a running profile: not offered (stop, edit, start).

## 3. Components

```
┌──────────────────────────── Giftunnel.app ────────────────────────────┐
│ Giftunnel (target, SwiftUI/AppKit)                                    │
│   App/      Main (app or command line, by the name it is called       │
│             with), GiftunnelApp ── MenuBarExtra (MenuView) + Settings,│
│             AppModel, AppControl (command line socket)                │
│   Menu/     MenuView, StatusIcon (idle / connecting / running /       │
│             alert), GlobalShortcut, KeyboardLayout                    │
│   Settings/ SettingsView, SettingsWindow, SettingsDraft; ProfilesTab, │
│             CandidateRow, NetworksTab, GeneralTab,                    │
│             ShortcutRecorderView, HelpView, StateDiagram, AboutView;  │
│             Input, NumberField, ProfileFilesUI (Export… / Import…)    │
│   System/   SystemEventMonitor (NSWorkspace sleep/wake, session,      │
│             lock, screensaver, NWPathMonitor), SystemNetwork          │
│             (NetworkProvider: Wi-Fi name with CoreWLAN + CoreLocation,│
│             gateway from the core's SystemGateway)                    │
│                                                                       │
│ GiftunnelCore (library, no UI — unit tested)                          │
│   Config/   Config (Codable, ConfigCoding), ConfigFile, ConfigStore   │
│             (load/save/watch), ConfigValidation, ConfigNetworks       │
│             (NetworkNow), ProfileFiles, ProfileNaming, Shortcut       │
│   Editing/  ConfigSession (pending changes, reload/save), ProfilesSync│
│             ProfileEdit, NetworkEdit, GeneralSettings, ConfigDiff     │
│   CommandLine/ CommandLineTool, CommandTable, ControlArguments,       │
│             ControlCommand, ControlOutput, ControlReplies,            │
│             ControlSocket, ControlWaits, PromptRelay, NetworksReport, │
│             Completion                                                │
│   Menu/     MenuContent (rows), StatusIconKind, AutoConnectToggle     │
│   App/      AppVersion, LaunchAtLogin, SingleInstance,                │
│             CommandLineLink, PrivateFile (0700 / 0600), JSONFile      │
│   SSH/      SSHCommandBuilder, SSHConfigAliases, SSHConfigFile        │
│             (ssh -F files), SSHVersion, CommandRunner                 │
│   Network/  NetworkConditions (NetworkProvider, SystemGateway,        │
│             ARPTable), NetworkFingerprint                             │
│   Tunnel/   Supervisor (owns all TunnelControllers), TunnelController │
│             (state machine), TunnelState, CandidateSelector,          │
│             PortProbe, ProcessLauncher, ProcessTable, Scheduler       │
│   State/    StateStore (state.json, LeftoverTunnels),                 │
│             AutoConnectMemory                                         │
│   Events/   SystemEvent, CutPolicy, SystemEventHandler (cuts,         │
│             suspension, wake sequence, auto connect retries)          │
│   Logging/  EventLog, LogRotation                                     │
│                                                                       │
│ GiftunnelAskpassKit (tiny library: AskpassMode, AskpassRelay)         │
│ giftunnel-askpass (executable, in Contents/MacOS; depends on the kit  │
│   only, not on GiftunnelCore: about 110 KB instead of 1.4 MB)         │
└───────────────────────────────────────────────────────────────────────┘
         │ spawns                     reads
         ▼                              ▼
   /usr/bin/ssh -D … -N          ~/.ssh/config (aliases only)
```

Dependencies point inward: the app target depends on `GiftunnelCore`; the core
never imports SwiftUI or AppKit. Everything with side effects in the core goes
through a protocol so tests can use fakes:

| Protocol | Real implementation | Purpose |
|---|---|---|
| `ProcessLauncher` | Foundation `Process` | start ssh, read stderr, observe exit, terminate |
| `PortProbe` | TCP connect to `127.0.0.1:port`; owners from `lsof`, off the main thread | readiness, "port already in use" |
| `NetworkProvider` | app `SystemNetwork`: CoreWLAN `ssidData()` (needs Location access); gateway from the core's `SystemGateway`: SystemConfiguration `State:/Network/Global/IPv4` (router, primary interface; one `SCDynamicStore` session, created at the first read), `sysctl` ARP table (MAC) | current Wi-Fi name and gateway MAC, for the conditions (§4.1) and the fingerprint (§7) |
| `ProcessTable` | `sysctl(KERN_PROCARGS2)`, `kill(2)` | leftover tunnels (§9), port owners stopped by Force start (D31) |
| `CommandRunner` | Foundation `Process`, killed after 5 s | short helper commands (`lsof`, `ssh -V`) |
| `Scheduler` | `DispatchQueue.asyncAfter` on the main queue | current time and delays (restart delay and window, readiness checks, sleep duration) |
| `LogSink` | `EventLog` | log lines |

## 4. Tunnel lifecycle

One `TunnelController` per **port**. It runs at most one profile.

```
            start(profile)
 stopped ─────────────────► starting(candidate i) ──port ready──► running
    ▲                             │  ssh exited / skipped            │
    │                             ▼                                  │ ssh exited on its own
    │                    next candidate…                             ▼
    │                             │ none left             autoRestart? ──no──► failed(reason)
    │                             ▼                                  │yes
    │                       failed(reason)              network same & not suspended?
    │                                                                │yes          │no (changed)
    │                                                                ▼             ▼
    │                                                         reconnecting    cut(networkChange)*
    │                                                       (= starting again, D9 applies)
    │
    └── stop() from any state (kills ssh, no relaunch)
        cut(reason) from any active state (kills ssh, no relaunch)
```
`*` only if `cutOn.networkChange` is true; otherwise it relaunches normally.

States exposed to the UI:

| State | Menu text |
|---|---|
| `stopped` | `Off` |
| `starting(host)` | `Connecting to <host>…` |
| `running(host, since)` | `Running` |
| `reconnecting(host)` | `Reconnecting…` |
| `failed(reason)` | `Failed: <reason>` |
| `cut(reason)` | `Cut: <reason>` (e.g. `Cut: sleep > 15 min`) |

### 4.1 Start

1. If the port has a running profile, stop it first (D5).
2. Check the port is free (`PortProbe`). If something else listens, fail with
   `Port <n> already in use` (+ the owning processes from
   `lsof -nP -iTCP:<n> -sTCP:LISTEN -Fpcn`, keeping those bound to `127.0.0.1` or to all
   addresses, i.e. the ones a connection to `127.0.0.1:<n>` reaches). `lsof` runs on a
   background queue and is killed after 5 s (every helper command has that timeout); the
   tunnel shows `starting` meanwhile.
3. For each candidate in order:
   - If the candidate has a network condition (`whenNetwork`) and the current
     network does not match, or is unknown: log `skipped` with the reason, next.
   - Launch ssh (§5). Wait until **either** the port accepts a TCP connection
     (checked every 200 ms for 2 s, then every second: a password dialog may last
     minutes) **or** ssh exits.
   - Port ready → check with `lsof` that this ssh is the process listening (another
     program may have taken the port while ssh was authenticating; ssh then cannot bind
     it). Another process (or none visible) → stop ssh, `failed("Port <n> already in
     use…")`. `lsof` failed → accepted, with a warning in the log.
   - Port ready and owned by this ssh → `running`. Record the network fingerprint (§7)
     and the candidate used.
   - ssh exited → log exit code and stderr, try next candidate.
   - There is no app-side timeout while ssh is alive: ssh's `ConnectTimeout` bounds
     the network part, and a password dialog may legitimately wait for the user.
4. No candidate left → `failed("all candidates failed")`. No retry (D9).

### 4.2 Unexpected exit while running

1. If the app is suspended while asleep, queue the event and handle it on resume (§6.3).
   If it is suspended because the network path is unsatisfied: with `autoRestart`,
   `cut(networkLost)` at once, and the exit is handled (steps 3–5) when the network is
   back; a cut or a dismiss meanwhile drops it. Without `autoRestart`,
   `failed("ssh exited (code n) without network")` at once.
2. If `autoRestart` is false → `failed("ssh exited (code n)")`.
3. If the current fingerprint differs from the recorded one and `cutOn.networkChange`
   is true → `cut(networkChange)`.
4. Restart guard (D24) exceeded → `failed("restart loop")`.
5. Wait `restartDelaySeconds` (D25). If another process listens on the port by then →
   `failed("Port <n> already in use…")` (no loop; a Force start frees it, D31). Else run
   §4.1 step 3 again (all candidates, from the first) in state `reconnecting`.

### 4.3 Stop / cut

Send SIGTERM to ssh's process group (each ssh is started in its own group, so its
ProxyCommand and an open askpass dialog go too: ssh killed during authentication does not
stop its ProxyCommand); if ssh is still alive after `stopGraceSeconds` (default 3), SIGKILL
to the group. The exit of ssh is reported once its stderr reached EOF, but at most 1 s
after the process exited (a surviving descendant may hold stderr open).
Mark the exit as expected so §4.2 is not triggered.

## 5. SSH command

```
<sshPath> -D 127.0.0.1:<port> -N
    -F ~/Library/Caches/Giftunnel/ssh/<default.conf | <hash>.conf>
    -o ConnectTimeout=<candidate.connectTimeoutSeconds ?? defaults.connectTimeoutSeconds>
    [-o BatchMode=yes]                        when interactive == false
    [-o PreferredAuthentications=publickey]   when autoRestart == true
    -- <host>
```

The `-F` file, written by the app (`SSHConfigFile`), holds the options that are the same
for every tunnel, then the standard config files, or the candidate's `configFile`
instead of them (as `ssh -F <configFile>` would):

```
ExitOnForwardFailure yes
ControlMaster no
ControlPath none
ServerAliveInterval <defaults.serverAliveInterval>
ServerAliveCountMax <defaults.serverAliveCountMax>
Include ~/.ssh/config                     default.conf
Include /etc/ssh/ssh_config
Include "<configFile, ~ expanded>"        <hash>.conf, instead of the two lines above
```

- Built as an argument array (never through a shell).
- `-D` and `-N` come first, so the port is the first thing `ps` shows; then `-F`, then
  the options of the profile and the candidate.
- `-D 127.0.0.1:<port>` binds localhost only.
- `--` + validation (host must not start with `-`, no whitespace) prevents option injection.
- `ExitOnForwardFailure yes` makes ssh exit if the port cannot be bound.
- `ControlMaster no` + `ControlPath none`: never use or create a multiplexed connection,
  so the ssh process launched by the app is always the one serving the port (D2), even
  if `~/.ssh/config` enables `ControlMaster`/`ControlPersist`.
- ssh keeps the first value it reads: command-line `-o` options, then the options of the
  `-F` file (before any `Host` line: every host), win over the included files.
- `ssh -F` replaces both `~/.ssh/config` and `/etc/ssh/ssh_config`: the file includes
  them again. ssh passes `-F` to the ssh it runs for a `ProxyJump`, not the `-o`
  options: a jump gets the options of the file (`ServerAlive*`, no multiplexing), not
  `ConnectTimeout`, `BatchMode` or `PreferredAuthentications`. A `ProxyCommand` gets
  neither (as before).
- One file per include choice: `default.conf`, or `<hash>.conf` for a `configFile`
  (FNV-1a 64 bits of its path, `~` expanded, in hex). Folder 0700, files 0600. In
  `Caches`: made again before each launch, so macOS may empty it. Its path must have no
  whitespace (else the candidate fails): for a `ProxyJump`, ssh runs
  `ssh -F <file> -W …` through `sh -c` without quoting the path (a path under
  `Application Support` would be split at the space). A file is
  written before each launch when its content differs (a change of
  `serverAliveInterval` / `serverAliveCountMax` applies at the next start). At app
  launch, the `.conf` files no candidate uses are removed.
- A `configFile` that is not a readable file, or a `-F` file that cannot be written,
  fails the candidate (logged; the next candidate is tried), as `ssh -F` fails on a
  missing file (`Include` would skip it silently).
- Requires OpenSSH ≥ 7.3 (2016: `Include`).
- stdin = `/dev/null`, stdout discarded, stderr read line by line into the log.

Environment = the app environment plus:

| Variable | Value | Note |
|---|---|---|
| `SSH_ASKPASS` | path of `Contents/MacOS/giftunnel-askpass` | |
| `SSH_ASKPASS_REQUIRE` | `force` | OpenSSH ≥ 8.4; ignored by older versions |
| `DISPLAY` | `:0` if not already set | makes older OpenSSH use askpass when there is no tty |
| `GIFTUNNEL_ASKPASS_CANCEL_LINE` | `giftunnel-askpass: cancelled by the user (<token>)` | Cancel abandons the start (§5.1); random token per launch |
| `GIFTUNNEL_ASKPASS_TOKEN` | the same token | names the tunnel when askpass asks the app (§5.1) |
| `GIFTUNNEL_ASKPASS_SOCKET` | the control socket (§12) | where askpass asks |

`SSH_AUTH_SOCK` is inherited (the macOS ssh-agent socket is provided by launchd to GUI apps).

At app start, run `<sshPath> -V`, log the version string. OpenSSH ≥ 7.3 is required
(`Include`, `ProxyJump`); the version is not checked.

### 5.1 Askpass helper (`giftunnel-askpass`)

- Called by ssh as `giftunnel-askpass "<prompt>"`.
- Shows a small AppKit dialog (activation policy `.accessory`, brought to front):
  - `SSH_ASKPASS_PROMPT=confirm` → message + OK / Cancel, no text field.
  - `SSH_ASKPASS_PROMPT=none` → information only, OK.
  - a yes/no question (prompt contains `(yes/no`, e.g. unknown host key
    `Are you sure you want to continue connecting (yes/no/[fingerprint])?`) →
    message + Yes / No buttons, no text field; **No** is the default button (Return), so
    accepting an unknown host key is a deliberate click; prints `yes` or `no`, exit 0.
  - otherwise → message + `NSSecureTextField` + OK / Cancel.
- OK → print the answer (a password; nothing for a confirmation or an information) to
  stdout, exit 0. Cancel → exit 1.
- Cancel abandons the whole start (the user's choice, not a failure): askpass writes the
  line given in `GIFTUNNEL_ASKPASS_CANCEL_LINE` on stderr (ssh's stderr, read by the app)
  and sends SIGTERM to its process group (ssh, its ProxyCommand, itself), so ssh does not
  ask again. On that line followed
  by the exit, the tunnel goes back to `stopped`: no other candidate, no alert. Without
  the variable (askpass not launched by a Giftunnel tunnel), Cancel only exits 1.
  The line ends with a random token, new for each ssh launch: a server banner (also
  written on ssh's stderr) cannot fake a cancel.
- The choice of the dialog is `AskpassMode` in `GiftunnelAskpassKit` (unit tested), a
  library shared with `GiftunnelCore` so the helper does not embed the core.
- Never logs the answer. The app logs each prompt with its place, never the answer
  nor ssh's text (§10): `password asked`, `password answered`, `yes/no question asked`,
  `confirmation asked`, `information shown`, with `(dial)` or `(term)`.

Prompts in the terminal. Before its dialog, askpass asks the app over
the control socket (`GIFTUNNEL_ASKPASS_SOCKET`, request `askpass` with the launch's
`GIFTUNNEL_ASKPASS_TOKEN`, the mode and ssh's text) where the prompt goes:
- the app finds the tunnel by its token; a `giftunnel start` / `restart` / `start --force`
  waiting for that profile with a terminal (stdin is a tty, `/dev/tty` opens, no
  `--no-wait`, no `--dialog`) gets it: the app sends `{"prompt":{id, profile, mode,
  text}}` on that command's connection, the command reads `/dev/tty` and replies
  `{"reply":{id, answer}}` (no answer: cancel), then gets its final answer as usual;
- askpass gets `answer` (prints it, exit 0), `cancel` (the Cancel above, its cancel line
  followed by ` in the terminal`: logged `(term)`), or `dialog`: no such command, the
  command already gone, the app unreachable, an unknown token. Never both at once.
- In the terminal: `[profile] ` before ssh's text; a password without echo, read by
  `readpassphrase(3)` (at most 1023 bytes; Ctrl-D = empty): the echo comes back on
  Ctrl-C, `kill`, a closed terminal (the command then dies of that signal, a calling
  script stops too) and Ctrl-Z (after `fg`: no echo, the question again); yes/no: empty or `n` = `no`, `y` = `yes`, else as typed (a fingerprint);
  confirmation `[y/N]`: `y` = OK, else Cancel; information: printed. Ctrl-C, or the
  terminal closed, while a prompt is shown = Cancel.
- The command's 30 s wait stops while a prompt is shown, and starts again after each answer.
- Menu, auto restart, auto connect, `restart-all`, `wait`: the dialog, as before.
- A dialog answered (OK, Yes, No) is told to the app too (`answered`), for the log.
- The relay (`PromptRelay`) is in the core, unit tested; the messages askpass shares
  with the core (`AskpassRequest`, `AskpassReply`) are in `GiftunnelAskpassKit`.

### 5.2 Hosts from `~/.ssh/config`

- `SSHConfigAliases`: reads `~/.ssh/config`, collects names from `Host` lines
  (keyword case-insensitive, `Host a b` and `Host=a` forms), skips patterns containing
  `*`, `?` or `!`. `Include` is **not** supported (not needed); log a
  warning if an `Include` line is found.
- A candidate with a `configFile`: the Settings host picker shows that file's aliases
  (read the same way, `Include` not followed), then those of `~/.ssh/config`; choosing
  one of the latter also sets the config back to `~/.ssh/config` (the host goes with
  its config). Read when first shown, again each time the window opens.

## 6. System events and cut policy

### 6.1 Sources (app target, `SystemEventMonitor`)

| Event | Source | API status |
|---|---|---|
| will sleep / did wake | `NSWorkspace.willSleepNotification` / `didWakeNotification` | documented |
| user switch out / in | `NSWorkspace.sessionDidResignActiveNotification` / `sessionDidBecomeActiveNotification` | documented |
| screen locked / unlocked | `DistributedNotificationCenter` `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked` | undocumented, widely used |
| screensaver start / stop | `DistributedNotificationCenter` `com.apple.screensaver.didstart` / `didstop` | undocumented, widely used |
| network path | `NWPathMonitor` (debounced 2 s) | documented |

They are translated to `SystemEvent` values and passed to `SystemEventHandler` (core):
it debounces the path updates (except the first one), applies `CutPolicy` (pure),
suspends the supervisor (§6.3) and runs the auto connect retries (§6.4, §6.5).

### 6.2 `CutPolicy` (global, from `cutOn`)

| Event | Cuts all active tunnels when |
|---|---|
| wake after sleep of duration d | `sleepLongerThanMinutes != null` and d > value (0 = any sleep) |
| screen locked | `screenLock == true` |
| screensaver started | `screensaver == true` |
| user switched out | `userSwitch == true` |
| fingerprint differs from the one recorded at `running` | `networkChange == true` |
| ssh exits while there is no network (§4.2) | always, that tunnel only, with `autoRestart` (not a `cutOn` setting); relaunched when the network is back |

"Active" = `starting`, `running`, `reconnecting`. A cut kills ssh, sets `cut(reason)`,
and the user must restart manually (D11), unless the profile has `autoConnect` (§6.4) or
the cut is `networkLost`. Cuts apply to all profiles, with or without
`autoRestart`.

There is no public API telling a normal sleep from a "standby"/hibernation; the sleep
duration (time between will-sleep and did-wake) is the criterion.

### 6.3 Suspension

- Between will-sleep and did-wake, and while the network path is unsatisfied, the
  supervisor is **suspended**. Asleep, unexpected ssh exits are queued, not acted upon.
  Without network, an exit is shown at once: `cut(networkLost)` with `autoRestart`
  (relaunched when the network is back), `failed` without (§4.2).
- On did-wake: apply the sleep rule first. If not cut, wait for a satisfied network
  path reported **after** the wake (max 30 s), apply the network-change rule, then
  process queued exits (§4.2). The path state from before the sleep is stale (Wi-Fi
  may not have its address yet): pending path updates are dropped at will-sleep.
  After 30 s without a new update, the rule is applied if the path is satisfied;
  otherwise the supervisor stays suspended until the path is satisfied.
- Screen unlocked or switched back to this user while still asleep (did-wake missed):
  the wake sequence runs then, so the supervisor does not stay suspended.
- A transient Wi-Fi drop that comes back with the same fingerprint is not a change.

### 6.4 Auto connect: retry on reconnect (profile option `autoConnect`, D32)

Off by default, per profile (config or Settings); requires `autoRestart` (which relaunches
a tunnel whose ssh dies while running) and `interactive: false` (public keys only: an
automatic start never opens a password dialog). Several profiles of a port may have it:
one of them starts (§6.5).
A **reconnection** is:

- the network path becomes satisfied after being unsatisfied, or the fingerprint changes
  (not the first path received at startup);
- the end of the wake sequence (§6.3), once the network is back;
- screen unlocked, or switched back to this macOS user (with a satisfied path, not
  asleep, not waiting for the network after a wake).

On a reconnection, after the network-change rule (a tunnel just cut is retried too),
every port in `failed` or `cut` whose profile (from the current config) has
`autoConnect` is started once. Skipped: a profile no longer in the config, a
profile moved to another port (starting it there would stop the profile running on that
port, D5), a profile without the option, and a port held by another process
(that needs a Force start, D31). A failed retry stays in alert until the next
reconnection: no loop.

Every 10 min (fixed, from the app launch), the same retry runs once more, with the same
skips (a profile moved to another port is not logged again), so a tunnel comes back
after an outage the Mac does not see (the box loses internet, the Wi-Fi stays up).
Not while asleep, without network or waiting for it after a wake, nor while the screen
is locked, the screensaver runs or another user is active: a tunnel cut by such an
event is retried when it ends (a reconnection), never during it. Log: `retry every 10 min`.

### 6.5 Auto connect: start at launch

When the app launches, **at login** (launch at login on, D17) **or by hand** (Finder,
`open`, the command line), every profile with `autoConnect` starts, except those the
user stopped. Quitting the app is not a stop: the next launch brings those tunnels back.

- **One per port.** Several profiles of a port with `autoConnect`: the one started by
  hand last on that port (remembered in `state.json`), else the first in profile order.
  If the user stopped that one, nothing starts on the port (another profile does not
  take its place). Start all ⏻ (D36) follows the same choice for a port where none of
  them is active, stops included.

- **Stop is remembered.** An explicit Stop of an `autoConnect` profile (menu click,
  `giftunnel stop`, Stop all, Stop all ⏻, `giftunnel auto off`) is saved in `state.json`;
  that profile does not start at the next launch. A manual start of it (Start, Restart, Retry, Force start) clears the
  mark. Starting another profile on its port (a switch) stops it the same way. Not a stop: Quit, logout, shutdown, system cuts (the profile stays in alert and
  is retried on reconnection, §6.4). A profile removed or renamed loses its mark.
- **Network first.** The starts wait for a satisfied network path (no attempt, no alert
  meanwhile), without a time limit. A pending start is dropped when the user starts or
  stops that port by hand meanwhile.
- The log says "start at launch" for these starts.

## 7. Network conditions and fingerprint

The current network is read when needed (no cache):
- **Wi-Fi name**: SSID of the Wi-Fi interface, as bytes (CoreWLAN `ssidData()`). Needs
  Location access (macOS rule); unknown when refused, Wi-Fi off or not connected.
- **Gateway**: router of the default route and primary interface (SystemConfiguration
  `State:/Network/Global/IPv4`, read by `SystemGateway` in the core through one session
  created at the first read); its MAC from the ARP table (`sysctl` `NET_RT_FLAGS`,
  `RTF_LLINFO`, no subprocess). Not identified when there is no IPv4 default route, the
  primary interface is a VPN (`utun`, no MAC), or the ARP entry is missing.

For the Settings window and `giftunnel networks`, `NetworkNow` (core) holds both values
and the link of the router (`Wi-Fi`, or the interface's name): it marks the current
network and gives the proposed names below.

Named networks (`networks` in `profiles.json`, CONFIG.md): a name (the Wi-Fi name
rule: 1 to 32 bytes in UTF-8, any character) for one test:
- **Router** (`gatewayMac` = a MAC): true only if the current gateway MAC is this one,
  whatever the link (the same box over Wi-Fi or cable).
- **Wi-Fi** (`gatewayMac` = `*`, with `ssid`): true only if the current Wi-Fi name has
  exactly these bytes (UTF-8, case-sensitive, no trimming), whatever the router (e.g.
  eduroam on any campus).
- Unknown current value → false: the candidate is skipped, the log says why
  (`Wi-Fi name unknown (Location access refused)`, `gateway not identified`,
  `not on network "home" (router)`).

A candidate has at most one condition, `whenNetwork: "<name>"`. The name is the link
between the rules (candidates) and the network: renaming a network or giving it a new
router MAC changes one entry. A network may exist without being used.

Names proposed when a network is created (Settings and command line): the current Wi-Fi
name as it is, then `-2`, `-3`… when taken (cut to stay within 32 bytes); on a cable, no
proposal (a name is typed).

Fingerprint = the gateway MAC (or "not identified"), recorded per tunnel when it reaches
`running`. A new start (Start, Retry, start at launch, retry on reconnect) forgets
the one of the previous run: until `running`, no network change can cut it. Change (`cutOn.networkChange`): another MAC, or identified ↔ not identified.
Not identified twice = no change (limitation: a network change under a VPN started
before the tunnel is not seen). Ethernet and Wi-Fi on the same box have the same
gateway MAC: no change. A transient drop that comes back to the same gateway is not a
change.

ARP entry missing right after a switch: when a satisfied path has a gateway IP but no
MAC yet, the event handler reads it again every second, up to 5 s, before applying the
network-change rule; still missing → not identified.

Logs show the fingerprint as `en0 gateway aa:bb:cc:dd:ee:ff`, `utun4 gateway not
identified` or `none`.

## 8. UI

### 8.1 Menu bar icon

Four template images in `Resources/Icons/`: 18×18 SVG, one colour on a transparent
background (macOS only uses the alpha channel and tints them for light and dark mode and
for the highlight). `make` copies them to `Contents/Resources/Icons/`; the app loads them
with `NSImage`, sets `isTemplate` and a size of 18×18 pt. A missing file falls back to an
SF Symbol (`network` for idle, connecting and running, `exclamationmark.triangle` for
alert). The idle icon is drawn at 50 % opacity (grey).

| Icon | File | Condition (priority order) |
|---|---|---|
| alert | `StatusAlert.svg` | at least one port in `failed` or `cut`, not yet acknowledged (D26) |
| connecting | `StatusConnecting.svg` | at least one tunnel `starting` / `reconnecting` (even if another one is `running`) |
| running | `StatusRunning.svg` | at least one tunnel `running` |
| idle | `StatusIdle.svg` | otherwise |

The app icon (Dock while Settings is open, Finder) is the running glyph on a rounded
square, drawn at build time by `scripts/make-app-icon.swift` from `StatusRunning.svg`,
then converted by `iconutil`.

### 8.2 Menu

One line per profile, in config order: a status dot, the profile name, and its port in a
column (D29):

```
🟢   frontdoor  ⏻    8080           ⌘1   (running through its first candidate)
⚪   cluster         8080           ⌘2   (off, same port as frontdoor)
🟢 ⎇ jump            8081           ⌘3   (running through a fallback candidate)
🟡   lab  ↻          8082           ⌘4   (connecting / reconnecting)
🟠   backup          8083           ⌘5   (cut by a system event)
🔴   nas             8084           ⌘6   (failed)
─────────────
Stop all                            (⌥: Restart all)
Start all ⏻                         ⌃⌥⌘G (if set)   (or Stop all ⏻)
Dismiss all alerts
─────────────
Settings…                           ⌘,
✓ Launch at login                   (same toggle as Settings › General)
Quit (stops all tunnels)            ⌘Q
```

| Dot | States | Click | With ⌥ held |
|---|---|---|---|
| 🟢 | `running` | Stop | ♻️ Restart |
| 🟡 | `starting`, `reconnecting` | Stop | ♻️ Restart |
| ⚪ | `stopped` | Start (stops the profile running on the same port first, D5) | — |
| 🟠 | `cut` (system event, not an error) | Dismiss (back to Off, clears the alert) | 💫 Retry, or 💢 Force start if another process listens on the port (D31) |
| 🔴 | `failed` (port in use, connection failure, restart loop) | Dismiss | 💫 Retry, or 💢 Force start if another process listens on the port (D31) |

- The dots and the ⌥ symbols are Unicode emoji, so they keep their colour in the native
  menu. The cause of a failure is in the tooltip and the log, not in the colour.
- A profile no longer in the config but still running keeps its 🟢 dot (the tooltip tells).
- After the name, one symbol for the profile options: `↻` = `autoRestart`, `⏻` =
  `autoRestart` + `autoConnect` (which requires `autoRestart`); spelled out in the
  tooltip.
- The first nine lines have the shortcuts ⌘1…⌘9 (click), ⌥⌘1…⌥⌘9 (⌥-click).
- The config and log files are opened from the Settings window (config: bar at the top;
  log: General › Logs). Above the profile lines, when needed: "⚠ <file> changed on disk —
  Open Settings…" when a config file was edited on disk (a warning only: the file is
  loaded in Settings), "✎ Unsaved changes — Open Settings…" while pending changes are
  left (§8.3, §12), and "⚠ Error in <file> — Open" with the error when a config file is
  invalid. Without profiles: "No profile — add one in Settings".
- "Stop all" stops every active tunnel and clears the alerts; with ⌥, "Restart all"
  restarts the active tunnels with the current config. "Dismiss all alerts" only dismisses
  every 🟠 / 🔴 line.
- "Start all ⏻ / Stop all ⏻" (D36) acts on the profiles with ⏻ Auto connect only: if at
  least one of them is not active (⚪, 🟠 or 🔴), it starts every one that is not
  active; when all of them are active (🟢 / 🟡), it stops them all, and that stop is
  remembered like a manual Stop (no start at the next launch, §6.5). Disabled when no
  profile has Auto connect. Same action: the global shortcut
  `toggleAutoConnectShortcut`, shown next to the item. The command line says which
  way: `giftunnel auto on` (start those not active) / `auto off` (stop them all).
- Whether the port of an alert line is in use is checked when the menu content is
  rebuilt (on every tunnel state change). Each global item is disabled when there is
  nothing to act on.
- After the dot of a running line, `⎇` = through a fallback candidate (an earlier
  candidate of this start or relaunch failed; a candidate skipped by its network
  condition does not count); nothing when through the first candidate tried. The candidate itself is in the
  tooltip. Every line keeps a slot as wide as `⎇` (padded with hair spaces), so the names
  stay aligned.
- The menu font is proportional and a SwiftUI menu item has no tab stops: the port column is
  obtained by measuring each text in the menu font and padding with spaces, then hair
  spaces (U+200A).
- The tooltip of a line gives the details: port, candidate in use (`profile → candidate`),
  state text (`Running`, `Failed: …`, `Cut: …`).
- A profile no longer in the config whose tunnel is not stopped stays listed until stopped
  (in alert: until dismissed). `giftunnel stop` / `dismiss` then answer
  `<profile>: stopped (no longer in the config)` / `<profile>: alert dismissed (no longer in
  the config)`.
- `autoRestart` is edited in the Settings window or with `giftunnel update --[no-]auto-restart`, never from the menu.

### 8.3 Settings window (tabs)

At the top, above the Profiles, Networks and General tabs: the path of the tab's file
(`profiles.json` for Profiles and Networks, `config.json` for General, not editable) with Open and Show in Finder. Reload
and Save, at the bottom, act on that file only.

| Tab | Content |
|---|---|
| Profiles | list (ordered, drag to reorder; + new, − delete, duplicate (named `<name>-copy`, or the first free `<name>-copy-2`…); Import… picks a file, in `profiles/` first, and adds its profile, asking for another name only when its name is taken; Export… writes the selected profile as shown to `profiles/<name>.json`, asking before replacing, §9); editor: name (prefilled with the first host, must be unique; only letters, digits, `.`, `_`, `-`, not starting with `-`, at most 24 characters: a longer one is typed as is and reported until shortened), port (default 8080, 1024–65535), ↻ Auto restart, ⏻ Auto connect (only with Auto restart and without Interactive), Interactive, candidates (ordered; ssh config menu before the host: `~/.ssh/config` (standard) or Choose a file… (`configFile`, §5); host picker from the file's aliases then `~/.ssh/config`'s, a host of the latter also sets the config back to `~/.ssh/config`; "Only on" menu: Any network (`globe`) · the named networks (`wifi.router` for a router, `wifi` for a Wi-Fi), "(current)" on those matching now · Add a network… (the sheet of the Networks tab; the host goes on the new network); `connectTimeoutSeconds`). Wi-Fi proposals need Location access; without it, a typed name only, with a hint |
| Networks | the named networks (`networks` of `profiles.json`), symbol `wifi.router` (router) or `wifi` (Wi-Fi, any router), with the candidates using each; the one matching now is marked "current" with its link (via Wi-Fi, via the interface's name). Edit… (the add sheet below, filled with the network: a Wi-Fi can become the current router, a router (its MAC kept) a Wi-Fi, the name changed with every candidate following; for the current router seen over Wi-Fi, its Wi-Fi name is proposed for both). Router: its MAC, Use current router (replaces its MAC). Wi-Fi: its name, flagged when no longer known by macOS (never removed). Forget: removes the network, after a confirmation listing the candidates using it; they are kept with its name, invalid (Save refused) until given another "Only on" in Profiles. Add a network… (same sheet as the Profiles tab): the Wi-Fi name, typed or picked in Known (the current Wi-Fi and those known by macOS, not named yet); when the router is identified and the Wi-Fi name is empty, the one it is reached over, or it is reached over cable, Match by: Wi-Fi name, any router (the default) or This router (its MAC, read, never typed; the default on cable); the name (proposed, §7). Adding the Wi-Fi the current router is reached over while that router is named, or the reverse, is allowed and reported (both would match there). Never changes macOS settings. Saved with the Profiles tab (`profiles.json`) |
| General | launch at login (toggle, applies at once, same as the menu item; "Open Login Items" when macOS waits for approval); cuts (`cutOn` toggles, sleep threshold or never); Notifications (main toggle, then connected, failed, cut; §8.4); SSH (path + detected version, connect timeout, ServerAlive interval/count, stop grace); Auto restart (delay, restart guard); Logs (folder: click shows it in the Finder, Choose… picks another, Default; `maxLines`; Open giftunnel.log) ; Start all ⏻ / Stop all ⏻ shortcut: shown as ⌃⌥⌘G (none by default; ⌃⌥⌘G suggested), Record… opens a sheet: press the keys (at least one of ⌃ ⌥ ⌘; a macOS shortcut never reaches the sheet: macOS acts, the sheet stays empty), press them again to test ("received by Giftunnel", nothing is started or stopped; if another app reacts instead, it holds the same keys), OK; Clear removes it; saved with config.json, active once saved; Command line: the `giftunnel` link (Install, Replace, Remove) and the completion lines (§12). Number fields (here, and port and connect timeout in Profiles) stay within the limits of CONFIG.md: a value over the maximum becomes the maximum as it is typed, one under the minimum becomes the minimum when the field is left (or Return) |
| Help | menu bar icons, line dots and symbols, shortcuts, Start all ⏻, the profiles.json status icons (§8.3), and the life-cycle diagram (states and transitions, §4) with its table on the right (actions, automation, events; hovering a key or a row highlights its arrows and boxes). The window is larger on this tab and grows around its centre, so the tab bar does not move |
| About | app icon, name, version, and where the name comes from: "Giftunnel" written once with braces by importance: gift (above), G + if + tunnel ("Graphical interface tunnel"), then gif and tun; a line for each, in the green of the app icon. Its tab icon is the menu bar icon |

The window edits a copy of the config (the pending changes, shared with the command
line). Nothing is trimmed or completed when saving: invalid values are reported, never
fixed, and a save with a problem is refused.

**General tab** (`config.json`): Save (⌘S) writes the file and applies it; Reload reads
it again and applies it (the tab's unsaved changes are dropped). When the file changed on
disk (or is invalid there), the footer says so and Save becomes **Overwrite**: it replaces
the file with the tab (without changes: puts back the config in use).

**Profiles and Networks tabs** (`profiles.json`): three versions are compared
(`ProfilesSync`): the reference (the config in use), the pending changes, and the file on
disk, read again whenever it changes. A pending profile is matched to the reference by an
identity kept in memory only (never written: a rename here keeps it); a profile of the
file by its name, or, when the reference one is gone from the file, by being equal to it
except the name (renamed by hand). Networks by name. Each row gets at most one status
icon (trailing, before the port; tooltip); a problem to fix has its own red octagon
(`exclamationmark.octagon.fill`, also in the editor and the footer):

| Status | Symbol | Colour | `giftunnel diff` |
|---|---|---|---|
| edited here, not saved | `macwindow` + a thick ring | teal | `edited` |
| new here, not saved | `macwindow` + `plus.circle.fill` | teal | `new` |
| deleted here, not saved (name struck through) | `macwindow` + `xmark.circle.fill` | teal | `deleted` |
| changed in the file | `doc.fill` + a thick ring | yellow | `disk` |
| only in the file (name in italics) | `doc.fill` + `plus.circle.fill` | yellow | `disk only` |
| deleted from the file | `doc.fill` + `xmark.circle.fill` | yellow | `disk deleted` |
| changed here and in the file, apart (or deleted on one side, changed on the other) | `macwindow` and `doc.fill` together | orange | `conflict` |

The symbol tells where the change was made (the window: here; the document: the file),
the badge what it is; the badge is cut out of the symbol, so the row shows through.

Changed on both sides to the same content shows as changed here. A profile deleted here
or only in the file has a row after the pending ones; selected, it shows read only (its
file and in-use versions). Footer: **Reload All** reads the file and applies it (asks
first when there are unsaved changes); **Save All** (⌘S) writes the pending version of
what changed here and the file's version of what changed there, and applies the result;
it is refused while a conflict is left (the footer counts them). Only the order changed:
the footer says "Order changed", saved by Save All. Under the editor of a profile with a
status (and in the read-only view): **Reload Profile** takes the file's version of that
profile only, pending and in use (a profile new here goes; one only in the file comes
in, after its predecessor in the file); **Save Profile** reads the file again, changes
only that profile in it (in place; a new one after its predecessor in the pending list,
else first; a deleted one removed) with the networks it uses, validates, writes, and puts
that profile only in use. A conflict is resolved by either: Save keeps yours, Reload
takes the file's. Networks have the same statuses and Save Network / Reload Network. "−"
deletes a profile in the pending changes only. While `profiles.json` is invalid on disk,
there is no disk status and no Save or Reload of one profile: the footer says so, Save
All becomes **Overwrite** (the tab replaces the file), Reload All reads it again.

Closing the window (⌘W or Escape, not in a sheet) keeps the draft (it is shared with the command line, §12); the menu shows "Unsaved changes" until it is saved or reloaded. "+" adds a profile named
`new-1` (the first free `new-N`; several may wait, like `giftunnel new`). The name is
prefilled: while it is automatic (`new-N`, never edited by hand), empty, or equal to the
first host, it follows the first host. A name typed by hand, even `new-3`, is no longer
automatic; a saved or loaded profile has no automatic name. While the window
is open the app shows a Dock icon: a menu bar app cannot otherwise take the focus.

Fields only accept characters of their format (digits for numbers, no whitespace in a
host). Invalid values are shown inline and not
saved. Changing a running profile applies at its
next start, except `autoRestart` which applies immediately.

### 8.4 Notifications

Off by default (`notifications.enabled`, Settings › General). On, macOS notifications tell
what happens to a tunnel **without the user**: a ↻ relaunch, a ⏻ auto connect (launch,
login, reconnection, alert retry), a system event (`cutOn`). Three sub settings, on by
default, choose the outcomes:

| Setting | When | Title | Body |
|---|---|---|---|
| `connected` | an unattended attempt reaches Running | 🟢 `<profile> (<port>)` connected | Running via `<host>` |
| `failed` | an unattended attempt ends in Failed, or a tunnel dies on its own and is not relaunched (also without network) | 🔴 `<profile> (<port>)` failed | the reason |
| `cut` | a tunnel is cut, including by a lost network | 🟠 `<profile> (<port>)` cut | Cut: `<reason>` |

An attempt started by someone (menu, shortcut, Settings, command line) is attended: its
outcome is not notified, since the user sees it. If that tunnel later dies on its own,
what follows is unattended again. A click on a notification does nothing special.

macOS asks for the permission once, when notifications are saved on (or at launch if
they are on). Refused, nothing is shown and a warning is logged once per launch; the
permission is changed in System Settings › Notifications › Giftunnel.

## 9. Files

| File | Owner | Format |
|---|---|---|
| `~/.config/giftunnel/config.json` | user (via app) | general settings, see `docs/CONFIG.md` |
| `~/.config/giftunnel/profiles.json` | user (via app) | profiles, see `docs/CONFIG.md` |
| `~/.config/giftunnel/profiles/<name>.json` | user (export / import) | one profile, as one entry of `profiles.json` (problems included: a way to keep an unfinished profile); the named networks its hosts use are not in it. Folder 0700, files 0600 |
| `<logs.directory>/giftunnel.log` (+ `giftunnel.log.1`), default `~/Library/Logs/Giftunnel` | app | text lines |
| `~/Library/Application Support/Giftunnel/state.json` | app | ssh processes alive (D30), profiles stopped by the user and last started per port (§6.5), see below |
| `~/Library/Caches/Giftunnel/ssh/*.conf` | app | the `-F` files of ssh (§5): `default.conf`, `<hash>.conf` per `configFile`. Folder 0700, files 0600 |

`state.json` (written by the app only; reset if unreadable or of another version):

```json
{
  "tunnels" : [
    { "arguments" : ["/usr/bin/ssh", "-D", "127.0.0.1:8080", "-N", "-F", "…/ssh/default.conf", "…", "--", "gw"],
      "pid" : 4242, "port" : 8080, "profile" : "frontdoor" }
  ],
  "lastAutoConnect" : { "8080" : "frontdoor" },
  "stoppedProfiles" : ["frontdoor"],
  "version" : 2
}
```

`stoppedProfiles` (optional, sorted): `autoConnect` profiles the user stopped (§6.5),
pruned of names no longer in the config. `lastAutoConnect` (optional): port → the
`autoConnect` profile last started by hand on it, the one that starts at launch when
several of that port may (§6.5); pruned the same way.

A record is added when ssh is launched and removed when it exits. At launch, for each
record whose pid is alive with exactly the same `arguments` (executable then argv), the
app sends SIGTERM to its process group (ssh and its ProxyCommand); a pid running another command was reused and is left alone. Then the
list is emptied.

Config handling (D33, D34), file by file:
- Missing file → create it with defaults (no profile).
- Written atomically (temp file + rename), pretty-printed, sorted keys, only values
  that differ from their default.
- Nothing is applied by itself: the app keeps what it read at launch / last reload /
  last save of each file. Reload and Save act on one file.
- Both files are watched (the **directory**, as editors may replace files, and each
  file, as others write in place): an edit shows `⚠ <file> changed on disk — Open
  Settings…` at the top of the menu and in the tab's footer. `config.json`: Save of the
  file changed or invalid on disk needs the explicit Overwrite (checked again at save
  time), Reload loads it. `profiles.json` (§8.3): Save All and Save Profile read it again
  and write the pending changes with the file's own (Overwrite only while it is invalid);
  after Save Profile or Reload Profile, the profiles in use may differ from the file: it
  stays flagged as changed until they match again.
- `$schema` is kept as read and written back; a file the app creates gets the URL of its
  schema in the repository (`ConfigFile.schemaURL`, raw file of `main`).
- Invalid file (JSON or validation, at launch or on Reload) → keep that file's previous
  content active, show `⚠ Error in <file> — Open` at the top of the menu, log the error.

## 10. Logging

Line format: time, level, source, tag (`[profile:port]` or `[system]`), message.

```
2026-11-17T18:14:02.900+01:00 INFO  (term) [frontdoor:8080] start requested
2026-11-17T18:14:03.512+01:00 INFO         [frontdoor:8080] candidate gw skipped: not on network "home" (router)
2026-11-17T18:14:04.020+01:00 INFO         [frontdoor:8080] starting ssh to frontdoor (pid 4242)
2026-11-17T18:14:05.311+01:00 INFO         [frontdoor:8080] running via frontdoor (en0 gateway 00:00:5e:00:53:01)
2026-11-17T19:02:41.877+01:00 SSH          [frontdoor:8080] Timeout, server frontdoor not responding.
2026-11-17T19:02:41.880+01:00 WARN         [frontdoor:8080] ssh exited (code 255)
2026-11-17T19:02:41.882+01:00 INFO  (auto) [frontdoor:8080] relaunching in 2 s
2026-11-17T20:30:00.004+01:00 INFO  (syst) [system] did wake after 42 min
2026-11-17T20:30:00.006+01:00 INFO  (auto) [frontdoor:8080] cut: sleep > 15 min
2026-11-17T20:31:12.500+01:00 INFO  (menu) [system] quit requested
```

Levels: `INFO`, `WARN`, `ERROR`, `SSH` (a line from ssh stderr).

Events logged: app start (version, ssh path and version), config loaded/invalid,
start/stop requests, candidate skipped/tried/failed, running (host, fingerprint),
ssh exit (code), relaunch, failure, cut (reason), sleep/wake (duration), lock/unlock,
screensaver, user switch, network change (old → new fingerprint), askpass prompts
(asked, answered, cancelled, §5.1), quit. Never log passwords or askpass answers.

Source (`LogSource`, always 6 characters, so the tags stay aligned):

| Source | The line comes from |
|---|---|
| `(menu)` | the menu bar menu |
| `(term)` | the `giftunnel` command, and a prompt asked, answered or cancelled in its terminal |
| `(keys)` | the global start/stop all shortcut (D36) |
| `(wind)` | the Settings window (Save, Reload, Save / Reload of one profile, Export, Import, launch at login, command line link) |
| `(dial)` | the askpass dialog (a prompt asked, answered or cancelled there) |
| `(auto)` | the app on its own: start at launch, retry on reconnect, retry every 10 min, relaunch, cut, start at launch skipped |
| `(syst)` | a system event observed: sleep/wake, lock, screensaver, user switch, network, a config file changed on disk, Location access changed, SIGTERM |
| 6 spaces | a consequence of a line above (ssh launched, candidate skipped or failed, running, failure, ssh's stderr, the stops of a Quit) or a note of the app (start, config loaded, shortcut active) |

`giftunnel log --profile <profile>` keeps the lines of `[<profile>:`, whatever their source.

Rotation (like logrotate, two files):
- `giftunnel.log` is the current file, `giftunnel.log.1` the previous one.
- Before writing a line, if the current file already has `maxLines` lines, it is renamed
  to `giftunnel.log.1` (replacing it) and a new `giftunnel.log` starts.
- If `maxLines` was lowered, the file renamed to `giftunnel.log.1` is trimmed to its last
  `maxLines` lines, so no file ever keeps more than `maxLines` lines after a rotation.

## 11. Security notes

- No shell: ssh is executed with an argument array.
- Host aliases validated (no leading `-`, no whitespace, no control characters) + `--`.
- SOCKS port bound to `127.0.0.1` only.
- The app never stores passwords; askpass answers are read by ssh from the helper's stdout and are never written to disk or logs.

## 12. Command line (D35)

One executable, two roles, chosen by the name it is called with:
- `Giftunnel` (the bundle executable, launched by the Finder, `open` or at login): the
  menu bar app.
- `giftunnel` (a symlink in a `PATH` folder to `Contents/MacOS/Giftunnel`): the command
  line client. Without arguments it prints the help; it never starts a second app.
  Settings › General › Command line installs it as `~/.local/bin/giftunnel` (Install,
  Replace when it points to another copy or nowhere, Remove) and shows the zsh and
  bash completion lines with a Copy button. A file there that is not a symlink is left alone.

Only one app instance runs: at startup the app takes an exclusive lock on
`~/Library/Application Support/Giftunnel/app.lock` (`flock`, released by the kernel when
the process exits; the file stays, so two instances always lock the same file). A second instance (e.g. the bundle executable run by hand) prints
"Giftunnel is already running" and exits with code 1 before touching state or tunnels.

The client talks to the running app; it never runs ssh (the app is the only owner of
the tunnels). If the app is not running, it launches its own copy: the `.app` around the executable
the link resolves to (`open -g <bundle>`; `open -g -b local.giftunnel` if that fails), and
the client waits for its socket. Never launch the app: `status`, `wait`, `quit`, `__uninstall`, `port`, `env` (they ask
the app only when it runs), `log`, `completion`, `help`, `--version`.

Protocol: Unix domain socket `~/Library/Application Support/Giftunnel/control.sock`
(mode 0600, owner only; removed when the app quits, replaced at launch when left by a
crash). One JSON request line (the command), one JSON answer line
(`exitCode`, `output` lines, `errors` lines), then the connection closes. Before the
answer, a start-like command with a terminal may get prompt lines and reply to each
(§5.1); askpass uses the same socket (request `askpass`).

| Command | Effect (same as the menu) |
|---|---|
| `status` [`--active`] [`--port <port>`] [`--names` \| `--json`] | one line per profile: dot, name, options, port, state. Filters combine: `--active` = starting, running or reconnecting; `--port <port>`; `--names` = names only, one per line. Never launches the app |
| `status <profile>` [`--json` \| `--state`] | that profile's line; `--state`: its state in one word (`off`, `starting`, `running`, `reconnecting`, `failed`, `cut`, as `state` in `--json`), for scripts; exit code from its state (below). Never launches the app |
| `wait <profile>` [`--timeout <seconds>`] | waits until the tunnel runs (default 30 s), whatever its state meanwhile; never starts it (for scripts, e.g. after an auto connect at login); exit code as `status` |
| `port <profile>` | its local SOCKS port: from the running app (config in use, then the pending changes), else from `profiles.json` (no app needed; an invalid file is reported as such). Profile names for the completion come the same way |
| `env <profile>` | `export ALL_PROXY=socks5h://127.0.0.1:<port>` for `eval` (curl, git, pip…; `socks5h`: names resolved through the tunnel). Firefox ignores it: there, SOCKS v5 host `127.0.0.1`, the port, and "Proxy DNS when using SOCKS v5" |
| `start <profile>` [`--force`] [`--no-wait`] [`--dialog`] | start (a profile in alert: start again, like the ⌥-click 💫); `--force`: SIGTERM to the program holding the port, then start (💢); a password is asked in the terminal (`--dialog`: in the askpass window, §5.1) |
| `stop` / `restart` `<profile>` (`restart`: [`--no-wait`] [`--dialog`], as `start`) | click on an active line / ⌥-click ♻️. `stop` of a profile not running: says so, exit 0; `restart` of one: "<profile> is not running (giftunnel start <profile>)", exit 1 |
| `dismiss <profile>` | dismiss an alert (🟠 / 🔴 → ⚪) |
| `stop-all`, `restart-all`, `dismiss-all` | the global menu items ("Dismiss all alerts" = `dismiss-all`) |
| `auto on` / `auto off` [`--no-wait`] | the ⏻ Auto connect profiles (D36): `on` starts those not active (waits for the outcomes like `start`), `off` stops them all (remembered like Stop). No Auto connect profile: says so, exit 0 |
| `reload` [`profiles` \| `general`] | Reload of the window: reads `profiles.json` and `config.json` again (or one of them); the pending changes of a file read are dropped (the answer says so). An invalid file: said, exit 1, the config in use is kept |
| `reload profiles <profile>…` [`--network <network>`]… | Reload Profile (and Reload Network) of each: the file's version, pending and in use |
| `settings` | open the Settings window |
| `config` [`<key>` [`<value>`]] | the settings of `config.json` (General tab) in the pending changes: all (`key  value` lines), one, or set one (then `save`). Keys as in `diff`: `defaults.*`, `logs.maxLines`, `logs.directory`, `cutOn.*`, `toggleAutoConnectShortcut`. Values: numbers within the limits (CONFIG.md), `on`/`off`, `never` for `cutOn.sleepLongerThanMinutes`, `none` for the shortcut; a bad value is refused at once, paths and macOS shortcuts at `save` |
| `launch-at-login` [`on` \| `off`] | shows the login item state, or changes it at once (no save), like the General tab toggle |
| `log` [`-f`] [`--profile <profile>`] | last 50 lines of the log file (`-f`: follow, with `tail -F`; `--profile`: only that profile's lines) |
| `quit` | quit the app (stops every tunnel) |
| `__uninstall` | hidden, for `make uninstall`: launch at login off (only the app can remove its login item), then quit |
| `completion zsh` | zsh completion script, for `eval "$(giftunnel completion zsh)"` in a file zsh reads at startup (`~/.zshrc` or a file it sources), after `compinit`; every new shell loads the installed version |
| `completion bash` | the same for bash (3.2, the one of macOS, or later): `eval "$(giftunnel completion bash)"` in `~/.bash_profile` |
| `help` [`<command>`] | usage of every command, or of one (also `giftunnel <command> --help`). The commands are described once (`CommandTable`): options checked, usage lines of the errors, help, command lists of the completions |
| `--version` | `giftunnel <version>`: the app's version, written into the bundle by the Makefile from git: `X.Y` on a clean tag `vX.Y`, else `<last tag> <branch> <commit date> <time> <short hash>` (+ ` dirty`); `GiftunnelVersion` in Info.plist (CFBundleShortVersionString: the last tag, `0.2` before the first one; CFBundleVersion: commit `YYYYMMDD.HHMM`) |

Start-like commands wait for the outcome (running, failed) up to 30 s; `--no-wait`
returns at once. The waits (these and `wait`, `ControlWaits` in the core) are answered
when the profile lines change and at their deadline; nothing polls. A password is asked in the command's terminal while it waits (§5.1);
in the app's askpass window with `--dialog`, `--no-wait`, or without a terminal.

Profile editing works on the pending changes shared with the Settings window (closing
the window keeps them; the menu shows "Unsaved changes" while they differ from the
files). `new` adds a profile to them at once, as the window's "+" does (shown in the
window, even incomplete); `save` writes them, refused while a problem is left
(`diff` lists them). Options come after the arguments.

| Command | Effect |
|---|---|
| `new` [`--name <name>`] [`--port <port>`] [`--[no-]auto-restart`] [`--[no-]auto-connect`] [`--[no-]interactive`] | add a profile to the pending changes: port 8080 unless `--port`, no host yet; named `<name>` (valid and free), else `new-1` (first free `new-N`, automatic: it follows its first host, §8.3). Prints its name and what to do next (`update <name> host <host>`, then `save`) |
| `update <profile>` [`--name <name>`] [`--port <port>`] [`--[no-]auto-restart`] [`--[no-]auto-connect`] [`--[no-]interactive`] [`--at <position>`] | change a profile in the pending changes (`--name`: rename; `--at`: its place in the list, 1 = first, past the end = last, as dragging it in the window) |
| `update <profile> host <host>` [`--config-file <file>` \| `--no-config-file`] [`--when-network <network>` \| `--any-network`] [`--timeout <seconds>`] [`--at <position>`] [`--remove`] | add the host (last, or at `--at`, 1-based), or change it if the profile has it (ssh config file, condition, timeout, `--at` moves it), or `--remove` it. `--config-file`: read instead of the standard ssh config files (§5; a relative path is made absolute from the command line's folder, `~` is kept); `--no-config-file`: the standard files. `--when-network`: a named network (`networks add-current` / `networks add` create them); `--any-network`: no condition. The name follows the first host as in the window (§8.3); the answer says so |
| `update <profile> --delete` | remove the profile from the pending changes |
| `duplicate <profile>` [`--name <name>`] | Duplicate of the window: a copy after it, named `<profile>-copy` (or the first free `-copy-N`), or `--name` |
| `export <profile>` [`--to <file>`] [`--force`] | write the profile as shown in the pending changes (problems included) to `~/.config/giftunnel/profiles/<profile>.json`, or `<file>`; an existing file is replaced only with `--force`. To print it: `show <profile> --json` (same JSON) |
| `import <file> \| <name> \| -` [`--name <name>`] | add the profile of a file (read by the command line; a bare name: `profiles/<name>.json`; `-`: stdin) to the pending changes. Its name, or `<name>`, must be valid and free: a taken name is refused (`--name`). A host's named network missing from the config is imported as is and reported as a problem (Save refused until fixed) |
| `show <profile> [--json]` | the profile as in the pending changes |
| `diff` | the statuses of profiles.json, one line each with its word (`edited`, `new`, `deleted`, `disk`, `disk only`, `disk deleted`, `conflict`; `order` when only the order changed; networks as `network <name>`; §8.3), the pending changes of config.json, then the problems |
| `save` [`--overwrite`] | Save All of the Profiles tab (refused on a conflict) and Save of config.json, for every file to save; config.json changed (or invalid) on disk is refused, profiles.json invalid on disk too, the answer says what to do. `--overwrite`: Overwrite of the window (the pending changes replace the file, also without pending changes: the config in use is written back) |
| `save <profile>…` [`--network <network>`]… | Save Profile (and Save Network) of each, in order: a profile by its shown name (pending, deleted here, or only in the file); stops at the first refusal |
| `networks [--json]` | the current Wi-Fi and router, the named networks (pending changes) with their hosts, and the Wi-Fi known by macOS (asks for Location access once); written `[Router] name`, `[Wi-Fi] name` |
| `networks add-current [<network>]` [`--router`] | name the current Wi-Fi, any router (refused when its name is unknown or already named), as Settings does by default; `--router`: the current router instead (its MAC is read; refused when not identified or already named). Without `<network>`: the proposed name (§7; none on a cable) |
| `networks add <network> --ssid <wifi-name>` | a Wi-Fi network (any router) for a Wi-Fi name typed by hand |
| `networks rename <network> [<new-name>]` | rename (every host follows); without `<new-name>`: the proposed name, for the current router seen over Wi-Fi |
| `networks use-current <network>` [`--any-router`] | the network becomes the current router (a router network: a new box; a Wi-Fi network: now matched by the MAC); `--any-router`: the current Wi-Fi name, any router. Refused when that router or Wi-Fi is already another network's |
| `networks forget <network>` [`--yes`] | without `--yes`: lists the hosts using it; with it: removes the network, those hosts stay invalid until given another network (`update … host … --when-network` or `--any-network`) |

Exit codes: 0 done; 1 the tunnel failed (or is not running, for `restart`; or a save was refused); 2 unknown profile or
bad usage; 3 the app cannot be reached. `status` and `wait` (by the tunnel state):
0 running, 1 failed, 4 off, 5 connecting (starting, reconnecting), 6 cut. The
`init.d` convention (3 = not running) is not used: 3 already means "app unreachable".

## 13. Out of scope

- `Include` support in `~/.ssh/config`.
- Universal (arm64 + x86_64) binary, Developer ID signing, notarization.
- Linux / Windows.

## 14. Dependencies and permissions

- Frameworks (Apple only, no third-party code): Foundation, SwiftUI, AppKit, Network
  (`NWPathMonitor`), ServiceManagement (launch at login), SystemConfiguration (gateway),
  CoreWLAN (Wi-Fi name), CoreLocation (Location access for the Wi-Fi name), Observation
  (`@Observable` models of the app), Carbon (the
  global shortcut: `RegisterEventHotKey`, `CopySymbolicHotKeys`; the keyboard layout's
  characters of the ⌘1…⌘9 menu keys, `UCKeyTranslate`; no permission), UserNotifications
  (§8.4), Darwin.
- **Notifications**: asked only when `notifications.enabled` is on (§8.4).
- **Location access**: asked only for the Wi-Fi name (macOS hides it without it): when
  a Wi-Fi network (`gatewayMac` `*`) exists, when the editor offers Wi-Fi names or
  proposes a name from the Wi-Fi, or for `giftunnel networks`. Refused → candidates on
  a Wi-Fi network are skipped, Settings offers a typed name only. macOS never asks
  again once refused: an "Open Location Settings…" button (host on a Wi-Fi network,
  Networks tab) opens System Settings › Privacy & Security › Location Services.
  No location is ever read or stored.
- Files read: `~/.ssh/config` (aliases), the config files, `state.json`. Written: the
  config files (Save), `state.json`, the logs, the `-F` files of ssh (§5).
- Processes run: `ssh` (tunnels, `ssh -V`), `lsof` (port owners), `open`
  (the command line launching the app), `tail` (`giftunnel log -f`; with `--profile`,
  `/bin/sh` with `grep`, the name passed as an argument); nothing else (the ARP table and the process
  table are read through `sysctl`).
- Signing: `make install` signs with a self-signed local certificate (stable
  identity: Location access and the login item survive updates). With an ad hoc
  signature (`./configure --ad-hoc`), macOS asks
  for Location access again after every build. `./configure --ad-hoc-builds` signs
  only the apps of `build/` ad hoc; the installed copy keeps the certificate.
