import Cocoa

/// Android emulator 以子进程方式启动：这样它继承本 app 的沙箱、受同一份生命周期管辖，
/// app 结束时不会留下孤儿进程。命令行本身由 Dart 拼装，原生侧只负责"跑起来"。
extension HostBridge {
  var vmIsRunning: Bool { vmProcess?.isRunning ?? false }

  func startVM(_ args: [String: Any]) throws -> Int {
    guard let executable = args["executable"] as? String,
          let arguments = args["arguments"] as? [String],
          let workingDirectory = args["workingDirectory"] as? String else {
      throw HostError(code: "bad-arguments", message: "Missing VM arguments")
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory, isDirectory: true)
    process.qualityOfService = .userInteractive

    // 把 app 自身的环境变量带下去，再让 Dart 传来的键值覆盖。
    // 用覆盖（而不是合并成数组）是为了让 Dart 能改掉继承来的同名变量。
    var merged = ProcessInfo.processInfo.environment
    if let environment = args["environment"] as? [String: String] {
      merged.merge(environment) { _, new in new }
    }
    // emulator 的窗口是它自己的原生窗口，会把自己当成"常规 App"，在 Dock 里多出一个
    // 图标。这里注入辅助 dylib：DYLD_INSERT_LIBRARIES 让 emulator 启动时加载它，
    // 它再把 activation policy 钉成 accessory（无 Dock 图标/菜单栏），并把窗口标题、
    // 退出确认框换成 app 的文案。其余 DS_* 变量就是传给那个 dylib 的文案参数。
    //
    // 注意：注入要求 emulator 可执行文件不是带 library-validation 的 hardened runtime，
    // 因此 bundle-runtime.sh 会对随包分发的副本重新做 ad-hoc 签名。
    if arguments.contains("-avd") {
      let dylib = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/NoDockIcon.dylib")
      if FileManager.default.fileExists(atPath: dylib.path) {
        merged["DYLD_INSERT_LIBRARIES"] = dylib.path
        merged["DS_WINDOW_TITLE"] = "AELauncher"
        merged["DS_QUIT_MESSAGE"] = "Are you sure you want to quit AELauncher?"
        merged["DS_CANCEL_TITLE"] = "Cancel"
        merged["DS_QUIT_TITLE"] = "Quit"
        merged["DS_APP_BUNDLE"] = Bundle.main.bundlePath
      }
    }
    // sdl2-compat（随包的 libSDL2-2.0.0.dylib）运行时用裸文件名 dlopen("libSDL3.dylib")，
    // 裸名只查 DYLD_LIBRARY_PATH 和当前工作目录，不会按 @loader_path 解析，于是
    // 麦克风走 SDL 音频后端时必然加载失败，QEMU 弹 "Failed loading SDL3 library"
    // 的致命错误然后退出。这里把随包分发的 Contents/Frameworks/qemu 补进搜索路径。
    let frameworks = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks/qemu")
    if FileManager.default.fileExists(atPath: frameworks.path) {
      var paths = [frameworks.path]
      if let existing = merged["DYLD_LIBRARY_PATH"], !existing.isEmpty {
        paths.append(existing)
      }
      merged["DYLD_LIBRARY_PATH"] = paths.joined(separator: ":")
      merged["DYLD_FALLBACK_LIBRARY_PATH"] = paths.joined(separator: ":")
    }
    process.environment = merged

    // 把 emulator 的命令行和输出留在磁盘旁边，出问题时能直接看到原因，
    // 也不必让它的日志混进 app 自身的 stdout。
    let logURL = URL(fileURLWithPath: workingDirectory, isDirectory: true).appendingPathComponent("aelauncher.log")
    FileManager.default.createFile(atPath: logURL.path, contents: nil)
    if let handle = try? FileHandle(forWritingTo: logURL) {
      handle.write(Data((([executable] + arguments).joined(separator: " ") + "\n\n").utf8))
      process.standardOutput = handle
      process.standardError = handle
    }

    // 无论 QEMU 是正常退出还是崩溃，都要收尾：关日志、删 pid 文件、清空引用，
    // 最后发一个 vm.exited 事件让 Dart 更新界面状态。
    // pid 文件必须在这里删：它代表"还有一个 QEMU 在跑"，留着会让下次启动时的
    // killStale 去处理一个已经不存在的进程。
    process.terminationHandler = { [weak self] finished in
      let pid = finished.processIdentifier
      try? self?.logHandles.removeValue(forKey: pid)?.close()
      self?.vmProcesses.removeValue(forKey: pid)
      let pidFile = URL(fileURLWithPath: workingDirectory, isDirectory: true).appendingPathComponent("qemu.pid")
      try? FileManager.default.removeItem(at: pidFile)
      self?.sendEvent(["event": "vm.exited", "pid": Int(pid), "code": Int(finished.terminationStatus)])
    }
    do {
      try process.run()
      let pid = process.processIdentifier
      vmProcesses[pid] = process
      return Int(pid)
    } catch {
      throw HostError(code: "launch", message: error.localizedDescription)
    }
  }

