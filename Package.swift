// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "swift-cddl",
  platforms: [
    .iOS(.v16),
    .macOS(.v13),
    .tvOS(.v16),
    .watchOS(.v9),
    .visionOS(.v1),
  ],
  products: [
    .library(name: "CDDL", targets: ["CDDL"])
  ],
  dependencies: [
    .package(url: "https://github.com/d-date/swift-cbor.git", from: "1.1.0")
  ],
  targets: [
    .target(name: "CDDL", dependencies: [.product(name: "CBOR", package: "swift-cbor")]),
    .testTarget(
      name: "CDDLTests",
      dependencies: ["CDDL", .product(name: "CBOR", package: "swift-cbor")],
      exclude: ["Differential", "Vectors"]
    ),
    .executableTarget(name: "FuzzCDDL", dependencies: ["CDDL", .product(name: "CBOR", package: "swift-cbor")]),
    .testTarget(name: "FuzzCDDLTests", dependencies: ["FuzzCDDL"]),
  ]
)
