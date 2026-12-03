// swift-tools-version: 6.0
import PackageDescription
import Foundation

// The Rust core is compiled into a static library. Its path depends on the
// build configuration, so it is resolved from the environment that
// `build.sh` sets up. A debug build looks in `target/debug`, a release
// build in `target/release`.
let coreTarget = ProcessInfo.processInfo.environment["CARGO_TARGET_DIR"]
    ?? "../core/target"
let coreLibrary = ProcessInfo.processInfo.environment["SIFT_CORE_DIR"]
    ?? "\(coreTarget)/debug"

let package = Package(
    name: "Sift",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Sift", targets: ["Sift"])
    ],
    targets: [
        // The C interface of the Rust core, exposed to Swift through a
        // module map.
        .target(
            name: "SiftCCore",
            path: "Sources/SiftCCore",
            linkerSettings: [
                .unsafeFlags([
                    "-L", coreLibrary,
                    "-lsift_core",
                ])
            ]
        ),
        .executableTarget(
            name: "Sift",
            dependencies: ["SiftCCore"],
            path: "Sources/Sift"
        ),
        .testTarget(
            name: "SiftTests",
            dependencies: ["Sift"],
            path: "Tests/SiftTests"
        ),
    ]
)
