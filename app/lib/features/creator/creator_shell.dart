import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/theme.dart';
import '../../core/ui_kit.dart';
import '../../models/clip.dart';
import '../../services/creator_service.dart';
import '../../state/auth_controller.dart';
import '../../widgets/premium_empty_state.dart';
import '../home/home_shell.dart' show AccountTab;
import 'creator_dashboard.dart' show requestPayoutFlow;

/// The app a creator signs in to.
///
/// A creator is here to upload clips and be paid for them. The customer's
/// tabs - a catalog to shop, an editor's drafts, a Subscribe button - had
/// nothing of theirs in them, and the studio was a row near Log out.
class CreatorShell extends StatefulWidget {
  const CreatorShell({super.key});
  @override
  State<CreatorShell> createState() => _CreatorShellState();
}

/// Which uploads the Uploads tab shows. The studio's status tiles open it on
/// the one that was tapped.
enum UploadFilter { all, live, review, changes, rejected }

extension on UploadFilter {
  String get label => switch (this) {
        UploadFilter.all => 'All',
        UploadFilter.live => 'Live',
        UploadFilter.review => 'In review',
        UploadFilter.changes => 'Needs changes',
        UploadFilter.rejected => 'Rejected',
      };

  bool matches(Clip c) => switch (this) {
        UploadFilter.all => true,
        UploadFilter.live => c.status == 'approved',
        UploadFilter.review => c.status == 'pending' || c.status == null,
        UploadFilter.changes => c.status == 'changes',
        UploadFilter.rejected => c.status == 'rejected',
      };
}

class _CreatorShellState extends State<CreatorShell> {
  int _index = 0; // 0 Studio · 1 Uploads · 2 Earnings · 3 Account
  UploadFilter _filter = UploadFilter.all;
  late Future<Map<String, dynamic>> _earnings;
  late Future<List<Clip>> _uploads;
  late Future<List<Map<String, dynamic>>> _payouts;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    final s = context.read<CreatorService>();
    _earnings = s.earnings();
    _uploads = s.myUploads();
    _payouts = s.payouts();
  }

  Future<void> _refresh() async {
    setState(_load);
    try {
      await Future.wait<Object>([_earnings, _uploads, _payouts]);
    } catch (_) {/* each section shows its own failure */}
  }

  Future<void> _upload() async {
    HapticFeedback.selectionClick();
    await context.push('/creator/upload');
    // whatever was submitted shows up in review straight away
    if (mounted) setState(_load);
  }

  Future<void> _withdraw(double available) async {
    if (await requestPayoutFlow(context, available) && mounted) setState(_load);
  }

  void _go(int i) {
    HapticFeedback.selectionClick();
    setState(() => _index = i);
  }

  void _openUploads(UploadFilter f) => setState(() {
        _filter = f;
        _index = 1;
      });

  @override
  Widget build(BuildContext context) {
    final tabs = [
      _StudioTab(
        earnings: _earnings,
        uploads: _uploads,
        onRefresh: _refresh,
        onUpload: _upload,
        onWithdraw: _withdraw,
        onOpenUploads: _openUploads,
      ),
      _UploadsTab(
        uploads: _uploads,
        filter: _filter,
        onFilter: (f) => setState(() => _filter = f),
        onRefresh: _refresh,
        onUpload: _upload,
      ),
      _EarningsTab(earnings: _earnings, payouts: _payouts, onRefresh: _refresh, onWithdraw: _withdraw),
      const AccountTab(creator: true),
    ];
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(bottom: false, child: IndexedStack(index: _index, children: tabs)),
      bottomNavigationBar: _CreatorTabBar(index: _index, onSelect: _go, onUpload: _upload),
    );
  }
}

// ── tab bar ───────────────────────────────────────────────────────────────────

/// Four tabs around one button: uploading is the thing a creator does, so it
/// sits in the middle of the bar rather than behind a screen.
class _CreatorTabBar extends StatelessWidget {
  const _CreatorTabBar({required this.index, required this.onSelect, required this.onUpload});
  final int index;
  final ValueChanged<int> onSelect;
  final VoidCallback onUpload;

  static const _items = [
    (Icons.home_outlined, Icons.home_rounded, 'Studio'),
    (Icons.video_library_outlined, Icons.video_library_rounded, 'Uploads'),
    (Icons.account_balance_wallet_outlined, Icons.account_balance_wallet_rounded, 'Earnings'),
    (Icons.person_outline_rounded, Icons.person_rounded, 'You'),
  ];

