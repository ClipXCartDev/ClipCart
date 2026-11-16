import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/theme.dart';
import '../../services/update_service.dart';
import '../../widgets/fun_fx.dart';
import '../../core/ui_kit.dart';
import '../../services/billing_service.dart';
import '../../state/auth_controller.dart';
import '../auth/change_password_sheet.dart';
import '../creator/creator_shell.dart';
import '../library/library_screen.dart';
import '../projects/projects_screen.dart';
import '../search/search_screen.dart';
import 'discover_screen.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

/// Lets child tabs request a tab switch (e.g. Home's search icon → Explore).
final ValueNotifier<int> homeTab = ValueNotifier<int>(0);

/// Set by Home's "See all" to pre-filter the Explore tab to a category.
final ValueNotifier<String?> exploreCategory = ValueNotifier<String?>(null);

/// Legacy — the dock no longer minimizes; kept so callers still compile.
final ValueNotifier<bool> navMinimized = ValueNotifier<bool>(false);

class _HomeShellState extends State<HomeShell> {
  int _index = 0;

  @override
  void initState() {
    super.initState();
    homeTab.addListener(_onTabRequest);
  }

  void _onTabRequest() {
    if (mounted && homeTab.value != _index) setState(() => _index = homeTab.value);
  }

  @override
  void dispose() {
    homeTab.removeListener(_onTabRequest);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A creator gets an app of their own: their clips, their earnings, the
    // upload button. These tabs are the catalog a customer shops in, and an
    // admin keeps them, reaching the studio from the header instead.
    if (context.watch<AuthController>().user?.role == 'editor') return const CreatorShell();
    // Five tabs: Home, Explore, Editor, My Clips, Account.
    const tabs = [
      DiscoverScreen(),           // 0 Home: rails of clips
      _ExploreTab(),              // 1 Explore: search grid
      ProjectsScreen(),           // 2 Editor: unfinished drafts
      LibraryScreen(tabIndex: 3), // 3 My Clips: created and liked
      AccountTab(),               // 4 Account
    ];
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        bottom: false,
        child: IndexedStack(
          index: _index.clamp(0, tabs.length - 1),
          // a tab out of sight stops its tickers (Home's meme ticker, the shine)
          children: [for (var i = 0; i < tabs.length; i++) TickerMode(enabled: i == _index, child: tabs[i])],
        ),
      ),
      bottomNavigationBar: _TabBar(
        index: _index,
        onSelect: (i) {
          HapticFeedback.selectionClick();
          homeTab.value = i;
          setState(() => _index = i);
        },
      ),
    );
  }
}

class _ExploreTab extends StatelessWidget {
  const _ExploreTab();
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String?>(
        valueListenable: exploreCategory,
        builder: (_, cat, __) => SearchScreen(key: ValueKey(cat), initialCategory: cat),
      );
}

const _tabItems = [
  (Icons.home_outlined, Icons.home_rounded, 'Home'),
  (Icons.grid_view_outlined, Icons.grid_view_rounded, 'Explore'),
  (Icons.auto_fix_high_outlined, Icons.auto_fix_high_rounded, 'Editor'),
  (Icons.folder_outlined, Icons.folder_rounded, 'My Clips'),
  (Icons.person_outline_rounded, Icons.person_rounded, 'Account'),
];

/// The raised dock; the chosen tab is lifted into a white pill.
class _TabBar extends StatelessWidget {
  const _TabBar({required this.index, required this.onSelect});
  final int index;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) => Dock(children: [
        for (var i = 0; i < _tabItems.length; i++)
          DockTab(
            icon: _tabItems[i].$1,
            activeIcon: _tabItems[i].$2,
            label: _tabItems[i].$3,
            selected: index == i,
            onTap: () => onSelect(i),
          ),
      ]);
}

class AccountTab extends StatefulWidget {
  const AccountTab({super.key, this.creator = false});

  /// In the creator's app: no plan card (a creator is paid, not charged) and
  /// no studio link (the whole app is the studio).
  final bool creator;
  @override
  State<AccountTab> createState() => _AccountTabState();
}

class _AccountTabState extends State<AccountTab> {
  late Future<Map<String, dynamic>?> _sub;
  int? _deviceCount;

  @override
  void initState() {
    super.initState();
    _sub = context.read<BillingService>().subscription().catchError((_) => null);
    _loadDevices();
  }

  Future<void> _loadDevices() async {
    try {
      final list = await context.read<AuthController>().auth.devices();
      if (mounted) setState(() => _deviceCount = list.length);
    } catch (_) {/* leave as unknown */}
  }

