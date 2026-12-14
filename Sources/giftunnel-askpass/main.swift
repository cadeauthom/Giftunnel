import AppKit
import GiftunnelAskpassKit

// SSH_ASKPASS helper (ARCHITECTURE §5.1).
//
// Called by ssh as `giftunnel-askpass "<prompt>"`. Shows a small dialog:
// - SSH_ASKPASS_PROMPT=confirm → message + OK / Cancel, no text field;
// - SSH_ASKPASS_PROMPT=none    → information only, OK;
// - a yes/no question (unknown host key: "...(yes/no/[fingerprint])?")
//                              → message + Yes / No buttons, No by default (Return),
//                                no text field; prints "yes" or "no", exit 0;
// - otherwise                  → message + secure text field + OK / Cancel.
// OK → the answer is printed on stdout, exit 0. Cancel → exit 1.
// When launched by a Giftunnel tunnel (GIFTUNNEL_ASKPASS_CANCEL_LINE set by the app in
// ssh's environment), Cancel also writes that line on stderr (read by the app) and
// sends SIGTERM to its process group, i.e. the tunnel's ssh and its ProxyCommand (the
// app starts each ssh in its own group): the whole connection is abandoned, ssh does
// not ask again.
// Before the dialog, askpass asks the app (GIFTUNNEL_ASKPASS_SOCKET, with the tunnel's
// GIFTUNNEL_ASKPASS_TOKEN) where the prompt goes: to the terminal of a `giftunnel start`
// waiting for this tunnel (the app relays the answer, or a cancel), or to the dialog (no
// such terminal, or the app cannot be reached). A dialog answered (OK, Yes, No) is told
// to the app too, for the log.
// The answer is never logged or written anywhere else.

let environment = ProcessInfo.processInfo.environment
let prompt = AskpassMode.prompt(arguments: Array(CommandLine.arguments.dropFirst()))
let mode = AskpassMode(environment: environment, prompt: prompt)
let relay = environment[AskpassEnvironment.tokenVariable].flatMap { token in
    environment[AskpassEnvironment.socketVariable].map { (token: token, socket: $0) }
}

/// Cancel: the whole start is abandoned (see above); `inTerminal` for the log.
func cancel(inTerminal: Bool) -> Never {
    if let line = environment[AskpassEnvironment.cancelLineVariable] {
        let text = line + (inTerminal ? AskpassEnvironment.terminalCancelSuffix : "")
        FileHandle.standardError.write(Data((text + "\n").utf8))
        signal(SIGTERM, SIG_IGN)  // this helper is in the group too: exit 1 normally
        kill(0, SIGTERM)
    }
    exit(1)
}

/// The answer ssh reads: a password, `yes` / `no`; nothing for a confirmation or an
/// information.
func finish(_ answer: String) -> Never {
    if mode == .secret || mode == .yesNo {
        FileHandle.standardOutput.write(Data((answer + "\n").utf8))
    }
    exit(0)
}

if let relay {
    switch AskpassRelayClient.send(AskpassRequest(kind: .ask, token: relay.token, mode: mode, prompt: prompt),
                                   socketPath: relay.socket) {
    case .answer(let text): finish(text)
    case .cancel: cancel(inTerminal: true)
    case .dialog: break
    }
}

/// The dialog was answered: told to the app for the log (not the answer).
func answeredInDialog() {
    guard let relay else { return }
    _ = AskpassRelayClient.send(AskpassRequest(kind: .answered, token: relay.token, mode: mode, prompt: ""),
                                socketPath: relay.socket, timeout: 2)
}

let app = NSApplication.shared
// No Dock icon, but allowed to come to the front above other apps.
app.setActivationPolicy(.accessory)

// Without a main menu, ⌘V / ⌘X / ⌘A / ⌘Z do nothing in text fields: their key
// equivalents come from the standard Edit menu. The menu is never shown
// (accessory app), it only provides the shortcuts.
let mainMenu = NSMenu()
let editItem = NSMenuItem()
let editMenu = NSMenu(title: "Edit")
editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
editItem.submenu = editMenu
mainMenu.addItem(editItem)
app.mainMenu = mainMenu

app.activate()

let alert = NSAlert()
alert.messageText = "Giftunnel — SSH"
alert.informativeText = prompt.isEmpty ? "ssh needs your input." : prompt
alert.alertStyle = mode == .information ? .informational : .warning
switch mode {
case .yesNo:
    // Accepting an unknown host key must be a deliberate click: Return answers No.
    let yes = alert.addButton(withTitle: "Yes")
    let no = alert.addButton(withTitle: "No")
    yes.keyEquivalent = ""
    no.keyEquivalent = "\r"
case .information:
    alert.addButton(withTitle: "OK")
case .confirm, .secret:
    alert.addButton(withTitle: "OK")
    alert.addButton(withTitle: "Cancel")
}

var field: NSSecureTextField?
if mode == .secret {
    let secure = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
    alert.accessoryView = secure
    field = secure
}

alert.window.level = .floating
alert.window.initialFirstResponder = field
alert.layout()
let response = alert.runModal()

if mode == .yesNo {
    answeredInDialog()
    finish(response == .alertFirstButtonReturn ? "yes" : "no")  // first button = Yes
}
guard response == .alertFirstButtonReturn else { cancel(inTerminal: false) }
answeredInDialog()
finish(field?.stringValue ?? "")
