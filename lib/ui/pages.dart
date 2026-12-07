// 设置页集合：全局设置（语言、通知、登录启动、关于），以及按镜像生效的资源、
// 应用、隐私、文件、存储、高级。
//
// 按镜像的页面都接受可选 image：镜像配置页传进来的是它自己，没传就用当前镜像。
// 页面只做展示与交互，状态与副作用交给 AELauncherController / AELauncherSettings /
// ImageConfigStore；所有文案都走 l10n 的符号 key。

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:aelauncher/core/app/android_app.dart';
import 'package:aelauncher/core/app/app_catalog.dart';
import 'package:aelauncher/core/host/config.dart';
import 'package:aelauncher/core/controller.dart';
import 'package:aelauncher/core/device/device_spoof.dart';
import 'package:aelauncher/core/device/package_installer.dart';
import 'package:aelauncher/core/host/paths.dart';
import 'package:aelauncher/core/device/permissions.dart';
import 'package:aelauncher/core/image_config.dart';
import 'package:aelauncher/core/status.dart';
import 'package:aelauncher/core/device/storage_janitor.dart';
import 'package:aelauncher/core/vm/android_image.dart';
import 'package:aelauncher/host/host_bridge.dart';
import 'package:aelauncher/l10n/l10n.dart';
import 'package:aelauncher/ui/theme.dart';
import 'package:aelauncher/ui/widgets.dart';

// MARK: - 全局设置

/// 全局设置：语言、宿主通知、登录启动与关于。具体镜像的资源/应用/隐私等都在
/// 各自的镜像配置页里，不在这里。
class SystemPage extends StatelessWidget {
  const SystemPage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = AELauncherController.instance;
    final settings = controller.settings;
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([controller, settings]),
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(AppTheme.pagePadding),
        children: [
          SettingsSectionCard(children: [
            ToggleRow(
              title: t('always_ready'),
              subtitle: t.format(
                  'start_with_your_computer_and_keep_android',
                  [AppConfig.displayName]),
              value: settings.startAtLogin,
              onChanged: (value) async {
                settings.update(() => settings.startAtLogin = value);
                await HostBridge.instance.setAutostart(value);
              },
            ),
          ]),
          const SizedBox(height: AppTheme.sectionGap),
          SettingsSectionCard(title: t('language'), children: [
            _RadioRow(
              title: t('follow_system'),
              detail: t('use_the_language_of_your_computer'),
              selected: settings.language == 'system',
              onTap: () => settings.update(() => settings.language = 'system'),
            ),
            _RadioRow(
              title: 'English',
              detail: t('english_interface'),
              selected: settings.language == 'en',
              onTap: () => settings.update(() => settings.language = 'en'),
            ),
            _RadioRow(
              title: '简体中文',
              detail: t('simplified_chinese_interface'),
              selected: settings.language == 'zh',
              onTap: () => settings.update(() => settings.language = 'zh'),
            ),
          ]),
          const SizedBox(height: AppTheme.sectionGap),
          SettingsSectionCard(title: t('integration'), children: [
            ToggleRow(
              title: t('show_android_notifications'),
              value: settings.notifications,
              onChanged: (value) {
                settings.update(() => settings.notifications = value);
                if (value) HostBridge.instance.requestNotifications();
              },
            ),
          ]),
          const SizedBox(height: AppTheme.sectionGap),
          SettingsSectionCard(title: t('about'), children: [
            Column(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(21),
                  child: Image.asset('assets/app_icon.png', width: 96, height: 96),
                ),
                const SizedBox(height: 10),
                Text(AppConfig.displayName, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                Text(t.format('version', [AppConfig.version]), style: TextStyle(fontSize: 12, color: context.secondaryText)),
              ],
            ),
          ]),
          const SizedBox(height: AppTheme.sectionGap),
          SettingsSectionCard(children: [
            SettingRow(title: t('device_name'), trailing: Text(AppConfig.deviceName, style: const TextStyle(fontSize: 12))),
            SettingRow(
              title: t('computer_app'),
              trailing: Text(t.format('version', [AppConfig.version]), style: const TextStyle(fontSize: 12)),
            ),
          ]),
        ],
      ),
    );
  }

}

class _RadioRow extends StatelessWidget {
  const _RadioRow({required this.title, required this.detail, required this.selected, required this.onTap});

