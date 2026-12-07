@Tags(['boot'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:aelauncher/core/adb/adb_connection.dart';
import 'package:aelauncher/core/adb/adb_key.dart';
import 'package:aelauncher/core/vm/android_image.dart';
import 'package:aelauncher/core/host/paths.dart';
import 'package:aelauncher/core/settings.dart';
import 'package:aelauncher/core/vm/vm_profile.dart';

const String kAvdName = 'aelauncher-smoke';
const int kConsolePort = 58526;
const int kAdbPort = kConsolePort + 1;

/// End-to-end check: prepare an AVD for the installed image, start the emulator
/// headless, wait for adbd, and require `sys.boot_completed == 1`.
///
/// 需要本机已装好 Android 镜像，因此默认跳过（普通 `flutter test` 不跑它）：
///
///   AELAUNCHER_BOOT_TEST=1 flutter test test/boot_smoke_test.dart
void main() {
  final enabled = Platform.environment['AELAUNCHER_BOOT_TEST'] == '1';
  test(
    'Android boots and adb reports sys.boot_completed',
    () async {
      final image = AndroidImage.current();
      expect(
        image,
        isNotNull,
        reason: 'Install an Android image before running this test.',
      );

      final settings = AELauncherSettings.instance;
      await settings.load();

      final emulator = VmProfile.emulatorExecutable();
      final emulatorHome = VmProfile.emulatorHome();
      expect(
        emulator,
        isNotNull,
        reason: 'Bundle the emulator or install the Android SDK first.',
      );
      expect(emulatorHome, isNotNull);

      VmProfile.prepareAvd(
        avdName: kAvdName,
        avdHome: AELauncherPaths.avd,
        imageDir: image!.systemDir,
        cpuCount: settings.cpuCount,
        memoryMB: settings.memoryMB,
        microphone: settings.microphone,
      );

      final args = VmProfile.launchArguments(
        avdName: kAvdName,
        dataDir: AELauncherPaths.vm,
        consolePort: kConsolePort,
      );
      final environment = Map<String, String>.from(Platform.environment)
        ..addAll(
          VmProfile.launchEnvironment(
            avdHome: AELauncherPaths.avd,
            emulatorHomeDir: Directory(emulatorHome!),
            emulatorDataHome: AELauncherPaths.vm,
          ),
        );

      final log = File('${AELauncherPaths.vm.path}/boot-smoke.log');
      final sink = log.openWrite();
      final process = await Process.start(
        emulator!,
        args,
        workingDirectory: AELauncherPaths.vm.path,
        environment: environment,
      );
      process.stdout.listen(sink.add);
      process.stderr.listen(sink.add);

      AdbConnection? adb;
      try {
        final key = await AdbKey.loadOrCreate(AELauncherPaths.adbKey);
        final deadline = DateTime.now().add(const Duration(minutes: 5));
        while (DateTime.now().isBefore(deadline)) {
          try {
            adb = await AdbConnection.connect(
              port: kAdbPort,
              key: key,
              timeout: const Duration(seconds: 2),
            );
            break;
          } catch (_) {
            await Future<void>.delayed(const Duration(seconds: 2));
          }
        }
        expect(
          adb,
          isNotNull,
          reason: 'adb never reached the virtual machine. See ${log.path}.',
        );
        final connection = adb!;

        var booted = '';
        while (DateTime.now().isBefore(deadline)) {
          booted = await connection.execString('getprop sys.boot_completed');
          if (booted.trim() == '1') break;
          await Future<void>.delayed(const Duration(seconds: 3));
        }
        expect(
          booted.trim(),
          '1',
          reason: 'Android started but never finished booting.',
        );

        final version = await connection.execString(
          'getprop ro.build.version.release',
        );
        // ignore: avoid_print
        print('BOOT OK: Android $version');
      } finally {
        adb?.close();
        process.kill(ProcessSignal.sigterm);
        await process.exitCode.timeout(
          const Duration(seconds: 10),
          onTimeout: () {
            process.kill(ProcessSignal.sigkill);
            return -1;
          },
        );
        await sink.close();
      }
    },
    timeout: const Timeout(Duration(minutes: 8)),
    skip: enabled
        ? null
        : 'Set AELAUNCHER_BOOT_TEST=1 to run the end-to-end boot check.',
  );
}
