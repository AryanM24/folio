// swift-tools-version: 6.2
//
// Folio — a native macOS editor for the files you actually use.
//
// The package is split into one module per editor so each can be built,
// tested and reasoned about on its own. `Folio` is the thin app target that
// composes them into document scenes. See docs/ARCHITECTURE.md.

import PackageDescription

/// UI modules run on the main actor by default (SE-0466); pure logic opts out with `nonisolated`.
let uiSettings: [SwiftSetting] = [
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
]

/// The conversion engine and the agent layer have no UI, so nothing there defaults to the main actor.
let engineSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
]

let editors = [
    "FolioPDF", "FolioDocs", "FolioSheets", "FolioImage", "FolioCode", "FolioMedia", "FolioArchive", "FolioPreview", "FolioLaTeX",
]

func editor(_ name: String, dependencies extra: [Target.Dependency] = []) -> Target {
    .target(
        name: name,
        dependencies: ["FolioKit"] + extra,
        swiftSettings: uiSettings
    )
}

/// One suite per module, plus `FolioTests` for the app target's pure logic (workspace
/// sorting, search, naming), which `@testable import Folio` reaches.
let testTargets: [Target] =
    (["FolioKit"] + editors + ["FolioIntelligence", "Folio"]).map { name in
        .testTarget(
            name: "\(name)Tests", dependencies: [.target(name: name)] + (name == "FolioArchive" ? ["CArchive"] : []),
            swiftSettings: uiSettings)
    }
    + ["FolioConvert", "FolioAgent"].map { name in
        .testTarget(name: "\(name)Tests", dependencies: [.target(name: name)], swiftSettings: engineSettings)
    }

let package = Package(
    name: "Folio",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Folio", targets: ["Folio"]),
        // Bundled as Folio.app/Contents/Helpers/folio (a different name from `Folio`,
        // since the Mac's file system ignores case).
        .executable(name: "folio-cli", targets: ["FolioCLI"]),
    ],
    dependencies: [
        // Reading and writing .xlsx / .ods packages (zip containers).
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19")
    ],
    targets: [
        .executableTarget(
            name: "Folio",
            dependencies: ["FolioKit", "FolioConvert", "FolioAgent", "FolioIntelligence"] + editors.map { .target(name: $0) },
            swiftSettings: uiSettings
        ),
        // `folio`: the command-line tool and local MCP server. One binary, both jobs.
        .executableTarget(name: "FolioCLI", dependencies: ["FolioAgent"], swiftSettings: engineSettings),
        .target(
            name: "FolioAgent",
            dependencies: ["FolioConvert", "FolioKit", "FolioIntelligence"] + editors.map { .target(name: $0) },
            swiftSettings: engineSettings
        ),
        .target(
            name: "FolioConvert",
            dependencies: ["FolioKit", "FolioDocs", "FolioSheets", "FolioCode", "FolioImage", "FolioIntelligence", "CArchive"],
            swiftSettings: engineSettings
        ),
        .target(name: "FolioKit", swiftSettings: uiSettings),
        editor("FolioPDF", dependencies: ["FolioIntelligence"]),
        editor("FolioDocs", dependencies: ["FolioIntelligence"]),
        editor("FolioSheets", dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation")]),
        editor("FolioImage"),
        editor("FolioCode"),
        editor("FolioMedia", dependencies: ["FolioConvert"]),
        editor("FolioArchive", dependencies: ["CArchive", "FolioConvert"]),
        editor("FolioPreview", dependencies: ["FolioConvert"]),
        // LaTeX: TextKit source editor, PDFKit preview with SyncTeX, and a compiler driver for an
        // installed TeX (latexmk) or an opt-in Tectonic. No TeX code is bundled (TeX Live is GPL).
        editor("FolioLaTeX", dependencies: ["FolioCode"]),
        // On-device AI (Foundation Models, Translation, Vision documents, VideoToolbox super
        // resolution). macOS 26 APIs sit behind #available and are weak-linked; platforms stay .v15.
        // Shared by the PDF and document inspectors, the engine's folio_extract and the catalog.
        .target(
            name: "FolioIntelligence", dependencies: ["FolioKit", "FolioSheets", "FolioImage"], swiftSettings: uiSettings),
        // The system libarchive (/usr/lib/libarchive.2.dylib). The SDK ships no headers, so
        // `shim.h` declares only the functions Folio calls.
        .systemLibrary(name: "CArchive"),
    ]
        + testTargets
)
