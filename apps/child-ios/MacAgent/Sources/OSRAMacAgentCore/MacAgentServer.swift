import Foundation
import FamilyShieldAgent

#if OSRA_PRODUCTION_SERVER && OSRA_PLANT_WRONG_HMAC_KEY
#error("the planted fault belongs to the test bed and never to a build for families")
#endif

/// The one server this build talks to (ADR-0041 D5: pairing has no server field). It is chosen when the build is
/// made: nothing on the Mac, the command line or the launchd job can point the daemon anywhere else. Only
/// `scripts/build-installer.sh` with `SERVER=production` sets `OSRA_PRODUCTION_SERVER`; every other build is staging.
public enum MacAgentServer {
    public static let stagingHost = "api.staging.osratech.com"
    public static let productionHost = "api.osratech.com"

    #if OSRA_PRODUCTION_SERVER
    public static let host = productionHost
    #else
    public static let host = stagingHost
    #endif

    public static let builtIn = URL(string: "https://\(host)")!

    /// Whether a stored pairing belongs to this build's server (the iPhone's rule, #634 G1).
    public static func isBuiltIn(_ url: URL) -> Bool {
        PairingServerField.sameServer(url.absoluteString, builtIn)
    }
}
