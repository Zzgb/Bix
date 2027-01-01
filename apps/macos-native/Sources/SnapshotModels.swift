import Foundation

/// 内核 `core.snapshot` 回包中原生菜单栏需要的字段。所有字段保持可选，
/// 兼容内核在停止、启动中或降级时省略部分字段的回包。
struct NativePortSettings: Decodable {
  var mixed: Int?
  var http: Int?
  var socks: Int?
  var redir: Int?
  var tproxy: Int?
}

struct NativeGroupMember: Decodable {
  var name: String
  var type: String?
  var kind: String?
}

struct NativeProxyGroup: Decodable, Identifiable {
  var name: String
  var type: String?
  var now: String?
  var all: [String]?
  var source: String?
  var selectable: Bool?
  var fixed: String?
  var members: [NativeGroupMember]?

  var id: String { name }

  /// 第三级菜单可选的节点名。优先使用内核确认的直接成员，避免把子策略组
  /// 或内置出站误当成可选节点；成员表缺省时退回 `all`。
  var nodeNames: [String] {
    if let members, !members.isEmpty {
      let nodes = members.filter { ($0.kind ?? "node") == "node" }.map(\.name)
      if !nodes.isEmpty { return nodes }
    }
    return all ?? []
  }

  var displayedNow: String {
    if let now, !now.isEmpty { return now }
    if let fixed, !fixed.isEmpty { return fixed }
    return "—"
  }
}

struct NativeProxyNodeInfo: Decodable {
  var name: String?
  var type: String?
  var delay: Int?
  /// 内核最近一次测速失败时为空/失败标记：值 "failed" 表示该节点当前无法连通（如超时）。
  var delayStatus: String?
}

struct NativeRecordCounts: Decodable {
  var connections: Int?
  var tcp: Int?
  var udp: Int?
  var requests: Int?
  var dns: Int?
}

struct NativeCoreSnapshot: Decodable {
  var coreVersion: String?
  var state: String?
  var mode: String?
  var revision: String?
  var profileId: String?
  var instanceId: String?
  var generation: Int?
  var startedAt: String?
  var systemProxy: Bool?
  var tun: Bool?
  var allowLan: Bool?
  var port: Int?
  var ports: NativePortSettings?
  var up: Int64?
  var down: Int64?
  var upPeak: Int64?
  var downPeak: Int64?
  var uploadTotal: Int64?
  var downloadTotal: Int64?
  var memory: Int64?
  var applicationMemory: Int64?
  var groups: [NativeProxyGroup]?
  var nodes: [NativeProxyNodeInfo]?
  var connections: [NativeConnectionRecord]?
  var recordCounts: NativeRecordCounts?
  var capabilities: [String: Bool]?
  var lastError: String?

  var groupList: [NativeProxyGroup] { groups ?? [] }
  var isRunning: Bool { state == "running" }
  var isChanging: Bool { state == "starting" || state == "stopping" }
}

/// `nodex.client.v1` 持久化记录里本阶段读取的字段；其余字段由旧客户端继续维护。
struct NativeStoredClient: Decodable {
  var profiles: [NativeStoredProfile]?
  var activeProfileId: String?
}

struct NativeStoredProfile: Decodable, Identifiable {
  var id: String
  var name: String
  var url: String?
  var config: String
  var revision: String
  var kind: String?
  var upload: Int64?
  var download: Int64?
  var total: Int64?
  var expire: Int64?
  var updatedAt: String?
  /// 由订阅响应头声明的账户入口信息（FBoard 用户中心或普通主页）。
  var apiType: String?
  var apiUrl: String?
  var homepage: String?
  /// 旧客户端保存在订阅记录里的自定义规则；首次使用原生规则页时只读接管。
  var routingRules: [NativeCustomRule]?
  /// 旧客户端保存的链式节点；原生首次使用时接管到原生存储。
  var proxyChains: [NativeProxyChain]?
  /// 账号订阅绑定的账号标识（站点 origin + 账号 id，登录时写入、不可修改）；未绑定账号时为 nil。
  var accountKey: String?
  /// 账号订阅绑定的账号显示名（用户名/邮箱），仅用于展示。
  var accountName: String?
  /// 账号订阅绑定的面板站点 origin。
  var accountSite: String?
}


/// 内核 `core.connectionPage` 的分页结果：只传当前页，避免每秒传全部连接。
struct NativeConnectionPage: Decodable {
  var instanceId: String?
  var sampledAt: String?
  var active: Int?
  var closed: Int?
  var matched: Int?
  var page: Int?
  var pageSize: Int?
  var rows: [NativeConnectionRecord]?
}

/// 原生「连接」页使用的活跃连接记录，字段来自内核 `core.snapshot` 的 connections。
struct NativeConnectionRecord: Decodable, Identifiable {
  var id: String
  var source: String?
  var process: String?
  var destination: String?
  var destinationHost: String?
  var destinationAddress: String?
  var network: String?
  var inbound: String?
  var rule: String?
  var chain: String?
  var outbound: String?
  var upload: Int64?
  var download: Int64?
  var startedAt: String?
}

/// 内核日志记录（`logs.get` 返回数组时的元素）。
struct NativeLogRecord: Decodable {
  var id: UInt64?
  var time: String?
  var level: String?
  var message: String?
}
