import Foundation

/// #2024: what the parents must hear about the PIN, kept on the phone until the server has it: that it opened the
/// phone, and that somebody tried wrong ones.
public enum PinReports {
    struct Report: Codable, Equatable {
        let id: UUID
        /// It belongs to one pairing and never goes to another family.
        let deviceId: String
        let childId: String
        let at: Date
        let clock: SosClock?
        /// The wrong tries that closed the PIN screen; nil when the right PIN opened the phone.
        let failures: Int?
    }

    private static let key = "pin.reports"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }

    /// Set by the host app: a report must not wait for the next contact when the phone is online.
    public static var sendSoon: () -> Void = {}

    /// Set while the PIN page is open and the phone did not open yet. Only in memory: after a relaunch the report goes.
    static var holdsUnlocks = false

    static func add(failures: Int? = nil, at: Date = Date(), clock: SosClock? = .now()) {
        guard let identity = AgentIdentityStore.load() else { return }
        save(load() + [Report(id: UUID(), deviceId: identity.deviceId, childId: identity.childId, at: at,
                              clock: clock, failures: failures)])
    }

    static func load() -> [Report] {
        guard let data = defaults?.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Report].self, from: data)) ?? []
    }

    static func clear() { defaults?.removeObject(forKey: key) }

    private static func save(_ reports: [Report]) {
        guard !reports.isEmpty else { return clear() }
        if let data = try? JSONEncoder().encode(reports) { defaults?.set(data, forKey: key) }
    }

    /// Sends what waits, oldest first. True while the server doesn't know about an unlock yet: a Lock in its queue may
    /// be older than the PIN, so it must not run.
    @discardableResult
    public static func flush(_ identity: AgentIdentity, client: CommandClient = CommandClient(),
                             clock: SosClock? = .now()) async -> Bool {
        for report in load() where !(holdsUnlocks && report.failures == nil) {
            var settled = report.deviceId != identity.deviceId
            if !settled {
                guard let request = request(report, identity, clock) else { continue }
                guard let answer = await client.answer(to: request) else { break } // no connection: not one more wait
                // A first answer only (#690): the rules route confirms a removal, and unpairing deletes the reports.
                DeviceRevocation.handle(status: answer.status, body: answer.body)
                settled = isSettled(answer.status)
            }
            // Read again: another one can have been added during the request.
            if settled { save(load().filter { $0.id != report.id }) }
        }
        return load().contains { $0.failures == nil }
    }

    /// Stored, or refused for good: a report the server never takes must not stop every Lock. An older server that
    /// doesn't know the address answers 404. 428 is a pause of the protection, and it ends.
    static func isSettled(_ status: Int) -> Bool {
        (200..<300).contains(status) || ((400..<500).contains(status) && ![401, 403, 408, 428, 429].contains(status))
    }

    private static func request(_ report: Report, _ identity: AgentIdentity, _ clock: SosClock?) -> URLRequest? {
        var request: URLRequest
        if let failures = report.failures {
            let time = Int64(report.at.timeIntervalSince1970 * 1000)
            guard let alert = AlertReporter(hmacSecret: AlertReporter.pairedHmacSecret()).makeRequest(
                category: "tamper", title: "Too many wrong parent-PIN tries",
                body: "The parent PIN was entered wrong \(failures) times on this phone. It is locked for a while.",
                childId: report.childId, metadata: ["type": "parent_pin_locked"],
                dedupeKey: "\(report.deviceId)|parent_pin_locked|\(time)|\(failures)") else { return nil }
            request = alert
        } else {
            request = URLRequest(url: identity.apiBaseURL.appendingPathComponent("v1/devices")
                .appendingPathComponent(identity.deviceId).appendingPathComponent("pin-unlock"))
            request.httpMethod = "POST"
            request.setValue("Bearer \(identity.deviceToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var body: [String: Any] = ["id": report.id.uuidString.lowercased()]
            // Nil after a restart; the server then counts from its last contact with this phone.
            if let tap = report.clock, let waited = clock?.waitedMs(since: tap) { body["waitedMs"] = waited }
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        request.timeoutInterval = 10 // a push wake has 25 seconds for this and everything after it
        return request
    }
}
