// swift-tools-version: 5.7
//
// Vendored WebDriverAgentLib — local Swift package scaffold.
//
// UPSTREAM HAS NO Package.swift. appium/WebDriverAgent (pinned at v16.15.3,
// see UPSTREAM.md) is distributed as an Xcode project + npm bundle only, so
// this manifest is hand-written for this staging copy. It is UNVERIFIED —
// no Swift toolchain exists on the staging machine, and the first Bitrise
// compile is expected to need iteration (see INTEGRATION-REPORT.md,
// "Likely Bitrise breaks"). The layout mirrors the upstream tree:
//
//   Sources/WebDriverAgentLib/            upstream WebDriverAgentLib/* verbatim
//   Sources/WebDriverAgentLib/PrivateHeaders/   upstream PrivateHeaders/* verbatim
//   Sources/WebDriverAgentLib/include/    the only headers exposed to clients
//                                         (FBWebServer.h, FBConfiguration.h —
//                                         verbatim copies) + a module map.
//
// The library product is DYNAMIC on purpose: FBWebServer discovers its
// route-handler classes at runtime by scanning the loaded class list for
// FBCommandHandler conformers (FBClassesThatConformsToProtocol). A static
// product risks the linker stripping "unreferenced" handler classes and
// silently losing routes (e.g. /status would answer but /session would 404).
import PackageDescription

let package = Package(
    name: "WebDriverAgent",
    platforms: [
        // WDA v14+ itself requires iOS 15+; the panel targets iOS 16.
        .iOS(.v16)
    ],
    products: [
        .library(
            name: "WebDriverAgentLib",
            type: .dynamic,
            targets: ["WebDriverAgentLib"]
        )
    ],
    targets: [
        .target(
            name: "WebDriverAgentLib",
            path: "Sources/WebDriverAgentLib",
            exclude: [
                // Upstream umbrella header: it imports <WebDriverAgentLib/…>
                // for ~80 headers (including CDStructures.h, which is not in
                // the source release) and would not compile as-is. The
                // module is formed from include/ instead.
                "WebDriverAgentLib.h"
            ],
            publicHeadersPath: "include",
            cSettings: [
                // Upstream .m files import each other with quoted imports
                // across subfolders, and import XCTest private headers from
                // PrivateHeaders/ (mirrors HEADER_SEARCH_PATHS in
                // WebDriverAgent.xcodeproj).
                .headerSearchPath("."),
                .headerSearchPath("Categories"),
                .headerSearchPath("Commands"),
                .headerSearchPath("Routing"),
                .headerSearchPath("Utilities"),
                .headerSearchPath("PrivateHeaders"),
                .headerSearchPath("PrivateHeaders/XCTest"),
                .headerSearchPath("include"),
            ],
            linkerSettings: [
                // XCTest is WEAK-linked deliberately: it is the one load-time
                // dependency that may be absent in a normal app's context.
                // Weak linking keeps the panel launching exactly as today
                // when agent mode is OFF; the XCTest symbols are only touched
                // when the server actually starts. See INTEGRATION-REPORT.md.
                .unsafeFlags(["-weak_framework", "XCTest"]),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ImageIO"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("UIKit"),
            ]
        )
    ]
)
