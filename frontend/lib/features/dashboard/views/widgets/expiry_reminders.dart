import 'dart:async';
import 'package:flutter/material.dart';
import 'package:gym_system/core/constants/app_settings.dart';
import 'package:gym_system/core/theme/colors.dart';
import 'package:gym_system/core/services/api_service.dart';
import 'package:gym_system/features/members/providers/members_provider.dart';

class ReminderItem {
  final String id;
  final String name;
  final String phone;
  final String plan;
  final DateTime expiryDate;

  /// 'idle' | 'queued' | 'sending' | 'sent'
  String queueState;
  double? activeDelaySec;
  DateTime? queuedAt;
  DateTime? sentAt;
  String sentChannel;

  ReminderItem({
    required this.id,
    required this.name,
    required this.phone,
    required this.plan,
    required this.expiryDate,
    this.queueState = 'idle',
    this.activeDelaySec,
    this.queuedAt,
    this.sentAt,
    this.sentChannel = 'WhatsApp',
  });

  bool get hasValidPhone {
    if (phone.trim().isEmpty) return false;
    final clean = phone.replaceAll(RegExp(r'\D'), '');
    return clean.length >= 7 && clean != '0000000' && clean != '3000000000';
  }

  bool get isSent => queueState == 'sent';
  bool get isQueued => queueState == 'queued';
  bool get isSending => queueState == 'sending';
  int get daysRemaining => expiryDate.difference(DateTime.now()).inDays;
  bool get isExpired => expiryDate.isBefore(DateTime.now());
}

class ExpiryRemindersWidget extends StatefulWidget {
  const ExpiryRemindersWidget({super.key});

  @override
  State<ExpiryRemindersWidget> createState() => _ExpiryRemindersWidgetState();
}

class _ExpiryRemindersWidgetState extends State<ExpiryRemindersWidget> {
  final MembersProvider _membersProvider = MembersProvider.instance;
  List<ReminderItem> _reminders = [];
  Timer? _livePollTimer;
  int _totalBatchQueued = 0;
  int _batchSentCount = 0;

  @override
  void initState() {
    super.initState();
    _initData();
    _membersProvider.addListener(_onMembersUpdated);
    AppSettings.instance.addListener(_onSettingsUpdated);
    // Check if backend already has active queue items on load
    _syncLiveQueueFromServer();
    _startLiveQueuePolling();
  }

  @override
  void dispose() {
    _livePollTimer?.cancel();
    _membersProvider.removeListener(_onMembersUpdated);
    AppSettings.instance.removeListener(_onSettingsUpdated);
    super.dispose();
  }

  void _onSettingsUpdated() {
    if (mounted) setState(() {});
  }

  bool _isToday(DateTime? dt) {
    if (dt == null) return false;
    final local = dt.toLocal();
    final now = DateTime.now();
    return local.year == now.year && local.month == now.month && local.day == now.day;
  }

  DateTime? _parseTimestamp(dynamic raw) {
    if (raw == null) return null;
    final s = raw.toString().trim();
    if (s.isEmpty) return null;
    final normalized = s.contains('T') ? s : '${s.replaceFirst(' ', 'T')}Z';
    return DateTime.tryParse(normalized)?.toLocal();
  }

  String _normalizePhone(String raw) {
    var clean = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (clean.startsWith('03')) {
      clean = '92${clean.substring(1)}';
    }
    return clean;
  }

  void _onMembersUpdated() {
    if (!mounted) return;
    // Preserve existing queue/sent states when member list updates
    final existingStates = <String, ReminderItem>{
      for (final r in _reminders) r.id: r,
    };
    setState(() {
      _initData(preserveFrom: existingStates);
    });
  }

  void _initData({Map<String, ReminderItem>? preserveFrom}) {
    final members = _membersProvider.allMembers;
    final dueMembers = members.where((m) {
      if (m.isVisitor || m.isDeactivated) return false;
      final days = m.expiryDate.difference(DateTime.now()).inDays;
      return m.isPaymentPending || m.isExpired || days <= 7;
    }).toList();

    if (dueMembers.isNotEmpty) {
      _reminders = dueMembers.map((m) {
        final prev = preserveFrom?[m.id];
        final cleanPhone = (m.phone ?? '').trim();
        return ReminderItem(
          id: m.id,
          name: m.name,
          phone: cleanPhone,
          plan: m.plan,
          expiryDate: m.expiryDate,
          queueState: prev?.queueState ?? 'idle',
          activeDelaySec: prev?.activeDelaySec,
          queuedAt: prev?.queuedAt,
          sentAt: prev?.sentAt,
          sentChannel: prev?.sentChannel ?? 'WhatsApp',
        );
      }).toList();
    } else {
      _reminders = [];
    }

    // Preserve any member already marked as sent today so they remain in Sent tab for reference for that day
    if (preserveFrom != null) {
      for (final prev in preserveFrom.values) {
        if (prev.isSent && _isToday(prev.sentAt)) {
          final existingIdx = _reminders.indexWhere((r) => r.id == prev.id);
          if (existingIdx != -1) {
            _reminders[existingIdx] = prev;
          } else {
            _reminders.add(prev);
          }
        }
      }
    }
  }

