import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'widgets/kpi_card.dart';
import 'widgets/live_feed.dart';
import 'widgets/expiry_reminders.dart';
import 'widgets/collect_payment_dialog.dart';
import 'package:gym_system/core/constants/app_settings.dart';
import 'package:gym_system/core/theme/colors.dart';
import 'package:gym_system/core/services/api_service.dart';
import 'package:gym_system/features/members/providers/members_provider.dart';
import 'package:gym_system/features/members/views/widgets/member_form_dialog.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final MembersProvider _membersProvider = MembersProvider.instance;
  Map<String, dynamic>? _liveStats;
  Timer? _statsPoller;
  bool _hasConnectedTablet = false;
  DateTime _selectedDate = DateTime.now();
  DateTime _lastKnownToday = DateTime.now();

  bool get _isViewingToday {
    final now = DateTime.now();
    return _selectedDate.year == now.year &&
        _selectedDate.month == now.month &&
        _selectedDate.day == now.day;
  }

  String _formatDateKey(DateTime d) {
    final yr = d.year.toString().padLeft(4, '0');
    final mo = d.month.toString().padLeft(2, '0');
    final da = d.day.toString().padLeft(2, '0');
    return '$yr-$mo-$da';
  }

  String _formatShortDate(DateTime d) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${months[d.month - 1]} ${d.day}';
  }

  @override
  void initState() {
    super.initState();
    _membersProvider.addListener(_onMembersUpdated);
    _fetchStats();
    _statsPoller = Timer.periodic(const Duration(seconds: 1), (_) => _fetchStats());
  }

  void _onMembersUpdated() {
    if (mounted) {
      setState(() {});
      _fetchStats();
    }
  }

  @override
  void dispose() {
    _membersProvider.removeListener(_onMembersUpdated);
    _statsPoller?.cancel();
    super.dispose();
  }

  Future<void> _fetchStats() async {
    try {
      final now = DateTime.now();
      // Automatic midnight rollover: if the real calendar day changed, reset the dashboard to Today!
      if (now.year != _lastKnownToday.year ||
          now.month != _lastKnownToday.month ||
          now.day != _lastKnownToday.day) {
        _lastKnownToday = now;
        _selectedDate = now;
      }

      final dateKey = _formatDateKey(_selectedDate);
      final stats = await ApiService.instance.getStats(date: dateKey);
      final hasTablet = await ApiService.instance.hasConnectedTablet();
      if (mounted) {
        setState(() {
          if (stats != null) _liveStats = stats;
          _hasConnectedTablet = hasTablet;
        });
      }
    } catch (_) {}
  }

  void _goToPreviousDate() {
    setState(() {
      _selectedDate = _selectedDate.subtract(const Duration(days: 1));
    });
    _fetchStats();
  }

  void _goToNextDate() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final current = DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day);
    if (current.isBefore(today)) {
      setState(() {
        _selectedDate = _selectedDate.add(const Duration(days: 1));
      });
      _fetchStats();
    }
  }

  void _resetToToday() {
    setState(() {
      _selectedDate = DateTime.now();
    });
    _fetchStats();
  }

  Future<void> _pickDashboardDate(BuildContext context) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate.isAfter(now) ? now : _selectedDate,
      firstDate: DateTime(2024, 1, 1),
      lastDate: now,
      builder: (ctx, child) {
        return Theme(
          data: Theme.of(ctx).copyWith(
            colorScheme: const ColorScheme.dark(
              primary: AppColors.primary,
              onPrimary: Colors.black,
              surface: AppColors.surface,
              onSurface: AppColors.textPrimary,
            ),
          ),
          child: child!,
        );
      },
    );
    if (picked != null && mounted) {
      setState(() {
        _selectedDate = picked;
      });
      _fetchStats();
    }
  }

  void _openNewRegistration(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => MemberFormDialog(
        provider: _membersProvider,
      ),
    );
  }

  void _openCollectPayment(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => const CollectPaymentDialog(),
    );
  }

  void _openTabletKioskDialog(BuildContext context) async {
    Map<String, dynamic>? netInfo = await ApiService.instance.getNetworkInfo();
    String fallbackLanIp = await ApiService.instance.resolveLocalLanIp();

    if (!context.mounted) return;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          String primaryIp = (netInfo?['primaryIp']?.toString() ?? '').trim();
          if (primaryIp.isEmpty ||
              primaryIp == 'localhost' ||
              primaryIp.startsWith('127.') ||
              primaryIp.startsWith('169.254.')) {
            primaryIp = fallbackLanIp;
          }
          final port = netInfo?['port'] ?? 5000;
          final resolvedBaseUrl = 'http://$primaryIp:$port';
          final tabletUrl = '$resolvedBaseUrl/tablet';
          final resolvedWsUrl = 'ws://$primaryIp:$port/ws';

          return AlertDialog(
            backgroundColor: AppColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: const BorderSide(color: AppColors.border),
            ),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.tablet_mac_rounded, color: AppColors.primary, size: 22),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Tablet Kiosk Scanner', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
                      SizedBox(height: 2),
                      Text('Scan QR or open in tablet browser', style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh Network IP',
                  onPressed: () async {
                    final freshInfo = await ApiService.instance.getNetworkInfo();
                    final freshIp = await ApiService.instance.resolveLocalLanIp();
                    setDialogState(() {
                      netInfo = freshInfo;
                      fallbackLanIp = freshIp;
                    });
                  },
                  icon: const Icon(Icons.refresh_rounded, color: AppColors.primary, size: 20),
                ),
              ],
            ),
            content: SizedBox(
              width: 380,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: QrImageView(
                      data: jsonEncode({
                        'serverUrl': resolvedBaseUrl,
                        'tabletUrl': tabletUrl,
                        'wsUrl': resolvedWsUrl,
                        'primaryIp': primaryIp,
                        'gymName': 'Lá Fitness',
                      }),
                      version: QrVersions.auto,
                      size: 200,
                      backgroundColor: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceLight,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.wifi_rounded, size: 15, color: AppColors.primary),
                        const SizedBox(width: 8),
                        Flexible(
                          child: SelectableText(
                            tabletUrl,
                            style: const TextStyle(
                              color: AppColors.primary,
                              fontWeight: FontWeight.bold,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Open this link on any tablet (Windows / iPad / Android) or scan this QR with the tablet camera to auto-connect. All new members sync live and attendance works offline!',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, color: AppColors.textMuted, height: 1.4),
                  ),
                ],
              ),
            ),
            actions: [
              OutlinedButton.icon(
                onPressed: () async {
                  try {
                    if (Platform.isWindows) {
                      await Process.run('cmd', ['/c', 'start', tabletUrl]);
                    } else if (Platform.isMacOS) {
                      await Process.run('open', [tabletUrl]);
                    } else if (Platform.isLinux) {
                      await Process.run('xdg-open', [tabletUrl]);
                    }
                  } catch (_) {}
                },
                icon: const Icon(Icons.open_in_browser_rounded, size: 16),
                label: const Text('Open in Browser'),
                style: OutlinedButton.styleFrom(foregroundColor: AppColors.primary),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.black,
                ),
                child: const Text('Done', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          );
        },
      ),
    );
    if (mounted) {
      _fetchStats();
    }
  }

  @override
  Widget build(BuildContext context) {
    final todayCheckinsInt = (_liveStats?['todayCheckins'] as num?)?.toInt() ?? 0;
    final yesterdayCheckinsInt = (_liveStats?['yesterdayCheckins'] as num?)?.toInt() ?? 0;
    final checkinDiff = todayCheckinsInt - yesterdayCheckinsInt;
    final isToday = _isViewingToday;
    final checkinCardTitle = isToday
        ? 'Total Check-ins Today'
        : 'Check-ins (${_formatShortDate(_selectedDate)})';
    final priorDayLabel = isToday ? 'yesterday' : 'prior day';
    final checkinTrend = checkinDiff >= 0 ? '+$checkinDiff vs $priorDayLabel' : '$checkinDiff vs $priorDayLabel';

    final hasLocal = !_membersProvider.isLoading || _membersProvider.allMembers.isNotEmpty;
    final activeInt = hasLocal
        ? _membersProvider.activeMembersCount
        : ((_liveStats?['activeMembers'] as num?)?.toInt() ?? _membersProvider.activeMembersCount);
    final dueInt = hasLocal
        ? _membersProvider.allMembers.where((m) => !m.isVisitor && (m.isPaymentPending || m.dueAmount > 0)).length
        : ((_liveStats?['dueMembers'] as num?)?.toInt() ?? _membersProvider.pendingPaymentCount);
    final expiredInt = hasLocal
        ? _membersProvider.expiredMembersCount
        : ((_liveStats?['expiredMembers'] as num?)?.toInt() ?? _membersProvider.expiredMembersCount);
    final totalInt = hasLocal
        ? _membersProvider.totalMembersCount
        : ((_liveStats?['totalMembers'] as num?)?.toInt() ?? _membersProvider.totalMembersCount);
    final visitorInt = hasLocal
        ? _membersProvider.allMembers.where((m) => m.isVisitor).length
        : ((_liveStats?['visitorMembers'] as num?)?.toInt() ?? 0);
    final regularInt = (totalInt - visitorInt).clamp(0, totalInt);
    final totalDueRs = (_liveStats?['totalDueAmount'] as num?)?.toDouble() ?? _membersProvider.totalDueAmount;
    final activeRate = totalInt > 0 ? ((activeInt / totalInt) * 100).round() : 0;

    final checkins = todayCheckinsInt.toString();
    final active = activeInt.toString();
    final due = (dueInt + expiredInt).toString();
    final total = totalInt.toString();

    return LayoutBuilder(
      builder: (context, outerConstraints) {
        final isShortScreen = outerConstraints.maxHeight < 780;
        final isCompactWidth = outerConstraints.maxWidth < 1180;
        final hPad = isCompactWidth ? 18.0 : 28.0;
        final vPad = isShortScreen ? 14.0 : 24.0;
        final sectionGap = isShortScreen ? 12.0 : 20.0;

        return Padding(
          padding: EdgeInsets.symmetric(horizontal: hPad, vertical: vPad),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Top Action Bar with Gym Dashboard branding and quick action buttons
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: isCompactWidth ? 16 : 20,
                  vertical: isShortScreen ? 11 : 16,
                ),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.border),
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final isCompact = constraints.maxWidth < 1040;

                    final titleWidget = Row(
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          decoration: const BoxDecoration(
                            color: AppColors.primary,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: AppColors.primary,
                                blurRadius: 6,
                                spreadRadius: 1,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Dashboard Overview',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                                  fontWeight: FontWeight.bold,
                                  fontSize: isShortScreen ? 19 : 22,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Daily Gym Operations, Live Attendance & Membership Overview',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AppColors.textMuted,
                                  fontSize: isShortScreen ? 11 : 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    );

                    final btnVPad = isShortScreen ? 8.5 : 11.0;
                    final btnHPad = isCompactWidth ? 11.0 : 14.0;
                    final btnFontSize = isCompactWidth ? 12.0 : 13.0;

                    final actionButtons = Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ElevatedButton.icon(
                          onPressed: () => _openNewRegistration(context),
                          icon: const Icon(Icons.person_add_alt_1_rounded, color: Colors.black, size: 16),
                          label: Text(
                            'New Registration',
                            style: TextStyle(
                              color: Colors.black,
                              fontWeight: FontWeight.bold,
                              fontSize: btnFontSize,
                            ),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primary,
                            foregroundColor: Colors.black,
                            elevation: 0,
                            padding: EdgeInsets.symmetric(horizontal: btnHPad, vertical: btnVPad),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => _openCollectPayment(context),
                          icon: const Icon(Icons.credit_card_rounded, color: AppColors.primary, size: 16),
                          label: Text(
                            'Collect Payment',
                            style: TextStyle(
                              color: AppColors.primary,
                              fontWeight: FontWeight.bold,
                              fontSize: btnFontSize,
                            ),
                          ),
                          style: OutlinedButton.styleFrom(
                            backgroundColor: AppColors.surfaceLight,
                            side: const BorderSide(color: AppColors.primary, width: 1.5),
                            padding: EdgeInsets.symmetric(horizontal: btnHPad, vertical: btnVPad),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => _openTabletKioskDialog(context),
                          icon: Icon(
                            Icons.tablet_mac_rounded,
                            color: _hasConnectedTablet ? AppColors.primary : const Color(0xFFFF1744),
                            size: 16,
                          ),
                          label: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'Tablet Kiosk',
                                style: TextStyle(
                                  color: _hasConnectedTablet ? AppColors.primary : const Color(0xFFFF1744),
                                  fontWeight: FontWeight.bold,
                                  fontSize: btnFontSize,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: _hasConnectedTablet ? AppColors.primary : const Color(0xFFFF1744),
                                  boxShadow: [
                                    BoxShadow(
                                      color: (_hasConnectedTablet ? AppColors.primary : const Color(0xFFFF1744)).withValues(alpha: 0.6),
                                      blurRadius: 4,
                                      spreadRadius: 1,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          style: OutlinedButton.styleFrom(
                            backgroundColor: _hasConnectedTablet
                                ? AppColors.surfaceLight
                                : const Color(0xFFFF1744).withValues(alpha: 0.08),
                            side: BorderSide(
                              color: _hasConnectedTablet ? AppColors.primary : const Color(0xFFFF1744),
                              width: 1.5,
                            ),
                            padding: EdgeInsets.symmetric(horizontal: btnHPad, vertical: btnVPad),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ],
                    );

                    if (isCompact) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          titleWidget,
                          const SizedBox(height: 10),
                          actionButtons,
                        ],
                      );
                    }

                    return Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(child: titleWidget),
                        const SizedBox(width: 12),
                        Flexible(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: actionButtons,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              SizedBox(height: sectionGap),

              // KPI Cards Grid (Directly from SQLite, dynamically sized for 14-inch & large screens)
              LayoutBuilder(
                builder: (context, constraints) {
                  final isNarrow = constraints.maxWidth < 900;
                  final aspect = isNarrow
                      ? 2.1
                      : (isShortScreen ? 2.15 : (constraints.maxWidth < 1200 ? 1.85 : 1.65));
                  final spacing = isShortScreen ? 12.0 : 18.0;
                  return GridView.count(
                    crossAxisCount: isNarrow ? 2 : 4,
                    shrinkWrap: true,
                    crossAxisSpacing: spacing,
                    mainAxisSpacing: spacing,
                    childAspectRatio: aspect,
                    physics: const NeverScrollableScrollPhysics(),
                    children: [
                      KpiCard(
                        title: checkinCardTitle,
                        value: checkins,
                        icon: Icons.login_rounded,
                        iconColor: AppColors.primary,
                        trend: checkinTrend,
                        isTrendUp: checkinDiff >= 0,
                        trendDescription: isToday
                            ? 'Yesterday: $yesterdayCheckinsInt check-ins'
                            : 'Prior day: $yesterdayCheckinsInt check-ins',
                      ),
                      KpiCard(
                        title: 'Active Members',
                        value: active,
                        icon: Icons.fitness_center_rounded,
                        iconColor: AppColors.primary,
                        trend: '$activeRate% Active',
                        isTrendUp: activeRate >= 50,
                        trendDescription: 'Paid & valid memberships',
                      ),
                      KpiCard(
                        title: 'Due / Expiring Soon',
                        value: due,
                        icon: Icons.warning_amber_rounded,
                        iconColor: AppColors.warning,
                        trend: totalDueRs > 0
                            ? 'Rs. ${AppSettings.formatAmount(totalDueRs)} Udhaar'
                            : (dueInt + expiredInt > 0 ? '${dueInt + expiredInt} Actionable' : 'Rs. 0 Udhaar'),
                        isTrendUp: dueInt == 0 && expiredInt == 0 && totalDueRs == 0,
                        trendDescription: (dueInt > 0 || expiredInt > 0)
                            ? '$dueInt Udhaar • $expiredInt expired'
                            : 'No overdue accounts',
                      ),
                      KpiCard(
                        title: 'Total Roster',
                        value: total,
                        icon: Icons.people_alt_rounded,
                        iconColor: AppColors.success,
                        trend: '$regularInt Regular',
                        isTrendUp: true,
                        trendDescription: visitorInt > 0
                            ? '$visitorInt Visitor passes issued'
                            : (totalInt > 0 ? 'All registered members' : 'No registered members yet'),
                      ),
                    ],
                  );
                },
              ),
              SizedBox(height: sectionGap),

              // Live Attendance & Expiry Reminders Sections
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 3,
                      child: LiveFeedWidget(
                        selectedDate: _selectedDate,
                        onPreviousDate: _goToPreviousDate,
                        onNextDate: _goToNextDate,
                        onPickDate: () => _pickDashboardDate(context),
                        onResetToday: _resetToToday,
                      ),
                    ),
                    SizedBox(width: isShortScreen ? 12 : 18),
                    const Expanded(
                      flex: 2,
                      child: ExpiryRemindersWidget(),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
