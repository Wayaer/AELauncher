// 一个正在运行的 Android 镜像实例。
//
// 多开时每个镜像有独立的 pid、ADB 端口对、userdata 目录、AVD 配置与应用列表；
// 这些都放在会话里，controller 只负责按镜像 key 管理会话集合。

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:aelauncher/core/adb/adb_connection.dart';
import 'package:aelauncher/core/app/android_app.dart';
import 'package:aelauncher/core/host/config.dart';
import 'package:aelauncher/core/host/paths.dart';
import 'package:aelauncher/core/status.dart';
import 'package:aelauncher/core/vm/android_image.dart';

class VmSession {
  VmSession(this.image)
      : avdName = 'aelauncher-${_slug(image.directory.path)}',
        dataDir = Directory(p.join(AELauncherPaths.vm.path, _slug(image.directory.path))) {
    state = AELauncherState.off;
  }

  final AndroidImage image;

  /// AVD 名与数据目录都以镜像路径的短哈希命名，多个镜像同时跑不会互相覆盖 userdata。
  final String avdName;
  final Directory dataDir;

  AELauncherState state = AELauncherState.off;
  int? pid;
  int adbPort = AppConfig.adbPort;
  AdbConnection? adb;
  String? androidVersion;
  List<AndroidApp> apps = [];
  Timer? notificationTimer;

  bool get isRunning => state == AELauncherState.starting || state == AELauncherState.running;

  void publishStatus() {
    AELauncherStatus(
      state: state,
      adbPort: adbPort,
      androidVersion: androidVersion,
      pid: pid ?? 0,
      vmPID: pid,
    ).write();
  }

  /// 打开日志文件的便捷方法（日志随数据目录隔离）。
  File get logFile => File(p.join(dataDir.path, 'aelauncher.log'));

  static String _slug(String path) {
    var hash = 0;
    for (final code in path.codeUnits) {
      hash = ((hash << 5) - hash + code) & 0x7fffffff;
    }
    return hash.toRadixString(36);
  }
}
