import Foundation

public enum Simulators {
    struct Device: Decodable {
        var udid: String
        var name: String
        var state: String
        var isAvailable: Bool
        var dataPathSize: Int64?
        var lastUsedAt: String?
        var lastUsed: Date? { lastUsedAt.flatMap { try? Date($0, strategy: .iso8601) } }
    }

    struct Runtime: Decodable {
        var identifier: String
        var runtimeIdentifier: String
        var build: String?
        var state: String?
        var deletable: Bool?
        var sizeBytes: Int64?
    }

    struct RuntimeInUse: Error, LocalizedError {
        var errorDescription: String? { "One of its simulators is running, or it is already gone." }
    }

    private struct Listing: Decodable { var devices: [String: [Device]] }

    static func items(home: URL) async -> [ReclaimableItem] {
        let folder = home.appending(path: "Library/Developer/CoreSimulator/Devices")
        guard
            FileManager.default.fileExists(atPath: folder.plainPath),
            await Shell.hasDeveloperTools(),
            let devices = try? await listDevices()
        else { return [] }
        // Xcode versions before 14 can't list runtimes.
        let runtimes = (try? await listRuntimes()) ?? Data()
        return parseRuntimes(runtimes, devices: devices) + parse(devices)
    }

    private static func listDevices() async throws -> Data {
        try await Shell.run("/usr/bin/xcrun", ["simctl", "list", "devices", "-j"])
    }

    private static func listRuntimes() async throws -> Data {
        try await Shell.run("/usr/bin/xcrun", ["simctl", "runtime", "list", "-j"])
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
                    date: device.lastUsed,
                    size: Measurement(allocated: size, reclaimable: size)
                )
            }
        }
    }

    /// System versions that can be removed. Leaves out those with a running simulator, because
    /// deleting a runtime shuts its simulators down.
    static func parseRuntimes(_ data: Data, devices: Data) -> [ReclaimableItem] {
        guard
            let runtimes = try? JSONDecoder().decode([String: Runtime].self, from: data),
            let listing = try? JSONDecoder().decode(Listing.self, from: devices)
        else { return [] }
        return runtimes.values.compactMap { runtime in
            let devices = listing.devices[runtime.runtimeIdentifier] ?? []
            guard
                runtime.deletable == true, runtime.state?.hasPrefix("Delet") != true,
                devices.allSatisfy({ $0.state == "Shutdown" })
            else { return nil }
            let size = runtime.sizeBytes ?? 0
            return ReclaimableItem(
                target: .simulatorRuntime(id: runtime.identifier),
                name: "\(runtimeName(runtime.runtimeIdentifier)) system version",
                detail: runtime.build ?? "",
                note: devices.isEmpty
                    ? "No simulator uses it"
                    : "\(devices.count) simulator\(devices.count == 1 ? "" : "s") won't start until you download it again in Xcode",
                advice: .review,
                date: devices.compactMap(\.lastUsed).max(),
                size: Measurement(allocated: size, reclaimable: size))
        }
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-27-0" → "iOS 27.0"
    private static func runtimeName(_ identifier: String) -> String {
        let parts = (identifier.split(separator: ".").last ?? "").split(separator: "-")
        guard let platform = parts.first else { return identifier }
        return "\(platform == "xrOS" ? "visionOS" : platform) \(parts.dropFirst().joined(separator: "."))"
    }

    public static func delete(udid: String) async throws {
        _ = try await Shell.run("/usr/bin/xcrun", ["simctl", "delete", udid])
    }

    /// Checks again right before deleting, because a simulator may have been started since the scan.
    public static func deleteRuntime(id: String) async throws {
        let removable = parseRuntimes(try await listRuntimes(), devices: try await listDevices())
        guard removable.contains(where: { $0.target == .simulatorRuntime(id: id) }) else { throw RuntimeInUse() }
        _ = try await Shell.run("/usr/bin/xcrun", ["simctl", "runtime", "delete", id])
    }
}
