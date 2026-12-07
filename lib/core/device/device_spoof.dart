// 把 Android 的设备信息伪装成小米 17。
//
// 只对 AOSP / Google APIs 这类 userdebug、eng 镜像生效：Play（user）镜像不能
// root，也不允许改写系统分区。做法是启动时带 -writable-system，再用 adb root +
// adb remount 把各分区挂成可写，改掉 build.prop 里的机型字段后重启。
//
// 改动落在 AVD 的可写 overlay 里，重置 Android 后会回到镜像原本的机型。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:aelauncher/core/adb/adb_connection.dart';
import 'package:aelauncher/core/vm/android_image.dart';

class DeviceSpoof {
  static const String model = 'Xiaomi 17';
  static const String brand = 'Xiaomi';
  static const String device = 'xiaomi17';
  static const String socModel = 'SM8850';

  /// 参与改写的 build.prop；不存在的路径会被跳过。
  ///
  /// Android 10+ 的镜像把各分区属性放在 `etc/build.prop`（例如
  /// /product/etc/build.prop），而不是分区根目录，所以两种路径都要覆盖。
  static const List<String> buildPropFiles = [
    '/system/build.prop',
    '/system_ext/build.prop',
    '/system_ext/etc/build.prop',
    '/product/build.prop',
    '/product/etc/build.prop',
    '/vendor/build.prop',
    '/vendor/etc/build.prop',
    '/vendor/odm/etc/build.prop',
    '/vendor/vendor_dlkm/etc/build.prop',
    '/vendor/odm_dlkm/etc/build.prop',
    '/odm/build.prop',
    '/odm/etc/build.prop',
  ];

  /// 镜像目录顶层的 build.prop 来自 /system，里面的 ro.build.type 决定能否 root。
  static bool supportsImage(AndroidImage image) {
    try {
      final file = File(p.join(image.directory.path, 'build.prop'));
      if (!file.existsSync()) return false;
      for (final line in file.readAsLinesSync()) {
        final text = line.trim();
        if (text.startsWith('ro.build.type=')) {
          final type = text.substring('ro.build.type='.length).trim();
          return type == 'userdebug' || type == 'eng';
        }
      }
    } catch (_) {}
    return false;
  }

  /// 确保当前设备已经是小米 17；需要时完成 root / remount / 改写 / 重启。
  ///
  /// [reconnect] 由调用方提供：连接回同一个 emulator 端口，内部自己重试。
  /// 返回之后仍然可用的 ADB 连接（中途重启会换一条新的）。
  static Future<AdbConnection> ensure(
    AdbConnection connection, {
    required Future<AdbConnection> Function() reconnect,
  }) async {
    var adb = connection;
    // 逐项检查，不能只看 model：旧版本可能只改了一部分（例如 type/tags 还是
    // userdebug/test-keys），那样指纹后缀也会露馅，需要重新补齐。
    final done = await _prop(adb, 'ro.product.model') == model &&
        await _prop(adb, 'ro.product.brand') == brand &&
        await _prop(adb, 'ro.product.device') == device &&
        await _prop(adb, 'ro.build.type') == 'user' &&
        await _prop(adb, 'ro.build.tags') == 'release-keys' &&
        await _prop(adb, 'ro.soc.model') == socModel &&
        (await _prop(adb, 'ro.build.fingerprint')).startsWith('Xiaomi/$device/$device:');
    if (done) return adb;

    var bootId = await _bootId(adb);
    adb = await _root(adb, reconnect);
    // root 前后的 boot_id 不变，用它作为“确实重启过”的判据。
    bootId ??= await _bootId(adb);

    var remount = '';
    try {
      remount = await _service(adb, 'remount:');
    } catch (_) {}
    if (_rebootRequired(remount)) {
      adb = await _reboot(adb, reconnect, bootId);
      bootId = await _bootId(adb) ?? bootId;
      adb = await _root(adb, reconnect);
      try {
        await _service(adb, 'remount:');
      } catch (_) {}
    }

    final release = await _prop(adb, 'ro.build.version.release');
    final buildId = await _prop(adb, 'ro.build.id');
    final output = await adb.execString(
      buildPropCommand(release: release, buildId: buildId),
      timeout: const Duration(minutes: 2),
    );

    adb = await _reboot(adb, reconnect, bootId);

    // 启动完成后再确认一次；没改成功时把原因交给调用方提示，但不影响继续使用。
    final applied = await _prop(adb, 'ro.product.model');
    if (applied != model) {
      final detail = output.trim();
      throw DeviceSpoofError(
        'Xiaomi 17 was not applied (ro.product.model=$applied)'
        '${detail.isEmpty ? '' : '; ${detail.length > 200 ? detail.substring(0, 200) : detail}'}',
      );
    }
    return adb;
  }

