// 各平台的 “虚拟机画像”。
//
// macOS 与 Windows 都跑 Google 官方的 Android Emulator（它是 QEMU 的下游分支，
// 带 gfxstream）。和裸 QEMU 相比，这里有三点不同：
//
//   * 启动方式是 AVD（`-avd <name>`），而不是一长串设备参数；
//   * 镜像目录里的 system/vendor/kernel/ramdisk 由 config.ini 的 image.sysdir.1
//     指过去，不再需要 pflash / qcow2 覆盖层；
//   * 图形走 `-gpu host`：guest 的 GL/Vulkan 调用经 gfxstream 转给宿主 GPU。
//
// 调用顺序：controller 先 prepareAvd() 写好 AVD 配置，再用 arguments() 拼命令行，
// 最后把 ANDROID_AVD_HOME 等环境变量一起交给原生宿主启动进程。

import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:aelauncher/core/host/config.dart';
import 'package:aelauncher/core/host/paths.dart';

class VmProfile {
  const VmProfile._();

  /// 客人机分辨率与密度。GPU 走宿主加速后可以按主流真机给到 1080p：
  /// 贴合窗口里相当于超采样，文字更锐利，窗口拉大也不会糊。
  /// 密度与宽度同比例（1080/720 × 288），dp 尺寸不变，界面布局和真机一致。
  static const int displayWidth = 1080;
  static const int displayHeight = 2400;
  static const int displayDensity = 432;

  /// 数据分区大小（GB）。装一些日常应用足够，太大只会多占宿主磁盘。
  static const int dataPartitionGB = 6;

  /// 随包分发的 emulator 目录（内含 `emulator` 可执行文件与它自己的 qemu/ 子目录）。
  /// 开发期允许退回本机 Android SDK 里那份。
  static String? emulatorHome() {
    // macOS：目录放在 Resources 下，且目录名不能与可执行文件名相同——否则
    // codesign 会把这个目录当成"扁平 bundle"，要求里面每个文件都有签名，
    // 打包时就会卡在 NOTICE.csv 之类的资源上。
    final bundled = AppConfig.isMacOS
        ? p.join(
            p.dirname(p.dirname(Platform.resolvedExecutable)),
            'Resources',
            'emulator-runtime',
          )
        : p.join(
            p.dirname(Platform.resolvedExecutable),
            'Helpers',
            'emulator',
          );
    final candidates = <String>[
      bundled,
      if (Platform.environment['ANDROID_HOME'] != null)
        p.join(Platform.environment['ANDROID_HOME']!, 'emulator'),
      if (Platform.environment['ANDROID_SDK_ROOT'] != null)
        p.join(Platform.environment['ANDROID_SDK_ROOT']!, 'emulator'),
      if (AppConfig.isMacOS && Platform.environment['HOME'] != null)
        p.join(
          Platform.environment['HOME']!,
          'Library',
          'Android',
          'sdk',
          'emulator',
        ),
    ];
    for (final candidate in candidates) {
      if (File(
        p.join(candidate, AppConfig.isWindows ? 'emulator.exe' : 'emulator'),
      ).existsSync()) {
        return candidate;
      }
    }
    return null;
  }

  /// emulator 可执行文件；找不到时返回 null，由 controller 转成“这个副本缺少引擎”的提示。
  static String? emulatorExecutable() {
    final home = emulatorHome();
    if (home == null) return null;
    return p.join(home, AppConfig.isWindows ? 'emulator.exe' : 'emulator');
  }

