import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:gym_system/core/constants/app_settings.dart';
import 'package:gym_system/core/theme/colors.dart';
import 'package:gym_system/features/dashboard/models/attendance_model.dart';
import 'package:gym_system/features/members/models/member_model.dart';
import 'package:gym_system/features/members/providers/members_provider.dart';
import 'package:gym_system/core/services/api_service.dart';
import 'collect_payment_dialog.dart';

class LiveFeedWidget extends StatefulWidget {
  final DateTime? selectedDate;
  final VoidCallback? onPreviousDate;
  final VoidCallback? onNextDate;
  final VoidCallback? onPickDate;
  final VoidCallback? onResetToday;

  const LiveFeedWidget({
    super.key,
    this.selectedDate,
    this.onPreviousDate,
    this.onNextDate,
    this.onPickDate,
    this.onResetToday,
  });

  @override
  State<LiveFeedWidget> createState() => _LiveFeedWidgetState();
}

class _LiveFeedWidgetState extends State<LiveFeedWidget> {
  List<AttendanceModel> _feed = [];
  Timer? _poller;
  bool _connected = false;

  static const Color _visitorColor = Color(0xFF00E5FF);

  DateTime get _effectiveDate => widget.selectedDate ?? DateTime.now();

  bool get _isViewingToday {
    final now = DateTime.now();
    final d = _effectiveDate;
    return d.year == now.year && d.month == now.month && d.day == now.day;
  }

  String _formatDateKey(DateTime d) {
    final yr = d.year.toString().padLeft(4, '0');
    final mo = d.month.toString().padLeft(2, '0');
    final da = d.day.toString().padLeft(2, '0');
    return '$yr-$mo-$da';
  }

