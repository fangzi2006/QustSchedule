/// 教务地址簿：一个学校一条，可新增、切换、删除。
///
/// 切换地址会丢掉当前会话（Cookie 跟主机绑定），所以切完直接回登录页。
/// 地址只在"登录成功"时才被收进这里，手滑打错的地址不会留在列表里。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../src/app_model.dart';
import '../src/route_settled.dart';
import '../src/school.dart';
import '../widgets/tactile_button.dart';

class SchoolAddressPage extends StatelessWidget {
  const SchoolAddressPage({super.key, required this.model});

  final AppModel model;

  @override
  Widget build(BuildContext context) {
    // 只听**偏好**的通知源（见 [AppModel.prefsNotifier]）：课表刷新那些
    // 与本页无关的 model 通知，不该让整页重建一次。
    return ListenableBuilder(
      listenable: model.prefs.prefsNotifier,
      builder: (context, _) {
        final theme = Theme.of(context);
        final addresses = model.schools;
        return Scaffold(
          appBar: TactileAppBar(
            leading: const TactileBackButton(),
            title: const Text('教务地址'),
            actions: <Widget>[
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: TactileIconButton(
                  icon: const Icon(Icons.add_rounded),
                  tooltip: '新增地址',
                  onPressed: () => _add(context),
                ),
              ),
            ],
          ),
          body: TransitionCacheExtentBuilder(
            builder: (context, scrollCacheExtent) => ListView(
              scrollCacheExtent: scrollCacheExtent,
              addAutomaticKeepAlives: false,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: <Widget>[
                Text(
                  '理论上支持新正方教务系统；切换线路后会用当前账号重新登录。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.hintColor,
                  ),
                ),
                const SizedBox(height: 12),
                for (final address in addresses) ...<Widget>[
                  Card(
                    child: ListTile(
                      leading: Icon(
                        sameSchool(address, model.session.schoolBaseUrl)
                            ? Icons.radio_button_checked_rounded
                            : Icons.radio_button_unchecked_rounded,
                        size: 20,
                        color: sameSchool(address, model.session.schoolBaseUrl)
                            ? theme.colorScheme.primary
                            : theme.hintColor,
                      ),
                      title: Text(
                        address,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: sameSchool(address, model.session.schoolBaseUrl)
                          ? Text(
                              '使用中',
                              style: TextStyle(
                                fontSize: 11,
                                color: theme.colorScheme.primary,
                              ),
                            )
                          : null,
                      trailing:
                          sameSchool(address, model.session.schoolBaseUrl) ||
                              presetSchoolUrls.any(
                                (preset) => sameSchool(preset, address),
                              )
                          ? null
                          : TactileIconButton(
                              icon: const Icon(Icons.delete_outline_rounded),
                              size: 32,
                              iconSize: 18,
                              surfaceStyle: TactileSurfaceStyle.tinted,
                              tooltip: '删除',
                              onPressed: () => _remove(context, address),
                            ),
                      onTap: () => _switchTo(context, address),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                const SizedBox(height: 4),
                TactileActionButton(
                  variant: TactileActionVariant.outlined,
                  onPressed: () => _add(context),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('新增教务地址'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _switchTo(BuildContext context, String address) async {
    if (sameSchool(address, model.session.schoolBaseUrl)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('切换教务地址'),
        content: Text(
          '将使用当前账号自动登录该教务地址：\n\n'
          '$address',
        ),
        actions: <Widget>[
          TactileActionButton(
            variant: TactileActionVariant.text,
            onPressed: () => Navigator.of(context).pop(false),
            label: const Text('取消'),
          ),
          TactileActionButton(
            variant: TactileActionVariant.filled,
            onPressed: () => Navigator.of(context).pop(true),
            label: const Text('切换'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!context.mounted) return;
    // 先把压在 HomeShell 上的页面全部收掉，否则主界面切成登录页时
    // 这些路由还盖在上面，用户会看到"点了切换没反应"。
    Navigator.of(context).popUntil((route) => route.isFirst);
    // 不等它：换地址 + 自动登录要联网，界面由外壳的加载态负责。
    unawaited(model.changeSchool(address));
  }

  Future<void> _add(BuildContext context) async {
    final entered = await showDialog<String>(
      context: context,
      builder: (context) => const _AddressDialog(),
    );
    if (entered == null) return;
    await model.prefs.addSchool(entered);
  }

  Future<void> _remove(BuildContext context, String address) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除教务地址'),
        content: Text(address),
        actions: <Widget>[
          TactileActionButton(
            variant: TactileActionVariant.text,
            onPressed: () => Navigator.of(context).pop(false),
            label: const Text('取消'),
          ),
          TactileActionButton(
            variant: TactileActionVariant.filled,
            onPressed: () => Navigator.of(context).pop(true),
            label: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true) await model.prefs.removeSchool(address);
  }
}

/// 新增地址：一个输入框 + 已知学校的快捷填法。
class _AddressDialog extends StatefulWidget {
  const _AddressDialog();

  @override
  State<_AddressDialog> createState() => _AddressDialogState();
}

class _AddressDialogState extends State<_AddressDialog> {
  final _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _controller.text.trim();
    if (text.isEmpty) {
      setState(() => _error = '请填写教务地址');
      return;
    }
    if (!RegExp(r'^(https?://)?[\w.-]+\.\w+').hasMatch(text)) {
      setState(() => _error = '看起来不是有效的地址');
      return;
    }
    Navigator.of(context).pop(text);
  }

  @override
  Widget build(BuildContext context) {
    // 软键盘弹出时不让 Dialog 按 viewInsets.bottom 挤压变短，
    // 否则内部预设按钮与底部操作栏会错位重叠。
    return MediaQuery.removeViewInsets(
      context: context,
      removeBottom: true,
      child: AlertDialog(
        title: const Text('新增教务地址'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            TextField(
              controller: _controller,
              autofocus: true,
              decoration: InputDecoration(
                labelText: '教务系统地址',
                hintText: 'https://jwglxt.qust.edu.cn/jwglxt',
                errorText: _error,
                helperText: '写到 /jwglxt 为止，不带登录页文件名',
                helperMaxLines: 2,
              ),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                for (final school in knownSchools)
                  ActionChip(
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                    label: Text(school.name),
                    onPressed: () => setState(() {
                      _controller.text = school.baseUrl;
                      _error = null;
                    }),
                  ),
              ],
            ),
          ],
        ),
        actions: <Widget>[
          TactileActionButton(
            variant: TactileActionVariant.text,
            onPressed: () => Navigator.of(context).pop(),
            label: const Text('取消'),
          ),
          TactileActionButton(
            variant: TactileActionVariant.filled,
            onPressed: _submit,
            label: const Text('添加'),
          ),
        ],
      ),
    );
  }
}
