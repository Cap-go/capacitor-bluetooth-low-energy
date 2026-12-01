// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CapgoCapacitorBluetoothLowEnergy",
    platforms: [.iOS(.v16)],
    products: [
        .library(
            name: "CapgoCapacitorBluetoothLowEnergy",
            targets: ["BluetoothLowEnergyPlugin"])
    ],
    dependencies: [
        .package(url: "https://github.com/ionic-team/capacitor.git", from: "9.0.0")
    ],
    targets: [
        .target(
            name: "BluetoothLowEnergyPlugin",
            dependencies: [
                .product(name: "Capacitor", package: "capacitor")
            ],
            path: "ios/Sources/BluetoothLowEnergyPlugin"),
        .testTarget(
            name: "BluetoothLowEnergyPluginTests",
            dependencies: ["BluetoothLowEnergyPlugin"],
            path: "ios/Tests/BluetoothLowEnergyPluginTests")
    ]
)