  List<ReminderItem> get _pendingList =>
      _reminders.where((r) => r.queueState != 'sent' && r.queueState != 'cooldown').toList();

  List<ReminderItem> get _sentList {
    final list = _reminders.where((r) => r.queueState == 'sent' && _isToday(r.sentAt)).toList();
    list.sort((a, b) =>
        (b.sentAt ?? DateTime.now()).compareTo(a.sentAt ?? DateTime.now()));
    return list;
  }

  bool get _hasActiveQueue =>
      _reminders.any((r) => r.queueState == 'queued' || r.queueState == 'sending');

  ReminderItem? get _currentlySendingItem {
    for (final r in _reminders) {
      if (r.queueState == 'sending') return r;
    }
    for (final r in _reminders) {
      if (r.queueState == 'queued') return r;
    }
    return null;
  }

  String _buildMessageForItem(ReminderItem item) {
    final settings = AppSettings.instance;
    final dateStr = item.expiryDate.toIso8601String().split('T')[0];
    final template = item.isExpired ? settings.templateExpired : settings.templateDue;
    return settings.renderTemplate(template, {
      'name': item.name,
      'plan': item.plan,
      'expiry_date': dateStr,
      'id': item.id,
    });
  }

  Future<void> _sendAllReminders() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (!AppSettings.instance.sendExpiryAlert) {
      messenger?.clearSnackBars();
      messenger?.showSnackBar(
        const SnackBar(
          duration: Duration(seconds: 3),
          content: Text('Expiry Reminders are turned OFF in Settings. Toggle them ON in Settings to send alerts.'),
          backgroundColor: AppColors.warning,
        ),
      );
      Future.delayed(const Duration(seconds: 3), () => messenger?.hideCurrentSnackBar());
      return;
    }

