import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:in_app_webview_flutter/flutter_inappwebview.dart';

import '../../core/app_config.dart';
import '../../core/http_session.dart';
import '../../core/url_opener.dart';
import '../../services/download_manager.dart';
import 'download_manager_page.dart';
import '../navigation/app_routes.dart';
import '../widgets/glass_menu.dart';
import '../widgets/glass_dialog.dart';

class InternalBrowserPage extends StatefulWidget {
  const InternalBrowserPage({super.key, required this.url, this.title = '内部浏览器'});
  final String url;
  final String title;

  @override
  State<InternalBrowserPage> createState() => _InternalBrowserPageState();
}

class _InternalBrowserPageState extends State<InternalBrowserPage> {
  InAppWebViewController? _controller;
  String _url = '';
  String _title = '正在加载…';
  int _progress = 0;
  bool _loading = true;
  String? _errorText;
  final Set<String> _activeDownloads = <String>{};

  /// 本页累计按了几次返回。超过阈值就直接关页面，兜住异步链路卡死。
  int _backAttempts = 0;

  /// 返回正在处理中，挡掉 400ms 等待窗口里的连击。
  bool _backBusy = false;

  @override
  void initState() {
    super.initState();
    _url = widget.url;
    _title = widget.title;
  }

  Future<void> _openExternal() async {
    final uri = Uri.tryParse(_url);
    if (uri == null || !{'http', 'https'}.contains(uri.scheme)) return;
    final confirmed = await showGlassDialog<bool>(
      context: context,
      builder: (context) => GlassDialog(
        title: const Text('打开外部浏览器'),
        content: const Text('将离开 MT论坛，交由系统浏览器打开当前链接。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('打开')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await UrlOpener.openExternal(context, _url);
  }

  Future<void> _downloadCurrentPage() async {
    final uri = Uri.tryParse(_url);
    if (uri == null || !{'http', 'https'}.contains(uri.scheme)) return;
    final ok = await showGlassDialog<bool>(
      context: context,
      builder: (context) => GlassDialog(
        title: const Text('下载文件'),
        content: Text('下载当前地址的内容？\n${uri.pathSegments.isEmpty ? _title : uri.pathSegments.last}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('开始下载')),
        ],
      ),
    );
    if (ok == true) {
      await _startDownload(_url, suggestedFilename: uri.pathSegments.isEmpty ? null : uri.pathSegments.last);
    }
  }

  /// WebView 页面触发文件下载时会走这里，统一接入应用下载管理器。
  Future<void> _startDownload(
    String rawUrl, {
    String? suggestedFilename,
    String? userAgent,
    String? contentDisposition,
  }) async {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || !{'http', 'https'}.contains(uri.scheme)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('不支持此下载链接')));
      }
      return;
    }
    if (!_activeDownloads.add(rawUrl)) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('该文件已在下载中')));
      return;
    }
    try {
      final cookies = await CookieManager.instance().getCookies(url: WebUri(rawUrl));
      final webCookieHeader = cookies.map((cookie) => '${cookie.name}=${cookie.value}').join('; ');
      final record = await DownloadManager.instance.download(
        rawUrl,
        suggestedFilename: suggestedFilename,
        headers: {
          'User-Agent': (userAgent?.trim().isNotEmpty ?? false) ? userAgent!.trim() : AppConfig.userAgent,
          'Referer': _url,
          if (webCookieHeader.isNotEmpty) 'Cookie': webCookieHeader,
          if (webCookieHeader.isEmpty && HttpSession.instance.cookieHeader.isNotEmpty && uri.host == Uri.parse(AppConfig.base).host)
            'Cookie': HttpSession.instance.cookieHeader,
        },
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('下载完成：${record.name}')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('下载失败：$e')));
      }
    } finally {
      _activeDownloads.remove(rawUrl);
    }
  }

  /// 问 WebView「还能不能后退」，问不出来就当不能。
  ///
  /// 这是整条返回链路最脆弱的一环：`canGoBack()` 是异步的平台通道调用，
  /// 只要它卡住（插件在部分机型/部分导航状态下会挂着不返回）或抛异常，
  /// 调用方 `await` 在上面就永远走不到后面的 `pop()`——
  /// 表现正是「返回箭头和系统返回键按了都没反应，页面像冻住」。
  /// 加超时把它变成有界操作，问不出来就按「退到底」处理，至少能出去。
  Future<bool> _canGoBackSafe(InAppWebViewController controller) async {
    try {
      return await controller.canGoBack().timeout(
        const Duration(milliseconds: 400),
        onTimeout: () => false,
      );
    } catch (_) {
      return false;
    }
  }

  /// 两个地址是不是「同一个文档」。
  ///
  /// 只比协议+主机+路径+查询串，忽略 `#` 片段。云盘分享这类 SPA 全站在
  /// 一个文档里用 hash 路由，后退一次只会改片段，界面照旧——把它当成
  /// 「真退了一层」就会让用户以为返回键坏了。
  static bool _sameDocument(String a, String b) {
    final ua = Uri.tryParse(a);
    final ub = Uri.tryParse(b);
    if (ua == null || ub == null) return a == b;
    return ua.scheme == ub.scheme &&
        ua.host == ub.host &&
        ua.port == ub.port &&
        ua.path == ub.path &&
        ua.query == ub.query;
  }

  Future<void> _back() async {
    if (!mounted) return;
    // 防重入：canGoBack 有 400ms 等待窗口，这段时间里连按会产生多个并发
    // 回调，每个都走到 pop()，一次点击就能退掉多层页面。
    if (_backBusy) return;
    _backBusy = true;
    try {
      _backAttempts++;
      // 硬兜底：同一个页面连按 3 次返回还在，说明整条 async 链路有东西
      // 卡住了（平台通道不回应、canGoBack 挂着、重定向死循环）。
      // 这时候必须无条件放人走，不能把用户关在这个页面里。
      if (_backAttempts >= 3) {
        if (mounted) Navigator.of(context).pop();
        return;
      }
      final controller = _controller;
      if (controller == null) {
        if (mounted) Navigator.of(context).pop();
        return;
      }
      final canGoBack = await _canGoBackSafe(controller);
      if (!mounted) return;
      if (!canGoBack) {
        Navigator.of(context).pop();
        return;
      }
      // 先记下当前地址，退完等跳转链走完再判断落地结果。
      var before = '';
      try {
        before = (await controller.getUrl())?.toString() ?? '';
      } catch (_) {
        before = '';
      }
      try {
        await controller.goBack();
      } catch (_) {
        if (mounted) Navigator.of(context).pop();
        return;
      }
      // goBack() 只保证「指令已交给 WebView」，不保证导航完成。
      // 这里必须等跳转链彻底走完再看最终地址——云盘分享页这类站点，
      // 后退会先落到一个 302 节点又被弹回原页，中途读到的地址是那个
      // 中间节点。之前一读到「地址变了」就 break，正好被这个中间态骗过，
      // 闭环识别彻底失效，用户按一次返回看到一瞬 loading 然后原地不动。
      var landed = before;
      var stable = 0;
      for (var i = 0; i < 25; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        if (!mounted) return;
        var now = landed;
        try {
          now = (await controller.getUrl())?.toString() ?? landed;
        } catch (_) {
          // 读不到就沿用上一次的结果，别把 landed 清空。
        }
        if (!_sameDocument(now, before)) {
          // 真的换页了，再看它稳不稳定。
          if (now == landed) {
            stable++;
            if (stable >= 3) {
              landed = now;
              break;
            }
          } else {
            stable = 0;
          }
        } else {
          stable = 0;
        }
        landed = now;
      }
      if (!mounted) return;
      // 等完整条跳转链，最终还停在同一个文档里 —— 说明这次「后退」
      // 只是同一页内的 hash / query 变化，或者被站点重定向弹回原处，
      // 用户看到的界面根本没动。这种情况立刻关页面，不能再让他对着
      // 一个不动的屏幕反复按：canGoBack 在这里恒为 true（那条历史永远在），
      // 一按就是「闪一下 loading、原地不动」。
      //
      // before 为空说明压根没读到起始地址，这时候「没变化」不可信，
      // 不能凭它关页面，否则会把正常站点误关。
      if (before.isNotEmpty && _sameDocument(landed, before)) {
        Navigator.of(context).pop();
        return;
      }
      // about:blank 是 WebView 的空起点，不是用户想看的页面。
      // 退到这儿等于白屏，直接关页面才算真正「退出去」。
      if (landed.startsWith('about:')) {
        Navigator.of(context).pop();
      }
    } finally {
      _backBusy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // 永远固定 false，把返回事件一律交给 _back 处理。
      //
      // 原来写的是 `canPop: !_canGoBack`，而 _canGoBack 是 WebView 历史栈
      // 的一份镜像，只在 onLoadStop 里刷新。站点用 History API 做站内路由
      // 时压根不触发 onLoadStop，镜像就停在旧值；跳转途中按返回同理。
      // 结果是返回键时灵时不灵——用户侧看到的就是「进了详情里的网址就退不出来」。
      //
      // 现在不吃任何镜像：按下那一刻现问 WebView，问不到就关页面。
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        unawaited(_back());
      },
      child: _buildScaffold(context),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(onPressed: _back, icon: const Icon(Icons.arrow_back_rounded)),
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15)),
          Text(_url, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelSmall),
        ]),
        actions: [
          IconButton(tooltip: '下载当前页面', onPressed: _downloadCurrentPage, icon: const Icon(Icons.download_rounded)),
          IconButton(tooltip: '下载管理', onPressed: () => Navigator.push(context, appRoute(builder: (_) => const DownloadManagerPage())), icon: const Icon(Icons.download_for_offline_outlined)),
          IconButton(tooltip: '外部浏览器打开', onPressed: _openExternal, icon: const Icon(Icons.open_in_browser_rounded)),
          GlassMenuButton<String>(
            tooltip: '更多',
            icon: Icons.more_vert_rounded,
            iconSize: 22,
            hitSize: 48,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            items: const [
              GlassMenuItem(value: 'refresh', label: '刷新', icon: Icons.refresh_rounded),
              GlassMenuItem(value: 'copy', label: '复制链接', icon: Icons.link_rounded),
            ],
            onSelected: (value) async {
              final messenger = ScaffoldMessenger.of(context);
              if (value == 'refresh') await _controller?.reload();
              if (value == 'copy') {
                await Clipboard.setData(ClipboardData(text: _url));
                messenger.showSnackBar(const SnackBar(content: Text('链接已复制')));
              }
            },
          ),
        ],
      ),
      body: Column(children: [
        if (_loading) LinearProgressIndicator(value: _progress == 0 ? null : _progress / 100, minHeight: 2),
        if (_errorText != null)
          // 加载失败/404 时给一条明确的回退通道。
          // 之前这里没有任何提示，白屏全靠用户自己摸返回键，
          // 而返回键又被上层的 PopScope 吃掉，等于彻底锁死。
          Material(
            color: Theme.of(context).colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
              child: Row(children: [
                Expanded(
                  child: Text(
                    _errorText!,
                    style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer, fontSize: 12),
                  ),
                ),
                TextButton(onPressed: () => _controller?.reload(), child: const Text('重试')),
                TextButton(onPressed: _back, child: const Text('返回')),
              ]),
            ),
          ),
        Expanded(
          child: InAppWebView(
            initialUrlRequest: URLRequest(
              url: WebUri(widget.url),
              headers: {
                'User-Agent': AppConfig.userAgent,
                if (HttpSession.instance.cookieHeader.isNotEmpty)
                  'Cookie': HttpSession.instance.cookieHeader,
              },
            ),
            initialSettings: InAppWebViewSettings(
              javaScriptEnabled: true,
              domStorageEnabled: true,
              useShouldOverrideUrlLoading: true,
              allowsBackForwardNavigationGestures: true,
              thirdPartyCookiesEnabled: true,
              supportMultipleWindows: false,
            ),
            onWebViewCreated: (controller) {
              _controller = controller;
            },
            onProgressChanged: (controller, progress) {
              if (mounted) {
                setState(() {
                  _progress = progress;
                  _loading = progress < 100;
                });
              }
            },
            onLoadStart: (controller, url) {
              if (mounted) {
                setState(() {
                  _url = url?.toString() ?? _url;
                  _loading = true;
                  _progress = 0;
                  _errorText = null;
                });
              }
            },
            // 历史栈一变就刷新顶栏显示。这里不再维护 canGoBack 镜像，
            // _back() 每次按下都直接问 WebView，避免镜像失同步。
            onUpdateVisitedHistory: (controller, url, isReload) {
              final next = url?.toString();
              if (!mounted || next == null || next == _url) return;
              setState(() => _url = next);
            },
            onReceivedHttpError: (controller, request, response) {
              // 主框架 4xx/5xx（典型是设计帖里那种死链 404）也要有出口，
              // 否则用户看到白页只会狂按返回。
              if (request.isForMainFrame == false) return;
              final code = response.statusCode ?? 0;
              if (code < 400) return;
              if (!mounted) return;
              setState(() {
                _loading = false;
                _progress = 100;
                _errorText = 'HTTP $code\n${response.reasonPhrase ?? ''}'.trim();
              });
            },
            onReceivedError: (controller, request, error) {
              if (request.isForMainFrame == false) return;
              if (!mounted) return;
              setState(() {
                _loading = false;
                _progress = 100;
                _errorText = error.description;
              });
            },
            onLoadStop: (controller, url) async {
              final title = await controller.getTitle();
              if (mounted) {
                setState(() {
                  _url = url?.toString() ?? _url;
                  _title = (title?.trim().isNotEmpty ?? false) ? title!.trim() : widget.title;
                  _loading = false;
                  _progress = 100;
                  // 新页面加载成功，返回计数归零。
                            _backAttempts = 0;
                });
              }
            },
            onDownloadStarting: (controller, request) async {
              unawaited(_startDownload(
                request.url.toString(),
                suggestedFilename: request.suggestedFilename,
                userAgent: request.userAgent,
                contentDisposition: request.contentDisposition,
              ));
              return null;
            },
            shouldOverrideUrlLoading: (controller, action) async {
              final raw = action.request.url?.toString() ?? '';
              final uri = Uri.tryParse(raw);
              if (uri == null) return NavigationActionPolicy.CANCEL;
              const inWeb = {'http', 'https', 'about', 'data', 'blob', 'file'};
              if (inWeb.contains(uri.scheme)) return NavigationActionPolicy.ALLOW;
              // 非 http 协议（tel: / mailto: / intent: / weixin: / alipays: …）
              // 以前一律 CANCEL，等于把这些链接吞掉——用户点「打电话」
              // 「在云盘 App 打开」毫无反应，又退不出这个页面，体感就是死界面。
              // 这里交给系统处理，WebView 侧取消导航。
              unawaited(UrlOpener.openExternal(context, raw));
              return NavigationActionPolicy.CANCEL;
            },
          ),
        ),
      ]),
    );
  }
}
