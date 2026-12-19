# Giftunnel

macOS menu bar app managing SSH SOCKS tunnels (`ssh -D`), with host fallback
(e.g. a host on the home network first, a public one otherwise), automatic relaunch, and cuts on system events (long sleep, user switch,
network change).

- Design: [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md)
- Configuration: [`docs/CONFIG.md`](docs/CONFIG.md), examples in [`docs/examples`](docs/examples)

## Build and install

Requires macOS 15+ and the Command Line Tools (Swift 6; `xcode-select --install`). No
third-party dependency. Everything goes through `make` (`make help` lists the targets):

```sh
./configure          # checks the tools, writes config.mk (options: ./configure --help)
make                 # release app in build/Giftunnel.app
make test            # unit tests (make test FILTER=Config: only the matching ones)
make install         # certificate if missing, build, install in /Applications
make uninstall       # quit and remove the installed app, the giftunnel command, state and caches
make remove-cert     # remove the signing certificate, after showing it (see Signing)
make debug           # debug app (symbols) in build/debug/Giftunnel.app, see Debugging
make clean           # remove build/ and .build/
```

`./configure` checks macOS, the Command Line Tools, Swift and the tools the build uses,
and writes `config.mk` (not committed; edit it by hand or run `./configure` again): the
options below, the full paths of the tools, and the toolchain's macro plugin folders.
Without `config.mk`, `make` stops and asks for `./configure` (`make help` and
`make clean` still work).

The `Makefile` does everything itself (no script): it lists the sources, rebuilds only
what changed (SwiftPM build of each product, then each file of the bundle, then the
signature), and holds the `cert`, `install` and `uninstall` steps.
`scripts/make-app-icon.swift` is the only helper: a Swift program that draws the app
icon.

Version (`giftunnel --version`, the log, Settings › About), written by the `Makefile` into
the bundle from git: on a tag `vX.Y` with nothing uncommitted, `X.Y`; otherwise the
last tag, the branch, the commit's date, time and short hash, e.g.
`1.0 main 2026-12-07 17:45 687d9e2`, with ` dirty` when there are uncommitted changes. Releases are tagged `vX.Y` (`v1.0`…).

Options:

| `./configure` | `config.mk` | Without the option |
|---|---|---|
| `--prefix=DIR` | `PREFIX` | `/Applications` |
| `--sign-identity=NAME`, `--ad-hoc` | `SIGN_IDENTITY` | `Giftunnel local` (`-` = ad hoc) |
| `--ad-hoc-builds` | `BUILD_SIGN_IDENTITY` | `SIGN_IDENTITY` (`-`: apps of `build/` signed ad hoc) |
| `--link-dir=DIR` | `LINK_DIR` | `~/.local/bin` |
| `--no-confirm` | `CONFIRM` | `yes`: `make install` asks before quitting the running app, `make uninstall` before removing it (`--no-confirm`: `no`, never asks) |
| `--no-osize` | `OSIZE` | `yes`: release `Giftunnel` optimized for size (`--no-osize`: for speed) |
| `--no-strip` | `STRIP_SYMBOLS` | `yes`: release binaries without symbols (`--no-strip`: symbols kept) |

Use `swift test` through `make test` only: with the Command Line Tools alone, the build
engine sometimes gives the compiler a wrong macro plugin path and `@Test` / `#expect`
fail to expand at random; `make` passes the folders found by `./configure`.

`make -s` (`--silent`) quiets the tools too: nothing is printed when all goes well,
only the errors, the warnings that need an action, and the question of install /
uninstall (`./configure --no-confirm` to skip it): `make -s install`.

With the Command Line Tools alone, every link prints
`ld: warning: search path '/Library/Developer/CommandLineTools/Developer/…' not found`:
SwiftPM always adds the folders of the test libraries, which only Xcode has. The
warnings are harmless and left as they are.

