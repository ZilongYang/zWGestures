import Foundation
import os

/// 诊断日志与诊断采集的总开关。
///
/// 2026-10-18 排查「轨迹不跟手 / 折线手势偶发不识别」时装了一批埋点（一笔内的事件时间线、
/// HID 事件新鲜度、每笔的结构摘要与轨迹点序列）。那些行对定位有用、对日常使用只是噪音，
/// 而且轨迹点序列要在拦截器线程上拼字符串。所以它们统一由环境变量 `ZWG_DIAG=1` 打开；
/// 默认关闭时**连采集都不做**，拦截器线程的开销回到埋点之前。
/// 现场数据与结论见 docs/ROADMAP.md §25，完整方案见 docs/PLAN-2026-10-18.md。
public enum Diagnostics {
    public static let isEnabled = ProcessInfo.processInfo.environment["ZWG_DIAG"] == "1"
}

/// Centralised `os.Logger` handles.
///
/// Prefer these over `print` so output is visible in Console.app or via:
/// `log stream --predicate 'subsystem == "io.github.zilongyang.zwgestures"'`
public enum Log {
    public static let subsystem = "io.github.zilongyang.zwgestures"

    public static let app = Logger(subsystem: subsystem, category: "app")
    public static let config = Logger(subsystem: subsystem, category: "config")
    public static let input = Logger(subsystem: subsystem, category: "input")
    public static let recog = Logger(subsystem: subsystem, category: "recog")
    public static let target = Logger(subsystem: subsystem, category: "target")
    public static let action = Logger(subsystem: subsystem, category: "action")
    public static let overlay = Logger(subsystem: subsystem, category: "overlay")
    public static let ui = Logger(subsystem: subsystem, category: "ui")
    public static let finder = Logger(subsystem: subsystem, category: "finder")
}
