// 主界面：顶部应用名与版本，右上角是导入和全局设置，下面是镜像列表。
//
// 每个镜像一张卡片：名字（可在配置页里改）、状态、启动/关闭，以及启动按钮左侧的设置图标。
// 点设置图标推入 ImageConfigPage，属于该镜像的设置（含删除镜像）都在那一页里。
// 还没有任何镜像时整页换成首次运行引导（SetupView）。

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:aelauncher/core/controller.dart';
import 'package:aelauncher/core/host/config.dart';
import 'package:aelauncher/core/image_config.dart';
import 'package:aelauncher/core/status.dart';
import 'package:aelauncher/core/vm/android_image.dart';
import 'package:aelauncher/host/host_bridge.dart';
import 'package:aelauncher/l10n/l10n.dart';
import 'package:aelauncher/ui/image_config_page.dart';
import 'package:aelauncher/ui/settings_window.dart';
import 'package:aelauncher/ui/setup_view.dart';
import 'package:aelauncher/ui/theme.dart';
import 'package:aelauncher/ui/widgets.dart';

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = AELauncherController.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([controller, controller.settings, ImageConfigStore.instance]),
      builder: (context, _) => Scaffold(
        body: Stack(
          children: [
            Positioned.fill(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const _Header(),
                  if (controller.notice != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                      child: NoticeBanner(
                        title: controller.notice!.title,
                        message: controller.notice!.message,
                        onDismiss: controller.dismissNotice,
                      ),
                    ),
                  Expanded(
                    // 这里必须是新实例：如果写成 const，Flutter 会因组件完全相同而
                    // 跳过重建，删除/新增/启动状态都会一直停在旧列表上。
                    child: controller.image == null ? const SetupView() : _ImageList(),
                  ),
                ],
              ),
            ),
            if (controller.busy != null)
              BusyOverlay(
                message: controller.busy!.message,
                title: controller.busy!.title,
                progress: controller.busy!.progress,
                received: controller.busy!.received,
                total: controller.busy!.total,
                startedAt: controller.busy!.startedAt,
                onCancel: controller.busy!.cancellable ? controller.cancelDownload : null,
              ),
          ],
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header();

  Future<void> _import() async {
    // 只接 zip 或已经解开的目录：两者最后都会经过 AndroidImage.inspect 的 SDK 校验。
    final paths = await HostBridge.instance.openFiles(
      extensions: const ['zip'],
      allowDirectories: true,
      multiple: false,
    );
    if (paths.isNotEmpty) await AELauncherController.instance.installImage(paths.first);
  }

  @override
  Widget build(BuildContext context) {
    final controller = AELauncherController.instance;
    final t = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 12, 6),
      child: Row(
        children: [
          AndroidBadge(state: controller.state, size: 38),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  AppConfig.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700, letterSpacing: -0.2),
                ),
                const SizedBox(height: 1),
                Text(
                  t.format('version', [AppConfig.version]),
                  style: TextStyle(fontSize: 11, color: context.secondaryText),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: t('settings_page'),
            icon: const Icon(Icons.tune_rounded, size: 20),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => const SettingsWindow()),
            ),
          ),
          const SizedBox(width: 2),
          FilledButton.tonal(
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 34),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
            ),
            onPressed: controller.busy != null ? null : _import,
            child: Text(t('import_short'), style: const TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }
}

class _ImageList extends StatelessWidget {
  const _ImageList();

  /// 已导入的镜像 + SDK 里可用的镜像，按路径去重后保持原顺序。
  List<AndroidImage> _images(AELauncherController controller) {
    final seen = <String>{};
    final result = <AndroidImage>[];
    for (final image in [...controller.installedImages, ...controller.sdkImages]) {
      if (seen.add(p.canonicalize(image.directory.path))) result.add(image);
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final controller = AELauncherController.instance;
    final images = _images(controller);
    final t = AppLocalizations.of(context);
    if (images.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.android_rounded, size: 40, color: context.secondaryText),
              const SizedBox(height: 12),
              Text(
                t('no_imported_images'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: context.secondaryText),
              ),
            ],
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 16),
      itemCount: images.length,
      separatorBuilder: (context, index) => const SizedBox(height: 8),
      itemBuilder: (context, index) => _ImageCard(image: images[index]),
    );
  }
}

class _ImageCard extends StatelessWidget {
  const _ImageCard({required this.image});

  final AndroidImage image;

  @override
  Widget build(BuildContext context) {
    final controller = AELauncherController.instance;
    final state = controller.stateOf(image);
    final label = ImageConfigStore.instance.labelFor(image);

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
      decoration: BoxDecoration(
        color: context.cardColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        StatusDot(state: state, size: 8),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            state.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: context.secondaryText),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // 设置（镜像配置）图标紧挨在启动按钮左侧；删除已收进配置页。
              _settingsButton(context),
              const SizedBox(width: 4),
              _startStopButton(context, state),
            ],
          ),
          // 路径整宽显示，最多两行。
          const SizedBox(height: 2),
          Text(
            image.directory.path,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10,
              height: 1.35,
              color: context.secondaryText.withValues(alpha: 0.8),
            ),
          ),
        ],
      ),
    );
  }

  /// 镜像设置入口：齿轮图标，点进去是只属于这个镜像的配置页。
  Widget _settingsButton(BuildContext context) {
    final t = AppLocalizations.of(context);
    return IconButton(
      tooltip: t('configure'),
      iconSize: 18,
      style: IconButton.styleFrom(
        fixedSize: const Size(30, 30),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: const Icon(Icons.settings_rounded),
      onPressed: () => Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => ImageConfigPage(image: image)),
      ),
    );
  }

  Widget _startStopButton(BuildContext context, AELauncherState state) {
    final controller = AELauncherController.instance;
    final t = AppLocalizations.of(context);
    final running = state == AELauncherState.running || state == AELauncherState.starting;
    final stopping = state == AELauncherState.stopping;
    return FilledButton(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 32),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
      onPressed: stopping ? null : (running ? () => controller.stop(image) : () => controller.start(image)),
      child: Text(running ? t('turn_off') : t('start'), style: const TextStyle(fontSize: 12)),
    );
  }
}