`make install`, in one go:
1. creates the signing certificate `SIGN_IDENTITY` in the login keychain if missing
   (`make cert`);
2. builds the app signed with it;
3. quits the running app: its tunnels stop (it asks first unless `CONFIRM = no`);
4. copies the app to `PREFIX`, replacing the installed one, and starts it;
5. starts again the tunnels that were active;
6. links the `giftunnel` command as `LINK_DIR/giftunnel` (a file there that is not a
   symbolic link is left alone);
7. leaves the installed copy as the only one Launch Services knows (`build/` comes back
   if it is opened by hand).

`make uninstall` asks first (unless `CONFIRM = no`), has the running app turn Launch at
login off and quit, then removes the installed app, the `giftunnel` link, the state
(`~/Library/Application Support/Giftunnel`) and the ssh config files the app writes
(`~/Library/Caches/Giftunnel`). What stays: the config (`~/.config/giftunnel`), the
logs (`~/Library/Logs/Giftunnel` by default) and the certificate (a new install keeps
the same signing identity, so the permissions given to the app; `make remove-cert`
removes it, see Signing).

Turn Launch at login on from the installed app: the login item is that copy.

### Signing

The certificate gives the app a stable identity across builds, so macOS keeps the
permissions given to it (login item, local network…). It stays on this Mac and does
not need to be trusted: `security find-identity -p codesigning` shows it as
`CSSMERR_TP_NOT_TRUSTED`, and `codesign` uses it all the same.
`./configure --sign-identity=NAME` names another certificate (any name macOS accepts:
spaces, quotes, `$`… all work; only a line break is refused); `./configure --ad-hoc`
builds with an ad hoc signature (no certificate).

`make remove-cert` removes the certificate `SIGN_IDENTITY` and its private key from the
login keychain (`make remove-cert SIGN_IDENTITY=NAME` for another one, e.g. after
`./configure --ad-hoc`). It first shows it: SHA-1, keychain and user, creation and
expiry dates, the apps of `PREFIX` and `build/` signed with it and when (its last known
uses), then always asks, whatever `CONFIRM`. It leaves alone a certificate it did not
make (not self-signed for code signing only), one without a private key, and a name
shared by several certificates (Keychain Access removes those). Apps signed with it keep
running; the next `make install` creates a new certificate, and macOS asks again for the
app's permissions.

The first signature with the certificate asks for the login keychain password
("Always Allow": `codesign` may then use this key, and only this one, without asking).
`./configure --ad-hoc-builds` signs the apps of `build/` (`make`, `make debug`) ad hoc,
without the keychain, and `make install` signs the installed copy with the certificate:
the prompt only comes with `make install`, but macOS forgets the permissions of the
`build/` apps after each build.

## Command line

The app's own executable is also the `giftunnel` command, when called through a link
with that name. The app runs the tunnels; the command only talks to it (it launches the
app if needed).

`make install` installs it. Settings › General › Command line › **Install** creates the link
`~/.local/bin/giftunnel` (that folder must be in your `PATH`); **Remove** deletes it.
By hand, in any folder of your `PATH`:

```sh
mkdir -p ~/.local/bin
ln -s /Applications/Giftunnel.app/Contents/MacOS/Giftunnel ~/.local/bin/giftunnel
giftunnel help
```

Completion for zsh: this line in a file zsh reads at startup (`~/.zshrc`, or a file it
sources), after `compinit`:

```sh
eval "$(giftunnel completion zsh)"
```

