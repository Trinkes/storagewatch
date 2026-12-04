import AppKit
import Foundation

// Entry point. Headless verification modes (`--dump-json`, `--scan`) run and exit
// before any GUI is created, so the binary is usable from scripts and tests.

let actions = CLI.parse(CommandLine.arguments)
let headless = actions.filter {
    if case .gui = $0 { return false }
    return true
}

if !headless.isEmpty {
    let settings = SettingsStore().settings
    let code = await CLI.run(actions: headless, settings: settings)
    exit(code)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