    // 1. Check if WhatsApp is connected
    final waStatus = await ApiService.instance.getRealWhatsAppStatus();
    if (waStatus == null || waStatus['isConnected'] != true) {
      messenger?.clearSnackBars();
      messenger?.showSnackBar(
        const SnackBar(
          backgroundColor: AppColors.error,
          behavior: SnackBarBehavior.floating,
          content: Row(
            children: [
              Icon(Icons.wifi_off_rounded, color: Colors.white, size: 20),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'First connect the WhatsApp',
                  style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      );
      Future.delayed(const Duration(seconds: 4), () => messenger?.hideCurrentSnackBar());
      return;
    }

    // 2. Check daily limit
    final status = await ApiService.instance.getWhatsAppStatus();
    final sentToday = status?['sentTodayCount'] as int? ?? 0;
    final limit = (status?['settings']?['daily_limit'] as num?)?.toInt() ?? 150;
    if (sentToday >= limit) {
      messenger?.clearSnackBars();
      messenger?.showSnackBar(
        const SnackBar(
          backgroundColor: AppColors.error,
          behavior: SnackBarBehavior.floating,
          content: Row(
            children: [
              Icon(Icons.timer_off_rounded, color: Colors.white, size: 20),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Today message limit reached so try tomorrow',
                  style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      );
      Future.delayed(const Duration(seconds: 4), () => messenger?.hideCurrentSnackBar());
      return;
    }

    final idleItems = _reminders.where((r) => r.queueState == 'idle' && r.hasValidPhone).toList();
    if (idleItems.isEmpty) {
      messenger?.clearSnackBars();
      if (_hasActiveQueue) {
        messenger?.showSnackBar(
          const SnackBar(
            duration: Duration(seconds: 3),
            content: Text('Reminders are already in the live queue and sending!'),
            backgroundColor: AppColors.surfaceLight,
          ),
        );
      } else {
        messenger?.showSnackBar(
          const SnackBar(
            duration: Duration(seconds: 3),
            content: Text('No pending reminders with a valid phone number to dispatch.'),
            backgroundColor: AppColors.surfaceLight,
          ),
        );
      }
      Future.delayed(const Duration(seconds: 3), () => messenger?.hideCurrentSnackBar());
      return;
    }

    final now = DateTime.now();
    int enqueuedCount = 0;
    String? haltedError;

    setState(() {
      _totalBatchQueued = 0;
      _batchSentCount = 0;
    });

    // Enqueue each reminder with the user's customized template from Settings
    for (final item in idleItems) {
      final msg = _buildMessageForItem(item);
      final ok = await ApiService.instance.sendWhatsAppMessage(
        memberId: item.id,
        phone: item.phone,
        text: msg,
        type: 'expiry_alert',
      );

      if (ok) {
        enqueuedCount++;
        if (mounted) {
          setState(() {
            _totalBatchQueued = enqueuedCount;
            item.queueState = enqueuedCount == 1 ? 'sending' : 'queued';
            item.queuedAt = now;
          });
        }
      } else {
        final err = ApiService.instance.lastWhatsAppError ?? 'Failed to send message';
        final code = ApiService.instance.lastWhatsAppErrorCode;

        if (mounted) {
          setState(() {
            item.queueState = 'idle';
          });
        }

        if (code == 'WHATSAPP_DISCONNECTED' || err.toLowerCase().contains('connect')) {
          haltedError = 'First connect the WhatsApp';
          break;
        } else if (code == 'DAILY_LIMIT_REACHED' || err.toLowerCase().contains('limit')) {
          haltedError = 'Today message limit reached so try tomorrow';
          break;
        } else if (code == 'NETWORK_ERROR') {
          haltedError = 'Network error. Please check internet connection.';
          break;
        }
      }
    }

    if (enqueuedCount > 0) {
      _startLiveQueuePolling();
    }

    if (!mounted) return;
    messenger?.clearSnackBars();
    if (haltedError != null) {
      messenger?.showSnackBar(
        SnackBar(
          backgroundColor: AppColors.error,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 4),
          content: Row(
            children: [
              const Icon(Icons.error_outline_rounded, color: Colors.white, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  enqueuedCount > 0 ? '$haltedError ($enqueuedCount queued before stop)' : haltedError,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        ),
      );
      Future.delayed(const Duration(seconds: 4), () => messenger?.hideCurrentSnackBar());
      return;
    }

    messenger?.showSnackBar(
      SnackBar(
        backgroundColor: const Color(0xFF1B1B20),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: AppColors.primary, width: 1),
        ),
        content: Row(
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.primary),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '⚡ $enqueuedCount reminders added to Live Queue! Watch them move to Sent as each completes.',
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
    Future.delayed(const Duration(seconds: 3), () => messenger?.hideCurrentSnackBar());
  }

  Future<void> _sendSingle(ReminderItem item) async {
    final messenger = ScaffoldMessenger.maybeOf(context);

    if (!item.hasValidPhone) {
      messenger?.clearSnackBars();
      messenger?.showSnackBar(
        const SnackBar(
          duration: Duration(seconds: 3),
          content: Text('Member does not have a valid phone number. Cannot send WhatsApp reminder.'),
          backgroundColor: AppColors.warning,
        ),
      );
      Future.delayed(const Duration(seconds: 3), () => messenger?.hideCurrentSnackBar());
      return;
    }

    if (!AppSettings.instance.sendExpiryAlert) {
      messenger?.clearSnackBars();
      messenger?.showSnackBar(
        const SnackBar(
          duration: Duration(seconds: 3),
          content: Text('Expiry Reminders are turned OFF in Settings. Toggle them ON in Settings to send alerts.'),
          backgroundColor: AppColors.warning,
        ),
      );
      Future.delayed(const Duration(seconds: 3), () => messenger?.hideCurrentSnackBar());
      return;
    }
    if (item.queueState != 'idle') return;

    // Check WhatsApp connection
    final waStatus = await ApiService.instance.getRealWhatsAppStatus();
    if (waStatus == null || waStatus['isConnected'] != true) {
      messenger?.clearSnackBars();
      messenger?.showSnackBar(
        const SnackBar(
          backgroundColor: AppColors.error,
          behavior: SnackBarBehavior.floating,
          content: Text('First connect the WhatsApp'),
        ),
      );
      Future.delayed(const Duration(seconds: 4), () => messenger?.hideCurrentSnackBar());
      return;
    }

    // Check daily limit
    final status = await ApiService.instance.getWhatsAppStatus();
    final sentToday = status?['sentTodayCount'] as int? ?? 0;
    final limit = (status?['settings']?['daily_limit'] as num?)?.toInt() ?? 150;
    if (sentToday >= limit) {
      messenger?.clearSnackBars();
      messenger?.showSnackBar(
        const SnackBar(
          backgroundColor: AppColors.error,
          behavior: SnackBarBehavior.floating,
          content: Text('Today message limit reached so try tomorrow'),
        ),
      );
      Future.delayed(const Duration(seconds: 4), () => messenger?.hideCurrentSnackBar());
      return;
    }

    final now = DateTime.now();
    final anySending = _reminders.any((r) => r.queueState == 'sending');

    setState(() {
      if (!_hasActiveQueue) {
        _totalBatchQueued = 1;
        _batchSentCount = 0;
      } else {
        _totalBatchQueued++;
      }
      item.queueState = anySending ? 'queued' : 'sending';
      item.queuedAt = now;
    });

    final msg = _buildMessageForItem(item);
    final ok = await ApiService.instance.sendWhatsAppMessage(
      memberId: item.id,
      phone: item.phone,
      text: msg,
      type: 'expiry_alert',
    );

    if (!ok) {
      final err = ApiService.instance.lastWhatsAppError ?? 'Failed to send message';
      setState(() {
        item.queueState = 'idle';
      });
      messenger?.clearSnackBars();
      messenger?.showSnackBar(
        SnackBar(
          backgroundColor: AppColors.error,
          behavior: SnackBarBehavior.floating,
          content: Text(err),
        ),
      );
    }

    _startLiveQueuePolling();
  }

  void _startLiveQueuePolling() {
    _livePollTimer?.cancel();
    _livePollTimer = Timer.periodic(const Duration(milliseconds: 1200), (_) {
      _syncLiveQueueFromServer();
    });
  }

  Future<void> _syncLiveQueueFromServer() async {
    if (!mounted) return;

    try {
      final statusDataFuture = ApiService.instance.getWhatsAppStatus();
      final logsFuture = ApiService.instance.getWhatsAppLogs(limit: 60);

      final results = await Future.wait([statusDataFuture, logsFuture]);
      if (!mounted) return;

      final statusData = results[0] as Map<String, dynamic>?;
      final logsList = results[1] as List<Map<String, dynamic>>? ?? [];

      final currentTask = statusData?['currentTask'] as Map<String, dynamic>?;
      final recentQueue = (statusData?['recentQueue'] is List)
          ? List<Map<String, dynamic>>.from(statusData!['recentQueue'] as List)
          : <Map<String, dynamic>>[];

      final activeMemberId = currentTask?['memberId']?.toString();
      final activePhone = currentTask?['phone'] != null
          ? _normalizePhone(currentTask!['phone'].toString())
          : null;
      final activeDelay = (currentTask?['delaySec'] is num)
          ? (currentTask!['delaySec'] as num).toDouble()
          : null;

      // Merge all rows (recent queue + logs)
      final allRows = <Map<String, dynamic>>[...recentQueue, ...logsList];

      bool changed = false;

      // 1. Process existing reminders in widget
      for (final item in _reminders) {
        final itemPhoneNorm = _normalizePhone(item.phone);

        // Evaluate reminder history in this member's current expiry cycle (since expiryDate - 7 days)
        final cycleStart = item.expiryDate.subtract(const Duration(days: 7));
        final sentDatesInCycle = <DateTime>[];
        Map<String, dynamic>? matchedSentTodayRow;

        for (final row in allRows) {
          final rowStatus = row['status']?.toString().toLowerCase();
          if (rowStatus != 'sent') continue;
          final mType = (row['message_type'] ?? '').toString().toLowerCase();
          if (mType == 'welcome' || mType == 'payment_receipt' || mType == 'pass_card') continue;

          final rowMemberId = row['member_id']?.toString();
          final rowPhone = _normalizePhone(row['recipient_phone']?.toString() ?? '');

          if ((rowMemberId != null && rowMemberId == item.id) ||
              (rowPhone.isNotEmpty && rowPhone == itemPhoneNorm)) {
            final ts = _parseTimestamp(row['processed_at'] ?? row['sent_at'] ?? row['created_at']);
            if (ts != null) {
              if (_isToday(ts) && matchedSentTodayRow == null) {
                matchedSentTodayRow = row;
              }
              if (!ts.isBefore(cycleStart)) {
                sentDatesInCycle.add(ts);
              }
            }
          }
        }

        if (matchedSentTodayRow != null) {
          final ts = _parseTimestamp(matchedSentTodayRow['processed_at'] ?? matchedSentTodayRow['created_at']) ?? DateTime.now();
          if (item.queueState != 'sent' || item.sentAt != ts) {
            item.queueState = 'sent';
            item.sentAt = ts;
            item.sentChannel = 'WhatsApp';
            item.activeDelaySec = null;
            changed = true;
          }
          continue;
        }

        // If item was marked sent today in local session, preserve it
        if (item.queueState == 'sent' && _isToday(item.sentAt)) {
          continue;
        }

        // Deduplicate sent timestamps by calendar day to count distinct reminder stages
        sentDatesInCycle.sort((a, b) => a.compareTo(b));
        final distinctDays = <DateTime>[];
        final seenDayKeys = <String>{};
        for (final dt in sentDatesInCycle) {
          final key = '${dt.year}-${dt.month}-${dt.day}';
          if (seenDayKeys.add(key)) {
            distinctDays.add(DateTime(dt.year, dt.month, dt.day));
          }
        }

        // Check if this member is in a cooldown window between scheduled reminders:
        // Stage 1: Initial reminder (0 sent)
        // Stage 2: 3 days after 1st reminder (1 sent, daysSinceLast >= 3)
        // Stage 3: After 1 month (30 days expired) (2 sent, daysExpired >= 30 && daysSinceLast >= 3)
        // Stage 4: 3 days after 1-month reminder (3 sent, daysSinceLast >= 3)
        // After 4 reminders (or 60 days expired): auto-deactivated / completed
        final now = DateTime.now();
        final todayStart = DateTime(now.year, now.month, now.day);
        final expStart = DateTime(item.expiryDate.year, item.expiryDate.month, item.expiryDate.day);
        final daysExpired = todayStart.difference(expStart).inDays;

        if (daysExpired >= 60) {
          if (item.queueState != 'cooldown') {
            item.queueState = 'cooldown';
            changed = true;
          }
          continue;
        }

        if (distinctDays.isNotEmpty) {
          final stageCount = distinctDays.length;
          final lastSentDay = distinctDays.last;
          final daysSinceLastSent = todayStart.difference(lastSentDay).inDays;

          bool eligibleNow = false;
          if (stageCount == 1) {
            eligibleNow = daysSinceLastSent >= 3;
          } else if (stageCount == 2) {
            eligibleNow = daysExpired >= 30 && daysSinceLastSent >= 3;
          } else if (stageCount == 3) {
            eligibleNow = daysSinceLastSent >= 3;
          } else {
            eligibleNow = false;
          }

          if (!eligibleNow) {
            if (item.queueState != 'cooldown') {
              item.queueState = 'cooldown';
              item.sentAt = null;
              item.activeDelaySec = null;
              changed = true;
            }
            continue;
          } else if (item.queueState == 'cooldown' || item.queueState == 'sent') {
            item.queueState = 'idle';
            item.sentAt = null;
            item.activeDelaySec = null;
            changed = true;
          }
        } else if (item.queueState == 'sent' || item.queueState == 'cooldown') {
          item.queueState = 'idle';
          item.sentAt = null;
          item.activeDelaySec = null;
          changed = true;
        }

        // Check recentQueue for pending/queued state
        Map<String, dynamic>? matchedQueueRow;
        for (final q in recentQueue) {
          final qMemberId = q['member_id']?.toString();
          final qPhone = _normalizePhone(q['recipient_phone']?.toString() ?? '');
          if ((qMemberId != null && qMemberId == item.id) ||
              (qPhone.isNotEmpty && qPhone == itemPhoneNorm)) {
            matchedQueueRow = q;
            break;
          }
        }

        // Check if this item is currently the active task being delayed/sent
        final isCurrent = (activeMemberId != null && activeMemberId == item.id) ||
            (activePhone != null && activePhone.isNotEmpty && activePhone == itemPhoneNorm);

        if (isCurrent) {
          if (item.queueState != 'sending' || item.activeDelaySec != activeDelay) {
            item.queueState = 'sending';
            item.activeDelaySec = activeDelay;
            changed = true;
          }
        } else if (matchedQueueRow != null &&
            (matchedQueueRow['status'] == 'pending' || matchedQueueRow['status'] == 'processing')) {
          if (item.queueState != 'queued') {
            item.queueState = 'queued';
            item.activeDelaySec = null;
            changed = true;
          }
        } else if (item.queueState == 'sending' && currentTask != null) {
          item.queueState = 'queued';
          item.activeDelaySec = null;
          changed = true;
        }
      }

      // 2. Add any member who received a message today but isn't in _reminders
      final allMembers = _membersProvider.allMembers;
      for (final row in allRows) {
        final rowStatus = row['status']?.toString().toLowerCase();
        if (rowStatus != 'sent') continue;

        final ts = _parseTimestamp(row['processed_at'] ?? row['created_at']);
        if (!_isToday(ts)) continue;

        final rowMemberId = row['member_id']?.toString();
        final rowPhone = _normalizePhone(row['recipient_phone']?.toString() ?? '');

        final exists = _reminders.any((r) =>
            (rowMemberId != null && r.id == rowMemberId) ||
            (rowPhone.isNotEmpty && _normalizePhone(r.phone) == rowPhone));

        if (!exists) {
          // Find member in allMembers
          final mem = allMembers.where((m) =>
              (rowMemberId != null && m.id == rowMemberId) ||
              (rowPhone.isNotEmpty && _normalizePhone(m.phone ?? '') == rowPhone)).firstOrNull;

          if (mem != null) {
            _reminders.add(ReminderItem(
              id: mem.id,
              name: mem.name,
              phone: mem.phone ?? row['recipient_phone']?.toString() ?? '',
              plan: mem.plan,
              expiryDate: mem.expiryDate,
              queueState: 'sent',
              sentAt: ts ?? DateTime.now(),
              sentChannel: 'WhatsApp',
            ));
            changed = true;
          }
        }
      }

      // Detect mid-process halt: WhatsApp disconnected, daily limit reached, or queue cleared/idle on server
      final waEngineStatus = statusData?['status']?.toString().toLowerCase() ?? 'idle';
      final isWaConnected = statusData?['realWhatsApp']?['isConnected'] == true;
      final pendingCountServer = (statusData?['pendingCount'] as num?)?.toInt() ?? 0;
      final sentTodayServer = (statusData?['sentTodayCount'] as num?)?.toInt() ?? 0;
      final dailyLimitServer = (statusData?['settings']?['daily_limit'] as num?)?.toInt() ?? 150;
      final isPausedServer = statusData?['isPaused'] == true;
      final isHaltedMidBatch = !isWaConnected ||
          waEngineStatus == 'disconnected' ||
          sentTodayServer >= dailyLimitServer ||
          (isPausedServer && pendingCountServer == 0) ||
          (currentTask == null && pendingCountServer == 0);

      if (isHaltedMidBatch && _hasActiveQueue) {
        final bool hadActiveBefore = _hasActiveQueue;
        for (final item in _reminders) {
          if (item.queueState == 'queued' || item.queueState == 'sending') {
            item.queueState = 'idle';
            item.activeDelaySec = null;
            changed = true;
          }
        }
        if (hadActiveBefore && mounted) {
          final messenger = ScaffoldMessenger.maybeOf(context);
          if (!isWaConnected || waEngineStatus == 'disconnected') {
            messenger?.clearSnackBars();
            messenger?.showSnackBar(
              const SnackBar(
                backgroundColor: AppColors.error,
                behavior: SnackBarBehavior.floating,
                duration: Duration(seconds: 4),
                content: Text('WhatsApp disconnected — sending stopped. First connect the WhatsApp.'),
              ),
            );
          } else if (sentTodayServer >= dailyLimitServer) {
            messenger?.clearSnackBars();
            messenger?.showSnackBar(
              const SnackBar(
                backgroundColor: AppColors.error,
                behavior: SnackBarBehavior.floating,
                duration: Duration(seconds: 4),
                content: Text('Today message limit reached so try tomorrow'),
              ),
            );
          }
        }
      }

      // Ensure at least the first queued item shows 'sending' if worker is busy
      if (!_reminders.any((r) => r.queueState == 'sending')) {
        final firstQueued = _reminders.where((r) => r.queueState == 'queued').firstOrNull;
        if (firstQueued != null && currentTask != null) {
          firstQueued.queueState = 'sending';
          firstQueued.activeDelaySec = activeDelay;
          changed = true;
        }
      }

      if (changed && mounted) {
        setState(() {});
      }
    } catch (_) {
      // Never fake-mark messages as sent if the backend or internet is unreachable!
      if (_hasActiveQueue && mounted) {
        setState(() {
          for (final item in _reminders) {
            if (item.queueState == 'queued' || item.queueState == 'sending') {
              item.queueState = 'idle';
              item.activeDelaySec = null;
            }
          }
        });
      }
    }

    if (!_hasActiveQueue) {
      _livePollTimer?.cancel();
    }
  }

  @override
  Widget build(BuildContext context) {
    final pending = _pendingList;
    final sent = _sentList;
    final activeItem = _currentlySendingItem;
    final queuedItems = pending.where((r) => r.isQueued || r.isSending).toList();

    return Card(
      child: DefaultTabController(
        length: 2,
        child: Padding(
          padding: const EdgeInsets.all(18.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header Row with Title and Send Reminders button
              Row(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: AppColors.primary.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: AppColors.primary.withValues(alpha: 0.3)),
                          ),
                          child: const Icon(Icons.schedule_send_rounded, color: AppColors.primary, size: 20),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Expiry Reminders',
                                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                !AppSettings.instance.sendExpiryAlert
                                    ? 'Paused (Turned OFF in Settings)'
                                    : (_hasActiveQueue
                                        ? 'Live Anti-Ban Queue Active (${queuedItems.length} remaining)'
                                        : 'Automated Membership Retention'),
                                style: TextStyle(
                                  color: !AppSettings.instance.sendExpiryAlert
                                      ? AppColors.warning
                                      : (_hasActiveQueue ? AppColors.primary : AppColors.textMuted),
                                  fontSize: 11,
                                  fontWeight: (_hasActiveQueue || !AppSettings.instance.sendExpiryAlert)
                                      ? FontWeight.w600
                                      : FontWeight.normal,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  // Send Reminders Button (Yellow Theme)
                  ElevatedButton.icon(
                    onPressed: (_hasActiveQueue || !AppSettings.instance.sendExpiryAlert) ? null : _sendAllReminders,
                    icon: _hasActiveQueue
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.primary),
                          )
                        : Icon(
                            !AppSettings.instance.sendExpiryAlert ? Icons.notifications_off_rounded : Icons.send_rounded,
                            size: 14,
                            color: !AppSettings.instance.sendExpiryAlert ? AppColors.textMuted : Colors.black,
                          ),
                    label: Text(
                      !AppSettings.instance.sendExpiryAlert
                          ? 'Reminders Off'
                          : (_hasActiveQueue
                              ? 'In Queue (${queuedItems.length})'
                              : 'Send Reminders'),
                      style: TextStyle(
                        color: !AppSettings.instance.sendExpiryAlert
                            ? AppColors.textMuted
                            : (_hasActiveQueue ? AppColors.primary : Colors.black),
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      disabledBackgroundColor: AppColors.primary.withValues(alpha: 0.15),
                      foregroundColor: Colors.black,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ],
              ),

              // Live Active Sending Banner (shown when queue is processing)
              if (_hasActiveQueue && activeItem != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.primary.withValues(alpha: 0.4)),
                  ),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: AppColors.primary,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Sending to ${activeItem.phone} (${activeItem.name})...',
                              style: const TextStyle(
                                color: AppColors.textPrimary,
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              activeItem.activeDelaySec != null
                                  ? 'Anti-ban human delay (${activeItem.activeDelaySec}s) • Will move to Sent automatically'
                                  : 'Processing in WhatsApp queue • Moving to Sent dynamically...',
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 10.5,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      if (_totalBatchQueued > 0)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: AppColors.surface,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: AppColors.primary.withValues(alpha: 0.35)),
                          ),
                          child: Text(
                            '$_batchSentCount/$_totalBatchQueued Sent',
                            style: const TextStyle(
                              color: AppColors.primary,
                              fontWeight: FontWeight.bold,
                              fontSize: 10.5,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 12),
              // Tab Bar: Pending vs Sent
              Container(
                decoration: const BoxDecoration(
                  border: Border(bottom: BorderSide(color: AppColors.border, width: 1)),
                ),
                child: TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  labelPadding: const EdgeInsets.symmetric(horizontal: 16),
                  indicatorColor: AppColors.primary,
                  indicatorWeight: 2.5,
                  labelColor: AppColors.primary,
                  unselectedLabelColor: AppColors.textMuted,
                  tabs: [
                    Tab(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('Pending / Queue', style: TextStyle(fontWeight: FontWeight.w700)),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: pending.isNotEmpty
                                  ? AppColors.primary.withValues(alpha: 0.2)
                                  : AppColors.surfaceLight,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: pending.isNotEmpty ? AppColors.primary : AppColors.border,
                                width: 0.8,
                              ),
                            ),
                            child: Text(
                              '${pending.length}',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: pending.isNotEmpty ? AppColors.primary : AppColors.textMuted,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Tab(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('Sent', style: TextStyle(fontWeight: FontWeight.w700)),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: sent.isNotEmpty
                                  ? AppColors.success.withValues(alpha: 0.18)
                                  : AppColors.surfaceLight,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: sent.isNotEmpty ? AppColors.success : AppColors.border,
                                width: 0.8,
                              ),
                            ),
                            child: Text(
                              '${sent.length}',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: sent.isNotEmpty ? AppColors.success : AppColors.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              // Tab Views
              Expanded(
                child: TabBarView(
                  children: [
                    // --- PENDING / LIVE QUEUE TAB ---
                    pending.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.check_circle_outline_rounded, color: AppColors.success, size: 40),
                                const SizedBox(height: 10),
                                const Text(
                                  'All reminders sent!',
                                  style: TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.bold),
                                ),
                                const SizedBox(height: 4),
                                const Text(
                                  'Switch to the Sent tab to view delivered messages.',
                                  style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                                ),
                                const SizedBox(height: 12),
                                OutlinedButton(
                                  onPressed: () => setState(() => _initData()),
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                  ),
                                  child: const Text('Reset List', style: TextStyle(fontSize: 12)),
                                ),
                              ],
                            ),
                          )
                        : ListView.separated(
                            itemCount: pending.length,
                            separatorBuilder: (context, index) => const Divider(color: AppColors.border, height: 1),
                            itemBuilder: (context, index) {
                              final item = pending[index];
                              final isExpired = item.isExpired;
                              final days = item.daysRemaining.abs();
                              final statusText = isExpired
                                  ? (days == 0 ? 'Expired today' : 'Expired $days days ago')
                                  : (days == 0 ? 'Expires today' : 'Expires in $days days');
                              final statusColor = isExpired ? AppColors.error : AppColors.warning;
                              final queueIdx = queuedItems.indexOf(item);

                              return AnimatedContainer(
                                duration: const Duration(milliseconds: 250),
                                margin: const EdgeInsets.symmetric(vertical: 4.0),
                                padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 6.0),
                                decoration: BoxDecoration(
                                  color: item.isSending
                                      ? AppColors.primary.withValues(alpha: 0.08)
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(10),
                                  border: item.isSending
                                      ? Border.all(color: AppColors.primary.withValues(alpha: 0.45), width: 1)
                                      : null,
                                ),
                                child: Row(
                                  children: [
                                    CircleAvatar(
                                      radius: 18,
                                      backgroundColor: item.isSending
                                          ? AppColors.primary.withValues(alpha: 0.2)
                                          : AppColors.surfaceLight,
                                      child: item.isSending
                                          ? const SizedBox(
                                              width: 16,
                                              height: 16,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                                color: AppColors.primary,
                                              ),
                                            )
                                          : Text(
                                              item.name.isNotEmpty ? item.name[0] : 'M',
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                color: isExpired ? AppColors.error : AppColors.primary,
                                              ),
                                            ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Flexible(
                                                child: Text(
                                                  item.name,
                                                  style: const TextStyle(
                                                    fontWeight: FontWeight.bold,
                                                    color: AppColors.textPrimary,
                                                    fontSize: 14,
                                                  ),
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: statusColor.withValues(alpha: 0.12),
                                                  borderRadius: BorderRadius.circular(6),
                                                  border: Border.all(
                                                    color: statusColor.withValues(alpha: 0.4),
                                                    width: 0.8,
                                                  ),
                                                ),
                                                child: Text(
                                                  statusText,
                                                  style: TextStyle(
                                                    color: statusColor,
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 3),
                                          Row(
                                            children: [
                                              Icon(
                                                Icons.phone_iphone_rounded,
                                                size: 12,
                                                color: item.isSending ? AppColors.primary : AppColors.textMuted,
                                              ),
                                              const SizedBox(width: 4),
                                              Flexible(
                                                child: Text(
                                                  '${item.hasValidPhone ? item.phone : 'No Phone'} • ${item.plan}',
                                                  style: TextStyle(
                                                    color: item.isSending
                                                        ? AppColors.primary
                                                        : (item.hasValidPhone ? AppColors.textMuted : AppColors.textSecondary),
                                                    fontWeight: item.isSending
                                                        ? FontWeight.w700
                                                        : FontWeight.normal,
                                                    fontSize: 11,
                                                  ),
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    // Live State Action / Status Pill
                                    if (item.isSending)
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                        decoration: BoxDecoration(
                                          color: AppColors.primary.withValues(alpha: 0.18),
                                          borderRadius: BorderRadius.circular(8),
                                          border: Border.all(color: AppColors.primary),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const SizedBox(
                                              width: 11,
                                              height: 11,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 1.8,
                                                color: AppColors.primary,
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            Text(
                                              item.activeDelaySec != null
                                                  ? 'Sending (${item.activeDelaySec}s)'
                                                  : 'Sending...',
                                              style: const TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.bold,
                                                color: AppColors.primary,
                                              ),
                                            ),
                                          ],
                                        ),
                                      )
                                    else if (item.isQueued)
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                        decoration: BoxDecoration(
                                          color: AppColors.surfaceLight,
                                          borderRadius: BorderRadius.circular(8),
                                          border: Border.all(color: AppColors.warning.withValues(alpha: 0.5)),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const Icon(Icons.hourglass_top_rounded, size: 13, color: AppColors.warning),
                                            const SizedBox(width: 4),
                                            Text(
                                              queueIdx >= 0 ? 'In Queue (#${queueIdx + 1})' : 'In Queue',
                                              style: const TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.bold,
                                                color: AppColors.warning,
                                              ),
                                            ),
                                          ],
                                        ),
                                      )
                                    else if (!item.hasValidPhone)
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                                        decoration: BoxDecoration(
                                          color: AppColors.surfaceLight,
                                          borderRadius: BorderRadius.circular(8),
                                          border: Border.all(color: AppColors.border),
                                        ),
                                        child: const Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.phone_disabled_rounded, size: 12, color: AppColors.textMuted),
                                            SizedBox(width: 4),
                                            Text(
                                              'No Phone',
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: AppColors.textMuted,
                                              ),
                                            ),
                                          ],
                                        ),
                                      )
                                    else
                                      Tooltip(
                                        message: 'Send WhatsApp reminder',
                                        child: InkWell(
                                          onTap: () => _sendSingle(item),
                                          borderRadius: BorderRadius.circular(8),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                            decoration: BoxDecoration(
                                              color: AppColors.surfaceLight,
                                              borderRadius: BorderRadius.circular(8),
                                              border: Border.all(color: AppColors.primary.withValues(alpha: 0.5)),
                                            ),
                                            child: const Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(Icons.send_outlined, size: 13, color: AppColors.primary),
                                                SizedBox(width: 4),
                                                Text(
                                                  'Remind',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.bold,
                                                    color: AppColors.primary,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              );
                            },
                          ),

                    // --- SENT TAB ---
                    sent.isEmpty
                        ? const Center(
                            child: Text(
                              'No sent reminders logged yet.',
                              style: TextStyle(color: AppColors.textMuted, fontSize: 13),
                            ),
                          )
                        : ListView.separated(
                            itemCount: sent.length,
                            separatorBuilder: (context, index) => const Divider(color: AppColors.border, height: 1),
                            itemBuilder: (context, index) {
                              final item = sent[index];
                              final timeStr = item.sentAt != null
                                  ? (item.sentAt!.difference(DateTime.now()).inMinutes.abs() < 2
                                      ? 'Just now'
                                      : 'Today at ${item.sentAt!.hour.toString().padLeft(2, '0')}:${item.sentAt!.minute.toString().padLeft(2, '0')}')
                                  : 'Recently';

                              return Padding(
                                padding: const EdgeInsets.symmetric(vertical: 8.0),
                                child: Row(
                                  children: [
                                    CircleAvatar(
                                      radius: 18,
                                      backgroundColor: AppColors.success.withValues(alpha: 0.15),
                                      child: const Icon(
                                        Icons.mark_chat_read_rounded,
                                        size: 16,
                                        color: AppColors.success,
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            item.name,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              color: AppColors.textPrimary,
                                              fontSize: 14,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            '${item.phone} • ${item.plan}',
                                            style: const TextStyle(
                                              color: AppColors.textMuted,
                                              fontSize: 11,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Column(
                                      crossAxisAlignment: CrossAxisAlignment.end,
                                      children: [
                                        Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const Icon(Icons.done_all_rounded, size: 14, color: AppColors.success),
                                            const SizedBox(width: 4),
                                            Text(
                                              item.sentChannel,
                                              style: const TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.bold,
                                                color: AppColors.success,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          timeStr,
                                          style: const TextStyle(
                                            fontSize: 10,
                                            color: AppColors.textMuted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
