import Foundation

/// 全部格式化器集中缓存：DateFormatter/ISO8601 创建成本高，禁止在渲染或轮询路径里反复新建。
/// 仅在主线程使用。
private enum NodexFormatters {
  static let elapsedParser: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()
  static let elapsedParserNoFraction: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
  }()
  static let expiryOutput: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
  }()
  static let todayKey: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
  }()
  static let dateTimeOutput: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "MM-dd HH:mm"
    return formatter
  }()
  static let logTimestampOutput: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "MM-dd HH:mm:ss"
    return formatter
  }()
}

/// 与主界面共用的字节格式：1024 进制，B 不带小数，其余最多两位小数。
func nodexBytes(_ value: Int64?, suffix: String = "") -> String {
  guard let value, value >= 0 else { return "—" }
  let units = ["B", "KB", "MB", "GB", "TB"]
  let amount = Double(value)
  let level = value > 0 ? min(4, Int(floor(log(amount) / log(1024)))) : 0
  let scaled = amount / pow(1024, Double(level))
  let text: String
  if level == 0 {
    text = String(format: "%.0f", scaled)
  } else {
    var fraction = String(format: "%.2f", scaled)
    while fraction.hasSuffix("0") { fraction.removeLast() }
    if fraction.hasSuffix(".") { fraction.removeLast() }
    text = fraction
  }
  return "\(text) \(units[level])\(suffix)"
}

/// 运行时长：内核 startedAt 为 RFC3339（Go 可能带纳秒小数），按本地当前时间折算 HH:MM:SS。
func nodexElapsed(_ startedAt: String?, now: Date = Date()) -> String {
  guard let startedAt else { return "—" }
  var start = NodexFormatters.elapsedParser.date(from: startedAt)
  if start == nil { start = NodexFormatters.elapsedParserNoFraction.date(from: startedAt) }
  guard let start else { return "—" }
  let seconds = max(0, Int(now.timeIntervalSince(start)))
  let hours = seconds / 3600
  let minutes = (seconds % 3600) / 60
  let remainder = seconds % 60
  return String(format: "%02d:%02d:%02d", hours, minutes, remainder)
}

/// 订阅到期时间：兼容秒与毫秒时间戳，按本地时区显示日期。
func nodexExpiry(_ expire: Int64?) -> String? {
  guard let expire, expire > 0 else { return nil }
  let seconds = expire > 1_000_000_000_000 ? Double(expire) / 1000 : Double(expire)
  let date = Date(timeIntervalSince1970: seconds)
  return NodexFormatters.expiryOutput.string(from: date)
}

/// 当前时间的中文短格式，供「今日已用」「运行时长」等概览行使用。
func nodexTodayKey(_ date: Date = Date()) -> String {
  NodexFormatters.todayKey.string(from: date)
}

/// ISO8601 时间转本地 "MM-dd HH:mm"；无法解析返回 nil。
func nodexDateTime(_ value: String?) -> String? {
  guard let value, !value.isEmpty else { return nil }
  var date = NodexFormatters.elapsedParser.date(from: value)
  if date == nil { date = NodexFormatters.elapsedParserNoFraction.date(from: value) }
  guard let date else { return nil }
  return NodexFormatters.dateTimeOutput.string(from: date)
}

/// 内核日志时间转本地 "MM-dd HH:mm:ss"；无法解析原样返回，供日志行与本地文件共用。
func nodexLogTimestamp(_ value: String?) -> String {
  guard let value else { return "-- --:--:--" }
  var date = NodexFormatters.elapsedParser.date(from: value)
  if date == nil { date = NodexFormatters.elapsedParserNoFraction.date(from: value) }
  guard let date else { return value }
  return NodexFormatters.logTimestampOutput.string(from: date)
}

/// 将内核/订阅中的节点 type 统一为界面展示的协议名。
func nodexProtocolLabel(_ raw: String?) -> String? {
  guard let raw else { return nil }
  let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !value.isEmpty else { return nil }
  switch value.lowercased() {
  case "shadowsocks", "ss": return "Shadowsocks (SS)"
  case "shadowsocksr", "ssr": return "ShadowsocksR (SSR)"
  case "snell": return "Snell"
  case "socks5", "socks": return "SOCKS5"
  case "http", "https": return "HTTP"
  case "vmess": return "VMess"
  case "vless": return "VLESS"
  case "trojan": return "Trojan"
  case "hysteria", "hy": return "Hysteria"
  case "hysteria2", "hy2": return "Hysteria2"
  case "wireguard", "wg": return "WireGuard"
  case "tuic": return "TUIC"
  case "ssh": return "SSH"
  case "mieru": return "Mieru"
  case "anytls": return "AnyTLS"
  case "sudoku": return "Sudoku"
  case "masque": return "MASQUE"
  case "trusttunnel": return "TrustTunnel"
  case "shadowquic": return "ShadowQUIC"
  case "openvpn": return "OpenVPN"
  case "tailscale": return "Tailscale"
  case "zerotier": return "ZeroTier"
  case "easytier": return "EasyTier"
  case "gostrelay", "gost-relay", "gost_relay": return "Gost Relay"
  case "rematch": return "Rematch"
  default: return value
  }
}
