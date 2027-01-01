import Foundation

struct NativeRuleHit: Decodable {
  var index: Int
  var disabled: Bool?
  var hits: String?
}

struct NativeConfigRule: Identifiable, Equatable {
  let id: Int
  let raw: String
  let type: String
  let value: String
  let target: String
}

/// 从已保存的 Mihomo YAML 配置里提取顶层 `rules:` 字符串列表；只读展示，不执行规则脚本。
enum NativeConfigRulesParser {
  static func parse(_ config: String) -> [NativeConfigRule] {
    let normalized = config.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    guard let start = lines.firstIndex(where: { line in
      guard let first = line.first, first != " ", first != "\t" else { return false }
      return line.hasPrefix("rules:")
    }) else { return [] }
    let inline = lines[start].dropFirst("rules:".count).trimmingCharacters(in: .whitespaces)
    if inline.hasPrefix("[") {
      // 行内数组形式（少见）：简单拆分顶层逗号。
      let inner = inline.dropFirst().dropLast(inline.hasSuffix("]") ? 1 : 0)
      let rawItems = splitFields(String(inner)).map { stripScalar($0.trimmingCharacters(in: .whitespaces)) }
      return rawItems.enumerated().filter { !$0.element.isEmpty }.map { makeRule(index: $0.offset, raw: $0.element) }
    }
    var result: [NativeConfigRule] = []
    var cursor = start + 1
    while cursor < lines.count {
      let line = lines[cursor]
      if let first = line.first, first != " ", first != "\t", !line.hasPrefix("#") { break }
      let trimmed = stripComment(line).trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("-") {
        let raw = stripScalar(trimmed.dropFirst().trimmingCharacters(in: .whitespaces))
        if !raw.isEmpty { result.append(makeRule(index: result.count, raw: raw)) }
      }
      cursor += 1
    }
    return result
  }

  static func makeRule(index: Int, raw: String) -> NativeConfigRule {
    let fields = splitFields(raw).map { $0.trimmingCharacters(in: .whitespaces) }
    let type = fields.first?.uppercased() ?? ""
    let target = fields.count >= 2 ? fields.last ?? "" : ""
    let value = fields.count >= 3 ? fields.dropFirst().dropLast().joined(separator: ",") : (fields.count == 2 ? fields[0] : raw)
    return NativeConfigRule(id: index, raw: raw, type: type, value: value, target: target)
  }

  static func splitFields(_ raw: String) -> [String] {
    var fields: [String] = []
    var current = ""
    var depth = 0
    var inSingle = false, inDouble = false
    var previous: Character = " "
    for ch in raw where !(ch == "#" && depth == 0 && !inSingle && !inDouble && (previous == " " || previous == "\t")) {
      if inDouble { current.append(ch); if ch == "\"" { inDouble = false }; previous = ch; continue }
      if inSingle { current.append(ch); if ch == "'" { inSingle = false }; previous = ch; continue }
      if ch == "\"" { inDouble = true; current.append(ch) }
      else if ch == "'" { inSingle = true; current.append(ch) }
      else if ch == "(" || ch == "[" || ch == "{" { depth += 1; current.append(ch) }
      else if ch == ")" || ch == "]" || ch == "}" { depth -= 1; current.append(ch) }
      else if ch == ",", depth == 0 { fields.append(current); current = "" }
      else { current.append(ch) }
      previous = ch
    }
    if !current.trimmingCharacters(in: .whitespaces).isEmpty || !fields.isEmpty { fields.append(current) }
    return fields
  }

  static func stripComment(_ line: String) -> String {
    var output = ""
    var inSingle = false, inDouble = false, escaped = false
    var previous: Character = " "
    for ch in line {
      if inDouble {
        output.append(ch)
        if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inDouble = false }
        previous = ch; continue
      }
      if inSingle { output.append(ch); if ch == "'" { inSingle = false }; previous = ch; continue }
      if ch == "\"" { inDouble = true; output.append(ch) }
      else if ch == "'" { inSingle = true; output.append(ch) }
      else if ch == "#", previous == " " || previous == "\t" { break }
      else { output.append(ch) }
      previous = ch
    }
    return output
  }

  static func stripScalar(_ raw: String) -> String {
    let value = raw.trimmingCharacters(in: .whitespaces)
    guard value.count >= 2 else { return value }
    if value.hasPrefix("\""), value.hasSuffix("\"") { return String(value.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"") }
    if value.hasPrefix("'"), value.hasSuffix("'") { return String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'") }
    return value
  }
}

struct NativeTraceRule: Decodable {
  var index: Int?
  var type: String?
  var payload: String?
  var adapter: String?
  var subRule: String?
}

struct NativeTraceStep: Decodable, Identifiable {
  var index: Int?
  var type: String?
  var payload: String?
  var adapter: String?
  var subRule: String?
  var status: String?
  var id: String { "\(index ?? -1)-\(type ?? "")-\(payload ?? "")-\(status ?? "")" }
}

struct NativeRuleTraceResult: Decodable {
  var mode: String?
  var revision: String?
  var profileId: String?
  var instanceId: String?
  var host: String?
  var port: Int?
  var network: String?
  var resolvedIp: String?
  var dnsAttempted: Bool?
  var dnsError: String?
  var outbound: String?
  var chain: [String]?
  var matchedRule: NativeTraceRule?
  var steps: [NativeTraceStep]?
  var omittedSteps: Int?
}


