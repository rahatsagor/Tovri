import AppKit

if Perf.enabled { Perf.log("[perf] entered main \(ProcessInfo.processInfo.systemUptime)") }

// A packaging check must finish before AppKit creates the application or
// opens any user session. Validate the actual embedded development metadata.
if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--verify-dev-build" {
    let bundle = Bundle.main
    guard bundle.bundleIdentifier == "app.tovri.Tovri.dev",
          bundle.object(forInfoDictionaryKey: "CFBundleName") as? String == "Tovri Dev",
          bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String == "",
          bundle.url(forResource: "AppIcon", withExtension: "icns") != nil else {
        FileHandle.standardError.write(Data("Invalid Tovri Dev bundle metadata or missing app icon.\n".utf8))
        exit(EXIT_FAILURE)
    }
    exit(EXIT_SUCCESS)
}

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--verify-sparkle-update" {
    MainActor.assumeIsolated {
        Updater.runLoopbackVerification(outputPath: CommandLine.arguments[2])
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
