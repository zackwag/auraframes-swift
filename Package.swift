// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AuraFrames",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "AuraFrames", targets: ["AuraFrames"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-openapi-generator", from: "1.0.0"),
        .package(url: "https://github.com/apple/swift-openapi-runtime", from: "1.0.0"),
        .package(url: "https://github.com/apple/swift-openapi-urlsession", from: "1.0.0"),
        .package(url: "https://github.com/apple/swift-http-types", from: "1.0.0"),
    ],
    targets: [
        // Generated from openapi.yaml at build time by the OpenAPI generator plugin.
        .target(
            name: "AuraFramesAPI",
            dependencies: [
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
            ],
            plugins: [
                .plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator"),
            ]
        ),
        // Hand-written layer: login, auth/device headers, pagination.
        .target(
            name: "AuraFrames",
            dependencies: [
                "AuraFramesAPI",
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
            ]
        ),
        .testTarget(
            name: "AuraFramesTests",
            dependencies: [
                "AuraFrames",
                "AuraFramesAPI",
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
            ]
        ),
    ]
)
