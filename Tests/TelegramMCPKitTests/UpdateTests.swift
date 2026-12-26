import Foundation
import Testing

@testable import TelegramMCPKit

@Suite("Updates")
struct UpdateTests {
    static let sequoia = AppVersion(OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0))
    static let sonoma = AppVersion(OperatingSystemVersion(majorVersion: 14, minorVersion: 7, patchVersion: 2))

    @Test func systemVersionReadsAsAVersion() {
        #expect(Self.sonoma.description == "14.7.2")
        #expect(Self.sonoma == AppVersion("14.7.2"))
        #expect(Self.sonoma < Self.sequoia)
    }

    @Test(arguments: ["15", "15.0", "15.0.0", " 15.0\n"])
    func anOlderSystemDoesNotMeetTheMinimum(value: String) throws {
        let requirement = try #require(SystemRequirement.unmet(minimumSystemVersion: value, on: Self.sonoma))
        #expect(requirement.minimum == AppVersion("15"))
        #expect(requirement.systemName == "macOS 15")
        #expect(SystemRequirement.unmet(minimumSystemVersion: value, on: Self.sequoia) == nil)
    }

    @Test func patchVersionsCount() throws {
        let requirement = try #require(SystemRequirement.unmet(minimumSystemVersion: "15.0.1", on: Self.sequoia))
        #expect(requirement.systemName == "macOS 15.0.1")
        #expect(SystemRequirement.unmet(minimumSystemVersion: "15.0.1", on: AppVersion("15.0.1")!) == nil)
        #expect(SystemRequirement.unmet(minimumSystemVersion: "15.0.1", on: AppVersion("15.1")!) == nil)
        #expect(SystemRequirement.unmet(minimumSystemVersion: "15.0.1", on: AppVersion("26.2")!) == nil)
    }

    @Test func numbersAreComparedAsNumbers() {
        #expect(SystemRequirement.unmet(minimumSystemVersion: "14.10", on: AppVersion("14.9")!) != nil)
        #expect(SystemRequirement.unmet(minimumSystemVersion: "9.0", on: AppVersion("14.0")!) == nil)
    }

    @Test(arguments: [nil, "", "fifteen", "15.x", "v15", "15.0-beta", 15, 15.0] as [(any Sendable)?])
    func aMissingOrUnreadableMinimumIsNoRequirement(value: (any Sendable)?) {
        #expect(SystemRequirement(minimumSystemVersion: value) == nil)
        #expect(SystemRequirement.unmet(minimumSystemVersion: value, on: AppVersion("10.0")!) == nil)
    }

    @Test func theMessageNamesTheReleaseAndTheSystem() throws {
        let requirement = try #require(SystemRequirement(minimumSystemVersion: "15.0"))
        #expect(requirement.message(for: AppVersion("0.2.0")!) == "Telegram MCP 0.2.0 requires macOS 15 or later. Update macOS to install it.")
        #expect(try #require(SystemRequirement(minimumSystemVersion: "15.4")).systemName == "macOS 15.4")
    }

    /// The value the updater finds in this app.
    @Test func theAppsOwnInfoPlistIsReadable() throws {
        let plist = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Resources/Info.plist")
        let info = try #require(NSDictionary(contentsOf: plist))
        let requirement = try #require(SystemRequirement(minimumSystemVersion: info[SystemRequirement.infoKey]))
        #expect(requirement.minimum == AppVersion("14.0"))
        #expect(SystemRequirement.unmet(minimumSystemVersion: info[SystemRequirement.infoKey], on: Self.sonoma) == nil)
        #expect(SystemRequirement.unmet(minimumSystemVersion: info[SystemRequirement.infoKey], on: AppVersion("13.6")!) == requirement)
    }
}