  /// 写 AVD 的 `<name>.ini` 与 `config.ini`。`imageDir` 是解压后含 system.img 的目录。
  ///
  /// AVD 目录放在 support 目录下（可写）；镜像本体可能来自只读位置，所以用绝对路径
  /// 通过 image.sysdir.1 指过去，而不是把镜像复制进 AVD。
  static void prepareAvd({
    required String avdName,
    required Directory avdHome,
    required Directory imageDir,
    required int cpuCount,
    required int memoryMB,
    required bool microphone,
  }) {
    final metadata = _readImageMetadata(imageDir);
    final avdDir = Directory(p.join(avdHome.path, '$avdName.avd'));
    if (!avdDir.existsSync()) avdDir.createSync(recursive: true);

    final ini = File(p.join(avdHome.path, '$avdName.ini'));
    ini.writeAsStringSync(
      [
        'avd.ini.encoding=UTF-8',
        'avd.ini.displayname=${AppConfig.displayName}',
        'path=${avdDir.path}',
        'path.rel=avd/$avdName.avd',
        'target=android-${metadata.apiLevel}',
        '',
      ].join('\n'),
      flush: true,
    );

    // systemDir 必须以 / 结尾，emulator 会把它和 system.img 直接拼起来。
    final systemDir = imageDir.path.endsWith(p.separator)
        ? imageDir.path
        : '${imageDir.path}${p.separator}';
    final config = File(p.join(avdDir.path, 'config.ini'));
    config.writeAsStringSync(
      [
        'avd.ini.encoding=UTF-8',
        'avd.id=$avdName',
        'avd.name=$avdName',
        'abi.type=${metadata.abi}',
        'hw.cpu.arch=${metadata.abi.startsWith('x86') ? 'x86_64' : 'arm64'}',
        'hw.cpu.ncore=$cpuCount',
        'hw.ramSize=${memoryMB}M',
        'vm.heapSize=256M',
        'image.sysdir.1=$systemDir',
        'tag.id=${metadata.tagId}',
        'tag.display=${metadata.tagId}',
        'target=android-${metadata.apiLevel}',
        'hw.lcd.width=$displayWidth',
        'hw.lcd.height=$displayHeight',
        'hw.lcd.density=$displayDensity',
        'hw.lcd.vsync=60',
        'hw.initialOrientation=portrait',
        // 核心：gfxstream 走宿主 GPU，而不是 guest 内的 SwiftShader。
        'hw.gpu.enabled=yes',
        'hw.gpu.mode=host',
        'hw.gltransport=pipe',
        // 键盘映射保持“无硬键盘”行为，让 Android 正常弹软键盘。
        'hw.keyboard=no',
        'hw.mainKeys=no',
        'hw.screen=multi-touch',
        'hw.trackBall=no',
        'hw.dPad=no',
        'hw.audioInput=${microphone ? 'yes' : 'no'}',
        'hw.audioOutput=yes',
        'hw.camera.back=none',
        'hw.camera.front=none',
        'hw.gps=no',
        'hw.sdCard=no',
        'disk.dataPartition.size=${dataPartitionGB}G',
        'disk.cachePartition=yes',
        'disk.cachePartition.size=66MB',
        // 不要关掉 userdata 的 qcow2：关掉之后 emulator 不会自己准备 userdata-qemu.img，
        // 首次启动会直接报 "Could not open .../userdata-qemu.img"，客户机也挂不上 /data。
        'showDeviceFrame=no',
        'PlayStore.enabled=no',
        'fastboot.forceColdBoot=yes',
        'fastboot.forceChosenSnapshotBoot=no',
        'fastboot.forceFastBoot=no',
        '',
      ].join('\n'),
      flush: true,
    );
  }

  /// emulator 的命令行。端口是 console 端口，adb 固定为 console+1。
  static List<String> launchArguments({
    required String avdName,
    required Directory dataDir,
    required int consolePort,
    bool writableSystem = false,
  }) {
    return <String>[
      '-avd', avdName,
      // userdata / cache / 快照都放这里，删掉它等于“恢复出厂”。
      '-datadir', dataDir.path,
      '-port', '$consolePort',
      // 不做快照，每次都是干净的一次冷启动；快照对镜像升级不友好。
      '-no-snapshot',
      // 伪装设备信息时要改 build.prop，系统分区必须可写；顺带会关闭 verity。
      if (writableSystem) '-writable-system',
      '-no-boot-anim',
      '-no-metrics',
      // gfxstream 转给宿主 GPU。
      '-gpu', 'host',
      // 客人机时区跟随默认设定，避免应用内时间与宿主相差 8 小时。
      '-timezone', 'Asia/Shanghai',
    ];
  }

  /// 启动 emulator 需要的环境变量：AVD 位置、SDK 根、emulator 自己的 home。
  static Map<String, String> launchEnvironment({
    required Directory avdHome,
    required Directory emulatorHomeDir,
    required Directory emulatorDataHome,
    Directory? imageDir,
  }) {
    final sdkRoot = _sdkRoot(imageDir);
    final env = <String, String>{
      'ANDROID_AVD_HOME': avdHome.path,
      'ANDROID_EMULATOR_HOME': emulatorDataHome.path,
      'ANDROID_SDK_ROOT': sdkRoot,
      'ANDROID_HOME': sdkRoot,
    };
    if (AppConfig.isWindows) {
      env['ANDROID_EMULATOR_USE_SYSTEM_LIBS'] = '1';
    }
    return env;
  }

  /// emulator 启动时会校验 SDK 根目录下有没有 platform-tools，否则直接报
  /// "Broken AVD system path" 退出。镜像在 SDK 里时用它所在的 SDK 根；
  /// 导入到应用数据目录的镜像不属于任何 SDK，就在 support 下准备一个只含
  /// platform-tools 的最小根目录。
  static String _sdkRoot(Directory? imageDir) {
    if (imageDir != null) {
      final root = _sdkRootOfImage(imageDir.path);
      if (Directory(p.join(root, 'platform-tools')).existsSync()) return root;
    }
    final minimal = Directory(p.join(AELauncherPaths.support.path, 'sdk'));
    final tools = Directory(p.join(minimal.path, 'platform-tools'));
    if (!tools.existsSync()) tools.createSync(recursive: true);
    _provideAdb(tools);
    return minimal.path;
  }