  Widget _tab(int i) => DockTab(
        icon: _items[i].$1,
        activeIcon: _items[i].$2,
        label: _items[i].$3,
        selected: index == i,
        onTap: () => onSelect(i),
      );

  @override
  Widget build(BuildContext context) {
    return Dock(children: [
            _tab(0),
            _tab(1),
            // uploading is what a creator does, so it is the button in the middle
            Expanded(
              // heightFactor 1: a bare Center grows to the full height it is
              // offered, and in a bottom bar that is the whole screen
              child: Center(
                heightFactor: 1,
                child: Semantics(
                  button: true,
                  label: 'Upload a clip',
                  child: Material(
                    color: AppColors.ink,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: onUpload,
                      child: const SizedBox(width: 52, height: 52, child: Icon(Icons.add_rounded, size: 28, color: AppColors.bg)),
                    ),
                  ),
                ),
              ),
            ),
            _tab(2),
            _tab(3),
          ]);
  }
}

// ── Studio ───────────────────────────────────────────────────────────────────

class _StudioTab extends StatelessWidget {
  const _StudioTab({
    required this.earnings,
    required this.uploads,
    required this.onRefresh,
    required this.onUpload,
    required this.onWithdraw,
    required this.onOpenUploads,
  });
  final Future<Map<String, dynamic>> earnings;
  final Future<List<Clip>> uploads;
  final Future<void> Function() onRefresh;
  final VoidCallback onUpload;
  final ValueChanged<double> onWithdraw;
  final ValueChanged<UploadFilter> onOpenUploads;

  @override
  Widget build(BuildContext context) {
    final name = (context.watch<AuthController>().user?.name ?? '').trim();
    final first = name.isEmpty ? '' : name.split(RegExp(r'\s+')).first;
    return RefreshIndicator(
      color: AppColors.ink,
      onRefresh: onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 6, 20, 32),
        children: [
          Row(children: [
            Expanded(child: Text(first.isEmpty ? 'Your studio' : 'Hi, $first', style: T.screenTitle)),
            CircleIconBtn(Icons.notifications_none_rounded, iconSize: 20, onTap: () => context.push('/notifications')),
          ]),
          const SizedBox(height: 18),
          _BalanceCard(earnings: earnings, onWithdraw: onWithdraw, onRetry: onRefresh),
          const SizedBox(height: 12),
          _UploadCta(onTap: onUpload),
          FutureBuilder<List<Clip>>(
            future: uploads,
            builder: (context, snap) {
              if (snap.connectionState == ConnectionState.waiting) {
                return const Padding(padding: EdgeInsets.all(36), child: Center(child: CircularProgressIndicator(color: AppColors.ink)));
              }
              if (snap.hasError) {
                return Padding(padding: const EdgeInsets.only(top: 20), child: _RetryPanel("Couldn't load your clips.", onRetry: onRefresh));
              }
              final clips = snap.data ?? const <Clip>[];
              int count(UploadFilter f) => clips.where(f.matches).length;
              final recent = clips.take(3).toList();
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const FieldLabel('Your clips'),
                Row(children: [
                  Expanded(child: _StatusTile(UploadFilter.live, count(UploadFilter.live), AppColors.okIcon, onOpenUploads)),
                  const SizedBox(width: 10),
                  Expanded(child: _StatusTile(UploadFilter.review, count(UploadFilter.review), AppColors.warnIcon, onOpenUploads)),
                ]),
                const SizedBox(height: 10),
                Row(children: [
                  Expanded(child: _StatusTile(UploadFilter.changes, count(UploadFilter.changes), AppColors.brandLight, onOpenUploads)),
                  const SizedBox(width: 10),
                  Expanded(child: _StatusTile(UploadFilter.rejected, count(UploadFilter.rejected), AppColors.errText, onOpenUploads)),
                ]),
                Padding(
                  padding: const EdgeInsets.only(top: 22, bottom: 10),
                  child: Row(children: [
                    const Expanded(child: Text('Recent uploads', style: T.section)),
                    if (clips.isNotEmpty)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onOpenUploads(UploadFilter.all),
                        child: const Padding(
                          padding: EdgeInsets.symmetric(vertical: 4),
                          child: Text('See all', style: TextStyle(fontFamily: kSans, fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.brandLight)),
                        ),
                      ),
                  ]),
                ),
                if (recent.isEmpty)
                  const InfoPanel('Nothing uploaded yet. Your first clip shows up here while it is in review.', icon: Icons.movie_creation_outlined)
                else
                  for (final c in recent) Padding(padding: const EdgeInsets.only(bottom: 10), child: _ClipRow(c)),
              ]);
            },
          ),
        ],
      ),
    );
  }
}

