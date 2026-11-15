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

    /// True when launchd started this process through the agent, at login or after a crash.
    /// launchd names its jobs' processes in `XPC_SERVICE_NAME`; apps opened from Finder get
    /// "0" or an `application.` name.
    static func launchedThisProcess(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment["XPC_SERVICE_NAME"] == label
    }
}
