import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

/// 把链接交给系统处理（浏览器 / 拨号 / 邮件 / 支付 App）。
///
/// 原来全项目 7 处都是裸调 `launchUrl(...)`，没有任何异常兜底和结果检查：
///
/// - 设备上没装能处理该 scheme 的应用 → 抛 `PlatformException`，
///   调用点又都在 async 回调里，异常直接打到 zone，用户侧点一下没反应；
/// - `launchUrl` 返回 false（有应用但没拉起）时同样静默失败；
/// - `uri` 解析不出来时 `Uri.parse` 会抛 `FormatException`。
///
/// 这三种情况在「正文里的链接」「关于页跳转」「外部浏览器打开」上都会遇到，
/// 表现一律是「点了没反应」，和返回键失灵混在一起很难分辨。
/// 统一收在这里，失败一律给提示，不再静默。
class UrlOpener {
  const UrlOpener._();

  /// 打开链接，返回是否真的拉起了外部应用。
  ///
  /// [context] 用于失败时弹 SnackBar；传 null 则静默返回 false。
  static Future<bool> openExternal(
    BuildContext? context,
    String rawUrl,
  ) async {
    // 先同步抓住 messenger。await 之后再碰 context 就会踩
    // use_build_context_synchronously：页面可能在等待期间被关掉。
    final messenger = context == null ? null : ScaffoldMessenger.maybeOf(context);

    final text = rawUrl.trim();
    if (text.isEmpty) {
      _toast(messenger, '链接为空');
      return false;
    }
    Uri? uri;
    try {
      uri = Uri.tryParse(text);
    } catch (_) {
      uri = null;
    }
    if (uri == null || uri.scheme.isEmpty) {
      _toast(messenger, '无法识别的链接：$text');
      return false;
    }
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok) {
        _toast(messenger, '没有应用能打开这个链接');
      }
      return ok;
    } catch (e) {
      _toast(messenger, '打开失败：${_short(e)}');
      return false;
    }
  }

  /// 从异常里抠出一句能看的短消息，别把整坨栈信息甩给用户。
  static String _short(Object e) {
    final text = e.toString().replaceAll('Exception: ', '').trim();
    if (text.isEmpty) return '未知错误';
    return text.length > 80 ? '${text.substring(0, 80)}…' : text;
  }

  static void _toast(ScaffoldMessengerState? messenger, String message) {
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}
