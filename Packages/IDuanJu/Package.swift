// swift-tools-version:5.9
//
// IDuanJu —— i短剧 完整功能子系统（找剧 / 音乐 / 插件 / 播放 / TVBox / Telegram），
// 除小说、漫画 UI 外整包移植。作为独立模块编译，Swift 5 语言模式，
// 与主工程 Swift 6 严格并发隔离，避免 200 个文件级别的符号与并发冲突。
import PackageDescription

let package = Package(
    name: "IDuanJu",
    // 主工程部署目标为 iOS 17.0；本模块用到 navigationDestination(item:) 等 iOS 17+ API，
    // platform 必须与主工程一致，否则编译器按更低版本检查会报 "only available in iOS 17+"。
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "IDuanJu", targets: ["IDuanJu"])
    ],
    dependencies: [
        .package(path: "../QuickJS"),
        .package(path: "../PythonHost"),
        .package(url: "https://github.com/mpvkit/MPVKit", from: "1.0.0"),
        .package(url: "https://github.com/Swiftgram/TDLibKit", exact: "1.5.2-tdlib-1.8.69-6126ecae"),
    ],
    targets: [
        .target(
            name: "IDuanJu",
            dependencies: [
                .product(name: "CQuickJS", package: "QuickJS"),
                .product(name: "CPythonHost", package: "PythonHost"),
                .product(name: "MPVKit", package: "MPVKit"),
                .product(name: "TDLibKit", package: "TDLibKit"),
            ],
            path: "Sources/IDuanJu",
            // libxml2 由 iOS SDK 自带 module map 提供（import libxml2 直接可用），
            // 无需 headerSearchPath；SDKROOT 宏在 SwiftPM 中非法，曾导致依赖解析失败。
            swiftSettings: [
                .define("IDUANJU_MODULE"),
            ]
        )
    ]
)
