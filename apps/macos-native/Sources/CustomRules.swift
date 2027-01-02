import Foundation

/// 原生本地自定义规则（保存在原生偏好里，不写共享 TS 状态；启动内核时以原生方式合入配置）。
struct NativeCustomRule: Codable, Identifiable, Equatable {
  var id: String
  var type: String
  var value: String
  var target: String
  var enabled: Bool
  var noResolve: Bool?
  /// 命中时发系统通知；间隔内同一规则不重复提醒。
  var notify: Bool? = nil
  /// 通知最小间隔（秒），nil 视为 60。
  var notifyInterval: Int? = nil
  /// 自定义通知正文；nil/留空使用默认文案。
  var notifyText: String? = nil

  var effectiveNotifyInterval: Int { max(5, notifyInterval ?? 60) }

  var raw: String {
    "\(type),\(value),\(target)" + (noResolve == true ? ",no-resolve" : "")
  }
}

/// 从菜单「添加规则…」带回来的快捷添加上下文（前台应用名/路径 + 最近的浏览器访问域名）。
struct RuleDraftContext: Identifiable, Equatable {
  let id: UUID
  let appName: String?
  let appPath: String?
  let domains: [String]
}

/// 将启用的本地自定义规则以 YAML 规则条目插入配置顶层 `rules:` 之前，保持其余内容不变。
enum NativeCustomRuleConfig {
  static func applying(customRules: [NativeCustomRule], to config: String) -> String {
    let enabled = customRules.filter { $0.enabled && !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
    guard !enabled.isEmpty else { return config }
    var normalized = config.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    // 含进程规则时确保内核启用进程查找，否则 PROCESS-PATH / PROCESS-NAME 无法匹配。
    let needsProcessLookup = enabled.contains { $0.type.uppercased() == "PROCESS-PATH" || $0.type.uppercased() == "PROCESS-NAME" }
    if needsProcessLookup, !normalized.split(separator: "\n").contains(where: { $0.hasPrefix("find-process-mode:") }) {
      normalized = "find-process-mode: always\n" + normalized
    }
    var lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let entries = enabled.map { rule -> String in
      let text = rule.raw.replacingOccurrences(of: "'", with: "''")
      return "- '\(text)'"
    }
    if let start = lines.firstIndex(where: { line in
      guard let first = line.first, first != " ", first != "\t" else { return false }
      return line.hasPrefix("rules:")
    }) {
      let rest = lines[start].dropFirst("rules:".count).trimmingCharacters(in: .whitespaces)
      let indent: String
      if let next = lines[(start + 1)...].first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty && $0.first != "#" }),
         let first = next.first, first == " " || first == "\t" {
        indent = String(next.prefix { $0 == " " || $0 == "\t" })
      } else {
        indent = "  "
      }
      var inserted = entries.map { indent + $0 }
      if rest.isEmpty {
        // 常见块列表：在 rules: 下一行插入。
      } else if rest == "[]" {
        lines[start] = "rules:"
      } else if rest.hasPrefix("[") && rest.hasSuffix("]") {
        // 行内数组（少见）：转换成块列表，保留原有规则在后。
        let inner = String(rest.dropFirst().dropLast())
        let originals = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        lines[start] = "rules:"
        inserted.append(contentsOf: originals.map { indent + "- \($0)" })
      } else {
        return config
      }
      lines.insert(contentsOf: inserted, at: start + 1)
      return lines.joined(separator: "\n") + (normalized.hasSuffix("\n") ? "\n" : "")
    }
    var suffix = "\nrules:\n"
    suffix += entries.map { "  " + $0 }.joined(separator: "\n") + "\n"
    return normalized + suffix
  }

  /// 最终规则视图：本地启用的自定义规则在前，订阅/配置规则在后。
  static func effectiveRules(customRules: [NativeCustomRule], configRules: [NativeConfigRule]) -> [NativeConfigRule] {
    let prefix = customRules.filter { $0.enabled && !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
    let combined = prefix.map(\.raw) + configRules.map(\.raw)
    return combined.enumerated().map { index, raw in NativeConfigRulesParser.makeRule(index: index, raw: raw) }
  }
}


extension Notification.Name {
  static let nodexOpenRules = Notification.Name("nodex.openRules")
  static let nodexOpenSettings = Notification.Name("nodex.openSettings")
  /// 运行日志已被清空：日志页据此丢弃本地缓存。
  static let nodexLogsCleared = Notification.Name("nodex.logsCleared")
}
