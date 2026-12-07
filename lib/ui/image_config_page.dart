// 单个镜像的配置页：改名，以及只属于这个镜像的资源、应用、隐私、文件、存储、高级。
//
// 从主界面的“配置”按钮推入（像应用的二级页），子页都把 image 继续传下去，
// 因此多开时打开哪个镜像的配置，改的就是哪个镜像。改名写进 ImageConfigStore，
// 主界面列表里的名字会随之更新。

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:aelauncher/core/controller.dart';
import 'package:aelauncher/core/image_config.dart';
import 'package:aelauncher/core/vm/android_image.dart';
import 'package:aelauncher/l10n/l10n.dart';
import 'package:aelauncher/ui/pages.dart';
import 'package:aelauncher/ui/theme.dart';
import 'package:aelauncher/ui/widgets.dart';

class ImageConfigPage extends StatefulWidget {
  const ImageConfigPage({super.key, required this.image});

  final AndroidImage image;

  @override
  State<ImageConfigPage> createState() => _ImageConfigPageState();
}

class _ImageConfigPageState extends State<ImageConfigPage> {
  @override
  void initState() {
    super.initState();
    // 「应用 N 个」读的是缓存；进配置页时主动查一次真实的安装列表。
    unawaited(AELauncherController.instance.refreshApps(widget.image));
  }

  @override
  Widget build(BuildContext context) {
    final controller = AELauncherController.instance;
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([controller, ImageConfigStore.instance]),
      builder: (context, _) {
        final label = ImageConfigStore.instance.labelFor(widget.image);
        final state = controller.stateOf(widget.image);
        return PushedPage(
          title: label,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            children: [
              SettingsSectionCard(children: [
                SettingRow(
                  title: t('image_name'),
                  subtitle: label,
                  trailing: TextButton(
                    onPressed: () => _rename(context, label),
                    child: Text(t('rename_image')),
                  ),
                ),
                SettingRow(
                  title: t('state'),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    StatusDot(state: state, size: 8),
                    const SizedBox(width: 6),
                    Text(state.title, style: const TextStyle(fontSize: 12)),
                  ]),
                ),
                // 路径可能很长，放在副标题上按宽度换行，整条路径都能看到。
                SettingRow(
                  title: t('image_path'),
                  subtitle: widget.image.directory.path,
                ),
              ]),
              const SizedBox(height: AppTheme.sectionGap),
              // 资源与高级直接排在这一页里；应用、隐私、文件、储存仍各自成页。
              ResourcesSection(image: widget.image),
              const SizedBox(height: AppTheme.sectionGap),
              SettingsSectionCard(children: [
                _navRow(
                  context,
                  title: t('apps_2'),
                  subtitle: t.format('apps', [controller.appsOf(widget.image).length]),
                  section: 'apps',
                  icon: Icons.grid_view_rounded,
                  builder: (_) => AppsPage(image: widget.image),
                ),
                _navRow(
                  context,
                  title: t('privacy'),
                  subtitle: t('which_android_apps_may_use_the_camera'),
                  section: 'privacy',
                  icon: Icons.lock_rounded,
                  builder: (_) => PrivacyPage(image: widget.image),
                ),
                _navRow(
                  context,
                  title: t('files'),
                  subtitle: t('share_files_between_your_computer_and_android'),
                  section: 'files',
                  icon: Icons.folder_rounded,
                  builder: (_) => FilesPage(image: widget.image),
                ),
                _navRow(
                  context,
                  title: t('storage'),
                  subtitle: t('space_android_uses_and_clean_up'),
                  section: 'storage',
                  icon: Icons.storage_rounded,
                  builder: (_) => const StoragePage(),
                ),
              ]),
              const SizedBox(height: AppTheme.sectionGap),
              AdvancedSection(image: widget.image),
              const SizedBox(height: AppTheme.sectionGap),
              // 删除放在最后，红色图标与登出/移除类操作一致；确认后连同目录一起删掉。
              SettingsSectionCard(children: [
                SettingRow(
                  title: t('delete_this_image'),
                  subtitle: t(controller.isSdkImage(widget.image)
                      ? 'delete_image_sdk_hint'
                      : 'delete_image_app_hint'),
                  leading: const SettingsTile(icon: Icons.delete_outline, tint: Color(0xFFFF3B30)),
                  trailing: Icon(Icons.chevron_right, size: 18, color: context.secondaryText),
                  onTap: () => _confirmDelete(context),
                ),
              ]),
            ],
          ),
        );
      },
    );
  }

  /// 二级页导航行：行首是该分组的彩色图标块，行尾是箭头。
  ///
  /// [section] 只用来取配色表（[SectionTint]）里的颜色，图标本身由 [icon] 决定。
  Widget _navRow(
    BuildContext context, {
    required String title,
    required String subtitle,
    required String section,
    required IconData icon,
    required WidgetBuilder builder,
  }) {
    return SettingRow(
      title: title,
      subtitle: subtitle,
      leading: SettingsTile(icon: icon, tint: SectionTint.of(section)),
      trailing: Icon(Icons.chevron_right, size: 18, color: context.secondaryText),
      // 子页本身只有内容（ListView/Column），必须套 PushedPage 才有返回按钮，
      // 也才有 Scaffold 提供的 Material，否则里面的 InkWell 会因找不到祖先而报错。
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (routeContext) => PushedPage(title: title, child: builder(routeContext)),
        ),
      ),
    );
  }

  Future<void> _rename(BuildContext context, String current) async {
    final t = AppLocalizations.of(context);
    final field = TextEditingController(text: current);
    final name = await showDialog<String>(
      context: context,
      barrierColor: AppTheme.barrierColor,
      builder: (context) => AlertDialog(
        title: Text(t('rename_image')),
        content: TextField(
          controller: field,
          autofocus: true,
          decoration: InputDecoration(hintText: t('image_name')),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(t('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, field.text), child: Text(t('save'))),
        ],
      ),
    );
    field.dispose();
    if (name == null) return;
    final trimmed = name.trim();
    // 清空名字等于恢复默认展示名。
    ImageConfigStore.instance.update(widget.image, (config) => config.name = trimmed.isEmpty ? null : trimmed);
  }

  /// 删除当前镜像：先确认，再从磁盘删掉（SDK 镜像会删 SDK 里的目录），
  /// 完成后返回主界面。正在运行的镜像由 controller 先关机。
  Future<void> _confirmDelete(BuildContext context) async {
    final t = AppLocalizations.of(context);
    final controller = AELauncherController.instance;
    final isSdk = controller.isSdkImage(widget.image);
    final label = ImageConfigStore.instance.labelFor(widget.image);
    final confirmed = await showDestructiveDialog(
      context,
      title: t('delete_image_confirm'),
      message: t.format(isSdk ? 'delete_image_sdk_message' : 'delete_image_message', [label]),
      confirmLabel: t('delete'),
    );
    if (!confirmed) return;
    await controller.removeImage(widget.image);
    if (context.mounted) Navigator.maybePop(context);
  }
}
