// 状态机与总编排：原 AELauncher.swift 里的全部业务逻辑都搬到了这里，
// 让 macOS 与 Windows 共享同一份实现。
//
// 边界划分：原生宿主只负责启动 QEMU 并持有它的窗口；ADB 会话、镜像管理、
// 应用安装、通知转发、托盘菜单模型都由 Dart 侧负责，通过 HostBridge 下发。
//
// 状态迁移：notInstalled -> off -> starting -> running -> stopping -> off，
// 启动失败则落到 failed（可从 failed 重新 start）。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'package:aelauncher/host/host_bridge.dart';
import 'package:aelauncher/l10n/l10n.dart';
import 'package:aelauncher/core/adb/adb_connection.dart';
import 'package:aelauncher/core/adb/adb_key.dart';
import 'package:aelauncher/core/adb/adb_sync.dart';
import 'package:aelauncher/core/app/android_app.dart';
import 'package:aelauncher/core/vm/android_image.dart';
import 'package:aelauncher/core/device/android_setup.dart';
import 'package:aelauncher/core/device/device_spoof.dart';
import 'package:aelauncher/core/app/app_catalog.dart';
import 'package:aelauncher/core/host/config.dart';
import 'package:aelauncher/core/vm/downloader.dart';
import 'package:aelauncher/core/device/notification_relay.dart';
import 'package:aelauncher/core/device/package_installer.dart';
import 'package:aelauncher/core/host/paths.dart';
import 'package:aelauncher/core/image_config.dart';
import 'package:aelauncher/core/settings.dart';
import 'package:aelauncher/core/status.dart';
import 'package:aelauncher/core/vm/vm_profile.dart';
import 'package:aelauncher/core/vm/vm_session.dart';

class Busy {
  const Busy(
    this.message, {
    this.title,
    this.progress,
    this.received,
    this.total,
    this.startedAt,
    this.cancellable = false,
  });

  final String message;

  /// 有标题时遮罩顶部显示它，正文只显示进度细节；没有标题就退回只显示 [message]。
  final String? title;
  final double? progress;

  /// 下载类任务才有：已接收字节、总字节与开始时间，用来显示容量和剩余时间。
  final int? received;
  final int? total;
  final DateTime? startedAt;

  /// 可中断的任务（下载镜像）才在遮罩上给一个“取消”按钮。
  final bool cancellable;
}

class Notice {
  const Notice(this.title, this.message);

  final String title;
  final String message;
}

class AELauncherController extends ChangeNotifier {
  AELauncherController._();

  static final AELauncherController instance = AELauncherController._();

  final AELauncherSettings settings = AELauncherSettings.instance;

  /// 每个镜像对应一个会话；key 是镜像目录路径。多开时各自持有 pid / 端口 / ADB / 数据目录。
  final Map<String, VmSession> sessions = {};

  /// 端口分配必须串行：并发启动多个镜像时，上一次分配要先把 adbPort 写回会话，
  /// 下一次计算被占用的端口才能避开它，否则两个实例会选中同一对端口。
  Future<void> _portQueue = Future<void>.value();

  /// 当前镜像（设置页、托盘、应用列表作用的对象）。切换它不会停止其他镜像。
  AndroidImage? image;
  Busy? busy;
  Notice? notice;

  StreamSubscription<Map<String, dynamic>>? _hostEvents;
  bool _initialized = false;
  bool _quitting = false;

  // 下面这组 getter 是「当前会话」的视图，保持原有的调用点不用改。
  VmSession? get currentSession =>
      image == null ? null : sessions[p.canonicalize(image!.directory.path)];
  AELauncherState get state => currentSession?.state ?? AELauncherState.notInstalled;
  List<AndroidApp> get apps => currentSession?.apps ?? const [];
  String? get androidVersion => currentSession?.androidVersion;
  AdbConnection? get adb => currentSession?.adb;
  int? get vmPid => currentSession?.pid;
  int get adbPort => currentSession?.adbPort ?? AppConfig.adbPort;

  /// 当前这次镜像下载的取消令牌，没有下载时为 null。
  CancelToken? _downloadToken;

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    await settings.load();
    await ImageConfigStore.instance.load();
    // bridge.apk 随 Flutter asset 打包，先解到 support 目录，后面装机时直接用。
    await _ensureBridgeApk();
    image = AndroidImage.current() ?? _sdkImage();
    if (image != null) _sessionFor(image!);

    _hostEvents = HostBridge.instance.events.listen(_onHostEvent);
    // 托盘文案是本地化过的，语言一变就得重画一次。
    settings.addListener(_syncTray);
    onLocaleChanged = _syncTray;
    if (settings.notifications) {
      await NotificationRelay.instance.requestPermission();
    }