  final String title;
  final String detail;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            selected ? Icons.check_circle : Icons.circle_outlined,
            size: 18,
            color: selected ? Theme.of(context).colorScheme.primary : context.secondaryText,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 13)),
                const SizedBox(height: 2),
                Text(detail, style: TextStyle(fontSize: 12, color: context.secondaryText, height: 1.3)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// MARK: - 资源

/// 资源上限：处理器核心与内存直接排在镜像配置页里，不再单独成页。
class ResourcesSection extends StatelessWidget {
  const ResourcesSection({super.key, required this.image});

  final AndroidImage image;

  @override
  Widget build(BuildContext context) {
    final settings = AELauncherController.instance.settings;
    final t = AppLocalizations.of(context);
    final config = ImageConfigStore.instance.of(image);
    return SettingsSectionCard(
      title: t('limits'),
      footer: t('these_are_the_most_android_can_use_changes'),
      children: [
        SettingRow(
          title: t('processor_cores_for_android'),
          trailing: SettingMenuButton<int>(
            valueLabel: '${config.cpuCount}',
            items: [
              for (final count in settings.cpuChoices)
                PopupMenuItem(height: 32, value: count, child: Text('$count')),
            ],
            onSelected: (value) =>
                ImageConfigStore.instance.update(image, (entry) => entry.cpuCount = value),
          ),
        ),
        SettingRow(
          title: t('memory_for_android'),
          trailing: SettingMenuButton<int>(
            valueLabel: t.format('gb', [config.memoryMB ~/ 1024]),
            items: [
              for (final memory in settings.memoryChoices)
                PopupMenuItem(
                  height: 32,
                  value: memory,
                  child: Text(t.format('gb', [memory ~/ 1024])),
                ),
            ],
            onSelected: (value) =>
                ImageConfigStore.instance.update(image, (entry) => entry.memoryMB = value),
          ),
        ),
      ],
    );
  }
}

// MARK: - 应用

class AppsPage extends StatefulWidget {
  const AppsPage({super.key, this.image});

  /// 配置页传进来的镜像；为空时用当前镜像。
  final AndroidImage? image;

  @override
  State<AppsPage> createState() => _AppsPageState();
}

class _AppsPageState extends State<AppsPage> {
  @override
  void initState() {
    super.initState();
    // 应用可能是在 Android 里装的，进页面时主动查一次，别只显示缓存。
    unawaited(AELauncherController.instance.refreshApps(widget.image));
  }

  @override
  Widget build(BuildContext context) {
    final controller = AELauncherController.instance;
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final target = widget.image ?? controller.image;
        final session = target == null ? controller.currentSession : controller.sessionOf(target);
        final apps = session?.apps ?? const <AndroidApp>[];
        final state = session?.state ?? AELauncherState.notInstalled;
        return Column(
          children: [
            Expanded(
              child: apps.isEmpty
                  ? _Placeholder(
                      icon: Icons.grid_view_rounded,
                      title: t('no_android_apps_yet'),
                      message: state == AELauncherState.running
                          ? t('install_an_apk_to_add_apps')
                          : t('start_android_to_see_its_apps_or_install'),
                      action: FilledButton(onPressed: () => _install(context, target), child: Text(t('install_apk'))),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      itemCount: apps.length,
                      separatorBuilder: (context, index) => Divider(height: 1, color: context.separatorColor),
                      itemBuilder: (context, index) => _appRow(context, controller, apps[index], target),
                    ),
            ),
            Container(height: 1, color: context.borderColor),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  // 窗口缩到一半时按钮还在，计数文本必须能让位。
                  Expanded(
                    child: Text(
                      t.format('apps', [apps.length]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: context.secondaryText),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 32),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => _install(context, target),
                    icon: const Icon(Icons.add, size: 16),
                    label: Text(t('install_apk')),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _appRow(BuildContext context, AELauncherController controller, AndroidApp app, AndroidImage? target) {
    final t = AppLocalizations.of(context);
    return Padding(
      // 窗口最小可以缩到一半，行内按钮也要跟着紧凑，否则应用名会被挤成零宽。
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          _AppIcon(package: app.package),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(app.label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
                Text(
                  app.versionName.isEmpty ? app.package : '${app.package} · ${app.versionName}',
                  style: TextStyle(fontSize: 11, color: context.secondaryText),
                ),
              ],
            ),
          ),
          if (!app.isSystem)
            IconButton(
              tooltip: t('uninstall'),
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.delete_outline, size: 18),
              onPressed: () => controller.uninstall(app, target: target),
            ),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
            ),
            onPressed: () => controller.open(app, target: target),
            child: Text(t('open')),
          ),
        ],
      ),
    );
  }

  Future<void> _install(BuildContext context, AndroidImage? target) async {
    final paths = await HostBridge.instance.openFiles(extensions: PackageInstaller.fileExtensions);
    if (paths.isNotEmpty) {
      await AELauncherController.instance.install(paths.map(File.new).toList(), target: target);
    }
  }
}

