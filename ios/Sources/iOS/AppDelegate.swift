import UIKit

// MARK: - iOS AppDelegate（B+C 返工 #6：后台会话系统回调）

/// iOS 端 UIApplicationDelegate：接管 background URLSession 的系统事件。
/// 通过 `UIApplicationDelegateAdaptor` 注入 AfusektApp（Shared，#if os(iOS) 守卫）。
///
/// 职责（只做这一件事）：
/// - handleEventsForBackgroundURLSession：APP 被系统唤醒投递下载事件时，
///   先确保 DownloadManager.shared 完成初始化（惰性 session 会重建并自动
///   恢复任务），再把系统 completionHandler 存进 DownloadManager；
/// - urlSessionDidFinishEvents（DownloadManager 内实现）回调该 handler 并置 nil。
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        // 触碰 shared 触发初始化：session（lazy）以本 identifier 重建，
        // background 任务由 URLSession 自动重投递给 delegate。
        let manager = DownloadManager.shared
        manager.backgroundCompletionHandler = completionHandler
    }
}