  /// emulator 启动时会在 SDK 根的 platform-tools 下探测 adb，找不到就弹
  /// “Could not automatically detect an ADB binary”。应用自身用纯 socket 的
  /// ADB，不依赖这个二进制；但空的 platform-tools 会让每次启动都弹一次窗。
  /// 把本机 SDK 里的 adb 复制过来即可，找不到时保持空目录（只影响 emulator
  /// 自带的拖放安装等功能，不影响应用本身的 ADB 连接）。
  static void _provideAdb(Directory tools) {
    final source = _hostAdb();
    if (source == null) return;
    try {
      final target = File(p.join(tools.path, p.basename(source.path)));
      if (target.existsSync() &&
          !source.lastModifiedSync().isAfter(target.lastModifiedSync())) {
        return;
      }
      source.copySync(target.path);
      if (AppConfig.isWindows) {
        // Windows 的 adb 依赖同目录下这两个 DLL，缺了会直接启动失败。
        for (final dll in const ['AdbWinApi.dll', 'AdbWinUsbApi.dll']) {
          final from = File(p.join(source.parent.path, dll));
          if (from.existsSync()) from.copySync(p.join(tools.path, dll));
        }
      }
    } catch (_) {
      // 复制失败不影响镜像启动，最坏只是继续弹检测提示。
    }
  }

  /// 本机 SDK 里的 adb；按平台常见位置依次查找。
  static File? _hostAdb() {
    final name = AppConfig.isWindows ? 'adb.exe' : 'adb';
    final home = Platform.environment['HOME'];
    final roots = <String>[
      ?Platform.environment['ANDROID_HOME'],
      ?Platform.environment['ANDROID_SDK_ROOT'],
      if (AppConfig.isMacOS && home != null)
        p.join(home, 'Library', 'Android', 'sdk'),
      if (AppConfig.isWindows &&
          Platform.environment['LOCALAPPDATA'] != null)
        p.join(Platform.environment['LOCALAPPDATA']!, 'Android', 'Sdk'),
      if (AppConfig.isLinux && home != null) p.join(home, 'Android', 'Sdk'),
    ];
    for (final root in roots) {
      final adb = File(p.join(root, 'platform-tools', name));
      if (adb.existsSync()) return adb;
    }
    return null;
  }

  /// 从 `.../system-images/<api>/<tag>/<abi>` 往上找到 SDK 根。
  static String _sdkRootOfImage(String imagePath) {
    final parts = p.split(imagePath);
    final index = parts.lastIndexOf('system-images');
    return index > 0 ? p.joinAll(parts.take(index)) : p.dirname(imagePath);
  }

  /// 从镜像目录推断 API level、tag 与 ABI。source.properties 最准，缺失时退回 build.prop。
  /// 这三项只影响 emulator 选中哪套默认特性与 CPU 架构，猜错会导致启动失败。
  static ({int apiLevel, String tagId, String abi}) _readImageMetadata(
    Directory imageDir,
  ) {
    var apiLevel = 35;
    var tagId = 'default';
    var abi = 'arm64-v8a';
    try {
      final props = File(p.join(imageDir.path, 'source.properties'));
      if (props.existsSync()) {
        for (final line in props.readAsLinesSync()) {
          final text = line.trim();
          final separator = text.indexOf('=');
          if (separator <= 0) continue;
          final key = text.substring(0, separator).trim();
          final value = text.substring(separator + 1).trim();
          switch (key) {
            // 老包的 Pkg.Path=system-images;android-35;google_apis;x86_64
            case 'Pkg.Path':
              final parts = value.split(';');
              if (parts.length >= 4) {
                final version = parts[1].replaceAll('android-', '');
                apiLevel = int.tryParse(version.split('.').first) ?? apiLevel;
                tagId = parts[2];
                abi = parts[3];
              }
              break;
            // 新包的 source.properties 不再写 Pkg.Path，拆成独立字段。
            case 'AndroidVersion.ApiLevel':
              apiLevel = int.tryParse(value.split('.').first) ?? apiLevel;
              break;
            case 'SystemImage.Abi':
              abi = value;
              break;
            case 'SystemImage.TagId':
              tagId = value;
              break;
          }
        }
      } else {
        final build = File(p.join(imageDir.path, 'build.prop'));
        if (build.existsSync()) {
          for (final line in build.readAsLinesSync()) {
            if (line.startsWith('ro.build.version.sdk=')) {
              apiLevel = int.tryParse(line.split('=')[1].trim()) ?? apiLevel;
            }
            if (line.startsWith('ro.product.cpu.abi=')) {
              abi = line.split('=')[1].trim();
            }
          }
        }
      }
    } catch (_) {}
    return (apiLevel: apiLevel, tagId: tagId, abi: abi);
  }
}