/// Balance and the three numbers behind it, with the one thing to do about it.
class _BalanceCard extends StatelessWidget {
  const _BalanceCard({required this.earnings, required this.onWithdraw, required this.onRetry});
  final Future<Map<String, dynamic>> earnings;
  final ValueChanged<double> onWithdraw;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Map<String, dynamic>>(
      future: earnings,
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return Container(
            height: 196,
            decoration: _card,
            child: const Center(child: CircularProgressIndicator(color: AppColors.ink)),
          );
        }
        if (snap.hasError) return _RetryPanel("Couldn't load your balance.", onRetry: onRetry);
        final e = snap.data ?? const {};
        final available = (e['available'] as num?)?.toDouble() ?? 0;
        Widget stat(String label, String value, {bool first = false}) => Expanded(
              child: Container(
                padding: EdgeInsets.only(left: first ? 0 : 12),
                decoration: first ? null : const BoxDecoration(border: Border(left: BorderSide(color: AppColors.line))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(value, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontFamily: kSans, fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.ink)),
                  const SizedBox(height: 2),
                  Text(label, style: const TextStyle(fontFamily: kSans, fontSize: 13, color: AppColors.inkMuted)),
                ]),
              ),
            );
        return Container(
          padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
          decoration: _card,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Ready to withdraw', style: TextStyle(fontFamily: kSans, fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.inkMuted)),
                  const SizedBox(height: 4),
                  FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(_usd(available), style: T.bigNumber)),
                ]),
              ),
              const SizedBox(width: 12),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.ink,
                  foregroundColor: AppColors.bg,
                  disabledBackgroundColor: AppColors.bgAlt,
                  disabledForegroundColor: AppColors.inkFaint,
                  minimumSize: const Size(0, 46),
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(R.inner)),
                  textStyle: const TextStyle(fontFamily: kSans, fontSize: 15, fontWeight: FontWeight.w700),
                ),
                onPressed: available > 0 ? () => onWithdraw(available) : null,
                child: const Text('Withdraw'),
              ),
            ]),
            const SizedBox(height: 14),
            const Divider(height: 1),
            const SizedBox(height: 12),
            Row(children: [
              stat('earned', _usd(e['earned']), first: true),
              stat('downloads', '${e['downloads'] ?? 0}'),
              stat('in payout', _usd(e['pending'])),
            ]),
          ]),
        );
      },
    );
  }

  // a card like the others: the money is the headline, not the decoration
  static final _card = BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(R.large));
}

class _UploadCta extends StatelessWidget {
  const _UploadCta({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.brand,
      borderRadius: BorderRadius.circular(R.large),
      child: InkWell(
        borderRadius: BorderRadius.circular(R.large),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 16, 14),
          child: Row(children: [
            Container(
              width: 40,
              height: 40,
              decoration: const BoxDecoration(color: AppColors.bg, shape: BoxShape.circle),
              child: const Icon(Icons.add_rounded, size: 24, color: AppColors.ink),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text('Upload a clip', style: TextStyle(fontFamily: kSans, fontSize: 17, fontWeight: FontWeight.w800, color: AppColors.onBrand)),
                SizedBox(height: 2),
                Text('Video, title, logo and subtitles', style: TextStyle(fontFamily: kSans, fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.onBrand)),
              ]),
            ),
            const Icon(Icons.chevron_right_rounded, color: AppColors.onBrand),
          ]),
        ),
      ),
    );
  }
}

class _StatusTile extends StatelessWidget {
  const _StatusTile(this.filter, this.count, this.dot, this.onTap);
  final UploadFilter filter;
  final int count;
  final Color dot;
  final ValueChanged<UploadFilter> onTap;

  @override
  Widget build(BuildContext context) {
    return DesignCard(
      padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
      radius: R.media,
      onTap: () => onTap(filter),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('$count', style: const TextStyle(fontFamily: kMono, fontSize: 22, height: 1.0, fontWeight: FontWeight.w600, color: AppColors.ink)),
            const SizedBox(height: 8),
            Row(children: [
              Container(width: 7, height: 7, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
              const SizedBox(width: 6),
              Flexible(child: Text(filter.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: T.bodySmall)),
            ]),
          ]),
        ),
        const Icon(Icons.chevron_right_rounded, size: 18, color: AppColors.chevron),
      ]),
    );
  }
}

// ── Uploads ──────────────────────────────────────────────────────────────────

