// swift-tools-version:6.1

import PackageDescription

let package = Package(
    name: "telegram-mcp",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "telegram-mcp", targets: ["telegram-mcp"]),
        .executable(name: "TelegramMCPBar", targets: ["TelegramMCPBar"]),
        .library(name: "MTProto", targets: ["MTProto"]),
    ],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.1"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.16.1"),  // the SDK's own; for `Transport`
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.15.0"),  // CryptoKit on macOS, BoringSSL on Linux
        .package(url: "https://github.com/mp-consulting/menubar-kit.git", from: "0.3.2"),
    ],
    targets: [
        // Telegram's client protocol: TL serialization (from the published schema), MTProto 2.0 encryption,
        // the auth key exchange, the TCP transport, sessions per data centre, sign-in (QR, code, 2FA password).
        .target(
            name: "MTProto",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "_CryptoExtras", package: "swift-crypto"),
                .target(name: "CZlib", condition: .when(platforms: [.linux])),
            ],
            linkerSettings: [.linkedLibrary("z")]
        ),
        .systemLibrary(name: "CZlib", pkgConfig: "zlib", providers: [.apt(["zlib1g-dev"])]),
        .testTarget(
            name: "MTProtoTests",
            dependencies: ["MTProto"]
        ),
        // The local copy of the chats: SQLite with full-text search. What the tools read.
        .target(
            name: "TelegramStore",
            dependencies: [.target(name: "CSQLite", condition: .when(platforms: [.linux]))],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // The system's SQLite where the SDK has no SQLite3 module (Linux: the image Glama reads the tools from).
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
        // The daemon: holds the connection, files what arrives into the store, sends what the tools ask for.
        .target(
            name: "TelegramLink",
            dependencies: ["MTProto", "TelegramStore"]
        ),
        // MCP tool surface, settings, approvals, activity log, remote access.
        .target(
            name: "TelegramMCPKit",
            dependencies: [
                "TelegramStore",
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
        .executableTarget(
            name: "telegram-mcp",
            dependencies: ["TelegramStore", "TelegramMCPKit", "TelegramFixtures", "TelegramLink"]
        ),
        .executableTarget(
            name: "TelegramMCPBar",
            dependencies: [
                "TelegramStore", "TelegramLink", "TelegramMCPKit",
                .product(name: "MPMenuBarKit", package: "menubar-kit"),
            ]
        ),
        // A made-up account for tests, screenshots and the Linux build.
        .target(
            name: "TelegramFixtures",
            dependencies: ["TelegramStore"]
        ),
        .testTarget(
            name: "TelegramMCPKitTests",
            dependencies: ["TelegramMCPKit", "TelegramFixtures", .product(name: "MCP", package: "swift-sdk")]
        ),
        .testTarget(
            name: "TelegramLinkTests",
            dependencies: ["TelegramLink", "MTProto", "TelegramStore"]
        ),
        .testTarget(
            name: "TelegramStoreTests",
            dependencies: ["TelegramStore"]
        ),
    ]
)
