// 首次运行：还没有镜像时的说明页。添加镜像统一走右上角的「导入」。

import 'package:material_ui/material_ui.dart';

import 'package:aelauncher/core/host/config.dart';
import 'package:aelauncher/core/status.dart';
import 'package:aelauncher/l10n/l10n.dart';
import 'package:aelauncher/ui/theme.dart';
import 'package:aelauncher/ui/widgets.dart';

class SetupView extends StatelessWidget {
  const SetupView({super.key});

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    // 窗口是 iPhone X 尺寸的竖屏手机比例：全部交给窄窗下的居中和换行，
    // 避免横向溢出。
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      child: Column(
        children: [
          const AndroidBadge(state: AELauncherState.off, size: 76),
          const SizedBox(height: 18),
          Text(
            t.format('set_up', [AppConfig.displayName]),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            t('android_apps_on_your_computer_aelauncher_runs'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: context.secondaryText, height: 1.4),
          ),
          const SizedBox(height: 18),
          _Bullet(
              icon: Icons.bolt_rounded,
              text: t('android_runs_in_a_lightweight_virtual_machine')),
          const SizedBox(height: 10),
          _Bullet(
              icon: Icons.lock_outline_rounded,
              text: t('everything_stays_on_this_computer_android_only')),
        ],
      ),
    );
  }
}

class _Bullet extends StatelessWidget {
  const _Bullet({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: const TextStyle(fontSize: 13, height: 1.35))),
      ],
    );
  }
}
