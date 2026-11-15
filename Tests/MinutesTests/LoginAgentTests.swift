import Foundation
import Testing
@testable import Minutes

@Suite struct LoginAgentTests {
    private static let plistURL = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Resources/\(LoginAgent.plistName)")

    private func agentPlist() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.plistURL)
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test func agentStartsTheBundledAppAtLogin() throws {
        let plist = try agentPlist()
        #expect(plist["Label"] as? String == LoginAgent.label)
        #expect(plist["BundleProgram"] as? String == "Contents/MacOS/Minutes")
        #expect(plist["RunAtLoad"] as? Bool == true)
        #expect(plist["AssociatedBundleIdentifiers"] as? [String] == ["io.github.xabilarra.Minutes"])
    }

    /// launchd reopens Minutes after a crash or kill, but a normal quit (exit 0) stays quit.
    @Test func agentReopensOnlyAfterAnUnsuccessfulExit() throws {
        let keepAlive = try #require(try agentPlist()["KeepAlive"] as? [String: Any])
        #expect(keepAlive.count == 1)
        #expect(keepAlive["SuccessfulExit"] as? Bool == false)
    }

    @Test func recognizesALaunchByTheAgent() {
        #expect(LoginAgent.launchedThisProcess(environment: ["XPC_SERVICE_NAME": LoginAgent.label]))
    }

    private static let finder = ["XPC_SERVICE_NAME": "application.io.github.xabilarra.Minutes.1.2"]

    @Test func copyOpenedFromFinderHandsItselfToTheAgent() {
        #expect(LoginAgent.shouldHandOff(
            environment: Self.finder, bundleURL: LoginAgent.installedAppURL, agentEnabled: true))
    }

    @Test func keepsRunningWhenHandingOffWouldNotHelpOrCouldLoop() {
        // The agent is off: launchd would not start anything.
        #expect(!LoginAgent.shouldHandOff(
            environment: Self.finder, bundleURL: LoginAgent.installedAppURL, agentEnabled: false))
        // launchd already runs this copy.
        #expect(!LoginAgent.shouldHandOff(
            environment: ["XPC_SERVICE_NAME": LoginAgent.label], bundleURL: LoginAgent.installedAppURL,
            agentEnabled: true))
        // The fallback after a failed hand-off must not hand off again.
        #expect(!LoginAgent.shouldHandOff(
            environment: Self.finder.merging([LoginAgent.noHandOffVariable: "1"]) { $1 },
            bundleURL: LoginAgent.installedAppURL, agentEnabled: true))
        // A development build elsewhere is not the copy the agent starts.
        #expect(!LoginAgent.shouldHandOff(
            environment: Self.finder, bundleURL: URL(filePath: "/tmp/build/Minutes.app"), agentEnabled: true))
    }

    @Test func agentCopyShowsTheWindowOnceAfterAHandOff() throws {
        let suite = "minutes-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(!LoginAgent.consumeWindowRequest(defaults: defaults))
        LoginAgent.requestWindow(defaults: defaults)
        #expect(LoginAgent.consumeWindowRequest(defaults: defaults))
        #expect(!LoginAgent.consumeWindowRequest(defaults: defaults))
    }

    @Test func doesNotTakeOtherLaunchesForTheAgent() {
        #expect(!LoginAgent.launchedThisProcess(environment: [:]))
        #expect(!LoginAgent.launchedThisProcess(environment: ["XPC_SERVICE_NAME": "0"]))
        #expect(!LoginAgent.launchedThisProcess(
            environment: ["XPC_SERVICE_NAME": "application.io.github.xabilarra.Minutes.123.456"]))
    }
}
