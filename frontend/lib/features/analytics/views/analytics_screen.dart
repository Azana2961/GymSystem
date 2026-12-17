import 'dart:async';
import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:gym_system/core/constants/app_settings.dart';
import 'package:gym_system/core/services/api_service.dart';
import 'package:gym_system/core/services/export_service.dart';
import 'package:gym_system/core/theme/colors.dart';
import 'package:gym_system/features/analytics/models/analytics_data.dart';
import 'package:gym_system/features/dashboard/views/widgets/collect_payment_dialog.dart';
import 'package:gym_system/features/members/models/member_model.dart';
import 'package:gym_system/features/members/providers/members_provider.dart';

class AnalyticsScreen extends StatefulWidget {
  const AnalyticsScreen({super.key});

  @override
  State<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends State<AnalyticsScreen> with SingleTickerProviderStateMixin {
  late TabController _tabController;

  final MembersProvider _membersProvider = MembersProvider.instance;
  bool _isLoading = false;
  bool _isExporting = false;
  String _exportingType = '';

  // ── Primary Timeframe (Period A) ──
  DateTime _startDateA = DateTime.now();
  DateTime _endDateA = DateTime.now();
  String _activePresetA = 'This Month'; // 'Today', 'Yesterday', 'This Week', 'This Month', 'Last 30 Days', 'Custom'

  // ── Comparison Timeframe (Period B) ──
  DateTime _startDateB = DateTime.now();
  DateTime _endDateB = DateTime.now();
  String _comparisonPreset = 'This Month vs Last Month'; // 'This Month vs Last Month', 'This Week vs Last Week', 'Today vs Yesterday', 'Last 30 Days vs Prior 30 Days', 'Custom'
  bool _isComparisonMode = false; // When false: clean single timeframe view; when true: dual-period comparison

  // Period A Data
  double _revenueA = 0.0;
  double _expensesA = 0.0;
  double _netA = 0.0;
  List<Map<String, dynamic>> _expensesListA = [];
  List<Map<String, dynamic>> _paymentsListA = [];

  // Period B Data
  double _revenueB = 0.0;
  double _expensesB = 0.0;
  double _netB = 0.0;
  List<Map<String, dynamic>> _expensesListB = [];
  List<Map<String, dynamic>> _paymentsListB = [];

  // Search & Filter State
  String _expenseSearch = '';
  String _defaulterSearch = '';

  // Attendance & Check-in Analytics
  List<Map<String, dynamic>> _attendanceFeed = [];
  int _todayCheckins = 0;
  Timer? _poller;

  Map<String, double> _getPaymentMethodTotals(List<Map<String, dynamic>> payments) {
    final map = <String, double>{};
    for (final m in AppSettings.instance.paymentMethods) {
      map[m] = 0.0;
    }
    for (final p in payments) {
      String m = (p['payment_method'] ?? 'Cash').toString().trim();
      if (m.isEmpty) m = 'Cash';
      final amt = (p['amount'] as num?)?.toDouble() ?? 0.0;
      map[m] = (map[m] ?? 0.0) + amt;
    }
    return map;
  }

  Map<String, double> _getExpenseMethodTotals(List<Map<String, dynamic>> expenses) {
    final map = <String, double>{};
    for (final m in AppSettings.instance.paymentMethods) {
      map[m] = 0.0;
    }
    for (final e in expenses) {
      String m = (e['payment_method'] ?? 'Cash').toString().trim();
      if (m.isEmpty) m = 'Cash';
      final amt = (e['amount'] as num?)?.toDouble() ?? 0.0;
      map[m] = (map[m] ?? 0.0) + amt;
    }
    return map;
  }

  String _formatSourceEquation(Map<String, double> methodTotals, double total) {
    if (methodTotals.isEmpty || total <= 0) {
      return 'Rs. 0';
    }
    final nonZero = methodTotals.entries.where((e) => e.value > 0).toList();
    if (nonZero.isEmpty) {
      return 'Rs. 0';
    }
    final parts = nonZero.map((e) => '${AppSettings.formatAmount(e.value)} in ${e.key}').toList();
    if (parts.length == 1) {
      return parts.first;
    }
    return '${parts.join(" + ")} = Rs. ${AppSettings.formatAmount(total)}';
  }

  String _formatMarginEquation(double revenue, double expenses, double net) {
    final revStr = 'Rev ${AppSettings.formatAmount(revenue)}';
    final expStr = 'Exp ${AppSettings.formatAmount(expenses)}';
    final sign = net >= 0 ? '+' : '-';
    return '$revStr - $expStr = $sign Rs. ${AppSettings.formatAmount(net.abs())}';
  }

  String _formatMarginChannelBreakdown(Map<String, double> revMethods, Map<String, double> expMethods) {
    final allKeys = {...revMethods.keys, ...expMethods.keys}.toList();
    if (allKeys.isEmpty) return 'No activity in this timeframe';
    final parts = <String>[];
    for (final k in allKeys) {
      final r = revMethods[k] ?? 0.0;
      final e = expMethods[k] ?? 0.0;
      final diff = r - e;
      if (r > 0 || e > 0) {
        final sign = diff >= 0 ? '+' : '-';
        parts.add('$k: $sign${AppSettings.formatAmount(diff.abs())}');
      }
    }
    if (parts.isEmpty) return 'Balanced';
    return parts.join(' | ');
  }

  @override
  void initState() {
    super.initState();
    // 3 tabs: Timeframe Comparison, Daily Expenses, Udhaar & Defaulters
    _tabController = TabController(length: 3, vsync: this);
    _tabController.addListener(() {
      if (mounted) setState(() {});
    });

    _membersProvider.addListener(_onDataChanged);
    AppSettings.instance.addListener(_onDataChanged);

    _setupInitialTimeframes();
    _fetchLiveData();

    _poller = Timer.periodic(const Duration(seconds: 5), (_) {
      _fetchLiveData(background: true);
    });
  }

  @override
  void dispose() {
    _poller?.cancel();
    _tabController.dispose();
    _membersProvider.removeListener(_onDataChanged);
    AppSettings.instance.removeListener(_onDataChanged);
    super.dispose();
  }

  void _onDataChanged() {
    if (mounted) setState(() {});
  }

  String _formatDate(DateTime d) {
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  String _displayDate(String rawDate) {
    if (rawDate.isEmpty) return '—';
    try {
      final parts = rawDate.split('T')[0].split(' ')[0].split('-');
      if (parts.length == 3) {
        final year = parts[0];
        final monthNum = int.tryParse(parts[1]) ?? 1;
        final day = parts[2];
        const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
        final mName = (monthNum >= 1 && monthNum <= 12) ? months[monthNum - 1] : parts[1];
        return '$day $mName $year';
      }
    } catch (_) {}
    return rawDate;
  }

  String _formatRangeLabel(DateTime start, DateTime end) {
    final sStr = _displayDate(_formatDate(start));
    final eStr = _displayDate(_formatDate(end));
    if (_formatDate(start) == _formatDate(end)) {
      return sStr;
    }
    return '$sStr — $eStr';
  }

  void _setupInitialTimeframes() {
    final now = DateTime.now();
    // Period A: This Month (1st to now)
    _startDateA = DateTime(now.year, now.month, 1);
    _endDateA = DateTime(now.year, now.month, now.day);
    _activePresetA = 'This Month';

    // Period B: Last Month (1st of last month to end of last month)
    final prevMonthLastDay = DateTime(now.year, now.month, 0);
    _startDateB = DateTime(prevMonthLastDay.year, prevMonthLastDay.month, 1);
    _endDateB = prevMonthLastDay;
    _comparisonPreset = 'This Month vs Last Month';
  }

  void _applyPresetA(String preset) {
    final now = DateTime.now();
    DateTime s = now;
    DateTime e = now;

    switch (preset) {
      case 'Today':
        s = DateTime(now.year, now.month, now.day);
        e = DateTime(now.year, now.month, now.day);
        break;
      case 'Yesterday':
        final yest = now.subtract(const Duration(days: 1));
        s = DateTime(yest.year, yest.month, yest.day);
        e = DateTime(yest.year, yest.month, yest.day);
        break;
      case 'This Week':
        final daysFromMon = (now.weekday - 1);
        s = DateTime(now.year, now.month, now.day).subtract(Duration(days: daysFromMon));
        e = DateTime(now.year, now.month, now.day);
        break;
      case 'This Month':
        s = DateTime(now.year, now.month, 1);
        e = DateTime(now.year, now.month, now.day);
        break;
      case 'Last 30 Days':
        s = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 30));
        e = DateTime(now.year, now.month, now.day);
        break;
    }

    setState(() {
      _activePresetA = preset;
      _startDateA = s;
      _endDateA = e;
    });

    _fetchLiveData();
  }

