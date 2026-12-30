// swift-tools-version: 5.9

// 這是 Xcode / Swift Playgrounds 的 App 專案格式（.swiftpm），請不要手動修改產品設定區塊。
import PackageDescription
import AppleProductTypes

let package = Package(
    name: "ProductMeasure",
    platforms: [
        .iOS("17.0")
    ],
    products: [
        .iOSApplication(
            name: "ProductMeasure",
            targets: ["AppModule"],
            bundleIdentifier: "com.example.productmeasure",
            teamIdentifier: "",
            displayVersion: "1.0",
            bundleVersion: "1",
            appIcon: .placeholder(icon: .camera),
            accentColor: .presetColor(.orange),
            supportedDeviceFamilies: [
                .phone
            ],
            supportedInterfaceOrientations: [
                .portrait
            ],
            capabilities: [
                .camera(purposeString: "用相機和 LiDAR 量測商品的長寬高。"),
                .photoLibraryAdd(purposeString: "把商品圖和尺寸圖存到相簿。")
            ]
        )
    ],
    targets: [
        .executableTarget(
            name: "AppModule",
            path: "."
        )
    ]
)