For bash (macOS's 3.2 or later), in `~/.bash_profile`:

```sh
eval "$(giftunnel completion bash)"
```

It is read again by every new shell, so new terminals follow an update of the app; an
open shell keeps the completion it loaded (`exec zsh` or `exec bash` to load the new one).

Examples: `giftunnel status`, `giftunnel start frontdoor`, `giftunnel restart frontdoor`,
`giftunnel auto on` / `giftunnel auto off` (the ⏻ Auto connect profiles),
`giftunnel log -f`, `giftunnel status --active`, `giftunnel status --port 8080`,
`giftunnel status frontdoor` (exit code: 0 running, 1 failed, 4 off, 5 connecting,
6 cut; `--state` prints the state in one word), `giftunnel wait frontdoor`, `eval "$(giftunnel env frontdoor)"` before `curl`.
`giftunnel start` and `restart` wait for the outcome (`--no-wait`: they do not); an ssh
password or passphrase of an interactive profile is then asked in that terminal
(`--dialog`: in the app's window).
`giftunnel new` adds a profile to the pending changes shared with the Settings window
(named `new-1` without `--name`: the name follows its first host); `giftunnel update`
changes profiles; `giftunnel save` writes everything (`giftunnel diff` shows it, with
what changed in the file too; `giftunnel save <profile>` writes one profile only;
`giftunnel reload` drops it):

```sh
giftunnel networks add-current home --router   # the current router, named "home"
giftunnel new --name frontdoor --port 8080 --auto-restart
giftunnel update frontdoor host gw --when-network home --timeout 3
giftunnel update frontdoor host frontdoor
giftunnel update lab --port 8081
giftunnel update lab host lab-gw --at 1
giftunnel diff && giftunnel save
giftunnel export frontdoor            # ~/.config/giftunnel/profiles/frontdoor.json
giftunnel import frontdoor --name frontdoor-2
```

See `docs/ARCHITECTURE.md` §12 for every command and the exit codes.

## SSH keys with a passphrase

Giftunnel has no key setting: ssh uses `ssh-agent` and `~/.ssh/config` (`IdentityFile`), as
in a terminal. A profile that is not interactive never asks anything (`BatchMode=yes`): a
key whose passphrase is not available fails. With the ssh of macOS (`/usr/bin/ssh`), the
passphrase can be kept in the login keychain, once:

```sh
ssh-add --apple-use-keychain ~/.ssh/id_ed25519
```

and read from it whenever the key is used, in `~/.ssh/config`:

```
Host *
  UseKeychain yes
  AddKeysToAgent yes
```

Another OpenSSH (Homebrew…) does not know `UseKeychain`: add `IgnoreUnknown UseKeychain`
before it if that ssh reads the same file.

## Debugging

The app must run from its bundle, so debug by attaching `lldb` to the process
started from `build/debug/Giftunnel.app` (`make debug`).

A release build (the default) has its symbols stripped (smaller binaries; crash reports
show no function names). Build with debug symbols:

```sh
make debug
```

Attach from launch (in one terminal, then start the app from another):

```sh
lldb --wait-for --attach-name Giftunnel
open build/debug/Giftunnel.app
```

Attach to the app already running:

```sh
lldb -n Giftunnel
```

Attaching works because the signature (ad hoc or self-signed) does not enable the
hardened runtime.
Do not add `--options runtime` to `codesign` in the `Makefile`: it would
prevent attaching.

## About the name

```
╭─gift╮
G i f t u n n e l
╰╯╰─╯ ╰─tunnel──╯
╰gif╯ ╰tun╯
```

- **gift**: a gift, hence the icon. Also a nod to the author's name.
- **G·if·tunnel**: **G**raphical **i**nter**f**ace **tunnel**: a menu bar interface for SSH
  SOCKS tunnels (`ssh -D`).
- **gif**: the generic tunnel interface of macOS and BSD (see `man 4 gif`).
- **tun**: the IP tunnel interface of Unix, `utun` on macOS.

Why not "proxy": the app does not proxy anything itself; it starts and watches the ssh
tunnels that provide the SOCKS proxy.

## License

MIT, see [`LICENSE`](LICENSE).

## AI

Giftunnel was developed with the help of AI: the code with Claude Code (Anthropic), the
SVG icons with Claude. Every change was specified, reviewed and tested by the author.
