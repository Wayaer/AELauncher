import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  /// 由 xib 唤醒后接管窗口：挂上 Flutter 的 contentViewController、设定初始尺寸，
  /// 再把自己的窗口引用交给 HostBridge，后续的显示/隐藏、通知点击都通过它进行。
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    // iPhone X 的尺寸（375 × 812 逻辑像素）。这是 1×（上限）：窗口可以等比例缩到
    // 一半，拖动任意一条边都会锁住 375:812，不会拉成别的比例。
    let contentSize = NSSize(width: 375, height: 812)
    self.setContentSize(contentSize)
    self.contentMinSize = NSSize(width: contentSize.width / 2, height: contentSize.height / 2)
    self.contentMaxSize = contentSize
    self.contentAspectRatio = contentSize
    self.styleMask.insert(.resizable)
    // 最大尺寸就是当前尺寸，放大按钮没有意义。
    self.standardWindowButton(.zoomButton)?.isEnabled = false
    self.title = "AELauncher"
    // 窗口圆角处会露出窗口自身的底色：不显式设置就是系统窗口色，会和 Flutter 的
    // 深/浅背景（#1E1E1E / #F2F2F7）在四角形成一圈色差。用动态色跟随外观切换。
    self.backgroundColor = NSColor(name: nil) { appearance in
      let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      return dark
        ? NSColor(srgbRed: 0x1E / 255.0, green: 0x1E / 255.0, blue: 0x1E / 255.0, alpha: 1)
        : NSColor(srgbRed: 0xF2 / 255.0, green: 0xF2 / 255.0, blue: 0xF7 / 255.0, alpha: 1)
    }
    // 标题栏与内容融合：透明标题栏直接露出上面那个背景色，再去掉标题栏下方的
    // 分割线，红黄绿按钮和标题就像落在内容背景上，而不是独立的一条窗体栏。
    self.titlebarAppearsTransparent = true
    self.titlebarSeparatorStyle = .none

    RegisterGeneratedPlugins(registry: flutterViewController)
    HostBridge.shared.register(window: self)

    super.awakeFromNib()
  }
}

/// 应用平时以菜单栏附属（accessory）身份运行：只有打开设置窗口时才升成常规应用，
/// 这样后台跑虚拟机时只留菜单栏图标，不占 Dock 和 Cmd-Tab。
extension HostBridge {
  func showWindow() {
    // 先升到 regular 再显示窗口：反过来的话窗口会出现一瞬没有 Dock 图标/菜单栏的
    // 中间态，而且部分版本的 makeKeyAndOrderFront 在 accessory 下不保证抢到焦点。
    NSApp.setActivationPolicy(.regular)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
}
