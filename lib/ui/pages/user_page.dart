import 'package:flutter/material.dart';

import '../../core/app_config.dart';
import '../../core/block_list.dart';
import '../../core/http_session.dart';
import '../../core/url_opener.dart';
import '../../data/forum_repository.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../widgets/glass_app_bar.dart';
import '../widgets/glass_dialog.dart';
import '../widgets/glass_menu.dart';
import '../widgets/state_views.dart';
import '../widgets/thread_feed.dart';
import '../widgets/user_avatar.dart';
import 'login_page.dart';
import 'pm_chat_page.dart';
import '../navigation/app_routes.dart';

/// 他人主页：资料、关注、私信与 TA 的主题 / 回复。
class UserPage extends StatefulWidget {
  const UserPage({super.key, required this.uid, this.name = ''});

  final int uid;
  final String name;

  @override
  State<UserPage> createState() => _UserPageState();
}

class _UserPageState extends State<UserPage> {
  UserProfile? _profile;
  String _hash = '';
  bool _loading = true;
  bool _followBusy = false;
  bool _following = false;
  bool _blockBusy = false;
  bool _blocked = false;
  String? _error;

  ForumRepository get _repo => AppState.instance.repo;

  bool get _isSelf => AppState.instance.profile?.uid == widget.uid;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (widget.uid <= 0) {
      setState(() {
        _loading = false;
        _error = '无法识别用户';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final (profile, hash, following, blocked) = await _repo.fetchUserProfile(widget.uid);
      if (!mounted) return;
      final name = profile.username.isNotEmpty ? profile.username : widget.name;
      setState(() {
        _profile = profile;
        _hash = hash;
        _following = following;
        // 站点黑名单和本机屏蔽取并集：本地屏蔽过的人，进主页也该显示已屏蔽。
        _blocked = blocked || BlockList.instance.blocksUser(name, uid: widget.uid);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e is SiteException ? e.message : '加载失败，请稍后重试';
      });
    }
  }

  Future<void> _toggleFollow() async {
    if (_followBusy) return;
    if (!AppState.instance.isLoggedIn) {
      final ok = await Navigator.of(context).push<bool>(
        noSwipeRoute(builder: (_) => const LoginPage()),
      );
      if (ok != true || !mounted) return;
    }
    setState(() => _followBusy = true);
    try {
      final following = await _repo.followUser(uid: widget.uid, follow: !_following, hash: _hash);
      if (!mounted) return;
      setState(() => _following = following);
      _toast(following ? '已关注' : '已取消关注');
    } catch (e) {
      _toast(e is SiteException ? e.message : '操作失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _followBusy = false);
    }
  }

  /// 拉黑 / 解除拉黑。两个方向都先确认：拉黑会挡住对方私信和留言。
  Future<void> _toggleBlock() async {
    if (_blockBusy) return;
    final name = _profile?.username.isNotEmpty == true ? _profile!.username : widget.name;
    final block = !_blocked;
    final who = name.isEmpty ? '该用户' : name;
    final confirmed = await showGlassDialog<bool>(
      context: context,
      builder: (context) => GlassDialog(
        title: Text(block ? '屏蔽用户' : '解除屏蔽'),
        content: Text(
          block
              ? '屏蔽后「$who」的主题、回复和点评都不会再显示。\n'
                  '屏蔽只在本机生效，可以随时在这里解除。'
              : '解除后「$who」的内容会重新出现在列表和帖子里。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(block ? '取消' : '保持屏蔽'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(block ? '屏蔽' : '解除屏蔽'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _blockBusy = true);
    try {
      // 本地名单先落，界面立刻生效，不依赖站点接口。
      if (block) {
        await BlockList.instance.blockUser(name, uid: widget.uid);
      } else {
        await BlockList.instance.unblockUser(BlockedUser(name: name, uid: widget.uid));
      }
      if (!mounted) return;
      setState(() => _blocked = block);

      if (!AppState.instance.isLoggedIn) {
        _toast(block ? '已屏蔽「$who」' : '已解除屏蔽');
        return;
      }
      // 站点黑名单是附加项：能设就设，设不上不影响本机屏蔽。
      try {
        if (block) {
          await _repo.blockUser(username: name, hash: _hash);
        } else {
          await _repo.unblockUser(uid: widget.uid);
        }
        _toast(block ? '已屏蔽「$who」' : '已解除屏蔽');
      } catch (_) {
        _toast(block ? '已在本机屏蔽「$who」' : '已在本机解除屏蔽');
      }
    } catch (e) {
      _toast(e is SiteException ? e.message : '操作失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _blockBusy = false);
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openPm() async {
    final name = _profile?.username.isNotEmpty == true ? _profile!.username : widget.name;
    if (!AppState.instance.isLoggedIn) {
      await Navigator.of(context).push<bool>(
        noSwipeRoute(builder: (_) => const LoginPage()),
      );
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push(appRoute(
      builder: (_) => PmChatPage(uid: widget.uid, name: name),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = _profile?.username.isNotEmpty == true ? _profile!.username : widget.name;
    final topInset = glassTopInset(context);
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        // 资料卡和帖子从玻璃顶栏背后滚过。
        extendBodyBehindAppBar: true,
        appBar: GlassAppBar(
          title: Text(
            _isSelf ? '我的主页' : (name.isEmpty ? '用户主页' : name),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            IconButton(
              tooltip: '在浏览器打开',
              onPressed: () => UrlOpener.openExternal(
                context,
                AppConfig.uri('home.php', {'mod': 'space', 'uid': '${widget.uid}', 'do': 'profile', 'mobile': '2'}).toString(),
              ),
              icon: const Icon(Icons.open_in_browser_rounded),
            ),
          ],
        ),
        body: _loading
            ? SkeletonView(kind: SkeletonKind.card, topInset: glassTopInset(context))
            : _error != null
                ? ErrorView(message: _error!, onRetry: _load)
                : TabBarView(
                    children: [
                      _tabFeed(
                        scheme: scheme,
                        name: name,
                        topInset: topInset,
                        loader: (page) => _repo.fetchUserThreads(widget.uid, page: page),
                        emptyText: 'TA 还没有发布过主题',
                      ),
                      _tabFeed(
                        scheme: scheme,
                        name: name,
                        topInset: topInset,
                        loader: (page) => _repo.fetchUserReplies(widget.uid, page: page),
                        emptyText: 'TA 还没有回复过帖子',
                      ),
                    ],
                  ),
      ),
    );
  }

  /// 每个 Tab 都是一个独立的流：资料卡打头，TabBar 滚到顶部后钉住并磨砂。
  ///
  /// 早先 header 和 TabBar 在 Column 里固定不动，只有下面的列表能滚，
  /// TabBar 背后永远是那张静态资料卡，做成玻璃也透不出东西。
  Widget _tabFeed({
    required ColorScheme scheme,
    required String name,
    required double topInset,
    required Future<List<ThreadSummary>> Function(int page) loader,
    required String emptyText,
  }) {
    return ThreadFeed(
      loader: loader,
      emptyText: emptyText,
      header: _header(scheme, name),
      pinnedHeader: TabBar(
        labelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
        tabs: [
          Tab(text: _isSelf ? '我的主题' : 'TA的主题'),
          Tab(text: _isSelf ? '我的回复' : 'TA的回复'),
        ],
        indicatorColor: scheme.primary,
      ),
      pinnedHeaderHeight: 48,
      pinnedHeaderFrost: 18,
      padding: EdgeInsets.fromLTRB(14, topInset + 10, 14, 24),
      refreshOffset: topInset + 10,
    );
  }

  Widget _header(ColorScheme scheme, String name) {
    final profile = _profile;
    final stats = <(String, String)>[
      ('主题', profile?.posts ?? ''),
      ('回复', profile?.replies ?? ''),
      ('金币', profile?.credits ?? ''),
      ('粉丝', profile?.followers ?? ''),
    ];
    return Container(
      // 左右留白交给 ThreadFeed 的 padding，这里再缩进一次会缩成 28。
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 12),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              UserAvatar(url: profile?.avatar ?? '', name: name, size: 56),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name.isEmpty ? 'MT论坛用户' : name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (profile?.group.isNotEmpty == true) _tag(scheme, profile!.group, scheme.primary),
                        if (profile?.level.isNotEmpty == true) _tag(scheme, profile!.level, scheme.tertiary),
                        if (_blocked) _tag(scheme, '已屏蔽', scheme.error),
                        _tag(scheme, 'UID ${widget.uid}', scheme.outline),
                      ],
                    ),
                    if (profile?.regTime.isNotEmpty == true) ...[
                      const SizedBox(height: 4),
                      Text(
                        '注册于 ${profile!.regTime}',
                        style: TextStyle(fontSize: 10.5, color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              for (final stat in stats)
                Expanded(
                  child: Column(
                    children: [
                      Text(
                        stat.$2.isEmpty ? '—' : stat.$2,
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 2),
                      Text(stat.$1, style: TextStyle(fontSize: 10.5, color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
            ],
          ),
          if (!_isSelf) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _followBusy ? null : _toggleFollow,
                    icon: _followBusy
                        ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                        : Icon(_following ? Icons.check_rounded : Icons.person_add_alt_1_rounded, size: 17),
                    label: Text(_following ? '已关注' : '关注'),
                    style: FilledButton.styleFrom(minimumSize: const Size(0, 36)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _openPm,
                    icon: const Icon(Icons.mail_outline_rounded, size: 17),
                    label: const Text('发消息'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size(0, 36)),
                  ),
                ),
                const SizedBox(width: 4),
                // 拉黑是低频且不可逆感很强的操作，收进「更多」里，
                // 不跟关注 / 发消息抢同一排按钮。
                GlassMenuButton<String>(
                  items: [
                    GlassMenuItem(
                      value: 'block',
                      label: _blocked ? '解除屏蔽' : '屏蔽该用户',
                      icon: _blocked ? Icons.lock_open_rounded : Icons.block_rounded,
                      danger: !_blocked,
                    ),
                  ],
                  onSelected: (_) => _toggleBlock(),
                  tooltip: '更多操作',
                  hitSize: 36,
                  color: _blocked ? scheme.error : scheme.outline,
                  padding: EdgeInsets.zero,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _tag(ColorScheme scheme, String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(7)),
        child: Text(text, style: TextStyle(fontSize: 10, color: color, fontWeight: FontWeight.w700)),
      );
}
