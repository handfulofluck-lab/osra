import CryptoKit
import FamilyShieldAgent
import Foundation
import ImageIO

/// The apps on this Mac, so the parent can choose which to block (roadmap 3.4, #628). It is the list Android sends:
/// identifier, name, whether macOS brought it, and its icon. Never what was opened, or when.
public struct AppInventory {
    public struct App: Equatable {
        var identifier: String
        var label: String
        var isSystem: Bool
        var url: URL
    }

    /// The server's limits (`POST /v1/devices/:id/apps`).
    static let maximumApps = 500
    static let maximumLabel = 100
    static let maximumIcon = 12_000

    /// Where a Mac keeps its apps; Safari has a place of its own.
    static func folders(childHome: URL?) -> [URL] {
        ["/Applications", "/System/Applications", "/System/Cryptexes/App/System/Applications"]
            .map { URL(fileURLWithPath: $0) } + [childHome?.appendingPathComponent("Applications")].compactMap { $0 }
    }

    /// Every app in the folders and one folder below them (Utilities, a maker's own folder), by name.
    static func apps(in folders: [URL]) -> [App] {
        var found: [String: App] = [:]
        for folder in folders {
            for url in contents(of: folder) {
                for app in url.pathExtension == "app" ? [url] : contents(of: url).filter({ $0.pathExtension == "app" }) {
                    guard let entry = entry(for: app), found[entry.identifier] == nil else { continue }
                    found[entry.identifier] = entry
                }
            }
        }
        return Array(found.values.sorted { ($0.label.lowercased(), $0.identifier) < ($1.label.lowercased(), $1.identifier) }
            .prefix(maximumApps))
    }

    private static func contents(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                      options: .skipsHiddenFiles)) ?? []
    }

    private static func entry(for app: URL) -> App? {
        guard let bundle = Bundle(url: app), let identifier = bundle.bundleIdentifier,
              identifier.count <= 255,
              identifier.range(of: #"^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)*$"#, options: .regularExpression) != nil,
              !identifier.lowercased().hasPrefix("com.osratech."),
              // A program without any window of its own is nothing a parent would look for.
              bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true else { return nil }
        return App(identifier: identifier, label: String(label(of: app).prefix(maximumLabel)),
                   isSystem: app.path.hasPrefix("/System/"), url: app)
    }

    /// The app's name, or its file name when it has none.
    static func label(of app: URL) -> String {
        let bundle = Bundle(url: app)
        let names = ["CFBundleDisplayName", "CFBundleName"].map { bundle?.object(forInfoDictionaryKey: $0) as? String }
        let name = names.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        return name ?? app.deletingPathExtension().lastPathComponent
    }

    /// The app's icon as a small PNG; nil when it has none that the server takes, and the parent sees a letter.
    static func icon(of app: URL) -> String? {
        guard let bundle = Bundle(url: app), let name = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String
        else { return nil }
        let file = (name as NSString).pathExtension.isEmpty ? name + ".icns" : name
        guard let url = bundle.resourceURL?.appendingPathComponent(file),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        for size in [72, 48, 32] {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceThumbnailMaxPixelSize: size]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let data = NSMutableData()
            guard let target = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(target, image, nil)
            guard CGImageDestinationFinalize(target) else { return nil }
            let text = (data as Data).base64EncodedString()
            if text.count <= maximumIcon { return text }
        }
        return nil
    }

    // MARK: - Sending

    /// Changes when the list does, and for every new pairing.
    static func fingerprint(_ apps: [App], deviceId: String) -> String {
        let lines = [deviceId] + apps.map { "\($0.identifier)\u{0}\($0.label)\u{0}\($0.isSystem)" }
        return SHA256.hash(data: Data(lines.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func body(_ apps: [App], icon: (URL) -> String? = icon(of:)) -> [String: Any] {
        ["version": 1, "apps": apps.map { app in
            var row: [String: Any] = ["packageId": app.identifier, "label": app.label, "isSystem": app.isSystem]
            row["icon"] = icon(app.url)
            return row
        }]
    }
}

/// Sends the list when it changed, and once a day in any case (Android's rhythm).
struct AppInventoryReporter {
    static let longest: TimeInterval = 24 * 60 * 60

    var session: URLSession = .shared
    var apps: () -> [AppInventory.App] = { AppInventory.apps(in: AppInventory.folders(childHome: AppInventoryReporter.childHome())) }
    var last: () -> (fingerprint: String, at: Date)? = { MacAgentState.appsReport() }
    var save: (String, Date) -> Void = { MacAgentState.setAppsReport($0, at: $1) }

    /// The HTTP status, 0 when offline, or nil when there was nothing to send.
    func send(_ identity: AgentIdentity, now: Date = Date()) async -> Int? {
        let found = apps()
        let fingerprint = AppInventory.fingerprint(found, deviceId: identity.deviceId)
        if let sent = last(), sent.fingerprint == fingerprint, now.timeIntervalSince(sent.at) < Self.longest { return nil }
        var request = URLRequest(url: identity.apiBaseURL.appendingPathComponent("v1/devices")
            .appendingPathComponent(identity.deviceId).appendingPathComponent("apps"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(identity.deviceToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60
        request.httpBody = try? JSONSerialization.data(withJSONObject: AppInventory.body(found))
        guard let (data, response) = try? await session.data(for: request) else { return 0 }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        DeviceRevocation.handle(status: status, body: data)
        if status == 202 { save(fingerprint, now) }
        return status
    }

    static func childHome() -> URL? {
        guard let name = MacAgentState.childUser(), let account = getpwnam(name), let home = account.pointee.pw_dir
        else { return nil }
        return URL(fileURLWithPath: String(cString: home))
    }
}