  void _applyComparisonPreset(String preset) {
    final now = DateTime.now();
    DateTime sA = now;
    DateTime eA = now;
    DateTime sB = now;
    DateTime eB = now;

    switch (preset) {
      case 'This Month vs Last Month':
        sA = DateTime(now.year, now.month, 1);
        eA = DateTime(now.year, now.month, now.day);
        final lastMonthEnd = DateTime(now.year, now.month, 0);
        sB = DateTime(lastMonthEnd.year, lastMonthEnd.month, 1);
        eB = lastMonthEnd;
        _activePresetA = 'This Month';
        break;
      case 'This Week vs Last Week':
        final daysFromMon = (now.weekday - 1);
        sA = DateTime(now.year, now.month, now.day).subtract(Duration(days: daysFromMon));
        eA = DateTime(now.year, now.month, now.day);
        sB = sA.subtract(const Duration(days: 7));
        eB = eA.subtract(const Duration(days: 7));
        _activePresetA = 'This Week';
        break;
      case 'Today vs Yesterday':
        sA = DateTime(now.year, now.month, now.day);
        eA = DateTime(now.year, now.month, now.day);
        final yest = now.subtract(const Duration(days: 1));
        sB = DateTime(yest.year, yest.month, yest.day);
        eB = DateTime(yest.year, yest.month, yest.day);
        _activePresetA = 'Today';
        break;
      case 'Last 30 Days vs Prior 30 Days':
        sA = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 30));
        eA = DateTime(now.year, now.month, now.day);
        sB = sA.subtract(const Duration(days: 30));
        eB = sA.subtract(const Duration(days: 1));
        _activePresetA = 'Last 30 Days';
        break;
    }

    setState(() {
      _comparisonPreset = preset;
      _startDateA = sA;
      _endDateA = eA;
      _startDateB = sB;
      _endDateB = eB;
    });

    _fetchLiveData();
  }

  Future<void> _pickCustomRangeA() async {
    final picked = await showDateRangePicker(
      context: context,
      initialDateRange: DateTimeRange(start: _startDateA, end: _endDateA),
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
      builder: (context, child) => Theme(
        data: ThemeData.dark().copyWith(
          colorScheme: const ColorScheme.dark(
            primary: AppColors.primary,
            onPrimary: Colors.black,
            surface: AppColors.surface,
            onSurface: AppColors.textPrimary,
          ),
          dialogTheme: const DialogThemeData(backgroundColor: AppColors.surface),
        ),
        child: child!,
      ),
    );

    if (picked != null) {
      setState(() {
        _activePresetA = 'Custom';
        _startDateA = picked.start;
        _endDateA = picked.end;
        _comparisonPreset = 'Custom';
      });
      _fetchLiveData();
    }
  }

  Future<void> _pickCustomRangeB() async {
    final picked = await showDateRangePicker(
      context: context,
      initialDateRange: DateTimeRange(start: _startDateB, end: _endDateB),
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
      builder: (context, child) => Theme(
        data: ThemeData.dark().copyWith(
          colorScheme: const ColorScheme.dark(
            primary: Color(0xFF42A5F5),
            onPrimary: Colors.black,
            surface: AppColors.surface,
            onSurface: AppColors.textPrimary,
          ),
          dialogTheme: const DialogThemeData(backgroundColor: AppColors.surface),
        ),
        child: child!,
      ),
    );

    if (picked != null) {
      setState(() {
        _comparisonPreset = 'Custom';
        _startDateB = picked.start;
        _endDateB = picked.end;
      });
      _fetchLiveData();
    }
  }

  Future<void> _fetchLiveData({bool background = false}) async {
    if (!background) {
      setState(() => _isLoading = true);
    }

    try {
      final sStrA = _formatDate(_startDateA);
      final eStrA = _formatDate(_endDateA);
      final sStrB = _formatDate(_startDateB);
      final eStrB = _formatDate(_endDateB);

      final results = await Future.wait([
        ApiService.instance.getLedgerReport(startDate: sStrA, endDate: eStrA),
        ApiService.instance.getLedgerReport(startDate: sStrB, endDate: eStrB),
        ApiService.instance.getAttendanceFeed(limit: 500),
        ApiService.instance.getStats(),
        ApiService.instance.getMembers(),
      ]);

      if (!mounted) return;

      final reportA = results[0] as Map<String, dynamic>?;
      final reportB = results[1] as Map<String, dynamic>?;
      final feed = results[2] as List<Map<String, dynamic>>? ?? [];
      final stats = results[3] as Map<String, dynamic>?;
      final freshMembers = results[4] as List<MemberModel>? ?? [];

      if (reportA != null) {
        final rawExpensesA = (reportA['expenses'] as List?)?.map((e) => Map<String, dynamic>.from(e as Map)).toList() ?? [];
        final rawPaymentsA = (reportA['payments'] as List?)?.map((p) => Map<String, dynamic>.from(p as Map)).toList() ?? [];

        _expensesListA = rawExpensesA;
        _paymentsListA = rawPaymentsA;

        _revenueA = (reportA['totalRevenue'] as num?)?.toDouble() ?? 0.0;
        _expensesA = (reportA['totalExpenses'] as num?)?.toDouble() ?? 0.0;
        _netA = (reportA['netBalance'] as num?)?.toDouble() ?? 0.0;
      }

      if (reportB != null) {
        final rawExpensesB = (reportB['expenses'] as List?)?.map((e) => Map<String, dynamic>.from(e as Map)).toList() ?? [];
        final rawPaymentsB = (reportB['payments'] as List?)?.map((p) => Map<String, dynamic>.from(p as Map)).toList() ?? [];

        _expensesListB = rawExpensesB;
        _paymentsListB = rawPaymentsB;

        _revenueB = (reportB['totalRevenue'] as num?)?.toDouble() ?? 0.0;
        _expensesB = (reportB['totalExpenses'] as num?)?.toDouble() ?? 0.0;
        _netB = (reportB['netBalance'] as num?)?.toDouble() ?? 0.0;
      }

      final todayCount = (stats?['todayCheckins'] as num?)?.toInt() ?? 0;
      if (freshMembers.length != _membersProvider.allMembers.length ||
          freshMembers.any((m) {
            final match = _membersProvider.allMembers.where((x) => x.id == m.id).firstOrNull;
            return match == null || match.paidAmount != m.paidAmount || match.dueAmount != m.dueAmount;
          })) {
        await _membersProvider.refresh();
      }

      setState(() {
        _attendanceFeed = feed;
        _todayCheckins = todayCount;
        _isLoading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // Monthly Analytics Report generation for backward-compatibility
  MonthlyAnalyticsReport get _report {
    final months = AnalyticsRepository.availableMonths;
    return AnalyticsRepository.getReport(
      months.first,
      liveMembers: _membersProvider.allMembers,
      attendanceFeed: _attendanceFeed,
      todayCheckins: _todayCheckins,
    );
  }

  /// Live Udhaar (Pending dues) list from SQLite
  List<DefaulterRecord> _getCombinedUdhaarList(MonthlyAnalyticsReport report) {
    final Map<String, DefaulterRecord> byId = {};

    for (final m in _membersProvider.allMembers) {
      if (m.isVisitor) continue;
      final hasDue = m.dueAmount > 0 || m.isPaymentPending;
      if (hasDue) {
        final amount = m.dueAmount > 0
            ? m.dueAmount
            : AppSettings.instance.getPlanPrice(m.plan);
        final overdueDays = m.expiryDate.isBefore(DateTime.now())
            ? DateTime.now().difference(m.expiryDate).inDays.clamp(1, 365)
            : 0;
        byId[m.id] = DefaulterRecord(
          id: m.id,
          name: m.name,
          phone: m.phone ?? '+92 300 0000000',
          plan: m.plan,
          amountDue: amount,
          daysOverdue: overdueDays,
        );
      }
    }

    for (final d in report.defaulters) {
      final liveMatch = _membersProvider.allMembers.where((m) => m.id == d.id).firstOrNull;
      if (liveMatch != null) {
        if (liveMatch.dueAmount <= 0 && !liveMatch.isPaymentPending) {
          continue;
        }
      }
      byId.putIfAbsent(d.id, () => d);
    }

    final list = byId.values.toList();
    list.sort((a, b) => b.amountDue.compareTo(a.amountDue));
    return list;
  }

  double _getLiveTotalUdhaar(List<DefaulterRecord> udhaarList) {
    return udhaarList.fold<double>(0.0, (sum, item) => sum + item.amountDue);
  }

  void _openCollectDialog(DefaulterRecord defaulter) {
    MemberModel? member;
    try {
      member = _membersProvider.allMembers.firstWhere((m) => m.id == defaulter.id);
    } catch (_) {
      member = MemberModel(
        id: defaulter.id,
        name: defaulter.name,
        plan: defaulter.plan,
        expiryDate: DateTime.now().subtract(Duration(days: defaulter.daysOverdue)),
        isPaymentPending: true,
        dueAmount: defaulter.amountDue,
        phone: defaulter.phone,
        notes: 'Udhaar Rs. ${AppSettings.formatAmount(defaulter.amountDue)}',
      );
    }

    showDialog(
      context: context,
      builder: (ctx) => CollectPaymentDialog(initialMember: member),
    ).then((_) => _fetchLiveData());
  }

  Future<void> _exportReport(String type) async {
    if (_isExporting) return;
    setState(() {
      _isExporting = true;
      _exportingType = type;
    });

    try {
      final report = _report;
      final udhaarList = _getCombinedUdhaarList(report);
      final totalUdhaar = _getLiveTotalUdhaar(udhaarList);
      final effectiveRevenue = _revenueA;

      final ExportResult result;
      if (type == 'csv') {
        result = await ExportService.instance.exportAnalyticsCsv(
          report: report,
          effectiveRevenue: effectiveRevenue,
          udhaarList: udhaarList,
          totalUdhaar: totalUdhaar,
          expenses: _expensesListA,
          payments: _paymentsListA,
          totalExpenses: _expensesA,
          netBalance: _netA,
          dateRangeLabel: _formatRangeLabel(_startDateA, _endDateA),
        );
      } else {
        result = await ExportService.instance.exportAnalyticsPdf(
          report: report,
          effectiveRevenue: effectiveRevenue,
          udhaarList: udhaarList,
          totalUdhaar: totalUdhaar,
          expenses: _expensesListA,
          payments: _paymentsListA,
          totalExpenses: _expensesA,
          netBalance: _netA,
          dateRangeLabel: _formatRangeLabel(_startDateA, _endDateA),
        );
      }

      if (!mounted) return;
      setState(() {
        _isExporting = false;
        _exportingType = '';
      });

      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.clearSnackBars();
      messenger?.showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFF1B1B20),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 4),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(
              color: result.success ? AppColors.success : AppColors.error,
              width: 1.2,
            ),
          ),
          content: Row(
            children: [
              Icon(
                result.success ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                color: result.success ? AppColors.success : AppColors.error,
                size: 20,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      result.success
                          ? '⚡ ${type.toUpperCase()} Report saved: ${result.fileName}'
                          : result.message,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                    if (result.success) ...[
                      const SizedBox(height: 2),
                      const Text(
                        'Saved to Downloads & opened in default app',
                        style: TextStyle(color: AppColors.textSecondary, fontSize: 11),
                      ),
                    ],
                  ],
                ),
              ),
              if (result.success) ...[
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () => ExportService.instance.revealInFolder(result.filePath),
                  child: const Text(
                    'Show in Folder',
                    style: TextStyle(color: AppColors.primary, fontWeight: FontWeight.bold, fontSize: 12),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _isExporting = false;
          _exportingType = '';
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(backgroundColor: AppColors.error, content: Text('Export failed: $e')),
        );
      }
    }
  }

  // --- ADD / EDIT EXPENSE MODAL ---
  void _showAddExpenseDialog({Map<String, dynamic>? editItem}) {
    final titleController = TextEditingController(text: editItem?['title'] ?? '');
    final amountController = TextEditingController(
      text: editItem != null ? (editItem['amount'] as num).toDouble().toStringAsFixed(0) : '',
    );
    final notesController = TextEditingController(text: editItem?['notes'] ?? '');

    final configuredMethods = AppSettings.instance.paymentMethods.isNotEmpty
        ? AppSettings.instance.paymentMethods
        : ['Cash'];
    String selectedMethod = editItem?['payment_method'] ?? configuredMethods.first;
    if (!configuredMethods.contains(selectedMethod)) {
      selectedMethod = configuredMethods.first;
    }

    DateTime expenseDate = editItem != null && editItem['expense_date'] != null
        ? (DateTime.tryParse(editItem['expense_date'].toString()) ?? DateTime.now())
        : DateTime.now();

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) {
          return AlertDialog(
            backgroundColor: AppColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: const BorderSide(color: AppColors.border),
            ),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.warning.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(Icons.receipt_long_rounded, color: AppColors.warning, size: 20),
                ),
                const SizedBox(width: 12),
                Text(
                  editItem != null ? 'Edit Expense' : 'Add Daily Gym Expense',
                  style: const TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.bold, fontSize: 18),
                ),
              ],
            ),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Title / Description', style: TextStyle(color: AppColors.textSecondary, fontSize: 12, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    TextField(
                      controller: titleController,
                      style: const TextStyle(color: AppColors.textPrimary),
                      decoration: InputDecoration(
                        hintText: 'e.g. Electric Bill, Trainer Salary, Cleaning Supplies',
                        hintStyle: const TextStyle(color: AppColors.textMuted, fontSize: 13),
                        filled: true,
                        fillColor: AppColors.background,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: AppColors.border)),
                      ),
                    ),
                    const SizedBox(height: 14),

                    Row(
                      children: [
                        Expanded(
                          flex: 6,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Amount (PKR)', style: TextStyle(color: AppColors.textSecondary, fontSize: 12, fontWeight: FontWeight.w600)),
                              const SizedBox(height: 6),
                              TextField(
                                controller: amountController,
                                keyboardType: TextInputType.number,
                                style: const TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.bold),
                                decoration: InputDecoration(
                                  prefixText: 'Rs. ',
                                  prefixStyle: const TextStyle(color: AppColors.primary, fontWeight: FontWeight.bold),
                                  hintText: '0',
                                  filled: true,
                                  fillColor: AppColors.background,
                                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: AppColors.border)),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          flex: 5,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Expense Date', style: TextStyle(color: AppColors.textSecondary, fontSize: 12, fontWeight: FontWeight.w600)),
                              const SizedBox(height: 6),
                              OutlinedButton.icon(
                                onPressed: () async {
                                  final d = await showDatePicker(
                                    context: context,
                                    initialDate: expenseDate,
                                    firstDate: DateTime(2020),
                                    lastDate: DateTime(2035),
                                  );
                                  if (d != null) {
                                    setModalState(() => expenseDate = d);
                                  }
                                },
                                icon: const Icon(Icons.calendar_today_rounded, size: 14, color: AppColors.primary),
                                label: Text(
                                  _displayDate(_formatDate(expenseDate)),
                                  style: const TextStyle(color: AppColors.primary, fontWeight: FontWeight.bold, fontSize: 12),
                                ),
                                style: OutlinedButton.styleFrom(
                                  side: const BorderSide(color: AppColors.border),
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 15),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    const Text('Payment Method', style: TextStyle(color: AppColors.textSecondary, fontSize: 12, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: configuredMethods.map((m) {
                        final isSel = selectedMethod == m;
                        return ChoiceChip(
                          avatar: isSel ? const Icon(Icons.check, size: 14, color: Colors.black) : null,
                          label: Text(m),
                          selected: isSel,
                          selectedColor: AppColors.primary,
                          backgroundColor: AppColors.background,
                          labelStyle: TextStyle(
                            color: isSel ? Colors.black : AppColors.textSecondary,
                            fontWeight: isSel ? FontWeight.bold : FontWeight.w500,
                            fontSize: 12,
                          ),
                          onSelected: (_) => setModalState(() => selectedMethod = m),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 14),

                    const Text('Additional Notes (Optional)', style: TextStyle(color: AppColors.textSecondary, fontSize: 12, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    TextField(
                      controller: notesController,
                      style: const TextStyle(color: AppColors.textPrimary),
                      maxLines: 2,
                      decoration: InputDecoration(
                        hintText: 'Vendor name, invoice number, receipt details...',
                        hintStyle: const TextStyle(color: AppColors.textMuted, fontSize: 12),
                        filled: true,
                        fillColor: AppColors.background,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: AppColors.border)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel', style: TextStyle(color: AppColors.textSecondary)),
              ),
              ElevatedButton.icon(
                onPressed: () async {
                  final title = titleController.text.trim();
                  final amount = double.tryParse(amountController.text.trim()) ?? 0.0;
                  if (title.isEmpty || amount <= 0) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(backgroundColor: AppColors.error, content: Text('Please enter a valid title and amount')),
                    );
                    return;
                  }

                  final messenger = ScaffoldMessenger.of(context);
                  Navigator.pop(ctx);
                  bool ok = false;
                  if (editItem != null) {
                    final expId = int.tryParse(editItem['id'].toString()) ?? 0;
                    ok = await ApiService.instance.updateExpense(
                      expId,
                      title: title,
                      category: 'General',
                      amount: amount,
                      paymentMethod: selectedMethod,
                      notes: notesController.text.trim(),
                      expenseDate: _formatDate(expenseDate),
                    );
                  } else {
                    ok = await ApiService.instance.createExpense(
                      title: title,
                      category: 'General',
                      amount: amount,
                      paymentMethod: selectedMethod,
                      notes: notesController.text.trim(),
                      expenseDate: _formatDate(expenseDate),
                    );
                  }

                  if (ok) {
                    _fetchLiveData();
                    messenger.showSnackBar(
                      SnackBar(
                        backgroundColor: AppColors.success,
                        content: Text(editItem != null ? 'Expense updated successfully!' : 'Expense recorded successfully!'),
                      ),
                    );
                  } else {
                    messenger.showSnackBar(
                      const SnackBar(backgroundColor: AppColors.error, content: Text('Failed to save expense to server.')),
                    );
                  }
                },
                icon: const Icon(Icons.check, size: 16, color: Colors.black),
                label: Text(editItem != null ? 'Update Expense' : 'Save Expense', style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
                style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary),
              ),
            ],
          );
        },
      ),
    );
  }



  void _confirmDeleteExpense(String id, String title) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Delete Expense Record?', style: TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.bold)),
        content: Text('Are you sure you want to delete "$title"? This will update your ledger balance.', style: const TextStyle(color: AppColors.textSecondary)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel', style: TextStyle(color: AppColors.textSecondary))),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(ctx);
              final expId = int.tryParse(id) ?? 0;
              final ok = await ApiService.instance.deleteExpense(expId);
              if (ok) {
                _fetchLiveData();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(backgroundColor: AppColors.success, content: Text('Expense deleted')));
                }
              }
            },
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.error),
            child: const Text('Delete', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    final udhaarList = _getCombinedUdhaarList(report);
    final totalUdhaar = _getLiveTotalUdhaar(udhaarList);
    final effectiveRevenue = _revenueA;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 26.0, vertical: 22.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── TOP HEADER (TITLE & ACTION BUTTONS) ──
            _buildUnifiedHeader(report, effectiveRevenue, totalUdhaar, udhaarList),
            const SizedBox(height: 18),

            // ── TAB BAR (TIMEFRAME, DAILY EXPENSES, UDHAAR & DEFAULTERS) ──
            Container(
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.border),
              ),
              child: TabBar(
                controller: _tabController,
                indicatorColor: AppColors.primary,
                indicatorWeight: 3,
                indicatorSize: TabBarIndicatorSize.tab,
                labelColor: AppColors.primary,
                unselectedLabelColor: AppColors.textSecondary,
                labelStyle: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                tabs: [
                  Tab(
                    icon: Icon(_isComparisonMode ? Icons.compare_arrows_rounded : Icons.calendar_today_rounded, size: 18),
                    text: _isComparisonMode ? 'Timeframe Comparison' : 'Timeframe',
                  ),
                  Tab(
                    icon: const Icon(Icons.receipt_long_rounded, size: 18),
                    text: 'Daily Expenses (${_expensesListA.length})',
                  ),
                  Tab(
                    icon: const Icon(Icons.warning_amber_rounded, size: 18),
                    text: 'Udhaar & Defaulters (${udhaarList.length})',
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),

            // ── SUB-TAB CONTENT ──
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 250),
              child: _buildCurrentTabContent(report, effectiveRevenue, totalUdhaar, udhaarList),
            ),
          ],
        ),
      ),
    );
  }

  // ── 1. UNIFIED HEADER WITH ACTION BUTTONS ──
  Widget _buildUnifiedHeader(
    MonthlyAnalyticsReport report,
    double effectiveRevenue,
    double totalUdhaar,
    List<DefaulterRecord> udhaarList,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          // Title & Subtitle
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: const BoxDecoration(
                  color: AppColors.primary,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(color: AppColors.primary, blurRadius: 6, spreadRadius: 1),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        'Analytics & Ledger Hub',
                        style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                          fontSize: 22,
                        ),
                      ),
                      if (_isLoading) ...[
                        const SizedBox(width: 10),
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.primary),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  const Text(
                    'Unified Financial Performance, Timeframe Comparison & Operational Ledger',
                    style: TextStyle(color: AppColors.textSecondary, fontSize: 12, fontWeight: FontWeight.w500),
                  ),
                ],
              ),
            ],
          ),

          // Action Buttons: + Add Expense, CSV, PDF
          Row(
            children: [
              ElevatedButton.icon(
                onPressed: () => _showAddExpenseDialog(),
                icon: const Icon(Icons.add_rounded, size: 16, color: Colors.white),
                label: const Text('Add Expense', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12.5)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFE65100),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                ),
              ),
              const SizedBox(width: 8),

              OutlinedButton.icon(
                onPressed: _isExporting ? null : () => _exportReport('csv'),
                icon: _isExporting && _exportingType == 'csv'
                    ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.primary))
                    : const Icon(Icons.table_chart_outlined, color: AppColors.primary, size: 15),
                label: const Text('CSV', style: TextStyle(color: AppColors.primary, fontWeight: FontWeight.bold, fontSize: 12.5)),
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: AppColors.primary),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                ),
              ),
              const SizedBox(width: 8),

              ElevatedButton.icon(
                onPressed: _isExporting ? null : () => _exportReport('pdf'),
                icon: _isExporting && _exportingType == 'pdf'
                    ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black))
                    : const Icon(Icons.picture_as_pdf_outlined, color: Colors.black, size: 15),
                label: const Text('PDF', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 12.5)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── 2. EXECUTIVE KPI CARDS ──
  Widget _buildExecutiveKpiCards({
    required double rangeRevenue,
    required double rangeExpenses,
    required double rangeNet,
    required double totalUdhaar,
    required int udhaarCount,
    required MonthlyAnalyticsReport report,
  }) {
    final isNetPositive = rangeNet >= 0;
    final revMethods = _getPaymentMethodTotals(_paymentsListA);
    final expMethods = _getExpenseMethodTotals(_expensesListA);
    final revEquation = _formatSourceEquation(revMethods, rangeRevenue);
    final expEquation = _formatSourceEquation(expMethods, rangeExpenses);
    final marginEquation = _formatMarginEquation(rangeRevenue, rangeExpenses, rangeNet);
    final channelNet = _formatMarginChannelBreakdown(revMethods, expMethods);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isNarrow = constraints.maxWidth < 1050;
        return Column(
          children: [
            // Row 1: 3 Financial Performance Cards with Exact Payment Source Formulas & Options Badges
            if (isNarrow)
              Column(
                children: [
                  _buildFinancialFormulaCard(
                    title: 'Timeframe Revenue',
                    totalValue: 'Rs. ${AppSettings.formatAmount(rangeRevenue)}',
                    formulaText: revEquation,
                    channelBreakdown: revMethods,
                    subtitle: '${_paymentsListA.length} payments received in this timeframe',
                    icon: Icons.account_balance_wallet_rounded,
                    accentColor: AppColors.primary,
                    isPositive: true,
                    badgeText: 'Total Inflow',
                  ),
                  const SizedBox(height: 12),
                  _buildFinancialFormulaCard(
                    title: 'Timeframe Expenses',
                    totalValue: 'Rs. ${AppSettings.formatAmount(rangeExpenses)}',
                    formulaText: expEquation,
                    channelBreakdown: expMethods,
                    subtitle: '${_expensesListA.length} expense items recorded in this timeframe',
                    icon: Icons.receipt_long_rounded,
                    accentColor: const Color(0xFFFFA726),
                    isPositive: false,
                    badgeText: 'Total Outflow',
                  ),
                  const SizedBox(height: 12),
                  _buildFinancialFormulaCard(
                    title: 'Net Profit Margin',
                    totalValue: '${isNetPositive ? "+" : "-"} Rs. ${AppSettings.formatAmount(rangeNet.abs())}',
                    formulaText: marginEquation,
                    subtitle: 'Channels: $channelNet',
                    icon: isNetPositive ? Icons.trending_up_rounded : Icons.trending_down_rounded,
                    accentColor: isNetPositive ? AppColors.success : AppColors.error,
                    isPositive: isNetPositive,
                    badgeText: isNetPositive ? 'Profitable' : 'Deficit',
                  ),
                ],
              )
            else
              Row(
                children: [
                  Expanded(
                    child: _buildFinancialFormulaCard(
                      title: 'Timeframe Revenue',
                      totalValue: 'Rs. ${AppSettings.formatAmount(rangeRevenue)}',
                      formulaText: revEquation,
                      channelBreakdown: revMethods,
                      subtitle: '${_paymentsListA.length} payments received in this timeframe',
                      icon: Icons.account_balance_wallet_rounded,
                      accentColor: AppColors.primary,
                      isPositive: true,
                      badgeText: 'Total Inflow',
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _buildFinancialFormulaCard(
                      title: 'Timeframe Expenses',
                      totalValue: 'Rs. ${AppSettings.formatAmount(rangeExpenses)}',
                      formulaText: expEquation,
                      channelBreakdown: expMethods,
                      subtitle: '${_expensesListA.length} expense items recorded in this timeframe',
                      icon: Icons.receipt_long_rounded,
                      accentColor: const Color(0xFFFFA726),
                      isPositive: false,
                      badgeText: 'Total Outflow',
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _buildFinancialFormulaCard(
                      title: 'Net Profit Margin',
                      totalValue: '${isNetPositive ? "+" : "-"} Rs. ${AppSettings.formatAmount(rangeNet.abs())}',
                      formulaText: marginEquation,
                      subtitle: 'Channels: $channelNet',
                      icon: isNetPositive ? Icons.trending_up_rounded : Icons.trending_down_rounded,
                      accentColor: isNetPositive ? AppColors.success : AppColors.error,
                      isPositive: isNetPositive,
                      badgeText: isNetPositive ? 'Profitable' : 'Deficit',
                    ),
                  ),
                ],
              ),
          ],
        );
      },
    );
  }

  Widget _buildFinancialFormulaCard({
    required String title,
    required String totalValue,
    required String formulaText,
    required String subtitle,
    required IconData icon,
    required Color accentColor,
    required bool isPositive,
    String? badgeText,
    Map<String, double>? channelBreakdown,
  }) {
    return Card(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18.0, vertical: 16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: accentColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(icon, color: accentColor, size: 18),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      title,
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                if (badgeText != null)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: (isPositive ? AppColors.success : AppColors.error).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: (isPositive ? AppColors.success : AppColors.error).withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      badgeText,
                      style: TextStyle(
                        color: isPositive ? AppColors.success : AppColors.error,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                totalValue,
                style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 23,
                  fontWeight: FontWeight.bold,
                  letterSpacing: -0.5,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.border),
              ),
              child: Row(
                children: [
                  Icon(Icons.functions_rounded, size: 15, color: accentColor),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      formulaText,
                      style: TextStyle(
                        color: accentColor,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            if (channelBreakdown != null && channelBreakdown.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: channelBreakdown.entries.map((e) {
                  final isNonZero = e.value > 0;
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: isNonZero ? accentColor.withValues(alpha: 0.12) : AppColors.background,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: isNonZero ? accentColor.withValues(alpha: 0.35) : AppColors.border,
                      ),
                    ),
                    child: Text(
                      '${AppSettings.formatAmount(e.value)} in ${e.key}',
                      style: TextStyle(
                        color: isNonZero ? AppColors.textPrimary : AppColors.textMuted,
                        fontSize: 10.5,
                        fontWeight: isNonZero ? FontWeight.bold : FontWeight.w500,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
            const SizedBox(height: 8),
            Text(
              subtitle,
              style: const TextStyle(color: AppColors.textSecondary, fontSize: 11),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  // ── 3. SUB-TAB VIEW DISPATCHER ──
  Widget _buildCurrentTabContent(
    MonthlyAnalyticsReport report,
    double effectiveRevenue,
    double totalUdhaar,
    List<DefaulterRecord> udhaarList,
  ) {
    switch (_tabController.index) {
      case 0:
        return _buildTimeframeComparisonTab(report);
      case 1:
        return _buildExpensesTab();
      case 2:
        return _buildUdhaarTab(udhaarList, totalUdhaar);
      default:
        return const SizedBox();
    }
  }

  // ── SINGLE TIMEFRAME OVERVIEW (SIMPLE SELECTION MODE) ──
  Widget _buildSingleTimeframeView(MonthlyAnalyticsReport report) {
    final effectiveRevenue = _revenueA;
    final effectiveExpenses = _expensesA;
    final effectiveNet = _revenueA - effectiveExpenses;
    final revMethodsA = _getPaymentMethodTotals(_paymentsListA);
    final expMethodsA = _getExpenseMethodTotals(_expensesListA);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Timeframe Presets & Custom Picker Control Bar
        Card(
          color: AppColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: AppColors.border),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                // Presets & Date Picker
                Expanded(
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ...['Today', 'Yesterday', 'This Week', 'This Month', 'Last 30 Days'].map((preset) {
                        final isSel = _activePresetA == preset;
                        return InkWell(
                          onTap: () => _applyPresetA(preset),
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: isSel ? AppColors.primary : AppColors.background,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: isSel ? AppColors.primary : AppColors.border),
                            ),
                            child: Text(
                              preset,
                              style: TextStyle(
                                color: isSel ? Colors.black : AppColors.textSecondary,
                                fontWeight: isSel ? FontWeight.bold : FontWeight.w500,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        );
                      }),

                      InkWell(
                        onTap: _pickCustomRangeA,
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: _activePresetA == 'Custom' ? AppColors.primary.withValues(alpha: 0.15) : AppColors.background,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: _activePresetA == 'Custom' ? AppColors.primary : AppColors.border,
                              width: _activePresetA == 'Custom' ? 1.5 : 1,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.calendar_month_rounded, color: AppColors.primary, size: 16),
                              const SizedBox(width: 8),
                              Text(
                                _formatRangeLabel(_startDateA, _endDateA),
                                style: const TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.bold, fontSize: 12.5),
                              ),
                              const SizedBox(width: 6),
                              const Icon(Icons.keyboard_arrow_down_rounded, color: AppColors.textSecondary, size: 18),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(width: 12),

                // Compare with another period button
                ElevatedButton.icon(
                  onPressed: () {
                    setState(() {
                      _isComparisonMode = true;
                    });
                  },
                  icon: const Icon(Icons.compare_arrows_rounded, size: 16, color: Colors.black),
                  label: const Text('Compare Timeframes', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 12.5)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 18),

        // 3 Executive Financial Cards
        _buildExecutiveKpiCards(
          rangeRevenue: effectiveRevenue,
          rangeExpenses: effectiveExpenses,
          rangeNet: effectiveNet,
          totalUdhaar: _getLiveTotalUdhaar(_getCombinedUdhaarList(report)),
          udhaarCount: _getCombinedUdhaarList(report).length,
          report: report,
        ),
        const SizedBox(height: 20),

        // Single Timeframe Performance Chart & Payment Channels Breakdown Row
        LayoutBuilder(
          builder: (context, constraints) {
            final isNarrow = constraints.maxWidth < 1050;
            if (isNarrow) {
              return Column(
                children: [
                  _buildSingleBarChartCard(),
                  const SizedBox(height: 18),
                  _buildSinglePaymentSourcesCard(revMethodsA, expMethodsA),
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 6, child: _buildSingleBarChartCard()),
                const SizedBox(width: 18),
                Expanded(flex: 6, child: _buildSinglePaymentSourcesCard(revMethodsA, expMethodsA)),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildSingleBarChartCard() {
    final maxVal = [_revenueA, _expensesA, _netA.abs()].reduce((a, b) => a > b ? a : b);
    final double maxY = maxVal <= 0 ? 30.0 : ((maxVal * 1.25) / 1000).ceil() * 1.0;
    final double interval = (maxY / 5).clamp(1.0, 500.0);

    return Card(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(22.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Financial Performance Breakdown', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: AppColors.textPrimary)),
                    const SizedBox(height: 4),
                    Text('Inflow, outflow, and net balance for ${_formatRangeLabel(_startDateA, _endDateA)}', style: const TextStyle(color: AppColors.textSecondary, fontSize: 12)),
                  ],
                ),
                Row(
                  children: [
                    _buildChartLegend('Revenue', AppColors.primary),
                    const SizedBox(width: 12),
                    _buildChartLegend('Expenses', const Color(0xFFFFA726)),
                    const SizedBox(width: 12),
                    _buildChartLegend('Net Profit', _netA >= 0 ? AppColors.success : AppColors.error),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 24),

            SizedBox(
              height: 240,
              child: BarChart(
                BarChartData(
                  alignment: BarChartAlignment.spaceAround,
                  maxY: maxY,
                  minY: 0,
                  barTouchData: BarTouchData(
                    enabled: true,
                    touchTooltipData: BarTouchTooltipData(
                      getTooltipItem: (group, groupIndex, rod, rodIndex) {
                        final catName = groupIndex == 0 ? 'Revenue (Inflow)' : (groupIndex == 1 ? 'Expenses (Outflow)' : 'Net Profit');
                        final valRs = (rod.toY * 1000).toDouble();
                        return BarTooltipItem(
                          '$catName\nRs. ${AppSettings.formatAmount(valRs)}',
                          const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 11),
                        );
                      },
                    ),
                  ),
                  titlesData: FlTitlesData(
                    show: true,
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        getTitlesWidget: (value, meta) {
                          final idx = value.toInt();
                          final label = idx == 0 ? 'Total Revenue' : (idx == 1 ? 'Total Expenses' : 'Net Margin');
                          return Padding(
                            padding: const EdgeInsets.only(top: 8.0),
                            child: Text(label, style: const TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.bold, fontSize: 12)),
                          );
                        },
                      ),
                    ),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 55,
                        interval: interval,
                        getTitlesWidget: (value, meta) {
                          if (value == 0) return const SizedBox();
                          return Text('Rs. ${value.toInt()}k', style: const TextStyle(color: AppColors.textSecondary, fontSize: 11));
                        },
                      ),
                    ),
                    topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  ),
                  gridData: FlGridData(
                    show: true,
                    drawVerticalLine: false,
                    horizontalInterval: interval,
                    getDrawingHorizontalLine: (value) => const FlLine(color: AppColors.border, strokeWidth: 1),
                  ),
                  borderData: FlBorderData(show: false),
                  barGroups: [
                    BarChartGroupData(
                      x: 0,
                      barRods: [
                        BarChartRodData(
                          toY: (_revenueA / 1000).clamp(0, maxY),
                          color: AppColors.primary,
                          width: 32,
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ],
                    ),
                    BarChartGroupData(
                      x: 1,
                      barRods: [
                        BarChartRodData(
                          toY: (_expensesA / 1000).clamp(0, maxY),
                          color: const Color(0xFFFFA726),
                          width: 32,
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ],
                    ),
                    BarChartGroupData(
                      x: 2,
                      barRods: [
                        BarChartRodData(
                          toY: (_netA.abs() / 1000).clamp(0, maxY),
                          color: _netA >= 0 ? AppColors.success : AppColors.error,
                          width: 32,
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSinglePaymentSourcesCard(Map<String, double> revA, Map<String, double> expA) {
    final allMethods = {
      ...AppSettings.instance.paymentMethods,
      ...revA.keys,
      ...expA.keys,
    }.toList();
    allMethods.sort();

    return Card(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(22.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Row(
                  children: [
                    Icon(Icons.account_balance_wallet_rounded, color: AppColors.primary, size: 20),
                    SizedBox(width: 8),
                    Text(
                      'Payment Sources & Inflow / Outflow',
                      style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold, color: AppColors.textPrimary),
                    ),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Text('Channel Breakdown', style: TextStyle(color: AppColors.primary, fontSize: 11, fontWeight: FontWeight.bold)),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Detailed revenue inflow, expense outflow, and net balance by payment channel',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
            ),
            const SizedBox(height: 16),

            if (allMethods.isEmpty)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 40),
                alignment: Alignment.center,
                child: const Text('No payment methods configured', style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: allMethods.length,
                  separatorBuilder: (context, index) => const Divider(color: AppColors.border, height: 14),
                  itemBuilder: (context, idx) {
                    final method = allMethods[idx];
                    final inAmt = revA[method] ?? 0.0;
                    final outAmt = expA[method] ?? 0.0;
                    final netAmt = inAmt - outAmt;

                    return Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: Row(
                            children: [
                              const Icon(Icons.payment_rounded, size: 14, color: AppColors.textSecondary),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  method,
                                  style: const TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.bold, fontSize: 12.5),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          flex: 4,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                inAmt > 0 ? '${AppSettings.formatAmount(inAmt)} in $method' : 'Rs. 0 In',
                                style: TextStyle(color: inAmt > 0 ? AppColors.success : AppColors.textMuted, fontSize: 11.5, fontWeight: FontWeight.bold),
                              ),
                              Text(
                                outAmt > 0 ? '${AppSettings.formatAmount(outAmt)} Out' : 'Rs. 0 Out',
                                style: const TextStyle(color: AppColors.textSecondary, fontSize: 10.5),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: (netAmt >= 0 ? AppColors.success : AppColors.error).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: (netAmt >= 0 ? AppColors.success : AppColors.error).withValues(alpha: 0.3),
                            ),
                          ),
                          child: Text(
                            'Net: ${netAmt >= 0 ? "+" : ""}${AppSettings.formatAmount(netAmt)}',
                            style: TextStyle(
                              color: netAmt >= 0 ? AppColors.success : AppColors.error,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ──────────────────────────────────────────────────────────────────────────
  // ── TAB 0: TIMEFRAME & COMPARISON ──
  // ──────────────────────────────────────────────────────────────────────────
  Widget _buildTimeframeComparisonTab(MonthlyAnalyticsReport report) {
    if (!_isComparisonMode) {
      return _buildSingleTimeframeView(report);
    }

    final revDiff = _revenueA - _revenueB;
    final expDiff = _expensesA - _expensesB;
    final netDiff = _netA - _netB;

    final revPct = _revenueB > 0 ? ((revDiff / _revenueB) * 100) : 0.0;
    final expPct = _expensesB > 0 ? ((expDiff / _expensesB) * 100) : 0.0;
    final netPct = _netB.abs() > 0 ? ((netDiff / _netB.abs()) * 100) : 0.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Comparison Controller Header Card
        Card(
          color: AppColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: AppColors.border),
          ),
          child: Padding(
            padding: const EdgeInsets.all(20.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.compare_arrows_rounded, color: AppColors.primary, size: 22),
                        SizedBox(width: 10),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Dual-Timeframe Financial Comparison',
                              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: AppColors.textPrimary),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Compare revenue, operational overhead, and net margins across two distinct date ranges side-by-side.',
                              style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                            ),
                          ],
                        ),
                      ],
                    ),

                    Row(
                      children: [
                        // Quick Comparison Presets Dropdown
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                          decoration: BoxDecoration(
                            color: AppColors.background,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: AppColors.primary.withValues(alpha: 0.5)),
                          ),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<String>(
                              value: _comparisonPreset,
                              dropdownColor: AppColors.surface,
                              icon: const Icon(Icons.keyboard_arrow_down_rounded, color: AppColors.primary),
                              style: const TextStyle(color: AppColors.primary, fontWeight: FontWeight.bold, fontSize: 13),
                              items: [
                                'This Month vs Last Month',
                                'This Week vs Last Week',
                                'Today vs Yesterday',
                                'Last 30 Days vs Prior 30 Days',
                                'Custom',
                              ].map((p) => DropdownMenuItem(value: p, child: Text(p))).toList(),
                              onChanged: (val) {
                                if (val != null) _applyComparisonPreset(val);
                              },
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),

                        OutlinedButton.icon(
                          onPressed: () => setState(() => _isComparisonMode = false),
                          icon: const Icon(Icons.close_rounded, size: 15, color: AppColors.textSecondary),
                          label: const Text('Exit Comparison', style: TextStyle(color: AppColors.textSecondary, fontWeight: FontWeight.bold, fontSize: 12)),
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(color: AppColors.border),
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                const Divider(color: AppColors.border, height: 1),
                const SizedBox(height: 16),

                // Side-by-Side Date Range Pickers (Timeframe A vs Timeframe B)
                Row(
                  children: [
                    // Timeframe A Banner
                    Expanded(
                      child: InkWell(
                        onTap: _pickCustomRangeA,
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: AppColors.primary.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: AppColors.primary.withValues(alpha: 0.4), width: 1.2),
                          ),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: AppColors.primary.withValues(alpha: 0.2),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Icon(Icons.event_note_rounded, color: AppColors.primary, size: 20),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('Timeframe A (Primary Period)', style: TextStyle(color: AppColors.primary, fontSize: 11, fontWeight: FontWeight.bold)),
                                    const SizedBox(height: 2),
                                    Text(
                                      _formatRangeLabel(_startDateA, _endDateA),
                                      style: const TextStyle(color: AppColors.textPrimary, fontSize: 13.5, fontWeight: FontWeight.bold),
                                    ),
                                  ],
                                ),
                              ),
                              const Icon(Icons.edit_calendar_rounded, color: AppColors.primary, size: 16),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),

                    const Icon(Icons.arrow_forward_rounded, color: AppColors.textMuted, size: 20),
                    const SizedBox(width: 16),

                    // Timeframe B Banner
                    Expanded(
                      child: InkWell(
                        onTap: _pickCustomRangeB,
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: const Color(0xFF42A5F5).withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: const Color(0xFF42A5F5).withValues(alpha: 0.4), width: 1.2),
                          ),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF42A5F5).withValues(alpha: 0.2),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Icon(Icons.history_rounded, color: Color(0xFF42A5F5), size: 20),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('Timeframe B (Baseline Period)', style: TextStyle(color: Color(0xFF42A5F5), fontSize: 11, fontWeight: FontWeight.bold)),
                                    const SizedBox(height: 2),
                                    Text(
                                      _formatRangeLabel(_startDateB, _endDateB),
                                      style: const TextStyle(color: AppColors.textPrimary, fontSize: 13.5, fontWeight: FontWeight.bold),
                                    ),
                                  ],
                                ),
                              ),
                              const Icon(Icons.edit_calendar_rounded, color: Color(0xFF42A5F5), size: 16),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 18),

        // 3 Key Side-by-Side Comparison Metric Cards with Source Breakdown Equations
        Builder(
          builder: (context) {
            final revMethodsA = _getPaymentMethodTotals(_paymentsListA);
            final expMethodsA = _getExpenseMethodTotals(_expensesListA);
            final revMethodsB = _getPaymentMethodTotals(_paymentsListB);
            final expMethodsB = _getExpenseMethodTotals(_expensesListB);

            final revEqA = _formatSourceEquation(revMethodsA, _revenueA);
            final revEqB = _formatSourceEquation(revMethodsB, _revenueB);
            final expEqA = _formatSourceEquation(expMethodsA, _expensesA);
            final expEqB = _formatSourceEquation(expMethodsB, _expensesB);
            final netEqA = _formatMarginEquation(_revenueA, _expensesA, _netA);
            final netEqB = _formatMarginEquation(_revenueB, _expensesB, _netB);

            return Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: _buildComparisonMetricCard(
                        title: 'Revenue Comparison',
                        valueA: _revenueA,
                        valueB: _revenueB,
                        detailA: revEqA,
                        detailB: revEqB,
                        diff: revDiff,
                        percent: revPct,
                        icon: Icons.account_balance_wallet_rounded,
                        isRevenueOrProfit: true,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: _buildComparisonMetricCard(
                        title: 'Operating Expenses',
                        valueA: _expensesA,
                        valueB: _expensesB,
                        detailA: expEqA,
                        detailB: expEqB,
                        diff: expDiff,
                        percent: expPct,
                        icon: Icons.receipt_long_rounded,
                        isRevenueOrProfit: false,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: _buildComparisonMetricCard(
                        title: 'Net Profit Margin',
                        valueA: _netA,
                        valueB: _netB,
                        detailA: netEqA,
                        detailB: netEqB,
                        diff: netDiff,
                        percent: netPct,
                        icon: Icons.insights_rounded,
                        isRevenueOrProfit: true,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),

                // Side-by-Side Comparative Bar Chart & Payment Source Matrix Row
                LayoutBuilder(
                  builder: (context, constraints) {
                    final isNarrow = constraints.maxWidth < 1050;
                    if (isNarrow) {
                      return Column(
                        children: [
                          _buildComparisonBarChartCard(),
                          const SizedBox(height: 16),
                          _buildPaymentSourceComparisonCard(
                            revA: revMethodsA,
                            expA: expMethodsA,
                            revB: revMethodsB,
                            expB: expMethodsB,
                          ),
                        ],
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(flex: 7, child: _buildComparisonBarChartCard()),
                        const SizedBox(width: 16),
                        Expanded(
                          flex: 5,
                          child: _buildPaymentSourceComparisonCard(
                            revA: revMethodsA,
                            expA: expMethodsA,
                            revB: revMethodsB,
                            expB: expMethodsB,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  // Side-by-Side Metric Card with Variance & Delta Pill
  Widget _buildComparisonMetricCard({
    required String title,
    required double valueA,
    required double valueB,
    required String detailA,
    required String detailB,
    required double diff,
    required double percent,
    required IconData icon,
    required bool isRevenueOrProfit,
  }) {
    // For expenses: lower is better (diff < 0 is good)
    // For revenue/profit: higher is better (diff > 0 is good)
    final isGood = isRevenueOrProfit ? diff >= 0 : diff <= 0;
    final color = isGood ? AppColors.success : AppColors.error;

    return Card(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(title, style: const TextStyle(color: AppColors.textSecondary, fontSize: 13, fontWeight: FontWeight.bold)),
                Icon(icon, color: AppColors.primary, size: 18),
              ],
            ),
            const SizedBox(height: 14),

            // Timeframe A vs Timeframe B side by side
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Period A', style: TextStyle(color: AppColors.primary, fontSize: 11, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 2),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'Rs. ${AppSettings.formatAmount(valueA)}',
                          style: const TextStyle(color: AppColors.textPrimary, fontSize: 17, fontWeight: FontWeight.bold),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(detailA, style: const TextStyle(color: AppColors.textSecondary, fontSize: 10.5)),
                    ],
                  ),
                ),
                Container(width: 1, height: 38, color: AppColors.border),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Period B', style: TextStyle(color: Color(0xFF42A5F5), fontSize: 11, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 2),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'Rs. ${AppSettings.formatAmount(valueB)}',
                          style: const TextStyle(color: AppColors.textSecondary, fontSize: 17, fontWeight: FontWeight.bold),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(detailB, style: const TextStyle(color: AppColors.textMuted, fontSize: 10.5)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),

            // Delta Badge
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: color.withValues(alpha: 0.35)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(diff >= 0 ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, size: 13, color: color),
                  const SizedBox(width: 4),
                  Text(
                    '${diff >= 0 ? "+" : "-"} Rs. ${AppSettings.formatAmount(diff.abs())} (${percent.abs().toStringAsFixed(1)}%)',
                    style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.bold),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Side-by-Side Comparison Bar Chart
  Widget _buildComparisonBarChartCard() {
    final maxVal = [_revenueA, _revenueB, _expensesA, _expensesB, _netA.abs(), _netB.abs()].reduce((a, b) => a > b ? a : b);
    final double maxY = maxVal <= 0 ? 30.0 : ((maxVal * 1.2) / 1000).ceil() * 1.0;
    final double interval = (maxY / 5).clamp(1.0, 500.0);

    return Card(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(22.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Comparative Performance Chart', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: AppColors.textPrimary)),
                    SizedBox(height: 4),
                    Text('Direct side-by-side comparison across Revenue, Expenses & Net Profit', style: TextStyle(color: AppColors.textSecondary, fontSize: 12)),
                  ],
                ),
                Row(
                  children: [
                    _buildChartLegend('Timeframe A', AppColors.primary),
                    const SizedBox(width: 14),
                    _buildChartLegend('Timeframe B', const Color(0xFF42A5F5)),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 24),

            SizedBox(
              height: 240,
              child: BarChart(
                BarChartData(
                  alignment: BarChartAlignment.spaceAround,
                  maxY: maxY,
                  minY: 0,
                  barTouchData: BarTouchData(
                    enabled: true,
                    touchTooltipData: BarTouchTooltipData(
                      getTooltipItem: (group, groupIndex, rod, rodIndex) {
                        final catName = groupIndex == 0 ? 'Revenue' : (groupIndex == 1 ? 'Expenses' : 'Net Margin');
                        final periodName = rodIndex == 0 ? 'Timeframe A' : 'Timeframe B';
                        final valRs = (rod.toY * 1000).toDouble();
                        return BarTooltipItem(
                          '$catName ($periodName)\nRs. ${AppSettings.formatAmount(valRs)}',
                          const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 11),
                        );
                      },
                    ),
                  ),
                  titlesData: FlTitlesData(
                    show: true,
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        getTitlesWidget: (value, meta) {
                          final idx = value.toInt();
                          final label = idx == 0 ? 'Total Revenue' : (idx == 1 ? 'Total Expenses' : 'Net Profit');
                          return Padding(
                            padding: const EdgeInsets.only(top: 8.0),
                            child: Text(label, style: const TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.bold, fontSize: 12)),
                          );
                        },
                      ),
                    ),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 55,
                        interval: interval,
                        getTitlesWidget: (value, meta) {
                          if (value == 0) return const SizedBox();
                          return Text('Rs. ${value.toInt()}k', style: const TextStyle(color: AppColors.textSecondary, fontSize: 11));
                        },
                      ),
                    ),
                    topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                  ),
                  gridData: FlGridData(
                    show: true,
                    drawVerticalLine: false,
                    horizontalInterval: interval,
                    getDrawingHorizontalLine: (value) => const FlLine(color: AppColors.border, strokeWidth: 1),
                  ),
                  borderData: FlBorderData(show: false),
                  barGroups: [
                    // Group 0: Revenue (A vs B)
                    BarChartGroupData(
                      x: 0,
                      barRods: [
                        BarChartRodData(
                          toY: (_revenueA / 1000).clamp(0, maxY),
                          color: AppColors.primary,
                          width: 22,
                          borderRadius: BorderRadius.circular(5),
                        ),
                        BarChartRodData(
                          toY: (_revenueB / 1000).clamp(0, maxY),
                          color: const Color(0xFF42A5F5),
                          width: 22,
                          borderRadius: BorderRadius.circular(5),
                        ),
                      ],
                    ),
                    // Group 1: Expenses (A vs B)
                    BarChartGroupData(
                      x: 1,
                      barRods: [
                        BarChartRodData(
                          toY: (_expensesA / 1000).clamp(0, maxY),
                          color: AppColors.primary,
                          width: 22,
                          borderRadius: BorderRadius.circular(5),
                        ),
                        BarChartRodData(
                          toY: (_expensesB / 1000).clamp(0, maxY),
                          color: const Color(0xFF42A5F5),
                          width: 22,
                          borderRadius: BorderRadius.circular(5),
                        ),
                      ],
                    ),
                    // Group 2: Net Profit (A vs B)
                    BarChartGroupData(
                      x: 2,
                      barRods: [
                        BarChartRodData(
                          toY: (_netA / 1000).clamp(0, maxY),
                          color: AppColors.primary,
                          width: 22,
                          borderRadius: BorderRadius.circular(5),
                        ),
                        BarChartRodData(
                          toY: (_netB / 1000).clamp(0, maxY),
                          color: const Color(0xFF42A5F5),
                          width: 22,
                          borderRadius: BorderRadius.circular(5),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Payment Sources & Channels Comparison Card (Period A vs Period B)
  Widget _buildPaymentSourceComparisonCard({
    required Map<String, double> revA,
    required Map<String, double> expA,
    required Map<String, double> revB,
    required Map<String, double> expB,
  }) {
    final allMethods = {
      ...AppSettings.instance.paymentMethods,
      ...revA.keys,
      ...expA.keys,
      ...revB.keys,
      ...expB.keys,
    }.toList();
    allMethods.sort();

    return Card(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(22.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Row(
                  children: [
                    Icon(Icons.account_balance_wallet_rounded, color: AppColors.primary, size: 20),
                    SizedBox(width: 8),
                    Text(
                      'Payment Sources & Inflow/Outflow',
                      style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold, color: AppColors.textPrimary),
                    ),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Text('Sources Breakdown', style: TextStyle(color: AppColors.primary, fontSize: 11, fontWeight: FontWeight.bold)),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Detailed side-by-side revenue inflow, expense outflow, and net balance by payment channel',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
            ),
            const SizedBox(height: 16),

            if (allMethods.isEmpty)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 40),
                alignment: Alignment.center,
                child: const Text('No transactions recorded in either timeframe', style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: allMethods.length,
                  separatorBuilder: (context, index) => const Divider(color: AppColors.border, height: 14),
                  itemBuilder: (context, idx) {
                    final method = allMethods[idx];
                    final inA = revA[method] ?? 0.0;
                    final outA = expA[method] ?? 0.0;
                    final netA = inA - outA;

                    final inB = revB[method] ?? 0.0;
                    final outB = expB[method] ?? 0.0;
                    final netB = inB - outB;

                    final diffNet = netA - netB;

                    return Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: Row(
                            children: [
                              const Icon(Icons.payment_rounded, size: 14, color: AppColors.textSecondary),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  method,
                                  style: const TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.bold, fontSize: 12.5),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          flex: 4,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(inA > 0 ? 'A: ${AppSettings.formatAmount(inA)} in $method' : 'A: Rs. 0 In', style: TextStyle(color: inA > 0 ? AppColors.primary : AppColors.textMuted, fontSize: 11, fontWeight: FontWeight.bold)),
                              Text(outA > 0 ? '${AppSettings.formatAmount(outA)} Out (Net: ${netA >= 0 ? "+" : ""}${AppSettings.formatAmount(netA)})' : 'Rs. 0 Out', style: const TextStyle(color: AppColors.textSecondary, fontSize: 10)),
                            ],
                          ),
                        ),
                        Expanded(
                          flex: 4,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(inB > 0 ? 'B: ${AppSettings.formatAmount(inB)} in $method' : 'B: Rs. 0 In', style: TextStyle(color: inB > 0 ? const Color(0xFF42A5F5) : AppColors.textMuted, fontSize: 11, fontWeight: FontWeight.bold)),
                              Text(outB > 0 ? '${AppSettings.formatAmount(outB)} Out (Net: ${netB >= 0 ? "+" : ""}${AppSettings.formatAmount(netB)})' : 'Rs. 0 Out', style: const TextStyle(color: AppColors.textMuted, fontSize: 10)),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: (diffNet >= 0 ? AppColors.success : AppColors.error).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            '${diffNet >= 0 ? "+" : ""}${AppSettings.formatAmount(diffNet)}',
                            style: TextStyle(
                              color: diffNet >= 0 ? AppColors.success : AppColors.error,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ──────────────────────────────────────────────────────────────────────────
  // ── TAB 1: DAILY EXPENSES TABLE ──
  // ──────────────────────────────────────────────────────────────────────────
  Widget _buildExpensesTab() {
    final filtered = _expensesListA.where((exp) {
      final t = (exp['title'] ?? '').toString().toLowerCase();
      final n = (exp['notes'] ?? '').toString().toLowerCase();
      final m = (exp['payment_method'] ?? '').toString().toLowerCase();
      return _expenseSearch.isEmpty ||
          t.contains(_expenseSearch.toLowerCase()) ||
          n.contains(_expenseSearch.toLowerCase()) ||
          m.contains(_expenseSearch.toLowerCase());
    }).toList();

    return Card(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: AppColors.border)),
      child: Padding(
        padding: const EdgeInsets.all(22.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  flex: 5,
                  child: TextField(
                    onChanged: (val) => setState(() => _expenseSearch = val),
                    style: const TextStyle(color: AppColors.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search, color: AppColors.textSecondary, size: 18),
                      hintText: 'Search expenses by title, method, or note...',
                      hintStyle: const TextStyle(color: AppColors.textMuted, fontSize: 13),
                      filled: true,
                      fillColor: AppColors.background,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: AppColors.border)),
                    ),
                  ),
                ),
                const Spacer(),

                ElevatedButton.icon(
                  onPressed: () => _showAddExpenseDialog(),
                  icon: const Icon(Icons.add, size: 16, color: Colors.white),
                  label: const Text('Add Expense', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                  style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFE65100)),
                ),
              ],
            ),
            const SizedBox(height: 18),

            if (filtered.isEmpty)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 48),
                alignment: Alignment.center,
                child: const Column(
                  children: [
                    Icon(Icons.receipt_long_rounded, color: AppColors.textMuted, size: 40),
                    SizedBox(height: 12),
                    Text('No Expenses Found', style: TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.bold, fontSize: 15)),
                    SizedBox(height: 4),
                    Text('No expense records match your active search and date range filters.', style: TextStyle(color: AppColors.textSecondary, fontSize: 12)),
                  ],
                ),
              )
            else
              Table(
                columnWidths: const {
                  0: FlexColumnWidth(1.6),
                  1: FlexColumnWidth(4.5),
                  2: FlexColumnWidth(2.2),
                  3: FlexColumnWidth(2.2),
                  4: FlexColumnWidth(1.5),
                },
                defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                children: [
                  TableRow(
                    decoration: const BoxDecoration(
                      border: Border(bottom: BorderSide(color: AppColors.border, width: 1.2)),
                    ),
                    children: [
                      _buildTableHeaderCell('Date'),
                      _buildTableHeaderCell('Description / Title'),
                      _buildTableHeaderCell('Payment Method'),
                      _buildTableHeaderCell('Amount', alignRight: true),
                      _buildTableHeaderCell('Actions', alignRight: true),
                    ],
                  ),
                  ...filtered.map((exp) {
                    final amt = (exp['amount'] as num?)?.toDouble() ?? 0.0;
                    final id = exp['id'].toString();
                    final method = (exp['payment_method'] ?? 'Cash').toString();

                    return TableRow(
                      decoration: const BoxDecoration(
                        border: Border(bottom: BorderSide(color: AppColors.border, width: 0.6)),
                      ),
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12.0),
                          child: Text(_displayDate(exp['expense_date'] ?? exp['date'] ?? ''), style: const TextStyle(color: AppColors.textSecondary, fontSize: 12)),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12.0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(exp['title'] ?? '', style: const TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.bold, fontSize: 13.5)),
                              if ((exp['notes'] ?? '').toString().isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2.0),
                                  child: Text(exp['notes'] ?? '', style: const TextStyle(color: AppColors.textSecondary, fontSize: 11)),
                                ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12.0),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: AppColors.primary.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: AppColors.primary.withValues(alpha: 0.3)),
                              ),
                              child: Text(method, style: const TextStyle(color: AppColors.primary, fontWeight: FontWeight.bold, fontSize: 12)),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12.0),
                          child: Text('Rs. ${AppSettings.formatAmount(amt)}', textAlign: TextAlign.right, style: const TextStyle(color: Color(0xFFFFA726), fontWeight: FontWeight.bold, fontSize: 13.5)),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12.0),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              IconButton(
                                icon: const Icon(Icons.edit_rounded, size: 16, color: AppColors.primary),
                                tooltip: 'Edit Expense',
                                onPressed: () => _showAddExpenseDialog(editItem: exp),
                              ),
                              IconButton(
                                icon: const Icon(Icons.delete_outline_rounded, size: 16, color: AppColors.error),
                                tooltip: 'Delete Expense',
                                onPressed: () => _confirmDeleteExpense(id, exp['title'] ?? 'Expense'),
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  }),
                ],
              ),
          ],
        ),
      ),
    );
  }

  // ──────────────────────────────────────────────────────────────────────────
  // ── TAB 2: UDHAAR & DEFAULTERS RECOVERY ──
  // ──────────────────────────────────────────────────────────────────────────
  Widget _buildUdhaarTab(List<DefaulterRecord> udhaarList, double totalUdhaar) {
    final filtered = udhaarList.where((d) {
      if (_defaulterSearch.isEmpty) return true;
      final q = _defaulterSearch.toLowerCase();
      return d.name.toLowerCase().contains(q) || d.id.toLowerCase().contains(q) || d.phone.contains(q);
    }).toList();

    return Card(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: AppColors.border)),
      child: Padding(
        padding: const EdgeInsets.all(22.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  flex: 5,
                  child: TextField(
                    onChanged: (val) => setState(() => _defaulterSearch = val),
                    style: const TextStyle(color: AppColors.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search, color: AppColors.textSecondary, size: 18),
                      hintText: 'Search defaulters by name or phone...',
                      hintStyle: const TextStyle(color: AppColors.textMuted, fontSize: 13),
                      filled: true,
                      fillColor: AppColors.background,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: AppColors.border)),
                    ),
                  ),
                ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: AppColors.warning.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppColors.warning.withValues(alpha: 0.4)),
                  ),
                  child: Text('Total Outstanding: Rs. ${AppSettings.formatAmount(totalUdhaar)}', style: const TextStyle(color: AppColors.warning, fontWeight: FontWeight.bold, fontSize: 13)),
                ),
              ],
            ),
            const SizedBox(height: 18),

            if (filtered.isEmpty)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 48),
                alignment: Alignment.center,
                child: const Column(
                  children: [
                    Icon(Icons.check_circle_outline_rounded, color: AppColors.success, size: 40),
                    SizedBox(height: 12),
                    Text('Zero Pending Udhaar!', style: TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.bold, fontSize: 15)),
                    SizedBox(height: 4),
                    Text('All member accounts are fully settled.', style: TextStyle(color: AppColors.textSecondary, fontSize: 12)),
                  ],
                ),
              )
            else
              Table(
                columnWidths: const {
                  0: FlexColumnWidth(1.2),
                  1: FlexColumnWidth(2.8),
                  2: FlexColumnWidth(2.0),
                  3: FlexColumnWidth(1.8),
                  4: FlexColumnWidth(1.6),
                  5: FlexColumnWidth(2.0),
                  6: FlexColumnWidth(2.0),
                },
                defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                children: [
                  TableRow(
                    decoration: const BoxDecoration(
                      border: Border(bottom: BorderSide(color: AppColors.border, width: 1.2)),
                    ),
                    children: [
                      _buildTableHeaderCell('Member ID'),
                      _buildTableHeaderCell('Name'),
                      _buildTableHeaderCell('Phone'),
                      _buildTableHeaderCell('Plan Tier'),
                      _buildTableHeaderCell('Status'),
                      _buildTableHeaderCell('Pending (PKR)', alignRight: true),
                      _buildTableHeaderCell('Action', alignRight: true),
                    ],
                  ),
                  ...filtered.map((d) {
                    final statusLabel = d.daysOverdue > 0 ? '${d.daysOverdue} days overdue' : 'Pending Fee';
                    return TableRow(
                      decoration: const BoxDecoration(
                        border: Border(bottom: BorderSide(color: AppColors.border, width: 0.6)),
                      ),
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12.0),
                          child: Text(d.id, style: const TextStyle(color: AppColors.primary, fontWeight: FontWeight.bold, fontSize: 12)),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12.0),
                          child: Text(d.name, style: const TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.bold, fontSize: 13)),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12.0),
                          child: Text(d.phone, style: const TextStyle(color: AppColors.textSecondary, fontSize: 12)),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12.0),
                          child: Text(d.plan, style: const TextStyle(color: AppColors.textSecondary, fontSize: 12)),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12.0),
                          child: Text(statusLabel, style: TextStyle(color: d.daysOverdue > 0 ? AppColors.error : AppColors.warning, fontSize: 11.5, fontWeight: FontWeight.w600)),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12.0),
                          child: Text('Rs. ${AppSettings.formatAmount(d.amountDue)}', textAlign: TextAlign.right, style: const TextStyle(color: AppColors.warning, fontWeight: FontWeight.bold, fontSize: 13.5)),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12.0),
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: ElevatedButton(
                              onPressed: () => _openCollectDialog(d),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppColors.primary,
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                              ),
                              child: const Text('Collect', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 11.5)),
                            ),
                          ),
                        ),
                      ],
                    );
                  }),
                ],
              ),
          ],
        ),
      ),
    );
  }

  // ── HELPER WIDGETS & METHODS ──
  Widget _buildTableHeaderCell(String text, {bool alignRight = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10.0),
      child: Text(
        text,
        textAlign: alignRight ? TextAlign.right : TextAlign.left,
        style: const TextStyle(color: AppColors.textSecondary, fontWeight: FontWeight.bold, fontSize: 12),
      ),
    );
  }

  Widget _buildChartLegend(String label, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 10, height: 10, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(color: AppColors.textSecondary, fontSize: 11, fontWeight: FontWeight.w600)),
      ],
    );
  }
}
