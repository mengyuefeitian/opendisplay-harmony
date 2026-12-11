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

// 真 framework 里这两类是 appcast 条目与更新状态；发送端只用它们做
// delegate 回调的参数类型，不读任何属性，所以空实现足够。
public final class SUAppcastItem: NSObject {}
public final class SPUUserUpdateState: NSObject {
    public var userInitiated = false
}

// 真 framework 里这些回调是 @optional；这里的实现全部落地了，因此把它们
// 声明成 required 也能编译。真实构建用真 framework，不受影响。
public protocol SPUStandardUserDriverDelegate: AnyObject {
    var supportsGentleScheduledUpdateReminders: Bool { get }
    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState)
    func standardUserDriverWillFinishUpdateSession()
}