  /// Re-fetch plan + device count (e.g. after returning from checkout or the
  /// devices screen) so the Account card never shows stale state.
  void _refresh() {
    if (!mounted) return;
    setState(() => _sub = context.read<BillingService>().subscription().catchError((_) => null));
    _loadDevices();
  }

  @override
  Widget build(BuildContext context) {
    final user = context.watch<AuthController>().user;
    final initial = (user?.name.isNotEmpty == true) ? user!.name[0].toUpperCase() : '?';
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
      children: [
        const Text('Account', style: T.screenTitle),
        const SizedBox(height: 10),
        // profile card
        DesignCard(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            Container(
              width: 44, height: 44, alignment: Alignment.center,
              decoration: const BoxDecoration(color: AppColors.brand, shape: BoxShape.circle),
              child: Text(initial, style: const TextStyle(fontFamily: kSans, fontSize: 18, fontWeight: FontWeight.w700, color: AppColors.onBrand)),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(user?.name ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontFamily: kSans, fontSize: 15.5, fontWeight: FontWeight.w600, color: AppColors.ink)),
                const SizedBox(height: 3),
                Text(user?.email ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: T.bodySmall),
              ]),
            ),
            if (widget.creator) const StatusPill('Creator', AppColors.brand, AppColors.onBrand),
          ]),
        ),
        // The studio is what a creator is here for, so it comes first rather
        // than between Plans and Log out.
        if (!widget.creator && user?.isEditor == true) ...[
          const SizedBox(height: 11),
          DesignCard(
            padding: const EdgeInsets.all(14),
            onTap: () => context.push('/creator'),
            child: const Row(children: [
              CircleAvatar(radius: 22, backgroundColor: AppColors.brandTint, child: Icon(Icons.video_call_rounded, color: AppColors.ink)),
              SizedBox(width: 13),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text('Creator studio', style: TextStyle(fontFamily: kSans, fontSize: 15.5, fontWeight: FontWeight.w600, color: AppColors.ink)),
                  SizedBox(height: 4),
                  Text('Upload clips, track downloads and earnings', style: T.bodySmall),
                ]),
              ),
              Icon(Icons.chevron_right_rounded, color: AppColors.mut),
            ]),
          ),
        ],
        if (!widget.creator) const SizedBox(height: 11),
        // dark plan card (§24)
        if (!widget.creator) FutureBuilder<Map<String, dynamic>?>(
          future: _sub,
          builder: (context, snap) {
            final sub = snap.data;
            final active = (sub?['status']?.toString())?.toLowerCase() == 'active';
            final planName = active ? (sub?['plan_name'] ?? sub?['plan'] ?? 'Pro').toString() : 'No plan';
            final until = (sub?['expires_at'] ?? sub?['active_until'] ?? sub?['current_period_end'])?.toString();
            // backend sends edit_credits (null = unlimited plan)
            final credits = active
                ? (sub != null && sub.containsKey('edit_credits') && sub['edit_credits'] == null ? 'Unlimited' : (sub?['edit_credits'] ?? sub?['credits_left'])?.toString())
                : null;
            return _PlanCard(planName: planName, active: active, until: until, credits: credits, isEditor: user?.isEditor == true);
          },
        ),
        const FieldLabel('Devices'),
        ListCard(children: [
          ListRowTile(icon: Icons.phone_android_rounded, label: 'This device', value: 'Active now', onTap: () async { await context.push('/devices'); _refresh(); }),
          ListRowTile(icon: Icons.devices_other_rounded, label: 'Manage devices', value: _deviceCount == null
                  ? '—'
                  // an account the server lets past the limit would read "3 of 2"
                  : _deviceCount! > 2
                      ? '$_deviceCount devices'
                      : '$_deviceCount of 2', onTap: () async { await context.push('/devices'); _refresh(); }),
        ]),
        const FieldLabel('Settings'),
        ListCard(children: [
          ListRowTile(label: 'Help & support', onTap: () => context.push('/support')),
          ListRowTile(label: 'Notifications', onTap: () => context.push('/notifications')),
          // Change password moved here from Help & support (client §7).
          ListRowTile(label: 'Change password', onTap: () => showAppSheet(context, (_) => const ChangePasswordSheet())),
          if (!widget.creator) ListRowTile(label: 'Plans & subscription', onTap: () async { await context.push('/plans'); _refresh(); }),
          ListRowTile(label: 'Log out', danger: true, chevron: false, onTap: () => context.read<AuthController>().logout()),
        ]),
        const SizedBox(height: 20),
        Center(
          child: Consumer<UpdateService>(
            // The build it actually is, not a number somebody has to remember
            // to edit in two places.
            builder: (context, u, _) => Text(
              u.installedVersion.isEmpty
                  ? 'ClipCart for Android and iOS'
                  : 'ClipCart ${u.installedVersion} (${u.installedBuild})',
              style: const TextStyle(fontFamily: kMono, fontSize: 11, color: AppColors.inkGhost),
            ),
          ),
        ),
      ],
    );
  }
}

