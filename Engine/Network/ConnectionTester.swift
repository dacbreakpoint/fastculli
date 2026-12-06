import Foundation

struct ConnectionReport: Sendable, Equatable {
    var version: ServerVersion
    var userName: String?
    /// Set when the key works but is not allowed to read the user profile.
    var note: String?
}

/// "Test connection": prove the URL and key work, and refuse anything older than Immich 3.2.
enum ConnectionTester {
    static func run(client: ImmichClient) async throws -> ConnectionReport {
        let version = try await client.serverVersion()
        guard version >= ServerVersion.minimumSupported else {
            throw ImmichError.unsupportedServerVersion(version)
        }
        do {
            let user = try await client.currentUser()
            return ConnectionReport(version: version, userName: user.name ?? user.email)
        } catch let error as ImmichError where error.isPermissionProblem {
            return ConnectionReport(
                version: version,
                userName: nil,
                note: "The key cannot read your profile, which is fine: culling only needs the four permissions listed below."
            )
        }
    }
}
