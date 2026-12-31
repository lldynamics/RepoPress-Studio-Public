// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "PersonalSitePublisherMac",
  defaultLocalization: "zh-Hans",
  platforms: [
    .macOS(.v14)
  ],
  products: [
    .library(
      name: "PublishingMarkdownCore",
      targets: ["PublishingMarkdownCore"]
    ),
    .library(
      name: "PublishingGitCore",
      targets: ["PublishingGitCore"]
    ),
    .library(
      name: "PublishingAICore",
      targets: ["PublishingAICore"]
    ),
    .library(
      name: "PublishingKnowledgeCore",
      targets: ["PublishingKnowledgeCore"]
    ),
    .library(
      name: "PublishingPreviewCore",
      targets: ["PublishingPreviewCore"]
    ),
    .library(
      name: "PublishingBackupCore",
      targets: ["PublishingBackupCore"]
    ),
    .library(
      name: "PublishingSyncCore",
      targets: ["PublishingSyncCore"]
    ),
    .library(
      name: "PublishingBrowserWorkbenchCore",
      targets: ["PublishingBrowserWorkbenchCore"]
    ),
    .library(
      name: "PublishingWorkbenchCore",
      targets: ["PublishingWorkbenchCore"]
    ),
    .executable(
      name: "PersonalSitePublisherMac",
      targets: ["PersonalSitePublisherMac"]
    ),
  ],
  dependencies: [
    .package(
      name: "RepoPressShared",
      path: "Shared/RepoPressCoreContracts/swift"
    ),
    .package(
      url: "https://github.com/tree-sitter/swift-tree-sitter",
      // The wrapper has no 0.25.0 tag. Keep the exact source used by the existing lockfile.
      revision: "08ef81eb8620617b55b08868126707ad72bf754f"
    ),
    .package(
      url: "https://github.com/tree-sitter-grammars/tree-sitter-markdown",
      from: "0.5.3"
    ),
    .package(
      url: "https://github.com/sparkle-project/Sparkle",
      from: "2.9.2"
    ),
  ],
  targets: [
    .target(
      name: "PublishingCoreSupport",
      dependencies: [
        .product(name: "RepoPressCore", package: "RepoPressShared")
      ],
      resources: [
        .process("Resources")
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .target(
      name: "PublishingDomainContracts",
      dependencies: [
        .product(name: "RepoPressCore", package: "RepoPressShared"),
        .product(name: "RepoPressAppleSupport", package: "RepoPressShared"),
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .target(
      name: "PublishingMarkdownCore",
      dependencies: [
        "PublishingCoreSupport",
        .product(name: "SwiftTreeSitter", package: "swift-tree-sitter"),
        .product(name: "SwiftTreeSitterLayer", package: "swift-tree-sitter"),
        .product(name: "TreeSitterMarkdown", package: "tree-sitter-markdown"),
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .target(
      name: "PublishingGitCore",
      dependencies: [
        "PublishingCoreSupport",
        "PublishingDomainContracts",
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .target(
      name: "PublishingAICore",
      dependencies: [
        "PublishingCoreSupport"
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .target(
      name: "PublishingKnowledgeCore",
      dependencies: [
        "PublishingCoreSupport",
        "PublishingMarkdownCore",
        .product(name: "RepoPressAppleSupport", package: "RepoPressShared"),
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ],
      linkerSettings: [
        .linkedLibrary("sqlite3"),
        .linkedLibrary("z"),
        .linkedFramework("PDFKit"),
        .linkedFramework("Vision"),
        .linkedFramework("CoreML"),
      ]
    ),
    .target(
      name: "PublishingPreviewCore",
      dependencies: [
        "PublishingCoreSupport",
        "PublishingDomainContracts",
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .target(
      name: "PublishingBackupCore",
      dependencies: [
        .product(name: "RepoPressAppleSupport", package: "RepoPressShared"),
        "PublishingCoreSupport",
        "PublishingDomainContracts",
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .target(
      name: "PublishingSyncCore",
      dependencies: [
        "PublishingCoreSupport",
        "PublishingGitCore",
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .target(
      name: "PublishingBrowserWorkbenchCore",
      dependencies: [
        "PublishingDomainContracts"
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ],
      linkerSettings: [
        .linkedLibrary("z")
      ]
    ),
    .target(
      name: "PublishingWorkbenchCore",
      dependencies: [
        .product(name: "RepoPressCore", package: "RepoPressShared"),
        .product(name: "RepoPressAppleSupport", package: "RepoPressShared"),
        "PublishingCoreSupport",
        "PublishingDomainContracts",
        "PublishingMarkdownCore",
        "PublishingGitCore",
        "PublishingAICore",
        "PublishingKnowledgeCore",
        "PublishingPreviewCore",
        "PublishingBackupCore",
        "PublishingSyncCore",
        "PublishingBrowserWorkbenchCore",
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ],
      linkerSettings: [
        .linkedLibrary("sqlite3"),
        .linkedLibrary("z"),
      ]
    ),
    .executableTarget(
      name: "PersonalSitePublisherMac",
      dependencies: [
        "PublishingAICore",
        "PublishingCoreSupport",
        "PublishingDomainContracts",
        "PublishingGitCore",
        "PublishingKnowledgeCore",
        "PublishingMarkdownCore",
        "PublishingPreviewCore",
        "PublishingBackupCore",
        "PublishingSyncCore",
        "PublishingBrowserWorkbenchCore",
        "PublishingWorkbenchCore",
        .product(name: "Sparkle", package: "Sparkle"),
      ],
      resources: [
        .process("Resources")
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .testTarget(
      name: "PublishingTestSupport",
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .testTarget(
      name: "PublishingMarkdownCoreTests",
      dependencies: [
        "PublishingCoreSupport",
        "PublishingMarkdownCore",
        "PublishingTestSupport",
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .testTarget(
      name: "PublishingGitCoreTests",
      dependencies: [
        "PublishingGitCore",
        "PublishingDomainContracts",
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .testTarget(
      name: "PublishingDomainContractsTests",
      dependencies: [
        "PublishingDomainContracts"
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .testTarget(
      name: "PublishingAICoreTests",
      dependencies: [
        "PublishingAICore",
        "PublishingCoreSupport",
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .testTarget(
      name: "PublishingCoreSupportTests",
      dependencies: [
        "PublishingCoreSupport"
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .testTarget(
      name: "PublishingKnowledgeCoreTests",
      dependencies: [
        "PublishingKnowledgeCore"
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .testTarget(
      name: "PublishingPreviewCoreTests",
      dependencies: [
        "PublishingDomainContracts",
        "PublishingPreviewCore",
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .testTarget(
      name: "PublishingBackupCoreTests",
      dependencies: [
        "PublishingBackupCore"
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .testTarget(
      name: "PublishingSyncCoreTests",
      dependencies: [
        "PublishingGitCore",
        "PublishingSyncCore",
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .testTarget(
      name: "PublishingBrowserWorkbenchCoreTests",
      dependencies: [
        "PublishingDomainContracts",
        "PublishingBrowserWorkbenchCore",
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .testTarget(
      name: "PublishingWorkbenchCoreTests",
      dependencies: [
        "PublishingAICore",
        "PublishingCoreSupport",
        "PublishingDomainContracts",
        "PublishingGitCore",
        "PublishingKnowledgeCore",
        "PublishingMarkdownCore",
        "PublishingPreviewCore",
        "PublishingBackupCore",
        "PublishingSyncCore",
        "PublishingBrowserWorkbenchCore",
        "PublishingWorkbenchCore",
        "PublishingTestSupport",
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
    .testTarget(
      name: "PersonalSitePublisherMacTests",
      dependencies: [
        "PersonalSitePublisherMac",
        "PublishingAICore",
        "PublishingCoreSupport",
        "PublishingDomainContracts",
        "PublishingGitCore",
        "PublishingKnowledgeCore",
        "PublishingMarkdownCore",
        "PublishingPreviewCore",
        "PublishingBackupCore",
        "PublishingBrowserWorkbenchCore",
        "PublishingWorkbenchCore",
        "PublishingTestSupport",
      ],
      swiftSettings: [
        .swiftLanguageMode(.v6)
      ]
    ),
  ]
)
