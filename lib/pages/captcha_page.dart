/// 验证码页：手动登录与自动重登共用。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../src/app_model.dart';
import '../theme/app_theme.dart';
import '../widgets/tactile_button.dart';

class CaptchaPage extends StatefulWidget {
  const CaptchaPage({
    super.key,
    required this.model,
    @visibleForTesting this.base64Decoder,
  });

  final AppModel model;
  final Uint8List? Function(String)? base64Decoder;

  @override
  State<CaptchaPage> createState() => _CaptchaPageState();
}

class _CaptchaPageState extends State<CaptchaPage> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  bool _busy = false;
  String? _cachedImageBase64;
  Uint8List? _cachedBytes;
  @visibleForTesting
  int debugDecodeCount = 0;

  AppModel get model => widget.model;

  @override
  void initState() {
    super.initState();
    _syncCaptchaBytes(model.session.captcha?.imageBase64);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void didUpdateWidget(covariant CaptchaPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncCaptchaBytes(model.session.captcha?.imageBase64);
  }

  @override
  void dispose() {
    _cachedImageBase64 = null;
    _cachedBytes = null;
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _syncCaptchaBytes(String? raw) {
    if (raw == _cachedImageBase64) return;
    _cachedImageBase64 = raw;
    _cachedBytes = raw == null ? null : _decodeCaptchaBytes(raw);
  }

  Uint8List? _bytesForCaptcha(String raw) {
    if (raw != _cachedImageBase64) {
      _syncCaptchaBytes(raw);
    }
    return _cachedBytes;
  }

  Uint8List? _decodeCaptchaBytes(String raw) {
    debugDecodeCount++;
    if (raw.trim().isEmpty) return null;
    try {
      final custom = widget.base64Decoder;
      return custom != null ? custom(raw) : base64Decode(raw);
    } catch (_) {
      return null;
    }
  }

  Future<void> _submit() async {
    if (_busy) return;
    final code = _controller.text.trim();
    if (code.isEmpty) return;
    setState(() => _busy = true);
    FocusScope.of(context).unfocus();
    try {
      await model.submitCaptcha(code);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
    if (!mounted || model.status != AppStatus.needCaptcha) return;
    _controller.clear();
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
      appBar: TactileAppBar(
        leading: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 12),
            child: TactileIconButton(
              icon: const Icon(Icons.close_rounded),
              tooltip: '取消',
              onPressed: model.cancelCaptcha,
            ),
          ),
        ),
        title: const Text('输入验证码'),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: ListenableBuilder(
                listenable: model.routeNotifier,
                builder: (context, _) {
                  final captcha = model.session.captcha;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      if (captcha == null)
                        Text(
                          '验证码已过期，请返回重新登录',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium,
                        )
                      else ...<Widget>[
                        Text(
                          '教务系统要求输入验证码',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleSmall,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '看不清可点击图片更换，登录进度将保留',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.hintColor,
                          ),
                        ),
                        const SizedBox(height: 18),
                        Center(
                          child: InkWell(
                            onTap: _busy ? null : model.refreshCaptcha,
                            borderRadius: BorderRadius.circular(
                              AppRadius.medium,
                            ),
                            child: Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: AppColors.of(context).captchaSurface,
                                borderRadius: BorderRadius.circular(
                                  AppRadius.medium,
                                ),
                                border: Border.all(
                                  color: scheme.outlineVariant,
                                ),
                              ),
                              child: Builder(
                                builder: (context) {
                                  final placeholder = SizedBox(
                                    height: 72,
                                    child: Center(
                                      child: Text(
                                        '验证码图片无法显示',
                                        // 验证码画布在任何主题下恒为白色，占位提示文字需固定深色防暗色下白底白字。
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: const Color(0xFF44474F),
                                            ),
                                      ),
                                    ),
                                  );
                                  final bytes = _bytesForCaptcha(
                                    captcha.imageBase64,
                                  );
                                  if (bytes == null) return placeholder;
                                  return Image.memory(
                                    bytes,
                                    height: 72,
                                    fit: BoxFit.contain,
                                    gaplessPlayback: true,
                                    errorBuilder: (context, error, stack) =>
                                        placeholder,
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 18),
                        TextField(
                          controller: _controller,
                          focusNode: _focus,
                          autofocus: true,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 20,
                            letterSpacing: 6,
                            fontWeight: FontWeight.w500,
                          ),
                          decoration: InputDecoration(
                            hintText: '输入验证码',
                            hintStyle:
                                (theme.inputDecorationTheme.hintStyle ??
                                        TextStyle(
                                          color: scheme.onSurfaceVariant
                                              .withValues(alpha: 0.40),
                                        ))
                                    .copyWith(
                                      fontSize: 15,
                                      letterSpacing: 0,
                                      fontWeight: FontWeight.w400,
                                    ),
                            suffixIcon: IconButton(
                              icon: const Icon(Icons.refresh_rounded, size: 20),
                              tooltip: '换一张',
                              onPressed: _busy ? null : model.refreshCaptcha,
                            ),
                          ),
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => _submit(),
                        ),
                        const SizedBox(height: 16),
                        TactileActionButton(
                          variant: TactileActionVariant.filled,
                          borderRadius: 14.0,
                          onPressed: _busy ? null : _submit,
                          label: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: _busy
                                ? const SizedBox(
                                    height: 18,
                                    width: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Text('提交'),
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      if (model.message.isNotEmpty)
                        Text(
                          model.message,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: model.status == AppStatus.failed
                                ? scheme.error
                                : null,
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