  String _formatCompactDateLabel(DateTime d) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(d.year, d.month, d.day);
    final diff = today.difference(target).inDays;
    final datePart = '${months[d.month - 1]} ${d.day}';
    if (diff == 0) return 'Today, $datePart';
    if (diff == 1) return 'Yesterday, $datePart';
    if (d.year != now.year) return '$datePart, ${d.year}';
    return datePart;
  }

  @override
  void initState() {
    super.initState();
    _feed = [];
    MembersProvider.instance.addListener(_onMembersChanged);
    _fetchLiveFeed();
    // Poll every 2 seconds for real-time tablet attendance updates
    _poller = Timer.periodic(const Duration(seconds: 2), (_) => _fetchLiveFeed());
  }

  @override
  void didUpdateWidget(covariant LiveFeedWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldD = oldWidget.selectedDate;
    final newD = widget.selectedDate;
    if (oldD?.year != newD?.year || oldD?.month != newD?.month || oldD?.day != newD?.day) {
      _fetchLiveFeed();
    }
  }

  void _onMembersChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    MembersProvider.instance.removeListener(_onMembersChanged);
    _poller?.cancel();
    super.dispose();
  }

  Future<void> _fetchLiveFeed() async {
    try {
      final targetDate = _effectiveDate;
      final dateKey = _formatDateKey(targetDate);
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
      final baseUrl = ApiService.instance.baseUrl;
      final request = await client.getUrl(
        Uri.parse('$baseUrl/api/attendance/feed?limit=300&date=$dateKey'),
      );
      final response = await request.close();
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;
        if (json['feed'] is List) {
          final list = (json['feed'] as List)
              .map((item) {
                final rawTs = (item['scanned_at'] ?? '').toString().trim();
                final normTs = rawTs.contains('T')
                    ? rawTs
                    : (rawTs.isNotEmpty ? '${rawTs.replaceFirst(' ', 'T')}Z' : '');
                final parsedTime = (DateTime.tryParse(normTs) ?? DateTime.now()).toLocal();
                final memberExpiry =
                    DateTime.tryParse(item['member_expiry'] ?? '') ?? DateTime.now().add(const Duration(days: 30));
                final rawStatus = (item['status'] ?? 'paid').toString();
                final dueAmt = (item['due_amount'] as num?)?.toDouble() ?? 0.0;
                final isPending = rawStatus == 'due' || dueAmt > 0;
                final qrToken = item['qr_token']?.toString();
                final member = MemberModel(
                  id: item['member_id'] ?? qrToken ?? 'M000',
                  name: item['member_name'] ?? 'Member',
                  plan: item['plan'] ?? (rawStatus == 'visitor' ? 'Visitor Pass' : 'Standard Plan'),
                  expiryDate: memberExpiry,
                  isPaymentPending: isPending,
                  dueAmount: dueAmt,
                  phone: item['phone'],
                  qrToken: qrToken,
                );
                return AttendanceModel(
                  member: member,
                  checkInTime: parsedTime,
                  statusOverride: rawStatus,
                  visitorPhotoUrl: item['visitor_photo']?.toString(),
                );
              })
              .where((att) =>
                  att.checkInTime.year == targetDate.year &&
                  att.checkInTime.month == targetDate.month &&
                  att.checkInTime.day == targetDate.day)
              .toList();

          // Safeguard: enforce strictly 1 attendance entry per member per day in the live feed
          final seenKeys = <String>{};
          final dedupedList = <AttendanceModel>[];
          for (final att in list) {
            final key = (att.member.id.isNotEmpty ? att.member.id : (att.member.qrToken ?? att.member.name)).trim().toUpperCase();
            if (seenKeys.add(key)) {
              dedupedList.add(att);
            }
          }

          if (mounted) {
            setState(() {
              _feed = dedupedList;
              _connected = true;
            });
            return;
          }
        }
      }
      if (mounted && !_connected) {
        setState(() => _connected = true);
      }
    } catch (_) {
      if (mounted && _connected) {
        setState(() => _connected = false);
      }
    }
  }

  String _resolvePhotoUrl(String rawUrl) {
    if (rawUrl.startsWith('http://') || rawUrl.startsWith('https://') || rawUrl.startsWith('data:')) {
      return rawUrl;
    }
    final base = ApiService.instance.baseUrl;
    return '$base${rawUrl.startsWith('/') ? '' : '/'}$rawUrl';
  }

  void _showMemberProfileDialog(BuildContext context, AttendanceModel item) {
    final rawPhoto = item.visitorPhotoUrl;
    final hasPhoto = rawPhoto != null && rawPhoto.isNotEmpty;
    final resolved = hasPhoto ? _resolvePhotoUrl(rawPhoto) : null;
    final timeStr =
        '${item.checkInTime.hour.toString().padLeft(2, '0')}:${item.checkInTime.minute.toString().padLeft(2, '0')}';

    final cat = item.category;

    showDialog(
      context: context,
      builder: (ctx) => AnimatedBuilder(
        animation: MembersProvider.instance,
        builder: (ctx, _) {
          final liveMember = MembersProvider.instance.allMembers
                  .where((m) => m.id == item.member.id)
                  .firstOrNull ??
              item.member;
          final bool isVisitor = liveMember.isVisitor || cat == 'visitor';
          final bool isAlreadyPaid = !isVisitor &&
              !liveMember.isExpired &&
              !liveMember.isPaymentPending &&
              liveMember.dueAmount <= 0;

          final Color accentColor = isAlreadyPaid
              ? AppColors.success
              : (cat == 'expired' || liveMember.isExpired
                  ? AppColors.error
                  : (cat == 'due' || liveMember.dueAmount > 0
                      ? AppColors.warning
                      : (isVisitor ? _visitorColor : AppColors.success)));

          final bool isDeactivatedMember = !isAlreadyPaid && (item.isDeactivated || liveMember.isDeactivated);
          final String statusLabel = isAlreadyPaid && (cat == 'expired' || cat == 'due')
              ? 'THIS MONTH FEE PAID'
              : (isDeactivatedMember
                  ? 'ACCOUNT DEACTIVATED (2+ MONTHS EXPIRED)'
                  : (cat == 'expired'
                      ? 'MEMBERSHIP EXPIRED'
                      : (cat == 'due'
                          ? 'UDHAAR / PAYMENT DUE'
                          : (isVisitor ? 'VISITOR GUEST PASS' : 'ACTIVE REGULAR MEMBER'))));

          return Dialog(
            backgroundColor: AppColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(color: accentColor.withValues(alpha: 0.6), width: 1.5),
            ),
            child: Container(
              width: 420,
              padding: const EdgeInsets.all(22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Top Bar: Status Badge + Close Button
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration (
                          color: accentColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: accentColor.withValues(alpha: 0.6)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isAlreadyPaid
                                  ? Icons.check_circle_rounded
                                  : (cat == 'expired'
                                      ? Icons.error_rounded
                                      : (cat == 'due'
                                          ? Icons.warning_rounded
                                          : (isVisitor ? Icons.badge_rounded : Icons.check_circle_rounded))),
                              color: accentColor,
                              size: 14,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              statusLabel,
                              style: TextStyle(
                                color: accentColor,
                                fontWeight: FontWeight.w900,
                                fontSize: 11,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(ctx),
                        icon: const Icon(Icons.close_rounded, size: 20, color: AppColors.textMuted),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // Avatar / Photo Snapshot Section
                  Center(
                    child: hasPhoto && resolved != null
                        ? Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(color: accentColor, width: 2),
                              boxShadow: [
                                BoxShadow(
                                  color: accentColor.withValues(alpha: 0.25),
                                  blurRadius: 16,
                                  spreadRadius: 2,
                                ),
                              ],
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(16),
                              child: resolved.startsWith('data:image')
                                  ? Image.memory(
                                      base64Decode(resolved.split(',').last),
                                      height: 220,
                                      width: double.infinity,
                                      fit: BoxFit.cover,
                                    )
                                  : Image.network(
                                      resolved,
                                      height: 220,
                                      width: double.infinity,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, _, _) => Container(
                                        height: 160,
                                        color: AppColors.surfaceLight,
                                        alignment: Alignment.center,
                                        child: const Icon(Icons.broken_image_rounded, color: AppColors.textMuted, size: 40),
                                      ),
                                    ),
                            ),
                          )
                        : Container(
                            width: 90,
                            height: 90,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: accentColor.withValues(alpha: 0.15),
                              border: Border.all(color: accentColor, width: 2.5),
                            ),
                            child: Center(
                              child: Text(
                                liveMember.name.isNotEmpty ? liveMember.name[0].toUpperCase() : 'M',
                                style: TextStyle(
                                  fontSize: 36,
                                  fontWeight: FontWeight.w900,
                                  color: accentColor,
                                ),
                              ),
                            ),
                          ),
                  ),
                  const SizedBox(height: 14),

                  // Name & Identifier
                  Center(
                    child: Column(
                      children: [
                        Text(
                          liveMember.name,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 20,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'ID: ${liveMember.id} • Pass: ${liveMember.qrToken ?? liveMember.id}',
                          style: const TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Member Details Grid / List Card
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceLight,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Column(
                      children: [
                        _buildProfileRow('Membership Plan', liveMember.plan, Icons.card_membership_rounded),
                        const Divider(height: 16, color: AppColors.border),
                        _buildProfileRow(
                          'Expiry Date',
                          liveMember.expiryDate.toString().split(' ').first,
                          Icons.event_rounded,
                          valueColor: liveMember.isExpired ? AppColors.error : AppColors.success,
                        ),
                        const Divider(height: 16, color: AppColors.border),
                        _buildProfileRow(
                          'Check-in Time',
                          'Today at $timeStr',
                          Icons.access_time_rounded,
                        ),
                        if (liveMember.phone != null && liveMember.phone!.isNotEmpty) ...[
                          const Divider(height: 16, color: AppColors.border),
                          _buildProfileRow('Phone', liveMember.phone!, Icons.phone_rounded),
                        ],
                      ],
                    ),
                  ),

                  // Outstanding Dues Alert Card if any
                  if (liveMember.dueAmount > 0) ...[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: AppColors.warning.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppColors.warning.withValues(alpha: 0.6)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.account_balance_wallet_rounded, color: AppColors.warning, size: 20),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Outstanding Udhaar / Due: Rs. ${AppSettings.formatAmount(liveMember.dueAmount)}',
                              style: const TextStyle(
                                color: AppColors.warning,
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ] else if (isAlreadyPaid) ...[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: AppColors.success.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppColors.success.withValues(alpha: 0.5)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.verified_rounded, color: AppColors.success, size: 20),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'This month\'s fee is paid (Valid until ${liveMember.expiryDate.toString().split(' ').first})',
                              style: const TextStyle(
                                color: AppColors.success,
                                fontWeight: FontWeight.bold,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  const SizedBox(height: 18),

                  // Bottom Action Buttons
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(ctx),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.textPrimary,
                            side: const BorderSide(color: AppColors.border),
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          child: const Text('Close'),
                        ),
                      ),
                      if (!isVisitor) ...[
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: ElevatedButton.icon(
                            onPressed: isAlreadyPaid
                                ? null
                                : () {
                                    Navigator.pop(ctx);
                                    showDialog(
                                      context: context,
                                      builder: (_) => CollectPaymentDialog(initialMember: liveMember),
                                    );
                                  },
                            icon: Icon(
                              isAlreadyPaid ? Icons.check_circle_rounded : Icons.payments_rounded,
                              color: isAlreadyPaid ? AppColors.textMuted : Colors.black,
                              size: 18,
                            ),
                            label: Text(
                              isAlreadyPaid ? 'Fee Paid (This Month)' : 'Collect Fee / Renew',
                              style: TextStyle(
                                color: isAlreadyPaid ? AppColors.textMuted : Colors.black,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.primary,
                              disabledBackgroundColor: Colors.white.withValues(alpha: 0.1),
                              disabledForegroundColor: AppColors.textMuted,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildProfileRow(String label, String value, IconData icon, {Color? valueColor}) {
    return Row(
      children: [
        Icon(icon, size: 16, color: AppColors.textMuted),
        const SizedBox(width: 8),
        Text(label, style: const TextStyle(color: AppColors.textMuted, fontSize: 12)),
        const Spacer(),
        Text(
          value,
          style: TextStyle(
            color: valueColor ?? AppColors.textPrimary,
            fontWeight: FontWeight.bold,
            fontSize: 12,
          ),
        ),
      ],
    );
  }

  Widget _buildDateNavigator({required bool isCompact}) {
    final isToday = _isViewingToday;
    final label = _formatCompactDateLabel(_effectiveDate);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!isToday && widget.onResetToday != null) ...[
          InkWell(
            onTap: widget.onResetToday,
            borderRadius: BorderRadius.circular(7),
            child: Container(
              padding: EdgeInsets.symmetric(horizontal: isCompact ? 6 : 8, vertical: 3.5),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: AppColors.primary.withValues(alpha: 0.5)),
              ),
              child: const Text(
                'Today',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.bold,
                  color: AppColors.primary,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
        ],
        Container(
          height: isCompact ? 26 : 28,
          decoration: BoxDecoration(
            color: AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isToday ? AppColors.border : AppColors.primary.withValues(alpha: 0.55),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                onTap: widget.onPreviousDate,
                borderRadius: const BorderRadius.horizontal(left: Radius.circular(7)),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: isCompact ? 5 : 6, vertical: 3),
                  child: const Icon(
                    Icons.chevron_left_rounded,
                    size: 16,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              InkWell(
                onTap: widget.onPickDate,
                child: Container(
                  padding: EdgeInsets.symmetric(horizontal: isCompact ? 6 : 8),
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    border: Border.symmetric(
                      vertical: BorderSide(color: AppColors.border, width: 0.8),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.calendar_today_rounded,
                        size: 11,
                        color: isToday ? AppColors.primary : AppColors.warning,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: isCompact ? 10.5 : 11.5,
                          fontWeight: FontWeight.bold,
                          color: isToday ? AppColors.textPrimary : AppColors.primary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              InkWell(
                onTap: isToday ? null : widget.onNextDate,
                borderRadius: const BorderRadius.horizontal(right: Radius.circular(7)),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: isCompact ? 5 : 6, vertical: 3),
                  child: Icon(
                    Icons.chevron_right_rounded,
                    size: 16,
                    color: isToday ? AppColors.textMuted.withValues(alpha: 0.35) : AppColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeList = _feed.where((a) => a.category == 'active').toList();
    final dueList = _feed.where((a) => a.category == 'due').toList();
    final expiredList = _feed.where((a) => a.category == 'expired').toList();
    final visitorList = _feed.where((a) => a.category == 'visitor').toList();

    return Card(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isCompactHeader = constraints.maxWidth < 560;
          return Padding(
            padding: EdgeInsets.all(isCompactHeader ? 12.0 : 16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header with Live Attendance + Scans count + Date Navigator (< Date >) + Live Sync
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              _isViewingToday ? 'Live Attendance' : 'Attendance History',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                                fontSize: isCompactHeader ? 15.5 : 18,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                            decoration: BoxDecoration(
                              color: AppColors.surfaceLight,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: AppColors.border),
                            ),
                            child: Text(
                              '${_feed.length} Scans',
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.bold,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.onPreviousDate != null) ...[
                          _buildDateNavigator(isCompact: isCompactHeader),
                          SizedBox(width: isCompactHeader ? 8 : 12),
                        ],
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: _connected ? AppColors.success : AppColors.warning,
                            shape: BoxShape.circle,
                          ),
                        ),
                        if (!isCompactHeader) ...[
                          const SizedBox(width: 5),
                          Text(
                            _connected ? (_isViewingToday ? 'Live Sync' : 'Archive') : 'Offline',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: _connected ? AppColors.success : AppColors.textSecondary,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
                SizedBox(height: isCompactHeader ? 10 : 14),

                // 4 Categorized Columns: Active | Due | Expired | Visitor
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: _buildAttendanceColumn(
                          title: 'Active',
                          icon: Icons.check_circle_rounded,
                          color: AppColors.success,
                          items: activeList,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _buildAttendanceColumn(
                          title: 'Due',
                          icon: Icons.schedule_rounded,
                          color: AppColors.warning,
                          items: dueList,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _buildAttendanceColumn(
                          title: 'Expired',
                          icon: Icons.cancel_rounded,
                          color: AppColors.error,
                          items: expiredList,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _buildAttendanceColumn(
                          title: 'Visitor',
                          icon: Icons.camera_alt_rounded,
                          color: _visitorColor,
                          items: visitorList,
                          isVisitorCol: true,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildAttendanceColumn({
    required String title,
    required IconData icon,
    required Color color,
    required List<AttendanceModel> items,
    bool isVisitorCol = false,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.background.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Column Header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(11)),
              border: Border(bottom: BorderSide(color: color.withValues(alpha: 0.22))),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Icon(icon, size: 14, color: color),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: color,
                            fontWeight: FontWeight.bold,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '${items.length}',
                    style: TextStyle(
                      color: color,
                      fontWeight: FontWeight.bold,
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Column Items List
          Expanded(
            child: items.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(12.0),
                      child: Text(
                        isVisitorCol ? 'No visitor scans' : 'No $title check-ins',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: AppColors.textMuted, fontSize: 11),
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(8),
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (context, index) {
                      final att = items[index];
                      final liveMember = MembersProvider.instance.allMembers
                              .where((m) => m.id == att.member.id)
                              .firstOrNull ??
                          att.member;
                      final bool isVisitor = liveMember.isVisitor || att.category == 'visitor';
                      final bool isAlreadyPaid = !isVisitor &&
                          !liveMember.isExpired &&
                          !liveMember.isPaymentPending &&
                          liveMember.dueAmount <= 0;
                      final bool wasActionable = att.category == 'due' || att.category == 'expired';

                      final timeStr =
                          '${att.checkInTime.hour.toString().padLeft(2, '0')}:${att.checkInTime.minute.toString().padLeft(2, '0')}';
                      final hasPhoto = att.visitorPhotoUrl != null && att.visitorPhotoUrl!.isNotEmpty;
                      final samePersonScansCount = _feed
                          .where((x) => x.member.id == att.member.id)
                          .length;

                      return InkWell(
                        onTap: () => _showMemberProfileDialog(context, att),
                        borderRadius: BorderRadius.circular(9),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
                          decoration: BoxDecoration(
                            color: AppColors.surface,
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(
                              color: (wasActionable && isAlreadyPaid)
                                  ? AppColors.success.withValues(alpha: 0.5)
                                  : (hasPhoto ? color.withValues(alpha: 0.6) : color.withValues(alpha: 0.2)),
                              width: hasPhoto ? 1.5 : 1.0,
                            ),
                          ),
                          child: Row(
                            children: [
                              _buildAvatar(att, (wasActionable && isAlreadyPaid) ? AppColors.success : color, hasPhoto),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            liveMember.name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: AppColors.textPrimary,
                                              fontWeight: FontWeight.bold,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ),
                                        if (samePersonScansCount > 1) ...[
                                          const SizedBox(width: 4),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 1),
                                            decoration: BoxDecoration(
                                              color: color.withValues(alpha: 0.18),
                                              borderRadius: BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              '×$samePersonScansCount',
                                              style: TextStyle(
                                                color: color,
                                                fontSize: 9.5,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '$timeStr • ${liveMember.id}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: AppColors.textMuted,
                                        fontSize: 10.5,
                                      ),
                                    ),
                                    if (liveMember.dueAmount > 0) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        'Udhaar: Rs. ${AppSettings.formatAmount(liveMember.dueAmount)}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: AppColors.warning,
                                          fontSize: 10,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ] else if (wasActionable && isAlreadyPaid) ...[
                                      const SizedBox(height: 2),
                                      const Text(
                                        '✓ This Month Paid',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: AppColors.success,
                                          fontSize: 10,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ] else if (!isAlreadyPaid && (att.isDeactivated || liveMember.isDeactivated)) ...[
                                      const SizedBox(height: 2),
                                      const Text(
                                        '⚠️ Deactivated (2+ Mo Expired)',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: AppColors.error,
                                          fontSize: 10,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: 2),
                                    Row(
                                      children: [
                                        Icon(
                                          hasPhoto ? Icons.photo_camera_rounded : Icons.person_search_rounded,
                                          size: 10,
                                          color: (wasActionable && isAlreadyPaid) ? AppColors.success : color,
                                        ),
                                        const SizedBox(width: 4),
                                        Expanded(
                                          child: Text(
                                            hasPhoto ? 'Photo • Tap for profile' : 'Tap for profile',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: (wasActionable && isAlreadyPaid) ? AppColors.success : color,
                                              fontSize: 9.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildAvatar(AttendanceModel att, Color color, bool hasPhoto) {
    if (hasPhoto) {
      final resolved = _resolvePhotoUrl(att.visitorPhotoUrl!);
      return Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: color, width: 1.5),
        ),
        child: ClipOval(
          child: resolved.startsWith('data:image')
              ? Image.memory(
                  base64Decode(resolved.split(',').last),
                  fit: BoxFit.cover,
                )
              : Image.network(
                  resolved,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => Icon(Icons.person_rounded, size: 18, color: color),
                ),
        ),
      );
    }

    return CircleAvatar(
      radius: 15,
      backgroundColor: color.withValues(alpha: 0.14),
      child: Text(
        att.member.name.isNotEmpty ? att.member.name[0].toUpperCase() : 'M',
        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: color),
      ),
    );
  }
}
