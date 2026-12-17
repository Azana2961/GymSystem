import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:gym_system/core/constants/app_settings.dart';
import 'package:gym_system/features/members/models/member_model.dart';

class ApiService {
  static final ApiService _instance = ApiService._internal();
  factory ApiService() => _instance;
  ApiService._internal();

  static ApiService get instance => _instance;

  String get baseUrl => AppSettings.instance.backendUrl;

  HttpClient _createClient() {
    return HttpClient()..connectionTimeout = const Duration(seconds: 4);
  }

  /// Check whether the local backend server is running and healthy
  Future<bool> checkHealth({Duration timeout = const Duration(seconds: 2)}) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(Uri.parse('$baseUrl/api/health')).timeout(timeout);
      final response = await request.close().timeout(timeout);
      return response.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  // ── 1. Members SQLite CRUD ──────────────────────────────────────────────

  /// Fetch all registered members from SQLite database
  Future<List<MemberModel>> getMembers() async {
    final client = _createClient();
    try {
      final request = await client.getUrl(Uri.parse('$baseUrl/api/members'));
      final response = await request.close();

      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;

        if (json['members'] is List) {
          return (json['members'] as List).map((m) {
            final expiry = DateTime.tryParse(m['expiry_date'] ?? '') ??
                DateTime.now().add(const Duration(days: 30));
            final dueAmt = (m['due_amount'] is num)
                ? (m['due_amount'] as num).toDouble()
                : (double.tryParse(m['due_amount']?.toString() ?? '0') ?? 0.0);
            final paidAmt = (m['paid_amount'] is num)
                ? (m['paid_amount'] as num).toDouble()
                : (double.tryParse(m['paid_amount']?.toString() ?? '0') ?? 0.0);
            final isDue = m['status'] == 'due' || dueAmt > 0;
            final isDeactivated = m['status'] == 'deactivated' ||
                DateTime.now().difference(expiry).inDays >= 60;
            final isExpired = isDeactivated ||
                m['status'] == 'expired' ||
                expiry.isBefore(DateTime.now());

            final createdAt = DateTime.tryParse(m['created_at']?.toString() ?? '');

            return MemberModel(
              id: m['id'] ?? m['qr_token'] ?? 'M000',
              name: m['name'] ?? 'Member',
              plan: m['plan'] ?? 'Basic Plan',
              expiryDate: expiry,
              startDate: createdAt,
              isPaymentPending: isDue,
              dueAmount: dueAmt,
              paidAmount: paidAmt,
              phone: m['phone'],
              email: m['email'],
              gender: m['gender'],
              notes: m['notes'],
              isActive: !isExpired && !isDue,
              qrToken: m['qr_token'] ?? m['id'],
            );
          }).toList();
        }
      }
    } catch (e) {
      // Return empty list on connection error so caller can fallback
    } finally {
      client.close();
    }
    return [];
  }

  /// Register a new member and generate QR pass in SQLite
  Future<Map<String, dynamic>?> registerMember(
    MemberModel member, {
    bool sendWelcome = true,
  }) async {
    final client = _createClient();
    try {
      final request = await client.postUrl(Uri.parse('$baseUrl/api/members/register'));
      request.headers.contentType = ContentType.json;

      final status = member.isVisitor
          ? 'visitor'
          : ((member.isPaymentPending || member.dueAmount > 0)
              ? 'due'
              : (member.isExpired ? 'expired' : 'paid'));

      final payload = jsonEncode({
        'id': member.id,
        'qr_token': member.qrToken ?? member.id,
        'name': member.name,
        'phone': member.phone,
        'email': member.email,
        'plan': member.plan,
        'expiry_date': member.expiryDate.toIso8601String().split('T')[0],
        'status': status,
        'gender': member.gender,
        'notes': member.notes,
        'due_amount': member.dueAmount,
        'paid_amount': member.paidAmount,
        'send_welcome': sendWelcome,
      });

      request.write(payload);
      final response = await request.close();

      if (response.statusCode == 200 || response.statusCode == 201) {
        final body = await response.transform(utf8.decoder).join();
        return jsonDecode(body) as Map<String, dynamic>;
      }
    } catch (_) {
    } finally {
      client.close();
    }
    return null;
  }

  /// Update an existing member record in SQLite
  Future<bool> updateMember(
    MemberModel member, {
    bool sendReceipt = false,
    double? paidAmount,
    String? paymentMethod,
  }) async {
    final client = _createClient();
    try {
      final request = await client.putUrl(Uri.parse('$baseUrl/api/members/${member.id}'));
      request.headers.contentType = ContentType.json;

      final status = member.isVisitor
          ? 'visitor'
          : ((member.isPaymentPending || member.dueAmount > 0)
              ? 'due'
              : (member.isExpired ? 'expired' : 'paid'));

      final payload = jsonEncode({
        'name': member.name,
        'phone': member.phone,
        'email': member.email,
        'plan': member.plan,
        'expiry_date': member.expiryDate.toIso8601String().split('T')[0],
        'status': status,
        'gender': member.gender,
        'notes': member.notes,
        'due_amount': member.dueAmount,
        'paid_amount': member.paidAmount.toInt(),
        'receipt_amount': paidAmount?.toInt() ?? member.paidAmount.toInt(),
        'send_receipt': sendReceipt,
        'payment_method': paymentMethod,
      });

      request.write(payload);
      final response = await request.close();
      return response.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  /// Delete a member from SQLite
  Future<bool> deleteMember(String id) async {
    final client = _createClient();
    try {
      final request = await client.deleteUrl(Uri.parse('$baseUrl/api/members/$id'));
      final response = await request.close();
      return response.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  // ── 2. Live Dashboard & Attendance Stats ─────────────────────────────────

  /// Fetch dashboard KPIs directly from SQLite
  Future<Map<String, dynamic>?> getStats({String? date}) async {
    final client = _createClient();
    try {
      final query = (date != null && date.isNotEmpty) ? '?date=$date' : '';
      final request = await client.getUrl(Uri.parse('$baseUrl/api/stats$query'));
      final response = await request.close();

      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;
        return json['stats'] as Map<String, dynamic>?;
      }
    } catch (_) {
    } finally {
      client.close();
    }
    return null;
  }

  /// Record an attendance scan in SQLite and broadcast to live feed
  Future<Map<String, dynamic>?> recordAttendanceScan(String qrToken) async {
    final client = _createClient();
    try {
      final request = await client.postUrl(Uri.parse('$baseUrl/api/attendance/scan'));
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode({
        'qr_token': qrToken,
        'scanned_at': DateTime.now().toIso8601String(),
      }));
      final response = await request.close();

      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        return jsonDecode(body) as Map<String, dynamic>;
      }
    } catch (_) {
    } finally {
      client.close();
    }
    return null;
  }

  /// Fetch real attendance records for a specific member from SQLite
  Future<List<Map<String, dynamic>>> getMemberAttendance(String memberId) async {
    final client = _createClient();
    try {
      final request = await client.getUrl(Uri.parse('$baseUrl/api/members/$memberId/attendance'));
      final response = await request.close();
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final data = jsonDecode(body);
        if (data['records'] is List) {
          return (data['records'] as List).cast<Map<String, dynamic>>();
        }
      }
    } catch (_) {
    } finally {
      client.close();
    }
    return [];
  }

  /// Fetch recent club attendance check-in feed from SQLite
  Future<List<Map<String, dynamic>>> getAttendanceFeed({int limit = 100, String? date}) async {
    final client = _createClient();
    try {
      final dateParam = (date != null && date.isNotEmpty) ? '&date=$date' : '';
      final request = await client.getUrl(Uri.parse('$baseUrl/api/attendance/feed?limit=$limit$dateParam'));
      final response = await request.close();
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final data = jsonDecode(body);
        if (data['feed'] is List) {
          return List<Map<String, dynamic>>.from(data['feed'] as List);
        }
      }
    } catch (_) {
    } finally {
      client.close();
    }
    return [];
  }

  // ── 3. WhatsApp Anti-Ban Automation ─────────────────────────────────────

  String? lastWhatsAppError;
  String? lastWhatsAppErrorCode;

  /// Trigger automated anti-ban WhatsApp reminders for all due and expired members
  Future<int> sendWhatsAppExpiryAlerts() async {
    final client = _createClient();
    try {
      final request = await client.postUrl(Uri.parse('$baseUrl/api/whatsapp/send-expiry-alerts'));
      request.headers.contentType = ContentType.json;
      request.write('{}');
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();

      if (response.statusCode == 200) {
        lastWhatsAppError = null;
        lastWhatsAppErrorCode = null;
        final json = jsonDecode(body) as Map<String, dynamic>;
        return json['count'] as int? ?? 0;
      } else {
        try {
          final json = jsonDecode(body) as Map<String, dynamic>;
          lastWhatsAppError = json['message'] as String? ?? 'Failed to send reminders';
          lastWhatsAppErrorCode = json['code'] as String?;
        } catch (_) {
          lastWhatsAppError = 'Server error (${response.statusCode})';
          lastWhatsAppErrorCode = null;
        }
      }
    } catch (_) {
      lastWhatsAppError = 'Network error. Please check internet connection.';
      lastWhatsAppErrorCode = 'NETWORK_ERROR';
    } finally {
      client.close();
    }
    return 0;
  }

  /// Enqueue a single verified test WhatsApp message with live delay countdown
  Future<bool> sendWhatsAppTest(String phone) async {
    final client = _createClient();
    try {
      final request = await client.postUrl(Uri.parse('$baseUrl/api/whatsapp/send-test'));
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode({'phone': phone}));
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();

      if (response.statusCode == 200) {
        lastWhatsAppError = null;
        lastWhatsAppErrorCode = null;
        return true;
      } else {
        try {
          final json = jsonDecode(body) as Map<String, dynamic>;
          lastWhatsAppError = json['message'] as String? ?? 'Failed to send test';
          lastWhatsAppErrorCode = json['code'] as String?;
        } catch (_) {
          lastWhatsAppError = 'Server error (${response.statusCode})';
          lastWhatsAppErrorCode = null;
        }
        return false;
      }
    } catch (_) {
      lastWhatsAppError = 'Network error. Please check internet connection.';
      lastWhatsAppErrorCode = 'NETWORK_ERROR';
      return false;
    } finally {
      client.close();
    }
  }

  /// Enqueue custom WhatsApp message (with optional Pass Card PNG image) into anti-ban queue
  Future<bool> sendWhatsAppMessage({
    String? memberId,
    required String phone,
    required String text,
    String type = 'custom',
    String? imageBase64,
  }) async {
    final client = _createClient();
    try {
      final request = await client.postUrl(Uri.parse('$baseUrl/api/whatsapp/send'));
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode({
        'member_id': memberId,
        'phone': phone,
        'text': text,
        'type': type,
        'image_base64': ?imageBase64,
      }));
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();

      if (response.statusCode == 200) {
        lastWhatsAppError = null;
        lastWhatsAppErrorCode = null;
        return true;
      } else {
        try {
          final json = jsonDecode(body) as Map<String, dynamic>;
          lastWhatsAppError = json['message'] as String? ?? 'Failed to send WhatsApp message';
          lastWhatsAppErrorCode = json['code'] as String?;
        } catch (_) {
          lastWhatsAppError = 'Server error (${response.statusCode})';
          lastWhatsAppErrorCode = null;
        }
        return false;
      }
    } catch (_) {
      lastWhatsAppError = 'Network error. Please check internet connection.';
      lastWhatsAppErrorCode = 'NETWORK_ERROR';
      return false;
    } finally {
      client.close();
    }
  }

  /// Fetch WhatsApp settings & custom message templates from backend
  Future<Map<String, dynamic>?> getWhatsAppSettings() async {
    final client = _createClient();
    try {
      final request = await client.getUrl(Uri.parse('$baseUrl/api/whatsapp/settings'));
      final response = await request.close();
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;
        return json['settings'] as Map<String, dynamic>?;
      }
    } catch (_) {
    } finally {
      client.close();
    }
    return null;
  }

  /// Save custom WhatsApp settings & message templates to backend
  Future<bool> updateWhatsAppSettings(Map<String, dynamic> settings) async {
    final client = _createClient();
    try {
      final request = await client.postUrl(Uri.parse('$baseUrl/api/whatsapp/settings'));
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(settings));
      final response = await request.close();
      return response.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  /// Fetch anti-ban WhatsApp queue and engine status
  Future<Map<String, dynamic>?> getWhatsAppStatus() async {
    final client = _createClient();
    try {
      final request = await client.getUrl(Uri.parse('$baseUrl/api/whatsapp/status'));
      final response = await request.close();
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        return jsonDecode(body) as Map<String, dynamic>;
      }
    } catch (_) {
    } finally {
      client.close();
    }
    return null;
  }

  /// Fetch historical sent WhatsApp logs
  Future<List<Map<String, dynamic>>> getWhatsAppLogs({int limit = 60}) async {
    final client = _createClient();
    try {
      final request = await client.getUrl(Uri.parse('$baseUrl/api/whatsapp/logs?limit=$limit'));
      final response = await request.close();
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body);
        if (json['logs'] is List) {
          return List<Map<String, dynamic>>.from(json['logs']);
        }
      }
    } catch (_) {
    } finally {
      client.close();
    }
    return [];
  }

  /// Fetch real WhatsApp Web client status and connected user details
  Future<Map<String, dynamic>?> getRealWhatsAppStatus() async {
    final client = _createClient();
    try {
      final request = await client.getUrl(Uri.parse('$baseUrl/api/whatsapp/real/status'));
      final response = await request.close();
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        return jsonDecode(body) as Map<String, dynamic>;
      }
    } catch (_) {
    } finally {
      client.close();
    }
    return null;
  }

  /// Fetch pairing QR code for Real WhatsApp Web
  Future<Map<String, dynamic>?> getRealWhatsAppQr({bool forceFresh = false}) async {
    final client = _createClient();
    try {
      final query = forceFresh ? '?fresh=1' : '';
      final request = await client.getUrl(Uri.parse('$baseUrl/api/whatsapp/real/qr$query'));
      final response = await request.close();
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        return jsonDecode(body) as Map<String, dynamic>;
      }
    } catch (_) {
    } finally {
      client.close();
    }
    return null;
  }

  /// Trigger or force-refresh a Real WhatsApp Web QR pairing session
  Future<Map<String, dynamic>?> startRealWhatsApp({bool forceReset = false}) async {
    final client = _createClient();
    try {
      final request = await client.postUrl(Uri.parse('$baseUrl/api/whatsapp/real/start'));
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode({'forceReset': forceReset}));
      final response = await request.close();
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        return jsonDecode(body) as Map<String, dynamic>;
      }
    } catch (_) {
    } finally {
      client.close();
    }
    return null;
  }

  /// Disconnect / logout real WhatsApp session
  Future<bool> disconnectRealWhatsApp() async {
    final client = _createClient();
    try {
      final request = await client.postUrl(Uri.parse('$baseUrl/api/whatsapp/real/logout'));
      final response = await request.close();
      return response.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  /// Directly send a real WhatsApp message to a phone number
  Future<bool> sendRealWhatsAppDirect({
    required String phone,
    required String text,
    bool immediate = false,
  }) async {
    final client = _createClient();
    try {
      final request = await client.postUrl(Uri.parse('$baseUrl/api/whatsapp/send-real'));
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode({
        'phone': phone,
        'text': text,
        'immediate': immediate,
      }));
      final response = await request.close();
      return response.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  // ── 4. Tablet IP Network Info ───────────────────────────────────────────

  /// Resolve the primary LAN IPv4 address directly from OS network interfaces
  /// so the Tablet Kiosk URL & QR never fall back to localhost when on Wi-Fi/Hotspot/LAN.
  Future<String> resolveLocalLanIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final preferred = <String>[];
      final standard = <String>[];
      final fallback = <String>[];

      for (final iface in interfaces) {
        final lower = iface.name.toLowerCase();
        final isVirtual = lower.contains('vethernet') ||
            lower.contains('wsl') ||
            lower.contains('vmware') ||
            lower.contains('virtualbox') ||
            lower.contains('vbox') ||
            lower.contains('docker') ||
            lower.contains('hyper-v') ||
            lower.contains('loopback') ||
            lower.contains('pseudo');

        final isPreferred = !isVirtual &&
            (lower.contains('wi-fi') ||
                lower.contains('wifi') ||
                lower.contains('wlan') ||
                lower.contains('wireless') ||
                lower.contains('local area connection*') ||
                lower.contains('hotspot') ||
                lower.contains('ethernet'));

        for (final addr in iface.addresses) {
          final ip = addr.address.trim();
          if (ip.isEmpty || ip.startsWith('127.') || ip.startsWith('169.254.')) {
            continue;
          }
          if (isPreferred) {
            preferred.add(ip);
          } else if (!isVirtual) {
            standard.add(ip);
          } else {
            fallback.add(ip);
          }
        }
      }

      final all = [...preferred, ...standard, ...fallback];
      if (all.isNotEmpty) return all.first;
    } catch (_) {}
    return '127.0.0.1';
  }

  /// Fetch local LAN IPs and tablet auto-connect details
  Future<Map<String, dynamic>?> getNetworkInfo() async {
    final localLanIp = await resolveLocalLanIp();
    final parsedBase = Uri.tryParse(baseUrl);
    final port = (parsedBase != null && parsedBase.hasPort) ? parsedBase.port : 5000;

    Map<String, dynamic>? serverInfo;
    final client = _createClient();
    try {
      final request = await client.getUrl(Uri.parse('$baseUrl/api/network/info'));
      final response = await request.close();
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        serverInfo = jsonDecode(body) as Map<String, dynamic>;
      }
    } catch (_) {
    } finally {
      client.close();
    }

    String bestIp = (serverInfo?['primaryIp']?.toString() ?? '').trim();
    final isBadIp = bestIp.isEmpty ||
        bestIp == 'localhost' ||
        bestIp.startsWith('127.') ||
        bestIp.startsWith('169.254.');

    if (isBadIp && localLanIp != '127.0.0.1') {
      bestIp = localLanIp;
    } else if (bestIp.isEmpty) {
      bestIp = localLanIp;
    }

    final resolvedBaseUrl = 'http://$bestIp:$port';
    final resolvedTabletUrl = '$resolvedBaseUrl/tablet';
    final resolvedWsUrl = 'ws://$bestIp:$port/ws';

    return {
      ...?serverInfo,
      'primaryIp': bestIp,
      'port': port,
      'baseUrl': resolvedBaseUrl,
      'tabletUrl': resolvedTabletUrl,
      'wsUrl': resolvedWsUrl,
    };
  }

  /// Instant reachability ping probe
  Future<bool> ping() async {
    final client = _createClient();
    try {
      final request = await client.getUrl(Uri.parse('$baseUrl/api/ping'));
      final response = await request.close();
      return response.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  /// Fetch registered tablet kiosk devices and their status
  Future<List<Map<String, dynamic>>> getTabletDevices() async {
    final client = _createClient();
    try {
      final request = await client.getUrl(Uri.parse('$baseUrl/api/tablet/devices'));
      final response = await request.close();
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;
        if (json['devices'] is List) {
          return List<Map<String, dynamic>>.from(json['devices'] as List);
        }
      }
    } catch (_) {
    } finally {
      client.close();
    }
    return [];
  }

  /// Check whether any tablet kiosk is currently connected & online
  Future<bool> hasConnectedTablet() async {
    final client = _createClient();
    try {
      final request = await client.getUrl(Uri.parse('$baseUrl/api/tablet/devices'));
      final response = await request.close();
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;
        if (json['hasConnectedTablet'] != null) {
          return json['hasConnectedTablet'] == true;
        }
        if (json['devices'] is List) {
          final list = json['devices'] as List;
          return list.any((d) => d['is_online'] == true);
        }
      }
    } catch (_) {
    } finally {
      client.close();
    }
    return false;
  }

  /// Signal all connected tablets to re-sync member roster
  Future<bool> triggerTabletSync() async {
    final client = _createClient();
    try {
      final request = await client.postUrl(Uri.parse('$baseUrl/api/tablet/broadcast-sync'));
      request.headers.contentType = ContentType.json;
      request.write('{}');
      final response = await request.close();
      return response.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  // ── Expenses & Ledger CRUD ──────────────────────────────────────────────

  /// Get expenses with optional start_date and end_date (YYYY-MM-DD)
  Future<List<Map<String, dynamic>>> getExpenses({String? startDate, String? endDate}) async {
    final client = _createClient();
    try {
      var uri = Uri.parse('$baseUrl/api/expenses');
      final queryParams = <String, String>{};
      if (startDate != null && startDate.isNotEmpty) queryParams['start_date'] = startDate;
      if (endDate != null && endDate.isNotEmpty) queryParams['end_date'] = endDate;
      if (queryParams.isNotEmpty) {
        uri = uri.replace(queryParameters: queryParams);
      }
      final request = await client.getUrl(uri);
      final response = await request.close();
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;
        if (json['expenses'] is List) {
          return List<Map<String, dynamic>>.from(json['expenses'] as List);
        }
      }
    } catch (_) {
    } finally {
      client.close();
    }
    return [];
  }

  /// Create a new expense
  Future<bool> createExpense({
    required String title,
    required String category,
    required double amount,
    String paymentMethod = 'Cash',
    String notes = '',
    String? expenseDate,
  }) async {
    final client = _createClient();
    try {
      final request = await client.postUrl(Uri.parse('$baseUrl/api/expenses'));
      request.headers.contentType = ContentType.json;
      final payload = {
        'title': title,
        'category': category,
        'amount': amount,
        'payment_method': paymentMethod,
        'notes': notes,
        'expense_date': expenseDate ?? DateTime.now().toIso8601String().substring(0, 10),
      };
      request.write(jsonEncode(payload));
      final response = await request.close();
      return response.statusCode == 200 || response.statusCode == 201;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  /// Update an existing expense
  Future<bool> updateExpense(
    int id, {
    String? title,
    String? category,
    double? amount,
    String? paymentMethod,
    String? notes,
    String? expenseDate,
  }) async {
    final client = _createClient();
    try {
      final request = await client.putUrl(Uri.parse('$baseUrl/api/expenses/$id'));
      request.headers.contentType = ContentType.json;
      final payload = <String, dynamic>{};
      if (title != null) payload['title'] = title;
      if (category != null) payload['category'] = category;
      if (amount != null) payload['amount'] = amount;
      if (paymentMethod != null) payload['payment_method'] = paymentMethod;
      if (notes != null) payload['notes'] = notes;
      if (expenseDate != null) payload['expense_date'] = expenseDate;
      request.write(jsonEncode(payload));
      final response = await request.close();
      return response.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  /// Delete an expense by ID
  Future<bool> deleteExpense(int id) async {
    final client = _createClient();
    try {
      final request = await client.deleteUrl(Uri.parse('$baseUrl/api/expenses/$id'));
      final response = await request.close();
      return response.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  /// Get comprehensive Ledger Report for a date range (defaults to today)
  Future<Map<String, dynamic>?> getLedgerReport({String? startDate, String? endDate}) async {
    final client = _createClient();
    try {
      var uri = Uri.parse('$baseUrl/api/ledger/report');
      final queryParams = <String, String>{};
      if (startDate != null && startDate.isNotEmpty) queryParams['start_date'] = startDate;
      if (endDate != null && endDate.isNotEmpty) queryParams['end_date'] = endDate;
      if (queryParams.isNotEmpty) {
        uri = uri.replace(queryParameters: queryParams);
      }
      final request = await client.getUrl(uri);
      final response = await request.close();
      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;
        if (json['success'] == true && json['report'] is Map) {
          return Map<String, dynamic>.from(json['report'] as Map);
        }
      }
    } catch (_) {
    } finally {
      client.close();
    }
    return null;
  }

  /// Record manual payment / revenue inflow
  Future<bool> createPayment({
    String? memberId,
    required String memberName,
    required double amount,
    String paymentType = 'Fee',
    String paymentMethod = 'Cash',
    String notes = '',
    String? paymentDate,
  }) async {
    final client = _createClient();
    try {
      final request = await client.postUrl(Uri.parse('$baseUrl/api/payments'));
      request.headers.contentType = ContentType.json;
      final payload = {
        'member_id': memberId,
        'member_name': memberName,
        'amount': amount,
        'payment_type': paymentType,
        'payment_method': paymentMethod,
        'notes': notes,
        'payment_date': paymentDate ?? DateTime.now().toIso8601String().substring(0, 10),
      };
      request.write(jsonEncode(payload));
      final response = await request.close();
      return response.statusCode == 200 || response.statusCode == 201;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }
}
