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

    @Test func doesNotTakeOtherLaunchesForTheAgent() {
        #expect(!LoginAgent.launchedThisProcess(environment: [:]))
        #expect(!LoginAgent.launchedThisProcess(environment: ["XPC_SERVICE_NAME": "0"]))
        #expect(!LoginAgent.launchedThisProcess(
            environment: ["XPC_SERVICE_NAME": "application.io.github.xabilarra.Minutes.123.456"]))
    }
}
