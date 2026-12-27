import Foundation
import os

/// 线上数据与本地缓存的入口校验（未进签名范围的字段、会交给外部命令的字符串、可能重复的键）。
enum InputGuards {
    static let log = Logger(subsystem: "com.joshlabs.joshbox", category: "input-guards")

    /// 校验目录里的 appBundleName（它不在签名范围内，却会被拿来拼路径）。
    /// 返回 nil 表示合格（含「没填」）；否则返回给用户看的原因。
    static func appBundleNameProblem(_ name: String?) -> String? {
        guard let name else { return nil }
        if name.isEmpty { return "应用包名为空" }
        if name.contains("/") || name.contains("\\") { return "应用包名含有路径分隔符" }
        if name.contains("..") { return "应用包名含有连续的点" }
        if !name.hasSuffix(".app") { return "应用包名不是以 .app 结尾" }
        return nil
    }

    private static let brewExtraChars: Set<Character> = [".", "_", "-", "@", "+"]

    /// Homebrew 包名白名单：只允许 ASCII 字母数字和 . _ - @ +，不含斜杠，不以横线开头，不为空。
    static func isValidBrewPackageName(_ name: String) -> Bool {
        guard let first = name.first, first != "-" else { return false }
        return name.allSatisfy { ch in
            (ch.isASCII && (ch.isLetter || ch.isNumber)) || brewExtraChars.contains(ch)
        }
    }

    /// 按键建索引；键重复时保留第一个，不崩溃，并记一条日志。
    static func indexKeepingFirst<Element, Key: Hashable>(
        _ items: [Element],
        source: String,
        key: (Element) -> Key
    ) -> [Key: Element] {
        var result: [Key: Element] = [:]
        result.reserveCapacity(items.count)
        for item in items {
            let k = key(item)
            if result[k] == nil {
                result[k] = item
            } else {
                log.error("\(source, privacy: .public)：发现重复的键 \(String(describing: k), privacy: .public)，保留第一个")
            }
        }
        return result
    }
}