class _UploadsTab extends StatelessWidget {
  const _UploadsTab({required this.uploads, required this.filter, required this.onFilter, required this.onRefresh, required this.onUpload});
  final Future<List<Clip>> uploads;
  final UploadFilter filter;
  final ValueChanged<UploadFilter> onFilter;
  final Future<void> Function() onRefresh;
  final VoidCallback onUpload;

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      color: AppColors.ink,
      onRefresh: onRefresh,
      child: FutureBuilder<List<Clip>>(
        future: uploads,
        builder: (context, snap) {
          final clips = snap.data ?? const <Clip>[];
          final shown = clips.where(filter.matches).toList();
          return ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 32),
            children: [
              Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Uploads', style: T.screenTitle),
                    const SizedBox(height: 8),
                    Text(snap.hasData ? '${clips.length} clip${clips.length == 1 ? '' : 's'}' : ' ', style: T.caption),
                  ]),
                ),
                CircleIconBtn(Icons.add_rounded, iconSize: 22, onTap: onUpload),
              ]),
              const SizedBox(height: 16),
              if (snap.connectionState == ConnectionState.waiting)
                const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator(color: AppColors.ink)))
              else if (snap.hasError)
                _RetryPanel("Couldn't load your clips.", onRetry: onRefresh)
              else ...[
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: [
                    for (final f in UploadFilter.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: PillChip('${f.label}  ${clips.where(f.matches).length}', selected: f == filter, onTap: () => onFilter(f)),
                      ),
                  ]),
                ),
                const SizedBox(height: 16),
                if (clips.isEmpty)
                  PremiumEmptyState(
                    icon: Icons.cloud_upload_outlined,
                    title: 'No uploads yet',
                    subtitle: 'Upload your first clip. Approved clips earn on every download.',
                    cta: 'Upload a clip',
                    onCta: onUpload,
                  )
                else if (shown.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 24),
                    child: Text('No clips ${filter == UploadFilter.review ? 'in review' : filter.label.toLowerCase()} right now.',
                        textAlign: TextAlign.center, style: T.bodySmall),
                  )
                else
                  for (final c in shown) Padding(padding: const EdgeInsets.only(bottom: 10), child: _ClipRow(c)),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// One upload: poster, what it is, how it is doing, and what the reviewer said.
class _ClipRow extends StatelessWidget {
  const _ClipRow(this.c);
  final Clip c;

  @override
  Widget build(BuildContext context) {
    final live = c.status == 'approved';
    final meta = <String>[
      c.category ?? c.genre ?? 'Uncategorised',
      if ((c.durationSec ?? 0) > 0) c.durationLabel,
      if (live) '${c.downloads} download${c.downloads == 1 ? '' : 's'}',
    ].join(', ');
    final note = live ? null : c.reviewNote;
    return DesignCard(
      padding: const EdgeInsets.all(10),
      radius: R.media,
      // a live clip opens as customers see it; the others have nowhere to go yet
      onTap: live ? () => context.push('/clip/${c.slug}') : null,
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(R.tile),
          child: SizedBox(
            width: 50,
            height: 66,
            child: c.thumb != null
                ? Image.network(c.thumb!, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const _ThumbPlaceholder())
                : const _ThumbPlaceholder(),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(c.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: T.cardTitle),
              const SizedBox(height: 8),
              _Progress(c.status),
              const SizedBox(height: 7),
              Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis, style: T.bodySmall),
              if (note != null && note.trim().isNotEmpty) ...[
                const SizedBox(height: 6),
                Text('“${note.trim()}”', maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontFamily: kSans, fontSize: 12, height: 1.35, fontStyle: FontStyle.italic,
                        color: c.status == 'rejected' ? AppColors.errText : AppColors.warnText)),
              ],
            ]),
          ),
        ),
        const SizedBox(width: 8),
        Padding(padding: const EdgeInsets.only(top: 3), child: _statusPill(c.status)),
      ]),
    );
  }

  static StatusPill _statusPill(String? s) => switch (s) {
        'approved' => StatusPill.ok('Live'),
        'pending' || null => StatusPill.warn('In review'),
        'changes' => StatusPill.warn('Changes'),
        'rejected' => StatusPill.err('Rejected'),
        _ => StatusPill.neutral(s),
      };
}

/// Uploaded, checked, live - where a clip is on its way to customers, as
/// three steps rather than a word to decode.
class _Progress extends StatelessWidget {
  const _Progress(this.status);
  final String? status;

