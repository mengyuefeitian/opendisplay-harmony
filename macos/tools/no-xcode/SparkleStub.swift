// 最小 Sparkle 存根：只够 Mac 发送端编译并运行，不含任何自动更新能力。
//
// 用途：在**没有 Xcode / 没有 SwiftPM**的机器上用 swiftc 直接构建本地开发版。
// 上游通过 SPM 依赖 Sparkle 2.x；本地私有构建不需要自动更新，用这个存根替代，
// 免去下载 framework、嵌入 XPC service、配 appcast 与 EdDSA 公钥那一整套。
//
// 真要用自动更新（发正式版）时删掉它，改回 Sparkle 官方 framework。
import Foundation

public final class SPUUpdater: NSObject {
    @objc public dynamic var canCheckForUpdates = true
    public var automaticallyChecksForUpdates = false
    public func checkForUpdates() {}
}

public final class SPUStandardUpdaterController: NSObject {
    public let updater = SPUUpdater()
    public init(startingUpdater: Bool,
                updaterDelegate: AnyObject?,
                userDriverDelegate: AnyObject?) {}
}
