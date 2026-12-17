  import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';
import '../models/member_item.dart';
import '../models/attendance_record.dart';
import 'offline_storage_service.dart';

class ScanResultInfo {
  final bool isOnline;
  final bool isRecognized;
  final String status; // 'paid', 'due', 'expired', 'visitor', 'unrecognized'
  final String memberName;
  final String plan;
  final String expiryDate;
  final String qrToken;
  final double dueAmount;
  final Uint8List? visitorPhotoBytes;

  const ScanResultInfo({
    required this.isOnline,
    required this.isRecognized,
    required this.status,
    required this.memberName,
    required this.plan,
    required this.expiryDate,
    required this.qrToken,
    this.dueAmount = 0.0,
    this.visitorPhotoBytes,
  });

  bool get isGranted => status == 'paid';
  bool get isVisitor => status == 'visitor';
  bool get isDue => status == 'due';
  bool get isExpired => status == 'expired';
  bool get isAlreadyCheckedIn => status == 'already_checked_in';
  bool get requiresPhoto => (isVisitor || isDue || isExpired) && !isAlreadyCheckedIn;
}

class KioskSyncService extends ChangeNotifier {
  static final KioskSyncService instance = KioskSyncService._internal();
  KioskSyncService._internal();

  final OfflineStorageService _storage = OfflineStorageService.instance;

  final Set<String> _checkedInTokensToday = {};
  String _checkedInDateKey = '';

  String _todayDateKey() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  void _ensureTodayFresh() {
    final today = _todayDateKey();
    if (_checkedInDateKey != today) {
      _checkedInDateKey = today;
      _checkedInTokensToday.clear();
    }
  }

  bool isCheckedInToday(String token) {
    _ensureTodayFresh();
    final t = token.trim();
    if (t.isEmpty) return false;
    if (_checkedInTokensToday.contains(t) || _checkedInTokensToday.contains(t.toUpperCase())) {
      return true;
    }
    final cached = _storage.findMember(t);
    if (cached != null) {
      final id = cached.id.trim();
      final qr = cached.qrToken.trim();
      if ((id.isNotEmpty && (_checkedInTokensToday.contains(id) || _checkedInTokensToday.contains(id.toUpperCase()))) ||
          (qr.isNotEmpty && (_checkedInTokensToday.contains(qr) || _checkedInTokensToday.contains(qr.toUpperCase())))) {
        return true;
      }
    }
    return false;
  }

  void markCheckedInToday(String token, {String? memberId}) {
    _ensureTodayFresh();
    for (final raw in [token, memberId]) {
      final t = (raw ?? '').trim();
      if (t.isNotEmpty) {
        _checkedInTokensToday.add(t);
        _checkedInTokensToday.add(t.toUpperCase());
      }
    }
  }

  bool _isOnline = false;
  bool get isOnline => _isOnline;

  bool _isSyncing = false;
  bool get isSyncing => _isSyncing;

  WebSocketChannel? _wsChannel;
  StreamSubscription? _wsSub;
  Timer? _reconnectTimer;
  Timer? _heartbeatTimer;

  int get cachedMembersCount => _storage.cachedMembersCount;
  int get pendingScansCount => _storage.pendingScansCount;
  List<MemberItem> get cachedMembers => _storage.allMembers;
  String get serverUrl => _storage.serverUrl;

  Future<void> init() async {
    await _storage.init();
    await connect();
  }

  Future<bool> connect() async {
    _reconnectTimer?.cancel();

    final target = serverUrl.trim();
    if (target.isEmpty) {
      _isOnline = false;
      notifyListeners();
      return false;
    }

    // Connect to the dynamically configured server URL (paired via QR code or entered in settings)
    final candidates = <String>{
      target,
    };

    bool reachable = false;
    for (final candidate in candidates) {
      if (candidate.trim().isEmpty) continue;
      try {
        final pingUri = Uri.parse('$candidate/api/ping');
        final res = await http.get(pingUri).timeout(const Duration(seconds: 2));
        if (res.statusCode == 200) {
          if (candidate != serverUrl) {
            await _storage.setServerUrl(candidate);
          }
          reachable = true;
          break;
        }
      } catch (_) {}
    }

    if (reachable) {
      _isOnline = true;
      notifyListeners();

      // Immediately send heartbeat to PC so PC dashboard turns yellow immediately!
      unawaited(_sendHeartbeat());

      // Sync latest members in background
      unawaited(syncMembersRoster());
      // Flush any queued offline scans (including verification photos) in background
      if (_storage.pendingScansCount > 0) {
        unawaited(flushOfflineScans());
      }
      // Open WebSocket Channel for instant live member updates
      _openWebSocket();
    } else {
      _isOnline = false;
      notifyListeners();
      _scheduleReconnect();
    }

    // 3. Heartbeat & Background Queue Monitor
    _startHeartbeat();
    return _isOnline;
  }