  @override
  Widget build(BuildContext context) {
    final (done, last) = switch (status) {
      'approved' => (3, AppColors.okIcon),
      'changes' => (3, AppColors.warnIcon),
      'rejected' => (3, AppColors.errText),
      _ => (1, AppColors.okIcon), // uploaded, being checked
    };
    Color seg(int i) => i < done ? (i == 2 ? last : AppColors.okIcon) : AppColors.bgAlt;
    return Row(children: [
      for (var i = 0; i < 3; i++) ...[
        if (i > 0) const SizedBox(width: 4),
        Expanded(child: Container(height: 4, decoration: BoxDecoration(color: seg(i), borderRadius: BorderRadius.circular(2)))),
      ],
    ]);
  }
}

class _ThumbPlaceholder extends StatelessWidget {
  const _ThumbPlaceholder();
  @override
  Widget build(BuildContext context) => const ColoredBox(
        color: AppColors.mediaPlaceholder,
        child: Center(child: Icon(Icons.movie_outlined, size: 20, color: AppColors.brandLight)),
      );
}

// ── Earnings ─────────────────────────────────────────────────────────────────

class _EarningsTab extends StatelessWidget {
  const _EarningsTab({required this.earnings, required this.payouts, required this.onRefresh, required this.onWithdraw});
  final Future<Map<String, dynamic>> earnings;
  final Future<List<Map<String, dynamic>>> payouts;
  final Future<void> Function() onRefresh;
  final ValueChanged<double> onWithdraw;

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      color: AppColors.ink,
      onRefresh: onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 6, 20, 32),
        children: [
          const Text('Earnings', style: T.screenTitle),
          const SizedBox(height: 18),
          _BalanceCard(earnings: earnings, onWithdraw: onWithdraw, onRetry: onRefresh),
          const SizedBox(height: 12),
          FutureBuilder<Map<String, dynamic>>(
            future: earnings,
            builder: (context, snap) {
              final e = snap.data;
              if (e == null) return const SizedBox.shrink();
              Widget tile(String label, String value) => Expanded(
                    child: DesignCard(
                      padding: const EdgeInsets.all(14),
                      radius: R.media,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(value, style: const TextStyle(fontFamily: kMono, fontSize: 17, height: 1.0, fontWeight: FontWeight.w600, color: AppColors.ink)),
                        const SizedBox(height: 8),
                        Text(label, style: T.bodySmall),
                      ]),
                    ),
                  );
              final rate = (e['rate'] as num?)?.toDouble();
              return Row(children: [
                tile('Per download', rate == null ? '—' : '\$${rate.toStringAsFixed(rate < 0.1 ? 3 : 2)}'),
                const SizedBox(width: 10),
                tile('Paid out so far', _usd(e['paid'])),
              ]);
            },
          ),
          const FieldLabel('Payout history', topGap: 24),
          FutureBuilder<List<Map<String, dynamic>>>(
            future: payouts,
            builder: (context, snap) {
              if (snap.connectionState == ConnectionState.waiting) {
                return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator(color: AppColors.ink)));
              }
              if (snap.hasError) return _RetryPanel("Couldn't load your payouts.", onRetry: onRefresh);
              final list = snap.data ?? const [];
              if (list.isEmpty) {
                return const InfoPanel('No payouts yet. Every withdrawal you request shows up here with its status.',
                    icon: Icons.receipt_long_outlined);
              }
              return ListCard(children: [
                for (final p in list)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(_usd(p['amount']), style: const TextStyle(fontFamily: kMono, fontSize: 15, fontWeight: FontWeight.w600, color: AppColors.ink)),
                          const SizedBox(height: 6),
                          Text(_date(p['paid_at'] ?? p['created_at']), style: T.caption),
                        ]),
                      ),
                      switch (p['status']) {
                        'paid' => StatusPill.ok('Paid'),
                        'rejected' => StatusPill.err('Declined'),
                        _ => StatusPill.warn('Requested'),
                      },
                    ]),
                  ),
              ]);
            },
          ),
          const SizedBox(height: 16),
          const Text('Payouts are sent in USDT to your saved address, usually within 3 business days.', style: T.bodySmall),
        ],
      ),
    );
  }
}

// ── shared ───────────────────────────────────────────────────────────────────

class _RetryPanel extends StatelessWidget {
  const _RetryPanel(this.message, {required this.onRetry});
  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) => DesignCard(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        child: Row(children: [
          Expanded(child: Text(message, style: T.rowLabel)),
          TextButton(onPressed: onRetry, child: const Text('Retry')),
        ]),
      );
}

String _usd(Object? v) => '\$${((v as num?) ?? 0).toStringAsFixed(2)}';

String _date(Object? iso) {
  final d = iso is String ? DateTime.tryParse(iso)?.toLocal() : null;
  if (d == null) return '';
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${d.day} ${m[d.month - 1]} ${d.year}';
}
