import CryptoKit
import Foundation

/// Why an update was refused or failed. The word is the log's and the server's (`UPDATE_FAILURE_CODES` in
/// `packages/shared-types`), where one reason has one name on every kind of device.
enum UpdateProblem: String, Codable, CaseIterable, Error {
    case badSignature = "bad_signature"
    case badManifest = "bad_manifest"
    case wrongPlatform = "wrong_platform"
    case expired = "expired_manifest"
    case older = "stale_manifest"
    case badAddress = "bad_url"
    case cutOff = "download"
    case wrongFile = "bad_hash"
    case noTeam = "no_team"
    case wrongSigner = "wrong_signer"
    case notNotarised = "not_notarised"
    case gatekeeperOff = "gatekeeper_off"
    case wrongPackage = "wrong_package"
    case wrongContents = "wrong_contents"
    case installerFailed = "installer_failed"
    case notStarted = "not_started"
    case interrupted
}

/// How the last check for an update ended. It goes to the server with the normal report (ADR-0060 decision 6, ADR-0041's
/// amendment U5) and holds no path and no name. Only the newest one is kept.
struct UpdateReport: Codable, Equatable {
    enum Result: String, Codable { case upToDate = "up_to_date", downloaded, installed, failed }

    var at: Date
    var result: Result
    var problem: UpdateProblem?
    /// The build it is about, when a signed manifest named one.
    var build: Int?

    var json: [String: Any] {
        var json: [String: Any] = ["channel": UpdateChannel.builtIn.name, "lastCheckAt": ISO8601DateFormatter().string(from: at),
                                   "lastResult": result.rawValue]
        json["failureCode"] = problem?.rawValue
        json["build"] = build
        return json
    }
}

/// Where this build looks for updates and whose word it takes.
struct UpdateChannel {
    /// The public halves of the two manifest keys by `keyId`, 64 hexadecimal digits each. Without a key the updater is
    /// off. The keys wait for the maintainer (ADR-0041, amendment, "What it needs from the maintainer").
    var keys: [String: String]
    var folder: String
    /// The server's word for it (ADR-0057).
    var name = "production"

    #if OSRA_PRODUCTION_SERVER
    static let builtIn = UpdateChannel(keys: [:], folder: "/mac/")
    #else
    static let builtIn = UpdateChannel(keys: [:], folder: "/mac/staging/", name: "stable")
    #endif

    static let host = "osratech.com"

    var isOn: Bool { !keys.isEmpty }
    var manifestURL: URL { URL(string: "https://\(Self.host)\(folder)latest.json")! }
    var signatureURL: URL { URL(string: "https://\(Self.host)\(folder)latest.json.sig")! }

    /// Checked part by part and not by how it begins. Only plain characters: no encoded dots or slashes, no query.
    func acceptsPackage(_ address: String) -> Bool {
        guard let parts = URLComponents(string: address), parts.scheme == "https", parts.host == Self.host,
              parts.user == nil, parts.password == nil, parts.port == nil, parts.query == nil, parts.fragment == nil,
              parts.percentEncodedPath.hasPrefix(folder), parts.percentEncodedPath.hasSuffix(".pkg") else { return false }
        let name = parts.percentEncodedPath.dropFirst(folder.count)
        return !name.hasPrefix(".") && name.unicodeScalars.allSatisfy {
            $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || "._-".unicodeScalars.contains($0))
        }
    }
}

/// `latest.json`: which package is the newest one for a Mac.
struct UpdateManifest: Codable, Equatable {
    var schema: Int
    var platform: String
    var keyId: String
    var version: String
    var build: Int
    var url: String
    var size: Int
    var sha256: String
    /// A security fix: it waits for a day at most, not for a week.
    var urgent: Bool
    var releasedAt: Date
    var expiresAt: Date

    static let largest = 500_000_000
    /// How far a Mac's clock may be behind the moment of the release.
    static let clockGap: TimeInterval = 24 * 60 * 60

    /// The signature is over the exact bytes, so nothing is read from them before it holds. `keyId` is read from the
    /// signed bytes afterwards and must name the key that signed them.
    static func read(_ json: Data, signature: Data, channel: UpdateChannel, now: Date) throws -> UpdateManifest {
        guard let text = String(data: signature, encoding: .utf8),
              let bytes = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let keyId = channel.keys.first(where: { isSigned(json, by: $0.value, bytes) })?.key
        else { throw UpdateProblem.badSignature }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            // With and without fractions of a second: Foundation's `.iso8601` refuses the first.
            let text = try decoder.singleValueContainer().decode(String.self)
            let reader = ISO8601DateFormatter()
            if let date = reader.date(from: text) { return date }
            reader.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let date = reader.date(from: text) else { throw UpdateProblem.badManifest }
            return date
        }
        // First, and alone: another platform's manifest may have other fields.
        struct Kind: Decodable { var platform: String? }
        guard (try? decoder.decode(Kind.self, from: json))?.platform == "macos" else { throw UpdateProblem.wrongPlatform }
        guard let manifest = try? decoder.decode(UpdateManifest.self, from: json), manifest.schema == 1,
              manifest.build > 0, (1...largest).contains(manifest.size),
              manifest.version.range(of: #"^\d{1,4}\.\d{1,4}\.\d{1,4}$"#, options: .regularExpression) != nil,
              manifest.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
        else { throw UpdateProblem.badManifest }
        guard manifest.keyId == keyId else { throw UpdateProblem.badSignature }
        guard now < manifest.expiresAt else { throw UpdateProblem.expired }
        // Remembered as the newest release, a wrong date far ahead would refuse every later manifest until then.
        guard manifest.releasedAt <= now + clockGap, manifest.releasedAt < manifest.expiresAt else { throw UpdateProblem.badManifest }
        guard channel.acceptsPackage(manifest.url) else { throw UpdateProblem.badAddress }
        return manifest
    }

    private static func isSigned(_ json: Data, by hex: String, _ signature: Data) -> Bool {
        guard let raw = Data(hex: hex), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
        return key.isValidSignature(signature, for: json)
    }
}

extension Data {
    init?(hex: String) {
        guard hex.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        var rest = hex[...]
        while !rest.isEmpty {
            guard let byte = UInt8(rest.prefix(2), radix: 16) else { return nil }
            bytes.append(byte)
            rest = rest.dropFirst(2)
        }
        self.init(bytes)
    }

    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
