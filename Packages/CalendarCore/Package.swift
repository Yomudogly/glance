// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CalendarCore", platforms: [.macOS(.v14)],
    products: [
        .library(name: "CalendarCore", targets: ["CalendarCore"]),
        .library(name: "DayviewServices", targets: ["DayviewServices"]),
        .library(name: "DayviewUI", targets: ["DayviewUI"]),
        .executable(name: "RenderSamples", targets: ["RenderSamples"])
    ],
    targets: [
        .target(name: "CalendarCore"),
        .target(name: "DayviewServices", dependencies: ["CalendarCore"]),
        .target(name: "DayviewUI", dependencies: ["CalendarCore"]),
        .executableTarget(name: "RenderSamples", dependencies: ["DayviewUI", "CalendarCore"]),
        .testTarget(name: "DayviewServicesTests", dependencies: ["DayviewServices"]),
        .testTarget(name: "CalendarCoreTests", dependencies: ["CalendarCore", "DayviewUI"])
    ]
)
