// 应用持续维护的状态文件，外部工具可以直接读取它判断当前情况。

import 'dart:convert';

import 'package:aelauncher/l10n/l10n.dart';
import 'package:aelauncher/core/host/paths.dart';

/// 六个状态。rawValue 会原样写进 status.json，给外部工具消费，所以不要随意改。
enum AELauncherState {
  notInstalled('notInstalled', 'not_set_up'),
  off('off', 'off'),
  starting('starting', 'starting'),
  running('running', 'running_2'),
  stopping('stopping', 'turning_off'),
  failed('failed', 'stopped_with_an_error');

  const AELauncherState(this.rawValue, this.titleKey);

  final String rawValue;
  final String titleKey;

  String get title => tr(titleKey);

  bool get isActive => this == starting || this == running || this == stopping;

  static AELauncherState fromRaw(String? value) {
    return values.firstWhere((state) => state.rawValue == value, orElse: () => off);
  }
}

/// status.json 的内容快照。读写都刻意容错：文件不存在或内容损坏时不让界面崩。
class AELauncherStatus {
  AELauncherStatus({
    required this.state,
    this.message,
    this.adbPort = 58526,
    this.androidVersion,
    this.pid = 0,
    DateTime? updated,
    this.vmPID,
  }) : updated = updated ?? DateTime.now();

  final AELauncherState state;
  final String? message;
  final int adbPort;
  final String? androidVersion;
  final int pid;
  final DateTime updated;
  final int? vmPID;

  Map<String, dynamic> toJson() => {
        'state': state.rawValue,
        if (message != null) 'message': message,
        'adbPort': adbPort,
        if (androidVersion != null) 'androidVersion': androidVersion,
        'pid': pid,
        'updated': updated.toIso8601String(),
        if (vmPID != null) 'vmPID': vmPID,
      };

  static AELauncherStatus? read() {
    try {
      final file = AELauncherPaths.status;
      if (!file.existsSync()) return null;
      final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      return AELauncherStatus(
        state: AELauncherState.fromRaw(json['state'] as String?),
        message: json['message'] as String?,
        adbPort: (json['adbPort'] as num?)?.toInt() ?? 58526,
        androidVersion: json['androidVersion'] as String?,
        pid: (json['pid'] as num?)?.toInt() ?? 0,
        updated: DateTime.tryParse(json['updated'] as String? ?? '') ?? DateTime.now(),
        vmPID: (json['vmPID'] as num?)?.toInt(),
      );
    } catch (_) {
      return null;
    }
  }

  void write() {
    try {
      AELauncherPaths.status.writeAsStringSync(jsonEncode(toJson()), flush: true);
    } catch (_) {}
  }
}