  /// 先礼后兵：`terminate()` 发 SIGTERM，让 QEMU 有机会关窗口、刷盘、正常退出；
  /// 超过 graceMs（默认 8 秒）还活着就 SIGKILL 强杀，避免关机流程被卡死。
  ///
  /// 用后台队列延时而不是阻塞主线程，是因为这段等待要跨越好几秒，
  /// 而 UI 和后续的 FFI 调用都还在主线程上排队。
  func stopVM(_ args: [String: Any]) {
    let pid = args["pid"] as? Int32 ?? 0
    guard let process = (pid == 0 ? vmProcess : vmProcesses[pid]), process.isRunning else {
      return
    }
    let grace = (args["graceMs"] as? Int ?? 8000)
    process.terminate()
    DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(grace)) {
      if process.isRunning { kill(pid, SIGKILL) }
    }
  }

  /// Cmd-Q 等任何绕过 Dart 托盘菜单的退出路径，也必须顺手把 QEMU 带走。
  ///
  /// 这里是同步等待（每 50ms 轮询，最多 5 秒）而不是像 stopVM 那样异步：
  /// 应用马上就要终止了，异步的 SIGKILL 定时器根本不会被触发，只能在此刻
  /// 阻塞等出结果，否则 QEMU 就成了孤儿进程继续占着磁盘和端口。
  func terminateVMForQuit() {
    for process in vmProcesses.values where process.isRunning {
      let pid = process.processIdentifier
      process.terminate()
      let deadline = Date().addingTimeInterval(5)
      while process.isRunning && Date() < deadline {
        usleep(50_000)
      }
      if process.isRunning {
        kill(pid, SIGKILL)
      }
    }
  }

  /// 把 QEMU 的显示窗口带到最前。它自己是 accessory 进程，跨进程直接
  /// `activate` 经常被系统忽略（窗口留在原层级），所以先发 Darwin 通知，
  /// 让注入了 NoDockIcon.dylib 的 QEMU 在自己的进程里把窗口抬起来；
  /// 通知不可用时（比如用了本机 SDK 的 emulator）再退回激活进程。
  func raiseEmulator() {
    guard let pid = vmProcess?.processIdentifier else { return }
    CFNotificationCenterPostNotification(
      CFNotificationCenterGetDarwinNotifyCenter(),
      CFNotificationName("com.aelauncher.emulator.raise" as CFString),
      nil, nil, true)
    NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateAllWindows])
  }

  /// 崩溃退出会留下 qemu.pid，下次启动时由这里清掉。
  ///
  /// 流程是 SIGTERM -> 最多等 4 秒 -> SIGKILL：残留进程可能正占着磁盘镜像的锁，
  /// 直接 SIGKILL 有损坏镜像的风险，所以先给它退出机会。`kill(pid, 0)` 只做权限
  /// 与存在性探测、不真的发信号，用来轮询进程是否还在。
  /// 无论进程是否还活着，最后都把 pid 文件删掉；否则这条残留记录会一直留着，
  /// 让每次启动都得重新走一遍清理流程。
  func killStale(_ args: [String: Any]) {
    guard let path = args["pidFile"] as? String,
          let text = try? String(contentsOfFile: path, encoding: .utf8),
          let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
    if kill(pid, 0) == 0 {
      kill(pid, SIGTERM)
      for _ in 0..<40 where kill(pid, 0) == 0 { usleep(100_000) }
      if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }
    try? FileManager.default.removeItem(atPath: path)
  }
}
