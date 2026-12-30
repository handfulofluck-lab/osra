// swift-tools-version:5.9
import PackageDescription

// Mac step (ii), #775 (roadmap 5.9, ADR-0036 rule 3): the OSRA Agent daemon. It is its own package, nested in
// the shared package's folder: SwiftPM reads only `Sources/` and `Tests/` of the package above, so the iPhone
// builds never compile this macOS-only executable, and the existing `apps/child-ios/**` CI path filter covers
// it unchanged. Everything portable (pairing, the HMAC signer, rule sync, the command drain, the identity
// store) comes from the package above as a dependency, not as a copy.
let package = Package(
    name: "OSRAMacAgent",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "osra-agent", targets: ["osra-agent"]),
        .library(name: "OSRAMacAgentCore", targets: ["OSRAMacAgentCore"]),
        .library(name: "OSRAMacAgentFilter", targets: ["OSRAMacAgentFilter"]),
        // Static, so the provider class is inside the system extension's own executable (`project.yml`). As a
        // dynamic library it was linked but never embedded, and the extension could not have started.
        .library(name: "OSRAFilterProvider", type: .static, targets: ["OSRAMacAgentFilterProvider"]),
        // Static for the same reason: the OSRA menu is inside the app's own executable (#2032).
        .library(name: "OSRAMenu", type: .static, targets: ["OSRAMacMenu"]),
    ],
    dependencies: [.package(path: "..")],
    targets: [
        // Step (iii), #988: the web filter's decision table, the daemon→extension snapshot and the capability
        // answer. Foundation only — no NetworkExtension — so it compiles and tests on any macOS runner, unsigned.
        .target(name: "OSRAMacAgentFilter"),
        // The system extension itself. Its logic is all in `OSRAMacAgentFilter`; this target only turns a flow
        // into a verdict, so it has no test target of its own and its proof is the signed device row.
        .target(
            name: "OSRAMacAgentFilterProvider",
            dependencies: ["OSRAMacAgentFilter"],
            linkerSettings: [.linkedFramework("NetworkExtension")]
        ),
        // #2032: what the menu and the daemon say to each other, and nothing else, so the menu never carries the
        // daemon's code.
        .target(name: "OSRAMacMenuLink"),
        .target(name: "OSRAMacMenu", dependencies: ["OSRAMacMenuLink"], resources: [.process("Resources")]),
        .target(
            name: "OSRAMacAgentCore",
            dependencies: [
                .product(name: "FamilyShieldAgent", package: "child-ios"),
                "OSRAMacAgentFilter",
                "OSRAMacMenuLink",
            ]
        ),
        .executableTarget(name: "osra-agent", dependencies: ["OSRAMacAgentCore"]),
        .testTarget(
            name: "OSRAMacAgentCoreTests",
            dependencies: ["OSRAMacAgentCore", "OSRAMacAgentFilter", "OSRAMacMenuLink", .product(name: "FamilyShieldAgent", package: "child-ios")]
        ),
        .testTarget(name: "OSRAMacAgentFilterTests", dependencies: ["OSRAMacAgentFilter"]),
        .testTarget(name: "OSRAMacMenuTests", dependencies: ["OSRAMacMenu", "OSRAMacMenuLink"]),
    ]
)
