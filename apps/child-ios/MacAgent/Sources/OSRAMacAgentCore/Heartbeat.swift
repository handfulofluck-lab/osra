import Foundation
import FamilyShieldAgent

/// The heartbeat: `POST /v1/devices/:id/telemetry` with the device token, the endpoint every agent uses. The
/// server answers by marking the device online and refreshing "last seen", which is what the parent app shows,
/// and a Mac that stops sending raises the missed-heartbeat tamper alert (ADR-0027).
///
/// The body is the capability report, the finished usage windows (#628) and, once, why an update did not work. It
/// carries no `appliedRulesVersion`: the daemon stores the rules and enforces none of them yet, and that field means
/// "saved and applied" (#475). The parent's "not picked up yet" line therefore stays, truthfully, until the steps
/// that enforce.
public struct HeartbeatClient {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    static func body(report: MacCapabilityReport, usage: [UsageWindow] = [],
                     updateProblem: UpdateProblem? = nil) -> [String: Any] {
        var body: [String: Any] = ["capabilities": report.json]
        if !usage.isEmpty { body["usageWindows"] = usage.map(\.json) }
        body["updateProblem"] = updateProblem?.rawValue
        return body
    }

    static func request(_ identity: AgentIdentity, report: MacCapabilityReport, usage: [UsageWindow] = [],
                        updateProblem: UpdateProblem? = nil) -> URLRequest {
        var request = URLRequest(url: identity.apiBaseURL.appendingPathComponent("v1/devices")
            .appendingPathComponent(identity.deviceId).appendingPathComponent("telemetry"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(identity.deviceToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(report.clientHeader, forHTTPHeaderField: "X-OSRA-Client")
        request.timeoutInterval = 20
        request.httpBody = try? JSONSerialization.data(withJSONObject: body(report: report, usage: usage,
                                                                               updateProblem: updateProblem))
        return request
    }

    /// Sends one heartbeat and returns the HTTP status (0 offline). A `device_revoked` answer unpairs this Mac
    /// through the shared code (#690), exactly as on the iPhone.
    @discardableResult
    func send(_ identity: AgentIdentity, report: MacCapabilityReport, usage: [UsageWindow] = [],
              updateProblem: UpdateProblem? = nil) async -> Int {
        do {
            let (data, response) = try await session.data(for: Self.request(identity, report: report, usage: usage,
                                                                                  updateProblem: updateProblem))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            DeviceRevocation.handle(status: status, body: data)
            return status
        } catch {
            return 0
        }
    }
}

/// One heartbeat with the usage that waits. The windows are let go only when the server has stored them.
enum UsageHeartbeat {
    static func send(windows: [UsageWindow], confirm: ([UsageWindow]) async -> Void, refuse: (UsageWindow) async -> Void,
                     heartbeat: ([UsageWindow]) async -> Int) async -> Int {
        let status = await heartbeat(windows)
        guard !windows.isEmpty else { return status }
        if status == 202 { await confirm(windows) }
        guard status == 400 else { return status }

        // The server refuses all of them for one bad window, so each goes by itself.
        var isStored = false
        if windows.count == 1 {
            await refuse(windows[0])
        } else {
            for window in windows {
                switch await heartbeat([window]) {
                case 202:
                    isStored = true
                    await confirm([window])
                case 400: await refuse(window)
                case let other: return other
                }
            }
        }
        // A refused count must not make the Mac look switched off.
        return isStored ? 202 : await heartbeat([])
    }
}