  /// 生成改写各分区 build.prop 的 shell 脚本。
  ///
  /// 属性名带分区前缀（ro.product.system.model、ro.product.vendor_dlkm.model 等），
  /// init 会按来源顺序合成通用值，所以每个前缀都要改。同时也把 Build.* 里
  /// 能暴露模拟器的字段（type/tags/user/host/board/soc、部分描述、蓝牙名）一起换掉。
  static String buildPropCommand({required String release, required String buildId}) {
    final version = release.isEmpty ? '14' : release;
    final id = buildId.isEmpty ? 'UE1A.230829.036.A1' : buildId;
    const incremental = 'V816.0.1.0.UNBCNXM';
    final fingerprint = 'Xiaomi/$device/$device:$version/$id/$incremental:user/release-keys';
    final description = '$device-user $version $id $incremental release-keys';

    // 分区前缀：init 会按来源顺序把带前缀的属性合成 ro.build.* / ro.product.*。
    const prefixes =
        r'(system|vendor|odm|product|system_ext|bootimage|system_dlkm|vendor_dlkm|odm_dlkm)\.';

    // 用 # 作分隔符：正则里的 | 是“或”，不能和 s|...|...| 的分隔符混用。
    String productRule(String key, String value) =>
        "-e 's#^(ro\\.product\\.($prefixes)?$key=).*#\\1$value#'";
    String buildRule(String key, String value) =>
        "-e 's#^(ro\\.($prefixes)?$key=).*#\\1$value#'";

    final edits = <String>[
      // 机型身份：Build.MODEL / BRAND / MANUFACTURER / DEVICE / PRODUCT / BOARD。
      productRule('model', model),
      productRule('brand', brand),
      productRule('manufacturer', brand),
      productRule('device', device),
      productRule('name', device),
      productRule('board', 'sun'),
      // 构建信息：真机是 user/release-keys，userdebug/test-keys 一眼就是模拟器。
      buildRule(r'build\.type', 'user'),
      buildRule(r'build\.tags', 'release-keys'),
      buildRule(r'build\.user', 'builder'),
      buildRule(r'build\.host', 'xiaomi-build'),
      buildRule(r'build\.flavor', '$device-user'),
      buildRule(r'build\.product', device),
      buildRule(r'build\.characteristics', 'default'),
      buildRule(r'build\.display\.id', incremental),
      buildRule(r'build\.description', description),
      buildRule(r'build\.version\.incremental', incremental),
      buildRule(r'build\.fingerprint', fingerprint),
      // SoC：Build.SOC_MANUFACTURER / SOC_MODEL。
      "-e 's#^(ro\\.soc\\.manufacturer=).*#\\1Qualcomm#'",
      "-e 's#^(ro\\.soc\\.model=).*#\\1$socModel#'",
      // 蓝牙默认名（设置页里也会显示为设备名称）。
      "-e 's#^(net\\.bt\\.name=).*#\\1$model#'",
    ];

    return 'for f in ${buildPropFiles.join(' ')}; do '
        '[ -f "\$f" ] || continue; '
        'sed -i -E ${edits.join(' ')} "\$f"; '
        'done';
  }

  /// remount 的输出里出现这些字样，说明当前挂载还不是可写状态，需要先重启一次。
  static bool _rebootRequired(String output) {
    final text = output.toLowerCase();
    if (text.isEmpty) return true;
    return text.contains('reboot') ||
        text.contains('could not') ||
        text.contains('failed') ||
        text.contains('not allowed');
  }

  static Future<String> _prop(AdbConnection adb, String key) async {
    try {
      return await adb.execString('getprop $key', timeout: const Duration(seconds: 5));
    } catch (_) {
      return '';
    }
  }

  static Future<String?> _bootId(AdbConnection adb) async {
    try {
      final value = await adb.execString(
        'cat /proc/sys/kernel/random/boot_id',
        timeout: const Duration(seconds: 5),
      );
      return value.isEmpty ? null : value;
    } catch (_) {
      return null;
    }
  }

  /// 执行 root: / remount: 这类服务；adbd 重启时会直接把流关掉，读取到 EOF 即返回。
  static Future<String> _service(AdbConnection adb, String service) async {
    final stream = await adb.openStream(service, timeout: const Duration(seconds: 10));
    try {
      final output = await stream.readToEnd(timeout: const Duration(seconds: 30));
      return utf8.decode(output, allowMalformed: true).trim();
    } finally {
      stream.close();
    }
  }

  /// adb root 会让 adbd 重启，旧连接随即失效，必须重新连一次。
  static Future<AdbConnection> _root(
    AdbConnection adb,
    Future<AdbConnection> Function() reconnect,
  ) async {
    try {
      await _service(adb, 'root:');
    } catch (_) {}
    adb.close();
    return reconnect();
  }

  /// 重启 guest；等它真正换了一个 boot_id 并完成启动后再把连接交回去。
  static Future<AdbConnection> _reboot(
    AdbConnection adb,
    Future<AdbConnection> Function() reconnect,
    String? previousBootId,
  ) async {
    try {
      await adb.execString('reboot', timeout: const Duration(seconds: 5));
    } catch (_) {}
    adb.close();
    // adbd 关闭前还可能应答几秒，等一下再连，避免连到正在关机的旧系统。
    await Future<void>.delayed(const Duration(seconds: 3));
    final next = await reconnect();
    return _waitBoot(next, reconnect, previousBootId);
  }

  /// 等到 sys.boot_completed=1；给了 [previousBootId] 时还要求 boot_id 已经变化。
  static Future<AdbConnection> _waitBoot(
    AdbConnection adb,
    Future<AdbConnection> Function() reconnect,
    String? previousBootId,
  ) async {
    final deadline = DateTime.now().add(const Duration(minutes: 4));
    while (DateTime.now().isBefore(deadline)) {
      try {
        if (previousBootId != null) {
          final current = await adb.execString(
            'cat /proc/sys/kernel/random/boot_id',
            timeout: const Duration(seconds: 5),
          );
          if (current.isEmpty || current == previousBootId) {
            await Future<void>.delayed(const Duration(seconds: 1));
            continue;
          }
        }
        final done = await adb.execString(
          'getprop sys.boot_completed',
          timeout: const Duration(seconds: 5),
        );
        if (done.trim() == '1') return adb;
      } catch (_) {
        // 重启过程中连接会断，换一条新的再继续等。
        try {
          adb = await reconnect();
        } catch (_) {}
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    return adb;
  }
}

class DeviceSpoofError implements Exception {
  DeviceSpoofError(this.message);

  final String message;

  @override
  String toString() => message;
}
