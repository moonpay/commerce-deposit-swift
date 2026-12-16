// swift-tools-version: 5.9
// Published as Package.swift at the root of moonpay/commerce-deposit-swift by the publish workflow.
// Platforms must match the internal Package.swift.

import PackageDescription

let package = Package(
    name: "MoonPayCommerceDeposit",
    platforms: [
        .iOS(.v17)
    ],
    products: [
        // SolisUI comes with it: the deposit framework links SolisUI.framework, and its API uses SolisTheme.
        .library(
            name: "MoonPayCommerceDeposit",
            targets: ["MoonPayCommerceDeposit", "SolisUI"]
        ),
        .library(
            name: "MoonPayCommerceWallet",
            targets: ["MoonPayCommerceWallet"]
        ),
    ],
    targets: [
        .binaryTarget(
            name: "MoonPayCommerceDeposit",
            path: "Binaries/MoonPayCommerceDeposit.xcframework.zip"
        ),
        .binaryTarget(
            name: "SolisUI",
            path: "Binaries/SolisUI.xcframework.zip"
        ),
        .binaryTarget(
            name: "MoonPayCommerceWallet",
            path: "Binaries/MoonPayCommerceWallet.xcframework.zip"
        ),
    ]
)
