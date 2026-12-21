// swift-tools-version:5.9
// Moteur d'Orso en Swift. Sur Linux, sert uniquement à tester la logique (voix, intentions,
// confidentialité) avec la même bibliothèque sherpa-onnx que l'app Mac. L'app Mac compile ces
// mêmes fichiers avec swiftc (scripts/construire.sh).
import PackageDescription

let lib = Context.environment["SHERPA_LIB"] ?? "/opt/sherpa/sherpa_onnx/lib"
let package = Package(
    name: "OrsoMoteur",
    platforms: [.macOS(.v13)],
    targets: [
        .systemLibrary(name: "CSherpa", path: "Sources/CSherpa"),
        .target(name: "OrsoMoteur", dependencies: ["CSherpa"], path: "Sources/OrsoMoteur",
                linkerSettings: [.unsafeFlags(["-L", lib, "-Xlinker", "-rpath", "-Xlinker", lib])]),
        .testTarget(name: "OrsoMoteurTests", dependencies: ["OrsoMoteur"], path: "Tests/OrsoMoteurTests"),
    ]
)
