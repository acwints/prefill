// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Prefill",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "Vendor/KeyType/AutocompleteCore"),
        .package(path: "Vendor/KeyType/AppCompatibility"),
        .package(path: "Vendor/KeyType/MacContextCapture"),
        .package(path: "Vendor/KeyType/TextInsertion"),
    ],
    targets: [
        .target(
            name: "PrefillBridge",
            dependencies: [
                .product(name: "AutocompleteCore", package: "AutocompleteCore"),
                .product(name: "AppCompatibility", package: "AppCompatibility"),
                .product(name: "TextInsertion", package: "TextInsertion"),
            ],
            path: "Sources/PrefillBridge"
        ),
        .executableTarget(
            name: "Prefill",
            dependencies: [
                "PrefillBridge",
                .product(name: "AutocompleteCore", package: "AutocompleteCore"),
                .product(name: "AppCompatibility", package: "AppCompatibility"),
                .product(name: "MacContextCapture", package: "MacContextCapture"),
                .product(name: "TextInsertion", package: "TextInsertion"),
            ],
            path: "Sources/Prefill",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "PrefillBridgeTests",
            dependencies: [
                "PrefillBridge",
                .product(name: "AutocompleteCore", package: "AutocompleteCore"),
                .product(name: "AppCompatibility", package: "AppCompatibility"),
                .product(name: "TextInsertion", package: "TextInsertion"),
            ],
            path: "Tests/PrefillBridgeTests"
        ),
        .testTarget(name: "PrefillTests", dependencies: ["Prefill"], path: "Tests/PrefillTests"),
    ]
)