/// Dark plan contrast card (§24) — `ink` fill, light copy, brand pill.
class _PlanCard extends StatelessWidget {
  const _PlanCard({required this.planName, required this.active, required this.until, required this.credits, required this.isEditor});
  final String planName;
  final bool active;
  final String? until, credits;
  final bool isEditor;

  @override
  Widget build(BuildContext context) {
    String fmtDate(String? s) {
      if (s == null) return '—';
      final d = DateTime.tryParse(s);
      if (d == null) return s.length > 10 ? s.substring(0, 10) : s;
      const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
      // the year matters: this is an expiry, and "22 Oct" on 22 Oct reads
      // as expiring today when the plan actually runs to next year
      return '${d.day} ${m[d.month - 1]} ${d.year}';
    }

    Widget stat(String label, String value) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(label, style: const TextStyle(fontFamily: kSans, fontSize: 11.5, color: AppColors.inkFaint)),
          const SizedBox(height: 8),
          Text(value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontFamily: kSans, fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.ink)),
        ]);

    final card = Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(active ? R.large - 2 : R.large),
        border: active ? null : Border.all(color: AppColors.line),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              const Text('Your plan', style: TextStyle(fontFamily: kSans, fontSize: 12, color: AppColors.inkMuted)),
              const SizedBox(height: 4),
              Text(planName, style: const TextStyle(fontFamily: kSans, fontSize: 21, fontWeight: FontWeight.w600, letterSpacing: -0.5, color: AppColors.ink)),
            ]),
          ),
          active ? const ProBadge(size: ProSize.medium, label: 'ACTIVE') : StatusPill.err('Inactive'),
        ]),
        const SizedBox(height: 12),
        // The stats share whatever the button leaves. Laid out loose, a longer
        // date (the year) simply ran underneath the button.
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Flexible(child: stat('Edit credits', active ? (credits ?? '—') : '0 / 0')),
              const SizedBox(width: 14),
              stat('Active until', active ? fmtDate(until) : '—'),
            ]),
          ),
          const SizedBox(width: 10),
          EditorPill(active ? 'Manage' : 'Subscribe', onTap: () => context.push('/plans')),
        ]),
        if (_paceHint(active, credits, until) != null) ...[
          const SizedBox(height: 10),
          Text(_paceHint(active, credits, until)!, style: const TextStyle(fontFamily: kSans, fontSize: 12, color: AppColors.inkMuted)),
        ],
      ]),
    );
    if (!active) return card;
    // a member's card is edged in the same platinum as their badge
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(R.large),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFEEF2F8), Color(0xFF9AA6BE), Color(0xFFDDE3ED)],
        ),
        boxShadow: const [BoxShadow(color: Color(0x3398A6C0), blurRadius: 18, offset: Offset(0, 6))],
      ),
      child: card,
    );
  }

  /// A plan's two raw numbers (credits left, days left) only matter together —
  /// on a metered plan, "N credits" alone doesn't say whether that's generous
  /// or about to run out for someone posting on a daily cadence. Unlimited
  /// plans and inactive/unparseable states show nothing (there's no pace to give).
  String? _paceHint(bool active, String? credits, String? until) {
    if (!active || credits == null || credits == 'Unlimited') return null;
    final n = int.tryParse(credits);
    final end = until != null ? DateTime.tryParse(until) : null;
    if (n == null || end == null) return null;
    final daysLeft = end.difference(DateTime.now()).inHours / 24;
    if (daysLeft <= 0) return n > 0 ? 'Plan ends today' : 'No credits left — plan ends today';
    if (n <= 0) return 'No credits left. Renews in ${daysLeft.round()} days';
    final perDay = n / daysLeft;
    return perDay >= 1
        ? '≈${perDay.round()}/day left to stay on pace'
        : 'About ${daysLeft.round()} day${daysLeft.round() == 1 ? '' : 's'} of edits left at this pace';
  }
}