    notifyListeners();
    _publishStatus();
    _syncTray();

    if (settings.startAtLogin && image != null) {
      // 等托盘建好之后再拉起来，Android 就会安静地在后台启动。
      unawaited(start());
    }
  }

  String get statusLine => trf('android_2', [state.title]);

  void dismissNotice() {
    notice = null;
    notifyListeners();
  }

  // MARK: 生命周期

  Future<void> start([AndroidImage? target]) async {
    final currentImage = target ?? image;
    if (currentImage == null) {
      notifyListeners();
      await HostBridge.instance.showWindow();
      return;
    }
    final session = _sessionFor(currentImage);
    if (session.isRunning) return;

    // 启动另一个镜像时，当前视图切到它；不影响其他正在运行的会话。
    image = currentImage;
    // 启动过程不走全局忙碌遮罩：状态直接写进该镜像的状态行，
    // 这样其他镜像的卡片仍然可以点击、可以同时启动。
    session.state = AELauncherState.starting;
    notifyListeners();
    _publishStatus();
    _syncTray();

    try {
      // 先确认 emulator 引擎在，缺了直接给出可操作的错误。
      final executable = VmProfile.emulatorExecutable();
      final emulatorHome = VmProfile.emulatorHome();
      if (executable == null || emulatorHome == null) {
        throw trf('qemu_is_missing_from_this_copy_of_reinstall', [AppConfig.displayName]);
      }

      // 每个会话独立一对端口。分配串行化，多个镜像同时启动也不会抢同一对端口。
      final consolePort = await _allocateConsolePort(session);

      // 数据目录按镜像隔离；上一次异常退出留下的 pid 文件也要在这里清。
      await session.dataDir.create(recursive: true);
      await HostBridge.instance.killStale(p.join(session.dataDir.path, 'qemu.pid'));

      // 写 AVD：镜像目录、分辨率、GPU host，以及这个镜像自己的 CPU / 内存配额。
      final config = ImageConfigStore.instance.of(currentImage);
      // Play（user）镜像不能 root，伪装只对 AOSP / Google APIs 这类可调试镜像开启。
      final spoof = config.spoofDevice && DeviceSpoof.supportsImage(currentImage);
      VmProfile.prepareAvd(
        avdName: session.avdName,
        avdHome: AELauncherPaths.avd,
        imageDir: currentImage.systemDir,
        cpuCount: config.cpuCount,
        memoryMB: config.memoryMB,
        microphone: config.microphone,
      );

      final args = VmProfile.launchArguments(
        avdName: session.avdName,
        dataDir: session.dataDir,
        consolePort: consolePort,
        writableSystem: spoof,
      );
      final pid = await HostBridge.instance.startVm(
        executable: executable,
        arguments: args,
        workingDirectory: session.dataDir.path,
        environment: VmProfile.launchEnvironment(
          avdHome: AELauncherPaths.avd,
          emulatorHomeDir: Directory(emulatorHome),
          emulatorDataHome: session.dataDir,
          imageDir: currentImage.systemDir,
        ),
      );
      if (pid == null || pid <= 0) {
        throw tr('android_couldn_t_start');
      }
      session.pid = pid;

      final connection = await _connectUntilBooted(pid, session.adbPort);
      session.adb = connection;
      // 连上只是第一步：要等 sys.boot_completed，再把 bridge 装上并读版本号。
      session.androidVersion = await AndroidSetup.boot(connection, bridge: _bridgeFile());
      if (spoof) await _spoofDevice(session, pid);
      await syncApps(session);

      session.state = AELauncherState.running;
      _startNotificationPolling(session);
    } catch (error) {
      // 任一环节失败都要把已经起来的 QEMU 杀掉，否则会留下孤儿进程。
      session.state = AELauncherState.failed;
      notice = Notice(tr('android_could_not_start'), error.toString());
      if (session.pid != null) {
        await HostBridge.instance.stopVm(session.pid!);
        session.pid = null;
      }
      session.adb?.close();
      session.adb = null;
    }

    notifyListeners();
    _publishStatus();
    _syncTray();
  }

  /// 轮询直到能连上 adbd：QEMU 起来后 guest 还要经历 GRUB、内核、adbd 启动，
  /// 中途进程挂掉就立刻失败，不再空等到 3 分钟。
  Future<AdbConnection> _connectUntilBooted(int pid, int port) async {
    final key = await AdbKey.loadOrCreate(AELauncherPaths.adbKey);
    final deadline = DateTime.now().add(const Duration(minutes: 3));
    Object? lastError;
    while (DateTime.now().isBefore(deadline)) {
      if (!await HostBridge.instance.isVmRunning(pid)) {
        throw tr('android_didn_t_finish_starting');
      }
      try {
        final connection = await AdbConnection.connect(
          port: port,
          key: key,
          timeout: const Duration(seconds: 2),
          // 首次连接需要用户在 Android 里点“允许 USB 调试”，所以这里等 20 秒。
          authorizationTimeout: const Duration(seconds: 20),
        );
        return connection;
      } catch (error) {
        lastError = error;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    throw trf('couldn_t_connect_to_android', [lastError ?? tr('timed_out')]);
  }

  /// 把设备信息伪装成小米 17。过程中会重启一到两次，失败只提示，不阻断开机。
  Future<void> _spoofDevice(VmSession session, int pid) async {
    final connection = session.adb;
    if (connection == null) return;
    try {
      session.adb = await DeviceSpoof.ensure(
        connection,
        reconnect: () => _connectUntilBooted(pid, session.adbPort),
      );
    } catch (error) {
      notice = Notice(tr('device_disguise_failed'), error.toString());
      // 中途重启会让旧连接失效；能连回来就继续，应用列表和通知还要用。
      if (session.adb?.isConnected != true) {
        try {
          session.adb = await _connectUntilBooted(pid, session.adbPort);
        } catch (_) {}
      }
    }
    // 重启后屏幕可能还停在熄屏状态，唤醒并解开锁屏，避免窗口一直是黑的。
    // 设置里的「设备名称」是持久化的 Settings 值，不会跟着 Build.MODEL 变，单独写一次。
    final adb = session.adb;
    if (adb != null && adb.isConnected) {
      for (final command in [
        'svc power stayon true',
        'input keyevent KEYCODE_WAKEUP',
        'wm dismiss-keyguard',
        'settings put global device_name "${DeviceSpoof.model}"',
        'settings put secure bluetooth_name "${DeviceSpoof.model}"',
      ]) {
        try {
          await adb.execString(command, timeout: const Duration(seconds: 5));
        } catch (_) {}
      }
    }
  }

  /// 停止某个镜像（默认当前视图指向的镜像），不影响其他会话。
  Future<void> stop([AndroidImage? target]) async {
    final session = target == null ? currentSession : sessions[p.canonicalize(target.directory.path)];
    if (session == null ||
        session.state == AELauncherState.off ||
        session.state == AELauncherState.notInstalled) {
      return;
    }
    session.state = AELauncherState.stopping;
    notifyListeners();
    _publishStatus();
    _syncTray();

    session.notificationTimer?.cancel();
    session.notificationTimer = null;
    // 先断 ADB 再停 QEMU：反过来会在 shutdown 过程中抛一堆 EOF 错误。
    session.adb?.close();
    session.adb = null;
    NotificationRelay.instance.reset();

    if (session.pid != null) {
      await HostBridge.instance.stopVm(session.pid!);
      session.pid = null;
    }
    session.state = AELauncherState.off;
    notifyListeners();
    _publishStatus();
    _syncTray();
  }

  Future<void> restart() async {
    final current = image;
    await stop(current);
    await start(current);
  }

  /// 菜单栏的“退出”。停掉所有镜像并等它们真正退出，保证不留孤儿进程。
  Future<void> quit() async {
    if (_quitting) return;
    _quitting = true;
    final pids = sessions.values.map((session) => session.pid).whereType<int>().toList();
    for (final session in sessions.values.toList()) {
      await stop(session.image);
    }
    for (final pid in pids) {
      // 最多等 8 秒（80 × 100ms）；等不到就直接交给宿主退出，避免卡死在菜单栏。
      for (var attempt = 0; attempt < 80; attempt++) {
        if (!await HostBridge.instance.isVmRunning(pid)) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    await HostBridge.instance.quit();
  }

  // MARK: 应用

  Future<void> syncApps([VmSession? session]) async {
    session ??= currentSession;
    final connection = session?.adb;
    if (session == null || connection == null) return;
    try {
      // bridge app 用 ContentProvider 暴露已安装应用列表，无需自己解析 pm 输出。
      final text = await connection.execString(
        'content read --uri content://${AppConfig.bridgePackage}/apps.json',
        timeout: const Duration(seconds: 30),
      );
      final decoded = jsonDecode(text) as List<dynamic>;
      session.apps = decoded.map((item) => AndroidApp.fromJson(item as Map<String, dynamic>)).toList();
      AppStore.save(session.apps);
      notifyListeners();
      await _syncIcons(connection, session);
    } catch (_) {}
  }

  /// bridge 会把每个应用的图标以 PNG 提供，这里缓存到 icons/<包名>.png。
  Future<void> _syncIcons(AdbConnection connection, VmSession session) async {
    for (final app in session.apps) {
      final icon = AELauncherPaths.icon(app.package);
      if (icon.existsSync() && await icon.length() > 0) continue;
      try {
        final bytes = await connection.exec(
          'content read --uri content://${AppConfig.bridgePackage}/icon/${app.package}',
          timeout: const Duration(seconds: 10),
        );
        // 校验 PNG 魔数，避免把错误页或空内容写成“图标”。
        if (bytes.length > 100 && bytes[0] == 0x89 && bytes[1] == 0x50) {
          await icon.writeAsBytes(bytes, flush: true);
        }
      } catch (_) {}
    }
    if (session.apps.isNotEmpty) notifyListeners();
  }

  Future<void> install(List<File> files, {AndroidImage? target}) async {
    if (files.isEmpty) return;
    final currentImage = target ?? image;
    if (currentImage == null) return;
    final session = _sessionFor(currentImage);
    // 装应用要求这个镜像的 Android 已在跑；没跑就先启动，启动失败就直接返回，不弹多余的错。
    if (session.state != AELauncherState.running) {
      await start(currentImage);
      if (session.state != AELauncherState.running) return;
    }
    final connection = session.adb;
    if (connection == null) return;

    for (final file in files) {
      busy = Busy(trf('installing', [p.basename(file.path)]));
      notifyListeners();
      try {
        await PackageInstaller.install(file, connection, progress: (value) {
          busy = Busy(trf('installing', [p.basename(file.path)]), progress: value);
          notifyListeners();
        });
      } catch (error) {
        notice = Notice(trf('could_not_install', [p.basename(file.path)]), error.toString());
      }
    }
    busy = null;
    notifyListeners();
    await syncApps(session);
  }

  Future<void> uninstall(AndroidApp app, {AndroidImage? target}) async {
    final session = target == null ? currentSession : sessionOf(target);
    final connection = session?.adb;
    if (session == null || connection == null) return;
    try {
      await connection.execString('pm uninstall ${app.package}');
      await syncApps(session);
    } catch (error) {
      notice = Notice(trf('could_not_uninstall', [app.label]), error.toString());
      notifyListeners();
    }
  }

  Future<void> open(AndroidApp app, {AndroidImage? target}) async {
    final connection = target == null ? adb : sessionOf(target)?.adb;
    if (connection == null) return;
    try {
      await AppCatalog.open(app.package, activity: app.activity, adb: connection);
    } catch (error) {
      notice = Notice(trf('could_not_open', [app.label]), error.toString());
      notifyListeners();
    }
  }

  Future<void> openPackage(String package) async {
    final app = apps.where((entry) => entry.package == package).firstOrNull;
    if (app != null) return open(app);
    final connection = adb;
    if (connection == null) return;
    try {
      await AppCatalog.open(package, adb: connection);
    } catch (_) {}
  }

  Future<void> sendFiles(List<File> files, {AndroidImage? target}) async {
    final connection = target == null ? adb : sessionOf(target)?.adb;
    if (connection == null) return;
    busy = Busy(tr('sending_files_to_android'));
    notifyListeners();
    try {
      // 统一放到 /sdcard/Download，Android 的文件管理器里一眼能看到。
      await connection.execString('mkdir -p /sdcard/Download');
      for (final file in files) {
        await connection.pushFile(file, '/sdcard/Download/${p.basename(file.path)}');
      }
    } catch (error) {
      notice = Notice(tr('could_not_send_files'), error.toString());
    } finally {
      busy = null;
      notifyListeners();
    }
  }

  // MARK: 镜像

  /// 找 bridge.apk：优先 support 目录（运行期解压出来的那份），
  /// 再退回可执行文件旁边（打包发布时的位置）。
  File? _bridgeFile() {
    final candidates = [
      File(p.join(AELauncherPaths.support.path, 'bridge.apk')),
      File(p.join(p.dirname(Platform.resolvedExecutable), 'bridge.apk')),
    ];
    for (final candidate in candidates) {
      if (candidate.existsSync()) return candidate;
    }
    return null;
  }

  /// bridge app 作为 Flutter asset 随包发布，首次使用时解压到 adbkey 旁边。
  /// 长度一致就跳过，避免每次启动都重写文件。
  Future<void> _ensureBridgeApk() async {
    try {
      final target = File(p.join(AELauncherPaths.support.path, 'bridge.apk'));
      final data = await rootBundle.load('assets/bridge.apk');
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      if (!target.existsSync() || await target.length() != bytes.length) {
        await target.writeAsBytes(bytes, flush: true);
      }
    } catch (_) {}
  }

  /// 串行分配一对端口并立刻写回会话。并发启动多个镜像时，
  /// 后一次分配会看到前一次的结果，从而避开已占用的端口。
  Future<int> _allocateConsolePort(VmSession session) {
    final allocated = _portQueue.then((_) async {
      final usedPorts = sessions.values
          .where((other) => other != session)
          .map((other) => other.adbPort - 1)
          .toSet();
      final consolePort = await _freePortPair(AppConfig.adbPort, usedPorts);
      session.adbPort = consolePort + 1;
      return consolePort;
    });
    // 分配失败也要让队列继续，否则后续镜像永远启动不了。
    _portQueue = allocated.then<void>((_) {}, onError: (_) {});
    return allocated;
  }

  /// 挑一对空闲端口（console 必须偶数，adb 是 console+1）。
  Future<int> _freePortPair(int preferred, [Set<int> exclude = const {}]) async {
    Future<bool> available(int port) async {
      if (exclude.contains(port) || exclude.contains(port + 1)) return false;
      return await _isPortFree(port) && await _isPortFree(port + 1);
    }

    if (await available(preferred)) return preferred;
    for (var attempt = 0; attempt < 40; attempt++) {
      final candidate = await _freePort();
      final even = candidate.isEven ? candidate : candidate - 1;
      if (even <= 1024 || even >= 65535) continue;
      if (await available(even)) return even;
    }
    throw tr('android_couldn_t_start');
  }

  /// 用“能不能 bind”来判断端口是否空闲，比解析 lsof 更可靠且跨平台。
  Future<bool> _isPortFree(int port) async {
    try {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
      await socket.close();
      return true;
    } on SocketException {
      return false;
    }
  }

  /// bind(0) 交给系统挑一个临时端口，然后立刻释放。
  Future<int> _freePort() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    return port;
  }

  /// 让正在进行的镜像下载尽快停下来；半成品文件由 [Downloader] 删除。
  void cancelDownload() => _downloadToken?.cancel();

  Future<void> downloadImage({String? version}) async {
    busy = Busy(tr('finding_the_latest_android'));
    notifyListeners();
    final token = CancelToken();
    _downloadToken = token;
    try {
      final release = await Downloader.latestImage(version: version);
      if (release == null) {
        throw tr('no_android_image_is_available_to_download_yet');
      }
      final destination = File(p.join(AELauncherPaths.downloads.path, release.assetName));
      final startedAt = DateTime.now();
      busy = Busy(tr('downloading_android'),
          title: tr('download_android'),
          progress: 0,
          received: 0,
          total: release.size,
          startedAt: startedAt,
          cancellable: true);
      notifyListeners();
      await Downloader.download(
        release.url,
        destination,
        sha256Digest: release.digest,
        cancelToken: token,
        progress: (value, received, total) {
          // total 来自 Content-Length，走重定向或分块时可能缺失，退回 release 里的资源大小。
          busy = Busy(
            tr('downloading_android'),
            title: tr('download_android'),
            progress: value,
            received: received,
            total: total > 0 ? total : release.size,
            startedAt: startedAt,
            cancellable: true,
          );
          notifyListeners();
        },
      );
      await installImage(destination.path);
    } on DownloadCancelled {
      // 用户自己取消的，不算失败，安静地收起遮罩即可。
      busy = null;
      notifyListeners();
    } catch (error) {
      busy = null;
      notice = Notice(tr('couldn_t_download_android'), error.toString());
      notifyListeners();
    } finally {
      if (identical(_downloadToken, token)) _downloadToken = null;
    }
  }

  /// 镜像管理页的数据源：已导入的镜像 + Android SDK 里可直接使用的镜像。
  List<AndroidImage> get installedImages => AndroidImage.installedImages();
  List<AndroidImage> get sdkImages => AndroidImage.fromSdk();

  /// 是不是 SDK 目录里的镜像（主界面只对应用内导入的镜像直接给出删除按钮）。
  bool isSdkImage(AndroidImage image) => !p.isWithin(AELauncherPaths.rom.path, image.directory.path);

  /// 某个镜像当前是否在运行（镜像页每行显示状态/按钮用）。
  AELauncherState stateOf(AndroidImage image) =>
      sessions[p.canonicalize(image.directory.path)]?.state ?? AELauncherState.notInstalled;

  /// 某个镜像的会话；配置页用它读该镜像自己的应用、版本与 ADB 连接。
  VmSession? sessionOf(AndroidImage target) => sessions[p.canonicalize(target.directory.path)];

  /// 某个镜像已安装的应用；镜像没在运行时为空。
  List<AndroidApp> appsOf(AndroidImage target) => sessionOf(target)?.apps ?? const [];

  /// 打开应用/隐私等页面时主动查一次已安装应用。APP 可能是在 Android 里装的，
  /// 缓存不会自动更新；Android 没在跑就保持原样。
  Future<void> refreshApps([AndroidImage? target]) async {
    final session = target == null ? currentSession : sessionOf(target);
    if (session == null || session.state != AELauncherState.running) return;
    await syncApps(session);
  }

  /// 某个镜像正在运行的 Android 版本。
  String? androidVersionOf(AndroidImage target) => sessionOf(target)?.androidVersion;

  /// 某个镜像的 ADB 端口；没启动时退回默认端口。
  int adbPortOf(AndroidImage target) => sessionOf(target)?.adbPort ?? AppConfig.adbPort;

  /// 当前视图指向的镜像；设置页与托盘用它决定作用对象。
  AndroidImage? get activeImage => image;

  /// 取得（或创建）某个镜像对应的会话。多开时每个镜像独立运行状态。
  VmSession _sessionFor(AndroidImage target) {
    final key = p.canonicalize(target.directory.path);
    return sessions.putIfAbsent(key, () => VmSession(target));
  }

  /// 切换设置页/托盘当前展示的镜像；不停止其他正在运行的镜像。
  Future<void> selectImage(AndroidImage target) async {
    image = target;
    _sessionFor(target);
    try {
      target.makeCurrent();
    } catch (_) {}
    notifyListeners();
    _syncTray();
  }

  /// 删除一个镜像。必须先关闭该镜像的会话；删当前镜像后切到另一个仍可用的镜像。
  /// 应用导入的镜像和 Android SDK 里的镜像都可以删，后者会连同 SDK 里的目录一起删除。
  Future<void> removeImage(AndroidImage target) async {
    if (sessionOf(target)?.isRunning ?? false) await stop(target);
    await AndroidImage.delete(target);
    ImageConfigStore.instance.forget(target);

    final key = p.canonicalize(target.directory.path);
    sessions.remove(key);
    if (image != null && p.equals(image!.directory.path, target.directory.path)) {
      image = null;
    }
    if (image == null) {
      final next = AndroidImage.installedImages().firstOrNull ?? AndroidImage.fromSdk().firstOrNull;
      if (next != null) {
        image = next;
        _sessionFor(next);
        try {
          next.makeCurrent();
        } catch (_) {}
      }
    }
    notifyListeners();
    _publishStatus();
    _syncTray();
  }

  /// 优先使用 Android SDK 里已经装好的镜像：不复制、不下载，直接把目录记进
  /// current.json，下次启动不再重复扫描。没有 SDK 镜像时返回 null。
  AndroidImage? _sdkImage() {
    final candidates = AndroidImage.fromSdk();
    if (candidates.isEmpty) return null;
    final picked = candidates.first;
    try {
      picked.makeCurrent();
    } catch (_) {}
    return picked;
  }

  /// 供引导页的“使用 Android SDK 镜像”按钮调用：直接引用，不复制、不下载。
  Future<void> installSdkImage() async {
    final picked = _sdkImage();
    if (picked == null) {
      notice = Notice(
        tr('couldn_t_install_android'),
        tr('no_android_image_is_available_to_download_yet'),
      );
      notifyListeners();
      return;
    }
    busy = null;
    image = picked;
    _sessionFor(picked);
    notifyListeners();
    _publishStatus();
    _syncTray();
  }

  Future<void> installImage(String path) async {
    busy = Busy(tr('installing_android'), progress: 0);
    notifyListeners();
    try {
      void onProgress(double value) {
        busy = Busy(tr('installing_android'), progress: value);
        notifyListeners();
      }

      final type = FileSystemEntity.typeSync(path);
      final AndroidImage installed;
      // 用户既可能选 .zip/.utm 包，也可能选已经解开的目录，两条路都要支持。
      if (type == FileSystemEntityType.directory) {
        installed = await AndroidImage.installDirectory(Directory(path), progress: onProgress);
      } else {
        installed = await AndroidImage.install(File(path), progress: onProgress);
      }
      image = installed;
      _sessionFor(installed);
      busy = null;
    } catch (error) {
      busy = null;
      notice = Notice(tr('couldn_t_install_android'), error.toString());
    }
    notifyListeners();
    _publishStatus();
    _syncTray();
  }

  /// 恢复出厂：删掉某个镜像（默认当前镜像）的运行时数据，镜像本身保留。
  Future<void> resetAndroid({AndroidImage? target}) async {
    await stop(target);
    final session = target == null ? currentSession : sessionOf(target);
    if (session != null) {
      await _clearSessionData(session);
      session.androidVersion = null;
      session.apps = [];
    }
    notifyListeners();
    _publishStatus();
    _syncTray();
  }

  Future<void> _clearSessionData(VmSession session) async {
    try {
      if (session.dataDir.existsSync()) {
        await session.dataDir.delete(recursive: true);
      }
    } catch (_) {}
  }

  void appstoreReset() {
    final session = currentSession;
    if (session != null) session.apps = [];
    AppStore.save(session?.apps ?? const []);
  }

  // MARK: 通知

  void _startNotificationPolling(VmSession session) {
    session.notificationTimer?.cancel();
    if (!settings.notifications) return;
    // bridge 侧只缓存“当前活跃的通知”，5 秒拉一次足够，也不必维持长连接。
    session.notificationTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _pollNotifications(session),
    );
    unawaited(_pollNotifications(session));
  }

  Future<void> _pollNotifications(VmSession session) async {
    final connection = session.adb;
    if (connection == null) return;
    try {
      final text = await connection.execString(
        'content read --uri content://${AppConfig.bridgePackage}/notifications.json',
        timeout: const Duration(seconds: 10),
      );
      final decoded = jsonDecode(text) as List<dynamic>;
      final notifications = decoded
          .map((item) => AndroidNotification.fromJson(item as Map<String, dynamic>))
          .toList();
      await NotificationRelay.instance.update(notifications, session.apps);
    } catch (_) {}
  }

  // MARK: 宿主事件

  /// 宿主通过 FFI 轮询上来的事件：VM 退出、托盘点击、URL scheme、文件打开、通知点击。
  void _onHostEvent(Map<String, dynamic> event) {
    switch (event['event']) {
      case 'vm.exited':
        // 按 pid 找到对应会话，只更新那一个镜像，不影响其他正在运行的实例。
        final exitedPid = (event['pid'] as num?)?.toInt();
        final session = sessions.values
            .where((session) => session.pid == exitedPid)
            .firstOrNull;
        if (session == null || !session.isRunning) return;
        final code = (event['code'] as num?)?.toInt() ?? 0;
        session.adb?.close();
        session.adb = null;
        session.pid = null;
        session.notificationTimer?.cancel();
        session.notificationTimer = null;
        if (code != 0) {
          session.state = AELauncherState.failed;
          notice = Notice(tr('android_stopped'), tr('the_virtual_machine_exited_unexpectedly'));
        } else {
          session.state = AELauncherState.off;
        }
        notifyListeners();
        _publishStatus();
        _syncTray();
      case 'tray.menu':
        final id = event['id'] as String?;
        if (id != null) unawaited(_onTrayAction(id));
      case 'links.uriOpened':
        final uri = event['uri'] as String?;
        if (uri != null) unawaited(_onUri(uri));
      case 'files.opened':
        // 从 Finder / 资源管理器拖进来的文件：能装的当 APK 装，镜像包则走安装镜像。
        final paths = (event['paths'] as List<dynamic>?)?.whereType<String>().toList() ?? const [];
        final packages = paths.map(File.new).where(PackageInstaller.canInstall).toList();
        if (packages.isNotEmpty) {
          unawaited(install(packages));
        } else {
          // 镜像既可能是 zip，也可能是已经解开的 system-image 目录。
          final images = paths.where((path) {
            if (path.toLowerCase().endsWith('.zip')) return true;
            return FileSystemEntity.typeSync(path) == FileSystemEntityType.directory;
          }).toList();
          if (images.isNotEmpty) unawaited(installImage(images.first));
        }
      case 'notification.clicked':
        final package = event['package'] as String?;
        if (package != null) unawaited(openPackage(package));
    }
  }

  /// 处理 los:// 链接。scheme 必须匹配 AppConfig.urlScheme，其他来源一律忽略，
  /// 防止任意网页通过自定义协议直接驱动本应用。
  Future<void> _onUri(String raw) async {
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.scheme.toLowerCase() != AppConfig.urlScheme) return;
    final package = uri.queryParameters['package'];
    switch (uri.host.toLowerCase()) {
      case 'start':
        await start();
      case 'open':
        if (package != null) await openPackage(package);
      case 'settings':
        await HostBridge.instance.showWindow();
    }
  }

  /// 托盘菜单项全部由 Dart 生成 id（见 _syncTray），这里按 id 前缀分派，
  /// 原生侧只回传被点中的 id，不理解菜单语义。
  Future<void> _onTrayAction(String id) async {
    if (id == 'start') return start();
    if (id == 'stop') return stop();
    if (id == 'restart') return restart();
    if (id == 'show' || id == 'settings' || id == 'setup') {
      await HostBridge.instance.showWindow();
      return;
    }
    if (id == 'showEmulator') {
      await HostBridge.instance.showEmulator();
      return;
    }
    if (id == 'quit') return quit();
    if (id == 'installApp') {
      final files = await HostBridge.instance.openFiles(extensions: PackageInstaller.fileExtensions);
      return install(files.map(File.new).toList());
    }
    if (id == 'alwaysReady') {
      settings.update(() => settings.startAtLogin = !settings.startAtLogin);
      await HostBridge.instance.setAutostart(settings.startAtLogin);
      return;
    }
    if (id.startsWith('open:')) {
      return openPackage(id.substring(5));
    }
  }

  // MARK: 状态与托盘

  /// 写 status.json，方便外部脚本 / 调试工具读取当前状态。
  void _publishStatus() {
    AELauncherStatus(
      state: state,
      adbPort: adbPort,
      androidVersion: androidVersion,
      vmPID: vmPid,
    ).write();
  }

  /// 托盘菜单完全在 Dart 侧组装（文案、勾选状态、图标样式），再整体下发给原生渲染。
  /// 这样换语言 / 换状态只需重建模型，原生侧不用关心菜单结构。
  void _syncTray() {
    final items = <Map<String, dynamic>>[];
    // 最上面固定一个“显示窗口”：窗口关掉后菜单栏是唯一入口，放第一条最顺手。
    items.add({'type': 'item', 'id': 'show', 'label': tr('show_window')});
    items.add({'type': 'separator'});
    items.add({'type': 'text', 'label': statusLine});
    if (state == AELauncherState.failed) {
      items.add({'type': 'text', 'label': tr('stopped_with_an_error')});
    }
    items.add({'type': 'separator'});

    // 每个状态只暴露合理的操作：off/failed 只能启动，running 才能重启和关机。
    switch (state) {
      case AELauncherState.off:
      case AELauncherState.failed:
        items.add({'type': 'item', 'id': 'start', 'label': tr('start_android')});
      case AELauncherState.running:
        // 模拟器窗口（QEMU）可能被其他窗口盖住，给一个直接把 Android 提到最前的入口。
        if (AppConfig.isMacOS) {
          items.add({'type': 'item', 'id': 'showEmulator', 'label': tr('show_emulator')});
        }
        items.add({'type': 'item', 'id': 'restart', 'label': tr('restart_android')});
        items.add({'type': 'item', 'id': 'stop', 'label': tr('turn_off_android_2')});
      case AELauncherState.starting:
        items.add({'type': 'item', 'id': 'stop', 'label': tr('turn_off_android_2')});
      case AELauncherState.notInstalled:
        items.add({'type': 'item', 'id': 'setup', 'label': tr('set_up_android')});
      case AELauncherState.stopping:
        break;
    }

    // 没有镜像时常驻和安装应用都无从谈起，整组隐藏，只留引导与退出。
    if (image != null) {
      items.add({'type': 'separator'});
      items.add({
        'type': 'item',
        'id': 'alwaysReady',
        'label': tr('always_ready_start_with_this_computer'),
        'checked': settings.startAtLogin,
      });

      items.add({'type': 'separator'});
      if (apps.isNotEmpty) {
        items.add({
          'type': 'submenu',
          'label': tr('open_android_app'),
          'items': [
            for (final app in apps) {'type': 'item', 'id': 'open:${app.package}', 'label': app.label},
          ],
        });
      }
      items.add({'type': 'item', 'id': 'installApp', 'label': tr('install_android_app')});
    }

    items.add({'type': 'separator'});
    items.add({'type': 'item', 'id': 'settings', 'label': tr('settings')});
    items.add({'type': 'item', 'id': 'quit', 'label': trf('quit', [AppConfig.displayName])});

    final model = <String, dynamic>{
      'iconStyle': _iconStyle,
      'items': items,
    };
    unawaited(HostBridge.instance.setTray(model));
  }

  /// 托盘图标样式：运行实心、启动/停止中变暗、失败告警、未运行为描边。
  String get _iconStyle {
    switch (state) {
      case AELauncherState.running:
        return 'solid';
      case AELauncherState.starting:
      case AELauncherState.stopping:
        return 'dimmed';
      case AELauncherState.failed:
        return 'warning';
      case AELauncherState.off:
      case AELauncherState.notInstalled:
        return 'outline';
    }
  }

  @override
  void dispose() {
    for (final session in sessions.values) {
      session.notificationTimer?.cancel();
    }
    _hostEvents?.cancel();
    super.dispose();
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
