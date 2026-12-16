import Foundation

/// 定制点 2：遥测抽象。
/// Android 版依赖 Firebase Analytics / Crashlytics / Installations / Sessions /
/// MLKit Firelog / OpenTelemetry API；本定制版全部移除，
/// 只保留协议与调用点，默认实现 NullTelemetry 全部落空。
protocol Telemetry {
    func screenView(_ screen: String)
    func logEvent(_ name: String, parameters: [String: String])
    func recordError(_ error: Error, context: String)
    func setUserProperty(_ value: String?, forKey key: String)
}

/// 默认实现：什么都不做（无 Firebase、无分析、无崩溃上报）。
struct NullTelemetry: Telemetry {
    func screenView(_ screen: String) {}
    func logEvent(_ name: String, parameters: [String: String]) {}
    func recordError(_ error: Error, context: String) {}
    func setUserProperty(_ value: String?, forKey key: String) {}
}