class _AppIcon extends StatelessWidget {
  const _AppIcon({required this.package});

  final String package;

  @override
  Widget build(BuildContext context) {
    final file = AELauncherPaths.icon(package);
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: file.existsSync()
          ? Image.file(file, width: 36, height: 36, fit: BoxFit.cover)
          : Container(
              width: 36,
              height: 36,
              color: context.borderColor,
              child: Icon(Icons.apps, size: 20, color: context.secondaryText),
            ),
    );
  }
}

// MARK: - 隐私

class PrivacyPage extends StatefulWidget {
  const PrivacyPage({super.key, this.image});

  /// 配置页传进来的镜像；为空时用当前镜像。
  final AndroidImage? image;

  @override
  State<PrivacyPage> createState() => _PrivacyPageState();
}

class _PrivacyPageState extends State<PrivacyPage> {
  PrivacyCategory? _selected;

  @override
  void initState() {
    super.initState();
    // 权限列表按应用展示，进页面时先把安装列表查新。
    unawaited(AELauncherController.instance.refreshApps(widget.image));
  }

  @override
  Widget build(BuildContext context) {
    final controller = AELauncherController.instance;
    final privacy = PrivacyCenter.instance;
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([controller, privacy, controller.settings, ImageConfigStore.instance]),
      builder: (context, _) {
        final target = widget.image ?? controller.image;
        final session = target == null ? controller.currentSession : controller.sessionOf(target);
        if (target == null || session == null || session.state != AELauncherState.running) {
          // 权限状态要靠 dumpsys 读取，Android 没运行时只能显示占位提示。
          return _Placeholder(
            icon: Icons.shield_outlined,
            title: t('android_is_off'),
            message: t('start_android_to_see_which_apps_can_use'),
            action: FilledButton(
              onPressed: target == null ? null : () => controller.start(target),
              child: Text(t('start_android')),
            ),
          );
        }
        final selected = _selected;
        if (selected == null) return _categoryList(context, controller, privacy, target);
        return _categoryDetail(context, controller, privacy, target, selected);
      },
    );
  }

  Widget _categoryList(BuildContext context, AELauncherController controller, PrivacyCenter privacy, AndroidImage target) {
    final t = AppLocalizations.of(context);
    final apps = controller.appsOf(target);
    final adb = controller.sessionOf(target)?.adb;
    return ListView(
      padding: const EdgeInsets.all(AppTheme.pagePadding),
      children: [
        SettingsSectionCard(
          footer: t('apps_ask_for_access_when_they_need_it'),
          children: [
            for (final category in PrivacyCategory.values)
              InkWell(
                onTap: () {
                  setState(() => _selected = category);
                  if (adb != null) privacy.refresh(apps, adb);
                },
                child: Row(
                  children: [
                    _PrivacySymbol(category: category),
                    const SizedBox(width: 10),
                    Expanded(child: Text(category.title, style: const TextStyle(fontSize: 13))),
                    if (privacy.appsIn(category, apps).isNotEmpty)
                      Text('${privacy.appsIn(category, apps).length}',
                          style: TextStyle(fontSize: 12, color: context.secondaryText)),
                    const SizedBox(width: 6),
                    Icon(Icons.chevron_right, size: 18, color: context.secondaryText),
                  ],
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _categoryDetail(
      BuildContext context, AELauncherController controller, PrivacyCenter privacy, AndroidImage target, PrivacyCategory category) {
    final apps = privacy.appsIn(category, controller.appsOf(target));
    final config = ImageConfigStore.instance.of(target);
    final t = AppLocalizations.of(context);
    return ListView(
      padding: const EdgeInsets.all(AppTheme.pagePadding),
      children: [
        Row(
          children: [
            IconButton(icon: const Icon(Icons.arrow_back, size: 18), onPressed: () => setState(() => _selected = null)),
            Text(category.title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
          ],
        ),
        const SizedBox(height: 8),
        if (category == PrivacyCategory.microphone)
          SettingsSectionCard(
            footer: t('android_has_no_microphone_when_this_is_off'),
            children: [
              ToggleRow(
                title: t('let_android_use_this_computer_s_microphone'),
                value: config.microphone,
                onChanged: (value) =>
                    ImageConfigStore.instance.update(target, (entry) => entry.microphone = value),
              ),
            ],
          ),
        const SizedBox(height: AppTheme.sectionGap),
        SettingsSectionCard(
          title: t.format('apps_that_asked_to', [category.detail]),
          children: [
            if (privacy.loading)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(children: [
                  const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 10),
                  Text(t('checking_apps')),
                ]),
              )
            else if (apps.isEmpty)
              Text(t.format('no_apps_have_asked_to', [category.detail]),
                  style: TextStyle(fontSize: 12, color: context.secondaryText))
            else
              for (final app in apps) _privacyRow(context, privacy, controller, target, app, category),
          ],
        ),
      ],
    );
  }

  Widget _privacyRow(BuildContext context, PrivacyCenter privacy, AELauncherController controller, AndroidImage target,
      AndroidApp app, PrivacyCategory category) {
    final access = privacy.accessOf(app, category);
    final changing = privacy.isChanging(app, category);
    final adb = controller.sessionOf(target)?.adb;
    return Row(
      children: [
        _AppIcon(package: app.package),
        const SizedBox(width: 10),
        Expanded(child: Text(app.label, style: const TextStyle(fontSize: 13))),
        if (changing)
          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
        else if (access?.locked == true)
          Icon(Icons.lock, size: 14, color: context.secondaryText),
        const SizedBox(width: 8),
        Switch(
          value: access?.allowed ?? false,
          onChanged: access == null || access.locked || adb == null
              ? null
              : (value) => privacy.set(value, app, category, adb),
        ),
      ],
    );
  }
}

class _PrivacySymbol extends StatelessWidget {
  const _PrivacySymbol({required this.category});

  final PrivacyCategory category;

  IconData get _icon {
    switch (category) {
      case PrivacyCategory.camera:
        return Icons.photo_camera_rounded;
      case PrivacyCategory.microphone:
        return Icons.mic_rounded;
      case PrivacyCategory.location:
        return Icons.location_on_rounded;
      case PrivacyCategory.contacts:
        return Icons.person_rounded;
      case PrivacyCategory.calendars:
        return Icons.calendar_month_rounded;
      case PrivacyCategory.photos:
        return Icons.photo_rounded;
      case PrivacyCategory.music:
        return Icons.music_note_rounded;
      case PrivacyCategory.files:
        return Icons.folder_rounded;
      case PrivacyCategory.notifications:
        return Icons.notifications_rounded;
      case PrivacyCategory.phone:
        return Icons.phone_rounded;
      case PrivacyCategory.callLogs:
        return Icons.list_alt_rounded;
      case PrivacyCategory.messages:
        return Icons.message_rounded;
      case PrivacyCategory.nearby:
        return Icons.sensors_rounded;
      case PrivacyCategory.bodySensors:
        return Icons.favorite_rounded;
      case PrivacyCategory.activity:
        return Icons.directions_walk_rounded;
    }
  }

  Color get _color {
    switch (category) {
      case PrivacyCategory.camera:
      case PrivacyCategory.photos:
        return const Color(0xFF8E8E93);
      case PrivacyCategory.microphone:
      case PrivacyCategory.music:
      case PrivacyCategory.bodySensors:
        return const Color(0xFFFF3B30);
      case PrivacyCategory.location:
      case PrivacyCategory.files:
      case PrivacyCategory.nearby:
        return const Color(0xFF007AFF);
      case PrivacyCategory.contacts:
      case PrivacyCategory.calendars:
        return const Color(0xFFFF9500);
      case PrivacyCategory.notifications:
        return const Color(0xFFFF2D55);
      case PrivacyCategory.phone:
      case PrivacyCategory.callLogs:
      case PrivacyCategory.messages:
      case PrivacyCategory.activity:
        return const Color(0xFF34C759);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(color: _color, borderRadius: BorderRadius.circular(5)),
      child: Icon(_icon, size: 13, color: Colors.white),
    );
  }
}

// MARK: - 文件

class FilesPage extends StatelessWidget {
  const FilesPage({super.key, this.image});

  /// 配置页传进来的镜像；为空时用当前镜像。
  final AndroidImage? image;

  @override
  Widget build(BuildContext context) {
    final controller = AELauncherController.instance;
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(AppTheme.pagePadding),
        children: [
          SettingsSectionCard(children: [
            CustomPaint(
              painter: _DashedBorderPainter(context.borderColor, Theme.of(context).colorScheme.primary),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    Icon(Icons.file_download_outlined, size: 36, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(height: 12),
                    Text(t('send_files_to_android'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Text(
                      t('they_re_copied_into_android_s_download_folder'),
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: context.secondaryText),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton(onPressed: () => _choose(context), child: Text(t('choose_files'))),
                  ],
                ),
              ),
            ),
          ]),
          const SizedBox(height: AppTheme.sectionGap),
          SettingsSectionCard(
            footer: t('to_move_files_the_other_way_share_them'),
            children: [
              SettingRow(
                title: t('open_android_s_files_app'),
                trailing: Icon(Icons.open_in_new, size: 16, color: context.secondaryText),
                onTap: () {
                  final target = image ?? controller.image;
                  final adb = target == null ? controller.adb : controller.sessionOf(target)?.adb;
                  if (adb != null) AppCatalog.open('com.android.documentsui', adb: adb);
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _choose(BuildContext context) async {
    final paths = await HostBridge.instance.openFiles(multiple: true);
    if (paths.isNotEmpty) {
      await AELauncherController.instance.sendFiles(paths.map(File.new).toList(), target: image);
    }
  }
}

class _DashedBorderPainter extends CustomPainter {
  _DashedBorderPainter(this.border, this.accent);

  final Color border;
  final Color accent;

  /// 沿圆角矩形路径按 6px 实线 + 5px 空隙切段，画出虚线边框。
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = accent.withValues(alpha: 0.6)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final rrect = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(12));
    final path = Path()..addRRect(rrect);
    const dash = 6.0;
    const gap = 5.0;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        canvas.drawPath(metric.extractPath(distance, math.min(distance + dash, metric.length)), paint);
        distance += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedBorderPainter oldDelegate) => false;
}

// MARK: - 存储

class StoragePage extends StatefulWidget {
  const StoragePage({super.key});

  @override
  State<StoragePage> createState() => _StoragePageState();
}

class _StoragePageState extends State<StoragePage> {
  @override
  void initState() {
    super.initState();
    // 进入页面时重算占用，避免显示上次留下的旧数字。
    StorageJanitor.instance.refreshUsage();
  }

  @override
  Widget build(BuildContext context) {
    final controller = AELauncherController.instance;
    final janitor = StorageJanitor.instance;
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([controller, janitor]),
      builder: (context, _) {
        final usage = janitor.usage;
        return ListView(
          padding: const EdgeInsets.all(AppTheme.pagePadding),
          children: [
            SettingsSectionCard(
              title: t.format('space_used', [StorageJanitor.formatBytes(usage.total)]),
              children: [
                UsageBar(image: usage.image, data: usage.androidData, other: usage.other),
                _usageRow(context, t('android_image'), usage.image, Theme.of(context).colorScheme.primary),
                _usageRow(context, t('android_apps_and_data'), usage.androidData, const Color(0xFF34C759)),
                _usageRow(context, t('downloads_logs_and_other'), usage.other, const Color(0xFF8E8E93)),
              ],
            ),
            const SizedBox(height: AppTheme.sectionGap),
            SettingsSectionCard(
              title: t('clean_up'),
              footer: t('removes_finished_downloads_leftovers_from'),
              children: [
                Row(
                  children: [
                    OutlinedButton(
                      onPressed: janitor.isWorking ? null : janitor.cleanNow,
                      child: Text(janitor.isWorking ? t('cleaning_up') : t('clean_up_now')),
                    ),
                    const SizedBox(width: 10),
                    if (janitor.isWorking)
                      const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                    const Spacer(),
                    if (janitor.lastReport != null)
                      Text(janitor.lastReport!, style: TextStyle(fontSize: 12, color: context.secondaryText)),
                  ],
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _usageRow(BuildContext context, String title, int bytes, Color color) {
    return SettingRow(
      title: title,
      trailing: Text(StorageJanitor.formatBytes(bytes),
          style: const TextStyle(fontSize: 12, fontFeatures: [FontFeature.tabularFigures()])),    );
  }
}

// MARK: - 高级

/// 高级：开发者模式、Android 信息与重置，直接排在镜像配置页末尾。
class AdvancedSection extends StatelessWidget {
  const AdvancedSection({super.key, required this.image});

  final AndroidImage image;

  @override
  Widget build(BuildContext context) {
    final controller = AELauncherController.instance;
    final t = AppLocalizations.of(context);
    final config = ImageConfigStore.instance.of(image);
    final supportsSpoof = DeviceSpoof.supportsImage(image);
    // 端口与日志目录都按镜像隔离：多开时每个实例各有一对端口和一份日志。
    final adbAddress = '127.0.0.1:${controller.adbPortOf(image)}';
    final dataDir = controller.sessionOf(image)?.dataDir.path ?? AELauncherPaths.vm.path;
    final version = controller.androidVersionOf(image);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          title: t('developer'),
          footer: t.format('run_adb_connect_in_a_terminal_adb_only', [adbAddress]),
          children: [
            ToggleRow(
              title: t('developer_mode'),
              value: config.developerMode,
              onChanged: (value) =>
                  ImageConfigStore.instance.update(image, (entry) => entry.developerMode = value),
            ),
            if (config.developerMode)
              SettingRow(
                title: t('adb_address'),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  SelectableText(adbAddress, style: const TextStyle(fontSize: 12, fontFamily: 'Menlo')),
                  const SizedBox(width: 6),
                  IconButton(
                    tooltip: t('copy'),
                    icon: const Icon(Icons.content_copy, size: 16),
                    onPressed: () => Clipboard.setData(ClipboardData(text: 'adb connect $adbAddress')),
                  ),
                ]),
              ),
          ],
        ),
        const SizedBox(height: AppTheme.sectionGap),
        SettingsSectionCard(
          title: t('device_identity'),
          children: [
            ToggleRow(
              title: t('disguise_as_xiaomi_17'),
              // Play（user）镜像不能 root，开关置灰并说明原因。
              subtitle: supportsSpoof
                  ? t('disguise_as_xiaomi_17_hint')
                  : t('disguise_as_xiaomi_17_unsupported'),
              value: config.spoofDevice && supportsSpoof,
              onChanged: supportsSpoof
                  ? (value) => ImageConfigStore.instance.update(image, (entry) => entry.spoofDevice = value)
                  : null,
            ),
          ],
        ),
        const SizedBox(height: AppTheme.sectionGap),
        SettingsSectionCard(
          title: t('android'),
          children: [
            if (version != null)
              SettingRow(
                  title: t('running_version'),
                  trailing: Text(version, style: const TextStyle(fontSize: 12))),
            // 三个按钮加起来比卡片宽，窗口一窄就会溢出；用 Wrap 让它按需换行。
            // Wrap 会收缩包裹内容，外层卡片 Column 默认居中，这里显式靠左。
            Align(
              alignment: Alignment.centerLeft,
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () => HostBridge.instance.openPath(p.join(dataDir, 'qemu.log')),
                    child: Text(t('show_log')),
                  ),
                  OutlinedButton(
                    onPressed: () => HostBridge.instance.openPath(p.join(dataDir, 'console.log')),
                    child: Text(t('show_android_console')),
                  ),
                  OutlinedButton(
                    onPressed: () => HostBridge.instance.revealPath(dataDir),
                    child: Text(t('show_data_folder')),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: AppTheme.sectionGap),
        SettingsSectionCard(
          footer: t('removes_every_android_app_and_all_their_data'),
          children: [
            Row(
              children: [
                OutlinedButton(
                  style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFFF3B30)),
                  onPressed: () => _confirmReset(context),
                  child: Text(t('reset_android')),
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _confirmReset(BuildContext context) async {
    final t = AppLocalizations.of(context);
    final reset = await showDestructiveDialog(
      context,
      title: t('reset_android_2'),
      message: t('all_android_apps_and_their_data_will_be'),
      confirmLabel: t('reset'),
    );
    if (reset) await AELauncherController.instance.resetAndroid(target: image);
  }
}

// MARK: - 共用

class _Placeholder extends StatelessWidget {
  const _Placeholder({required this.icon, required this.title, required this.message, this.action});

  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    // 窗口可以缩到一半，空状态在矮窗口里放不下时允许滚动，而不是直接溢出。
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 44, color: context.secondaryText),
                  const SizedBox(height: 12),
                  Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  Text(message, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: context.secondaryText)),
                  if (action != null) ...[const SizedBox(height: 14), action!],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