/// 自定义规则导入：支持
/// 1) 完整 Clash/Mihomo 规则行 `TYPE,value,target[,no-resolve]`（可带 YAML `- ` 前缀、`#` 注释）；
/// 2) 省略目标策略的规则集行 `TYPE,value`（目标留空，由导入弹窗的统一目标策略补齐）；
/// 3) 域名列表写法 `+.example.com` / `example.com` / `.example.com` / CIDR（转为 DOMAIN-SUFFIX 或 IP-CIDR）。
enum NativeCustomRulesImportParser {
  private static let knownTypes: Set<String> = [
    "DOMAIN", "DOMAIN-SUFFIX", "DOMAIN-KEYWORD", "IP-CIDR", "IP-CIDR6", "GEOIP", "GEOSITE",
    "RULE-SET", "PROCESS-NAME", "PROCESS-PATH", "DST-PORT", "NETWORK", "AND", "OR", "NOT", "SUB-RULE",
    "SRC-IP-CIDR", "SRC-PORT", "IN-PORT", "IN-TYPE", "IN-USER", "DLCID", "IP-ASN", "SRC-GEOIP",
  ]

  static func parse(_ source: String) -> [NativeCustomRule] {
    let normalized = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    var result: [NativeCustomRule] = []
    for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
      var text = NativeConfigRulesParser.stripComment(String(rawLine)).trimmingCharacters(in: .whitespaces)
      if text.isEmpty || text == "---" || text == "..." || text.hasPrefix("#") { continue }
      if text.hasPrefix("- ") { text = String(text.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
      // 跳过 YAML 结构键（rules: / payload: / proxies: 等）和不含规则特征的头信息。
      if text.hasSuffix(":") && !text.contains(",") { continue }
      if ["payload:", "rules:", "rule-providers:", "proxy-groups:", "proxies:"].contains(text.lowercased()) { continue }
      if text.hasPrefix("{") || text.hasPrefix("[") { continue }
      if let rule = parseRuleLine(text) { result.append(rule) }
    }
    return result
  }

  static func parseRuleLine(_ rawLine: String) -> NativeCustomRule? {
    var text = rawLine.trimmingCharacters(in: .whitespaces)
    if text.count >= 2, (text.hasPrefix("'") && text.hasSuffix("'")) || (text.hasPrefix("\"") && text.hasSuffix("\"")) {
      text = String(text.dropFirst().dropLast())
    }
    guard !text.isEmpty else { return nil }
    // 常见域名列表写法：+.example.com / .example.com / example.com / CIDR。
    if !text.contains(",") {
      if text.hasPrefix("+.") {
        let domain = String(text.dropFirst(2)).lowercased()
        guard isValidDomain(domain) else { return nil }
        return make(type: "DOMAIN-SUFFIX", value: domain, target: "", noResolve: false)
      }
      if text.hasPrefix(".") {
        let domain = String(text.dropFirst()).lowercased()
        guard isValidDomain(domain) else { return nil }
        return make(type: "DOMAIN-SUFFIX", value: domain, target: "", noResolve: false)
      }
      if text.contains("/"), text.range(of: #"^[0-9a-fA-F:.]+/[0-9]{1,3}$"#, options: .regularExpression) != nil {
        return make(type: text.contains(":") ? "IP-CIDR6" : "IP-CIDR", value: text, target: "", noResolve: true)
      }
      let domain = text.lowercased()
      guard isValidDomain(domain) else { return nil }
      return make(type: "DOMAIN-SUFFIX", value: domain, target: "", noResolve: false)
    }
    let fields = NativeConfigRulesParser.splitFields(text).map { $0.trimmingCharacters(in: .whitespaces) }
    guard fields.count >= 2 else { return nil }
    let type = fields[0].uppercased()
    guard knownTypes.contains(type) || (type.range(of: #"^[A-Z][A-Z0-9-]{1,24}$"#, options: .regularExpression) != nil && type != "MATCH") else { return nil }
    if fields.count == 2 {
      let value = fields[1]
      guard !value.isEmpty else { return nil }
      return make(type: type, value: value, target: "", noResolve: false)
    }
    var target = fields.last ?? ""
    var noResolve = false
    var valueEnd = fields.count - 1
    if target.lowercased() == "no-resolve", fields.count >= 4 {
      noResolve = true
      target = fields[fields.count - 2]
      valueEnd = fields.count - 2
    }
    let value = fields[1..<valueEnd].joined(separator: ",")
    guard !value.isEmpty, !target.isEmpty else { return nil }
    return make(type: type, value: value, target: target, noResolve: noResolve)
  }

  private static func make(type: String, value: String, target: String, noResolve: Bool) -> NativeCustomRule {
    NativeCustomRule(id: "routing-\(UUID().uuidString.lowercased())", type: type, value: value, target: target, enabled: true, noResolve: noResolve ? true : nil)
  }

  private static func isValidDomain(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= 253 else { return false }
    return value.split(separator: ".").allSatisfy { label in
      !label.isEmpty && label.count <= 63 && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }
  }
}