  void _openWebSocket() {
    _wsSub?.cancel();
    try {
      _wsChannel?.sink.close();
    } catch (_) {}

    try {
      final uri = Uri.parse(serverUrl);
      final wsScheme = uri.scheme == 'https' ? 'wss' : 'ws';
      final port = uri.hasPort ? uri.port : 5000;
      final wsUrl = '$wsScheme://${uri.host}:$port/ws';

      final channel = WebSocketChannel.connect(Uri.parse(wsUrl));
      _wsChannel = channel;
      channel.ready.catchError((_) {
        _scheduleReconnect();
      });

      _wsSub = channel.stream.listen(
        (data) {
          _handleWsMessage(data.toString());
        },
        onDone: () {
          _scheduleReconnect();
        },
        onError: (_) {
          _scheduleReconnect();
        },
      );

      _isOnline = true;
      notifyListeners();
    } catch (_) {
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 4), () => connect());
  }

  void _handleWsMessage(String text) {
    try {
      final payload = jsonDecode(text) as Map<String, dynamic>;
      final type = payload['type'] as String?;
      final data = payload['data'];

      switch (type) {
        case 'member:new':
          if (data is Map<String, dynamic>) {
            final newMember = MemberItem.fromJson(data);
            _storage.saveMember(newMember);
            notifyListeners();
            debugPrint('[KioskSync] Real-time member synced from PC: ${newMember.name}');
          }
          break;

        case 'member:updated':
          if (data is Map<String, dynamic>) {
            final updated = MemberItem.fromJson(data);
            _storage.saveMember(updated);
            notifyListeners();
          }
          break;

        case 'member:deleted':
          if (data is Map<String, dynamic>) {
            final id = data['id']?.toString() ?? data['qr_token']?.toString();
            if (id != null) {
              _storage.removeMember(id);
              notifyListeners();
            }
          }
          break;

        case 'sync:force':
          syncMembersRoster();
          break;

        default:
          break;
      }
    } catch (_) {}
  }

  /// Download complete member roster for offline caching
  Future<int> syncMembersRoster() async {
    _isSyncing = true;
    notifyListeners();
    try {
      final res = await http
          .get(Uri.parse('$serverUrl/api/members/sync'))
          .timeout(const Duration(seconds: 5));
      if (res.statusCode == 200) {
        final json = jsonDecode(res.body) as Map<String, dynamic>;
        if (json['members'] is List) {
          final list = (json['members'] as List)
              .map((m) => MemberItem.fromJson(m as Map<String, dynamic>))
              .toList();
          await _storage.saveMembersBatch(list);
          if (json['checked_in_today'] is List) {
            _checkedInDateKey = _todayDateKey();
            _checkedInTokensToday.clear();
            for (final t in json['checked_in_today']) {
              markCheckedInToday(t.toString());
            }
          }
          _isOnline = true;
          _isSyncing = false;
          notifyListeners();
          return list.length;
        }
      }
    } catch (_) {}
    _isSyncing = false;
    notifyListeners();
    return 0;
  }

  /// Upload queued offline check-ins (with verification photos) to PC
  Future<int> flushOfflineScans() async {
    final pending = _storage.pendingScans;
    if (pending.isEmpty) return 0;

    try {
      final res = await http
          .post(
            Uri.parse('$serverUrl/api/attendance/batch'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'scans': pending.map((s) => s.toJson()).toList(),
            }),
          )
          .timeout(const Duration(seconds: 8));

      if (res.statusCode == 200) {
        final processed = pending.length;
        await _storage.clearPendingScans();
        _isOnline = true;
        notifyListeners();
        return processed;
      }
    } catch (_) {}
    return 0;
  }

  /// Look up a cached member by QR token or ID
  MemberItem? findMember(String qrToken) {
    return _storage.findMember(qrToken.trim());
  }

  /// Preview member status ('visitor', 'expired', 'due', 'paid', 'already_checked_in') before photo capture
  String previewMemberStatus(String qrToken) {
    final clean = qrToken.trim();
    if (isCheckedInToday(clean)) return 'already_checked_in';
    if (clean.toUpperCase().startsWith('VIS-')) return 'visitor';
    final member = _storage.findMember(clean);
    if (member != null) {
      if (member.isVisitor) return 'visitor';
      if (member.isExpired) return 'expired';
      if (member.isDue) return 'due';
      return 'paid';
    }
    return 'paid';
  }

  /// Check if a QR token requires a "Stay Still" verification photo ('visitor', 'due', or 'expired')
  bool requiresVerificationPhoto(String qrToken) {
    final status = previewMemberStatus(qrToken);
    return (status == 'visitor' || status == 'due' || status == 'expired') && status != 'already_checked_in';
  }

  /// Process an attendance scan (Online with immediate PC sync, or Offline with local verification & queuing)
  Future<ScanResultInfo> processScan(String qrToken, {Uint8List? visitorPhotoBytes}) async {
    final cleanToken = qrToken.trim();
    final timestamp = DateTime.now().toIso8601String();
    final visitorPhotoBase64 =
        visitorPhotoBytes != null ? base64Encode(visitorPhotoBytes) : null;

    final cached = _storage.findMember(cleanToken);
    if (isCheckedInToday(cleanToken)) {
      return ScanResultInfo(
        isOnline: _isOnline,
        isRecognized: true,
        status: 'already_checked_in',
        memberName: cached?.name ?? 'Member',
        plan: cached?.plan ?? 'Active Pass',
        expiryDate: cached?.expiryDate ?? '',
        qrToken: cleanToken,
        dueAmount: cached?.dueAmount ?? 0.0,
      );
    }

    // 1. Try Online Scan
    if (_isOnline) {
      try {
        final res = await http
            .post(
              Uri.parse('$serverUrl/api/attendance/scan'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'qr_token': cleanToken,
                'scanned_at': timestamp,
                'device_id': _storage.deviceId,
                'visitor_photo_base64': ?visitorPhotoBase64,
              }),
            )
            .timeout(const Duration(seconds: 3));

        if (res.statusCode == 200) {
          final json = jsonDecode(res.body) as Map<String, dynamic>;
          final memberData = json['member'] as Map<String, dynamic>?;
          final dueAmt = (memberData?['due_amount'] as num?)?.toDouble() ?? 0.0;
          final isAlreadyChecked = json['already_checked_in'] == true || json['status'] == 'already_checked_in';
          final resolvedStatus = isAlreadyChecked
              ? 'already_checked_in'
              : (json['status']?.toString() ?? (dueAmt > 0 ? 'due' : 'paid'));

          markCheckedInToday(cleanToken, memberId: memberData?['id']?.toString());

          if (memberData != null) {
            final realMemberStatus = memberData['status']?.toString() ?? (isAlreadyChecked ? (cached?.status ?? 'paid') : resolvedStatus);
            await _storage.saveMember(MemberItem(
              id: memberData['id']?.toString() ?? cleanToken,
              qrToken: cleanToken,
              name: memberData['name']?.toString() ?? 'Member',
              status: realMemberStatus == 'already_checked_in' ? (cached?.status ?? 'paid') : realMemberStatus,
              expiryDate: memberData['expiry_date']?.toString() ?? '',
              plan: memberData['plan']?.toString(),
              dueAmount: dueAmt,
            ));
          }
          if (_storage.pendingScansCount > 0) {
            unawaited(flushOfflineScans());
          }
          notifyListeners();
          return ScanResultInfo(
            isOnline: true,
            isRecognized: true,
            status: resolvedStatus,
            memberName: memberData?['name']?.toString() ?? 'Member',
            plan: memberData?['plan']?.toString() ?? 'Active Pass',
            expiryDate: memberData?['expiry_date']?.toString() ?? '',
            qrToken: cleanToken,
            dueAmount: dueAmt,
            visitorPhotoBytes: visitorPhotoBytes,
          );
        } else if (res.statusCode == 404) {
          final localFallback = _storage.findMember(cleanToken);
          if (localFallback == null) {
            return ScanResultInfo(
              isOnline: true,
              isRecognized: false,
              status: 'unrecognized',
              memberName: 'Unrecognized Pass',
              plan: 'QR Code Not Found in System',
              expiryDate: '',
              qrToken: cleanToken,
            );
          }
        }
      } catch (_) {
        _isOnline = false;
        notifyListeners();
        _scheduleReconnect();
      }
    } else {
      _scheduleReconnect();
    }

    // 2. Offline Fallback: Verify against local cached member roster & queue scan + photo
    final member = _storage.findMember(cleanToken);
    if (member != null) {
      final isVis = member.isVisitor;
      String status = isVis ? 'visitor' : (member.isDue ? 'due' : member.status);
      if (!isVis && member.isExpired) {
        status = 'expired';
      }

      markCheckedInToday(cleanToken);

      await _storage.addPendingScan(AttendanceRecord(
        qrToken: cleanToken,
        memberName: member.name,
        status: status,
        scannedAt: timestamp,
        deviceId: _storage.deviceId,
        visitorPhoto: visitorPhotoBase64,
      ));

      notifyListeners();

      return ScanResultInfo(
        isOnline: false,
        isRecognized: true,
        status: status,
        memberName: member.name,
        plan: member.plan ?? (isVis ? 'Visitor Pass' : 'Standard Plan'),
        expiryDate: member.expiryDate,
        qrToken: cleanToken,
        dueAmount: member.dueAmount,
        visitorPhotoBytes: visitorPhotoBytes,
      );
    } else {
      return ScanResultInfo(
        isOnline: false,
        isRecognized: false,
        status: 'unrecognized',
        memberName: 'Unrecognized Member',
        plan: 'Not Found in Offline Roster',
        expiryDate: '',
        qrToken: cleanToken,
      );
    }
  }

  Future<void> _sendHeartbeat() async {
    if (serverUrl.isEmpty) return;
    try {
      final res = await http
          .post(
            Uri.parse('$serverUrl/api/tablet/heartbeat'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'device_id': _storage.deviceId,
              'device_name': _storage.deviceName,
              'battery_level': 100,
              'app_version': '2.2.0-adaptive',
            }),
          )
          .timeout(const Duration(seconds: 3));
      if (res.statusCode == 200) {
        if (!_isOnline) {
          _isOnline = true;
          notifyListeners();
        }
        if (_storage.pendingScansCount > 0) {
          await flushOfflineScans();
        }
      } else {
        _isOnline = false;
        notifyListeners();
        _scheduleReconnect();
      }
    } catch (_) {
      try {
        final ping = await http.get(Uri.parse('$serverUrl/api/ping')).timeout(const Duration(seconds: 1));
        if (ping.statusCode == 200) {
          if (!_isOnline) {
            _isOnline = true;
            notifyListeners();
          }
          return;
        }
      } catch (_) {}
      _isOnline = false;
      notifyListeners();
      _scheduleReconnect();
    }
  }

  void _startHeartbeat() {
    int heartbeatCount = 0;
    _heartbeatTimer?.cancel();
    // Immediate heartbeat upon connection so PC dashboard indicator turns yellow in real-time
    _sendHeartbeat();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 20), (_) async {
      if (!_isOnline) {
        await connect();
        return;
      }

      heartbeatCount++;
      // Auto-refresh full member roster every ~2 minutes while online to guarantee 100% sync
      if (heartbeatCount % 5 == 0) {
        await syncMembersRoster();
      }

      await _sendHeartbeat();
    });
  }

  @override
  void dispose() {
    _reconnectTimer?.cancel();
    _heartbeatTimer?.cancel();
    _wsSub?.cancel();
    _wsChannel?.sink.close();
    super.dispose();
  }
}
