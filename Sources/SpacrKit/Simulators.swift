import Foundation

public enum Simulators {
    struct Device: Decodable {
        var udid: String
        var name: String
        var state: String
        var isAvailable: Bool
        var dataPathSize: Int64?
        var lastUsedAt: String?
    }

    private struct Listing: Decodable { var devices: [String: [Device]] }

    static func items(home: URL) async -> [ReclaimableItem] {
        let folder = home.appending(path: "Library/Developer/CoreSimulator/Devices")
        guard
            FileManager.default.fileExists(atPath: folder.plainPath),
            await Shell.hasDeveloperTools(),
            let data = try? await Shell.run("/usr/bin/xcrun", ["simctl", "list", "devices", "-j"])
        else { return [] }
        return parse(data)
    }

    static func parse(_ data: Data) -> [ReclaimableItem] {
        guard let listing = try? JSONDecoder().decode(Listing.self, from: data) else { return [] }
        return listing.devices.flatMap { runtime, devices in
            devices.filter { $0.state == "Shutdown" }.map { device in
                let size = device.dataPathSize ?? 0
                return ReclaimableItem(
                    target: .simulator(udid: device.udid),
                    name: device.name,
                    detail: runtimeName(runtime),
                    note: device.isAvailable
                        ? "Deletes this simulator with its apps and data"
                        : "Can't start, because its system version is no longer installed",
                    advice: .review, // unlike a cache, its data does not come back
                    date: device.lastUsedAt.flatMap { try? Date($0, strategy: .iso8601) },
                    size: Measurement(allocated: size, reclaimable: size)
                )
            }
        }
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-27-0" → "iOS 27.0"
    private static func runtimeName(_ identifier: String) -> String {
        let parts = (identifier.split(separator: ".").last ?? "").split(separator: "-")
        guard let platform = parts.first else { return identifier }
        return "\(platform) \(parts.dropFirst().joined(separator: "."))"
    }

    public static func delete(udid: String) async throws {
        _ = try await Shell.run("/usr/bin/xcrun", ["simctl", "delete", udid])
    }
}
