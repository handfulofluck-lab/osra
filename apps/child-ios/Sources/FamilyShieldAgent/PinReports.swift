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
        /// #2248: how long the PIN opened the phone; nil until a parent locks it again.
        var openMinutes: Int?
        /// #2248: that time is over. The id of the unlock it belongs to, and whether anything came back.
        var returnOf: UUID?
        var locked: Bool?
        /// What is on now. Without `locked`: it changed by itself after the return. Nil says nothing.
        var screen: Bool?
        var internet: Bool?

        var isUnlock: Bool { failures == nil && returnOf == nil }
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

    /// #2248: one report per opened PIN page, also when the parent chooses again after a failed try.
    static func addUnlock(id: UUID, openMinutes: Int?, at: Date = Date(), clock: SosClock? = .now()) {
        guard let identity = AgentIdentityStore.load() else { return }
        save(load().filter { $0.id != id } + [Report(id: id, deviceId: identity.deviceId, childId: identity.childId,
                                                     at: at, clock: clock, failures: nil, openMinutes: openMinutes)])
    }

    static func remove(id: UUID) { save(load().filter { $0.id != id }) }

    static func addReturn(of id: UUID, locked: Bool, screen: Bool, internet: Bool, at: Date, clock: SosClock?) {
        guard let identity = AgentIdentityStore.load() else { return }
        save(load() + [Report(id: UUID(), deviceId: identity.deviceId, childId: identity.childId, at: at, clock: clock,
                              failures: nil, returnOf: id, locked: locked, screen: screen, internet: internet)])
    }

    /// What came back has changed without a command. The server knows nothing of it otherwise.
    static func addState(of id: UUID, screen: Bool? = nil, internet: Bool? = nil, at: Date, clock: SosClock? = .now()) {
        guard let identity = AgentIdentityStore.load() else { return }
        save(load() + [Report(id: UUID(), deviceId: identity.deviceId, childId: identity.childId, at: at, clock: clock,
                              failures: nil, returnOf: id, screen: screen, internet: internet)])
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
        for report in load() where !(holdsUnlocks && report.isUnlock) {
            // In order for one opening: the server drops a return whose unlock it doesn't know yet, and a return that
            // arrives after its own end would read as locked.
            if let unlock = report.returnOf, load().prefix(while: { $0.id != report.id })
                .contains(where: { $0.id == unlock || $0.returnOf == unlock }) { continue }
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
        return load().contains(where: \.isUnlock)
    }

    /// #2248: the monitor extension tells the server itself, because a closed app may not run for hours. iOS stops the
    /// extension soon after its method returns, so this waits for the answer.
    static func sendFromExtension() {
        guard let identity = AgentIdentityStore.load() else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await flush(identity)
            done.signal()
        }
        _ = done.wait(timeout: .now() + 12)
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
            guard let alert = AlertReporter().makeRequest(
                category: "tamper", title: "Too many wrong parent-PIN tries",
                body: "The parent PIN was entered wrong \(failures) times on this phone. It is locked for a while.",
                childId: report.childId, metadata: ["type": "parent_pin_locked"],
                dedupeKey: "\(report.deviceId)|parent_pin_locked|\(time)|\(failures)") else { return nil }
            request = alert
        } else {
            request = URLRequest(url: identity.apiBaseURL.appendingPathComponent("v1/devices")
                .appendingPathComponent(identity.deviceId)
                .appendingPathComponent(report.isUnlock ? "pin-unlock" : report.locked == nil ? "pin-state" : "pin-relock"))
            request.httpMethod = "POST"
            request.setValue("Bearer \(identity.deviceToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var body: [String: Any] = ["id": (report.returnOf ?? report.id).uuidString.lowercased()]
            if let minutes = report.openMinutes { body["openMinutes"] = minutes }
            if let locked = report.locked { body["locked"] = locked }
            if let screen = report.screen { body["screen"] = screen }
            if let internet = report.internet { body["internet"] = internet }
            // Nil after a restart; the server then counts from its last contact with this phone.
            if let tap = report.clock, let waited = clock?.waitedMs(since: tap) { body["waitedMs"] = waited }
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        request.timeoutInterval = 10 // a push wake has 25 seconds for this and everything after it
        return request
    }
}
