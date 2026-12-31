import Foundation

/// Mac 独立版仅有一个普通用户内核。串行化初始化、偏好写入和连接变更；
/// 测速、订阅下载和诊断不占用该串行通道，以便并发测速和随时读取进度。
private actor NodexDesktopRuntime {
  private let runtime = NodexRuntime()
  private let store = NodexSecureStore()
  private let mitmHost = NodexLocalMitm()
  private var initialized = false

  func perform(_ method: String, _ payload: [String: Any]) async throws -> Any {
    if !initialized {
      try runtime.initialize(role: "tunnel")
      try NodexSettings.restoreDesired(runtime, store: store)
      initialized = true
    }

    switch method {
    case "core.start":
      var parameters = payload
      parameters.removeValue(forKey: "controlTileId")
      if parameters.removeValue(forKey: "restoreIfStopped") as? Bool == true {
        let current = try runtime.invoke("core.snapshot") as? [String: Any]
        guard let state = current?["state"] as? String, state == "stopped" || state == "error" else {
          throw NodexNativeError(code: "PROFILE_CHANGED", message: "连接状态已改变，未覆盖当前连接")
        }
      }
      // 首次连接由桌面偏好分别开启系统代理和 TUN。热切换时未指定的开关沿用内核实际状态。
      return try runtime.invoke(method, payload: parameters)
    case "core.stop", "core.select", "core.mode", "core.rules.set", "core.systemProxy", "core.tun", "core.desktopResume":
      return try runtime.invoke(method, payload: payload)
    case "settings.get", "settings.set", "settings.sync":
      let result = try runtime.invoke(method, payload: payload)
      if method == "settings.sync" {
        try store.write(NodexAppleConfiguration.desiredMirrorKey, value: payload)
      } else if method == "settings.set", let envelope = result as? [String: Any],
        let view = envelope["settings"] as? [String: Any] {
        try store.write(NodexAppleConfiguration.settingsKey, value: NodexSettings.patch(view))
        try store.write(NodexAppleConfiguration.desiredMirrorKey, value: NodexSettings.syncPayload(view))
      }
      return result
    case "mitm.get", "mitm.configure", "mitm.certificate", "mitm.set", "mitm.records", "mitm.clear":
      return try mitmHost.invoke(method, payload, runtime: runtime)
    default:
      let engine = runtime
      return try await Task.detached(priority: .userInitiated) {
        try engine.invoke(method, payload: payload)
      }.value
    }
  }

  func shutdown() throws {
    guard initialized else { return }
    // 仅真正退出时记录正在运行的开关。普通断开不触发下次启动时的自动连接。
    _ = try runtime.invoke("core.desktopExit")
  }
}

/// JS 桥接使用统一的命令和快照格式，桌面控制器直接管理本地内核。
@MainActor
final class NodexVPNController {
  static let shared = NodexVPNController()
  private let desktop = NodexDesktopRuntime()

  func request(_ method: String, _ payload: [String: Any]) async throws -> Any {
    let result = try await desktop.perform(method, payload)
    guard var snapshot = result as? [String: Any], var capabilities = snapshot["capabilities"] as? [String: Bool] else {
      return result
    }
    // 停止状态下也可根据内核上报的能力预选网络开关。
    capabilities.merge(["lan": false, "fileImport": true,
      "packetFlow": false, "previewDelayBatch": true, "startup": true]) { _, value in value }
    snapshot["capabilities"] = capabilities
    if let bytes = NodexProcessMemory.residentBytes { snapshot["applicationMemory"] = bytes }
    return snapshot
  }

  func snapshot(_ options: [String: Any] = [:]) async throws -> Any {
    try await request("core.snapshot", options)
  }
  func start(_ payload: [String: Any]) async throws -> Any {
    try await request("core.start", payload)
  }
  func stop(controlId: Any? = nil) async throws -> Any {
    try await request("core.stop", [:])
  }
  func shutdown() async throws { try await desktop.shutdown() }
  func validate(_ payload: [String: Any]) async throws -> Any {
    try await request("core.validate", payload)
  }
  func setRoutingRule(_ payload: [String: Any]) async throws -> Any {
    try await request("core.rules.set", payload)
  }
  func diagnose(_ method: String, _ payload: [String: Any]) async throws -> Any {
    try await request(method, payload)
  }
  func requestRemoteRule(_ method: String, _ payload: [String: Any]) async throws -> Any {
    try await request(method, payload)
  }
  func evaluateRoutingScript(_ method: String, _ payload: [String: Any]) async throws -> Any {
    try await request(method, payload)
  }
  func settings(_ method: String, _ payload: [String: Any]) async throws -> Any {
    try await request(method, payload)
  }
  func traffic(_ method: String, _ payload: [String: Any]) async throws -> Any {
    try await request(method, payload)
  }
  func localMitm(_ method: String, _ payload: [String: Any]) async throws -> Any {
    try await request(method, payload)
  }
}
