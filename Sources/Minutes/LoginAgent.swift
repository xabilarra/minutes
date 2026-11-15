import Foundation
import ServiceManagement

/// Opens Minutes at login through a launchd agent bundled in the app
/// (`Contents/Library/LaunchAgents`). launchd also reopens Minutes when it crashes or is killed;
/// a normal quit exits successfully and stays quit.
enum LoginAgent {
    static let label = "io.github.xabilarra.Minutes.agent"
    static let plistName = "\(label).plist"

    private static var service: SMAppService { .agent(plistName: plistName) }

    static var isEnabled: Bool { service.status == .enabled }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try service.register()
        } else {
            try service.unregister()
        }
    }

    /// Earlier builds registered the app itself as a login item: launchd never reopens it, and the
    /// registration breaks when the app moves. Replaces it with the agent once.
    static func replaceLegacyLoginItem() throws {
        guard SMAppService.mainApp.status == .enabled else { return }
        try SMAppService.mainApp.unregister()
        try service.register()
    }

    /// Where `scripts/build-app.sh --install` puts Minutes: the copy the agent starts.
    static let installedAppURL = URL(filePath: "/Applications/Minutes.app", directoryHint: .isDirectory)
    /// Set on the fallback launch after a failed hand-off so it does not hand off again.
    static let noHandOffVariable = "MINUTES_NO_HANDOFF"
    private static let windowRequestKey = "LoginAgentShowWindowOnNextLaunch"

    /// A copy opened from Finder while the agent is on hands itself to launchd, so launchd also
    /// reopens it after a crash instead of only from the next login.
    static func shouldHandOff(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleURL: URL = Bundle.main.bundleURL,
        agentEnabled: Bool = isEnabled
    ) -> Bool {
        agentEnabled
            && !launchedThisProcess(environment: environment)
            && environment[noHandOffVariable] == nil
            && bundleURL.standardizedFileURL.path == installedAppURL.standardizedFileURL.path
    }

    /// Quits this copy and has launchd start the agent's once this process has exited, or opens
    /// this copy again without handing off if launchd cannot. The agent's copy shows the window,
    /// as the user opened Minutes to see it.
    static func handOff() throws {
        requestWindow()
        let start = Process()
        start.executableURL = URL(filePath: "/bin/sh")
        start.arguments = [
            "-c", """
            while kill -0 "$1" 2>/dev/null; do sleep 0.1; done
            /bin/launchctl kickstart "gui/$(/usr/bin/id -u)/$2" || /usr/bin/open --env "$4=1" "$3"
            """, "hand-off",
            String(ProcessInfo.processInfo.processIdentifier), label, Bundle.main.bundleURL.path, noHandOffVariable,
        ]
        try start.run()
    }

    static func requestWindow(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: windowRequestKey)
    }

    /// True once after `handOff()`, so the agent's copy shows the window instead of starting silently.
    static func consumeWindowRequest(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.bool(forKey: windowRequestKey) else { return false }
        defaults.removeObject(forKey: windowRequestKey)
        return true
    }

    /// True when launchd started this process through the agent, at login or after a crash.
    /// launchd names its jobs' processes in `XPC_SERVICE_NAME`; apps opened from Finder get
    /// "0" or an `application.` name.
    static func launchedThisProcess(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment["XPC_SERVICE_NAME"] == label
    }
}
