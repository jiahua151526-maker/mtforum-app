import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../state/app_state.dart';
import '../services/message_notifier.dart';
import '../services/message_watch.dart';

import 'pages/boards_page.dart';
import 'pages/compose_page.dart';
import 'pages/home_page.dart';
import 'pages/notifications_page.dart';
import 'pages/pm_chat_page.dart';
import 'pages/profile_page.dart';
import 'pages/update_sheet.dart';
import 'pages/search_page.dart';
import 'widgets/app_bottom_nav.dart';
import 'widgets/glass_compose_button.dart';
import 'widgets/measure_height.dart';
import 'navigation/app_routes.dart';

/// 主框架：底部四栏 + 发帖入口。
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  int _index = 0;
  DateTime? _lastBackPressedAt;

  Timer? _autoCheckTimer;

  /// 点系统通知的回调（热启动）；冷启动那一次从启动 Intent 里取。
  StreamSubscription<String>? _notificationTaps;

  /// 上一次自动检查的时刻。冷启动必查；从后台回来则隔半小时才再查，
  /// 免得用户来回切应用就把 GitHub 的匿名额度撞干净。
  DateTime? _lastUpdateCheck;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 点通知回到 App 时 Flutter 已经活着，路由由原生主动递过来。
    MessageNotifier.bind();
    _notificationTaps = MessageNotifier.taps.listen(_openNotificationRoute);
    // 冷启动那一次走启动 Intent，等首帧之后再取，Navigator 才稳。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_consumeLaunchRoute());
      // main 里那次检测可能早于登录态恢复，这里补一次对齐。
      unawaited(MessageWatch.instance.sync());
    });
    // 等首屏稳下来再查，别和首页的帖子请求抢带宽，也别一进来就弹窗。
    _autoCheckTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) _autoCheckUpdate();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _autoCheckTimer?.cancel();
    _notificationTaps?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // 回到前台立刻对齐一次未读角标。
    unawaited(MessageWatch.instance.sync());
    final last = _lastUpdateCheck;
    // 启动时 Flutter 也会发一次 resumed，那次交给 initState 的定时器，
    // 这里只管「从后台切回来」，且半小时内不重复请求。
    if (last == null) return;
    if (DateTime.now().difference(last) >= const Duration(minutes: 30)) {
      _autoCheckUpdate();
    }
  }

  /// 冷启动：App 是被通知点开的，启动 Intent 里带着目标页面。
  Future<void> _consumeLaunchRoute() async {
    final raw = await MessageNotifier.consumeLaunchRoute();
    if (raw == null || !mounted) return;
    _openNotificationRoute(raw);
  }

  void _openNotificationRoute(String raw) {
    if (!mounted) return;
    final data = MessageWatch.decodeRoute(raw);
    if (data == null) return;
    switch (data['type']) {
      case 'pm':
        final uid = (data['uid'] as num?)?.toInt() ?? 0;
        if (uid <= 0) return;
        final name = (data['name'] as String?) ?? '';
        unawaited(
          Navigator.of(context)
              .push(appRoute(builder: (_) => PmChatPage(uid: uid, name: name)))
              .then((_) {
            if (mounted) unawaited(MessageWatch.instance.checkNow(force: true));
          }),
        );
      case 'notices':
        unawaited(
          Navigator.of(context)
              .push(appRoute(builder: (_) => const NotificationsPage()))
              .then((_) {
            if (mounted) unawaited(MessageWatch.instance.checkNow(force: true));
          }),
        );
    }
  }

  Future<void> _autoCheckUpdate() async {
    if (!mounted) return;
    _lastUpdateCheck = DateTime.now();
    // silent 只压掉「已是最新」的提示，有新版本照样弹更新面板。
    await checkForUpdates(context, silent: true);
  }

  late final List<Widget> _pages = [
    HomePage(onOpenSearch: () => setState(() => _index = 2)),
    const BoardsPage(),
    const SearchPage(),
    const ProfilePage(),
  ];

  Future<void> _openCompose() async {
    await Navigator.of(context)
        .push<bool>(noSwipeRoute(builder: (_) => const ComposePage()));
  }

  void _handleBack(bool didPop) {
    if (didPop) return;
    // 子页面由 Navigator 正常返回；只有根页面拦截系统返回手势。
    //
    // 以前这里只写了一句 `if (canPop) return;`——看着像「交给子页面处理」，
    // 实际上是把这颗返回键直接吞掉：事件已经派发到根 PopScope 了，
    // 再 return 不会有人替你转交。表现就是详情页里点开网址后，
    // 返回箭头/手势连按好几次才有反应，或者干脆退不动。
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    // 根 route 不是当前 route，说明顶上有子页面。这时这一颗返回键
    // 属于子页面，根这一层绝不能参与「双击退出」的判定——
    // 否则子页面刚 pop 掉、事件冒泡上来，就会在 2 秒窗口内命中
    // 双击逻辑，把整个 App 一起关掉（实测：视频页按一次返回直接回桌面）。
    final hasChildRoute = route?.isCurrent == false;
    if (navigator.canPop()) {
      // 用 maybePop 而不是 pop：根这一层不该替子页面做决定。
      // 内置浏览器页/播放器页自己也有 PopScope(canPop:false)，
      // 它们需要先退 WebView 历史，退到底才真正关页面。
      // 这里直接 pop 会绕过它们的 PopScope，一按就整页关掉。
      unawaited(navigator.maybePop());
      // 子页面参与了这一颗返回键，双击计时应从头算。
      _lastBackPressedAt = null;
      return;
    }
    if (hasChildRoute) {
      // 子页面把事件冒泡上来了，但它自己还没退完。不接管，也不计时。
      _lastBackPressedAt = null;
      return;
    }
    final now = DateTime.now();
    final last = _lastBackPressedAt;
    if (last != null && now.difference(last) <= const Duration(seconds: 2)) {
      unawaited(SystemNavigator.pop());
      return;
    }
    _lastBackPressedAt = now;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('再按一次返回键退出应用'),
          duration: Duration(seconds: 2),
        ),
      );
  }

  /// 底栏四项。未读角标只挂在「我的」上，消息入口在那一栏里。
  static final List<AppNavItem> _navItems = [
    const AppNavItem(
      icon: Icons.home_outlined,
      selectedIcon: Icons.home_rounded,
      label: '首页',
    ),
    const AppNavItem(
      icon: Icons.grid_view_outlined,
      selectedIcon: Icons.grid_view_rounded,
      label: '版块',
    ),
    const AppNavItem(
      icon: Icons.search_rounded,
      selectedIcon: Icons.search_rounded,
      label: '搜索',
    ),
    AppNavItem(
      icon: Icons.person_outline_rounded,
      selectedIcon: Icons.person_rounded,
      label: '我的',
      badge: MessageWatch.instance,
      badgeCount: () => MessageWatch.instance.unread,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // 固定 false，把系统返回事件无条件收进 onPopInvokedWithResult，
      // 由 _handleBack 在按下的那一刻现算该退子页面还是退根页面。
      //
      // 早先写的是 `canPop: Navigator.of(context).canPop()`——那是 build
      // 时的求值结果。push 子页面时 AppShell 不会 rebuild，这份快照永远
      // 停在 false，于是子页面上按返回全被这里吃掉，返回手势彻底失效。
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        _handleBack(didPop);
      },
      child: AnimatedBuilder(
        animation: AppState.instance,
        builder: (context, _) => Scaffold(
          extendBody: AppState.instance.floatingGlassNavActive,
          body: IndexedStack(index: _index, children: _pages),
          floatingActionButton: _index <= 1
              ? GlassComposeButton(onPressed: _openCompose)
              : null,
          bottomNavigationBar: _buildNav(),
        ),
      ),
    );
  }

  Widget _buildNav() {
    final state = AppState.instance;
    final nav = AppBottomNav(
      items: _navItems,
      currentIndex: _index,
      onSelected: (value) => setState(() => _index = value),
      floating: state.floatingGlassNavActive,
      glassOpacity: state.floatingGlassNavOpacity,
      glassBlur: state.floatingGlassNavBlur,
    );
    if (!state.floatingGlassNavActive) return nav;
    // 把悬浮底栏真实高度量出来给各页面用：列表末尾要补这么高，最后一张
    // 卡片才不会压进胶囊里。
    return MeasureHeight(onHeight: state.setFloatingNavHeight, child: nav);
  }
}
