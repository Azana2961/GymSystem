import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:gym_system/core/services/api_service.dart';

class MembershipPlanConfig {
  final String id;
  final String name;
  final double price;
  final int durationDays;
  final String description;

  const MembershipPlanConfig({
    required this.id,
    required this.name,
    required this.price,
    required this.durationDays,
    this.description = '',
  });

  MembershipPlanConfig copyWith({
    String? id,
    String? name,
    double? price,
    int? durationDays,
    String? description,
  }) {
    return MembershipPlanConfig(
      id: id ?? this.id,
      name: name ?? this.name,
      price: price ?? this.price,
      durationDays: durationDays ?? this.durationDays,
      description: description ?? this.description,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'price': price,
        'durationDays': durationDays,
        'description': description,
      };

  factory MembershipPlanConfig.fromJson(Map<String, dynamic> json) {
    return MembershipPlanConfig(
      id: json['id']?.toString() ?? 'plan',
      name: json['name']?.toString() ?? 'Plan',
      price: (json['price'] is num)
          ? (json['price'] as num).toDouble()
          : (double.tryParse(json['price']?.toString() ?? '0') ?? 0.0),
      durationDays: (json['durationDays'] is num)
          ? (json['durationDays'] as num).toInt()
          : (int.tryParse(json['durationDays']?.toString() ?? '30') ?? 30),
      description: json['description']?.toString() ?? '',
    );
  }
}

class AppSettings extends ChangeNotifier {
  static final AppSettings _instance = AppSettings._internal();
  factory AppSettings() => _instance;
  static AppSettings get instance => _instance;

  AppSettings._internal();

  // Admission / Joining Fee
  bool enableJoiningFee = true;
  double joiningFeeAmount = 2000.0;

  // Membership Plans & Add-on Combinations (Official Fee Structure)
  List<MembershipPlanConfig> plans = [
    const MembershipPlanConfig(
      id: 'monthly_standard',
      name: 'Monthly Standard (Without Treadmill)',
      price: 3000.0,
      durationDays: 30,
      description: 'Per Month fee without treadmill access',
    ),
    const MembershipPlanConfig(
      id: 'monthly_electric',
      name: 'Monthly Electric (With Treadmill)',
      price: 4500.0,
      durationDays: 30,
      description: 'Per Month fee with treadmill & cardio access',
    ),
    const MembershipPlanConfig(
      id: 'standard_zumba',
      name: 'Standard + Zumba Class',
      price: 5500.0,
      durationDays: 30,
      description: 'Standard gym access (no treadmill) + Zumba classes',
    ),
    const MembershipPlanConfig(
      id: 'electric_zumba',
      name: 'Electric + Zumba Class',
      price: 7000.0,
      durationDays: 30,
      description: 'Gym access with treadmill + Zumba classes',
    ),
    const MembershipPlanConfig(
      id: 'standard_gt',
      name: 'Standard + General Training',
      price: 9000.0,
      durationDays: 30,
      description: 'Standard gym access (no treadmill) + General trainer coaching',
    ),
    const MembershipPlanConfig(
      id: 'electric_gt',
      name: 'Electric + General Training',
      price: 10500.0,
      durationDays: 30,
      description: 'Gym access with treadmill + General trainer coaching',
    ),
    const MembershipPlanConfig(
      id: 'standard_pt',
      name: 'Standard + Personal Training',
      price: 15000.0,
      durationDays: 30,
      description: 'Standard gym access (no treadmill) + Dedicated 1-on-1 Personal Trainer',
    ),
    const MembershipPlanConfig(
      id: 'electric_pt',
      name: 'Electric + Personal Training',
      price: 16500.0,
      durationDays: 30,
      description: 'Gym access with treadmill + Dedicated 1-on-1 Personal Trainer',
    ),
    const MembershipPlanConfig(
      id: 'standard_zumba_gt',
      name: 'Standard + Zumba + General Training',
      price: 11500.0,
      durationDays: 30,
      description: 'Standard gym access + Zumba classes + General training coaching',
    ),
    const MembershipPlanConfig(
      id: 'electric_zumba_gt',
      name: 'Electric + Zumba + General Training',
      price: 13000.0,
      durationDays: 30,
      description: 'Gym access with treadmill + Zumba classes + General training coaching',
    ),
    const MembershipPlanConfig(
      id: 'standard_zumba_pt',
      name: 'Standard + Zumba + Personal Training',
      price: 17500.0,
      durationDays: 30,
      description: 'Standard gym access + Zumba classes + 1-on-1 Personal Training',
    ),
    const MembershipPlanConfig(
      id: 'electric_zumba_pt',
      name: 'Electric + Zumba + Personal Training',
      price: 19500.0,
      durationDays: 30,
      description: 'Gym access with treadmill + Zumba classes + 1-on-1 Personal Training',
    ),
    const MembershipPlanConfig(
      id: 'zumba_only',
      name: 'Zumba Class Only',
      price: 2500.0,
      durationDays: 30,
      description: 'Monthly Zumba classes only',
    ),
    const MembershipPlanConfig(
      id: 'gt_only',
      name: 'General Training Only',
      price: 6000.0,
      durationDays: 30,
      description: 'Monthly General Training coaching only',
    ),
    const MembershipPlanConfig(
      id: 'pt_only',
      name: 'Personal Training Only',
      price: 12000.0,
      durationDays: 30,
      description: 'Monthly 1-on-1 Dedicated Personal Training only',
    ),
  ];

  // Available Payment Methods
  List<String> paymentMethods = [
    'Cash',
    'Credit Card',
    'Debit Card',
    'Bank Transfer',
    'JazzCash',
    'Easypaisa',
  ];

  // Automated WhatsApp Notifications
  bool sendExpiryAlert = true;
  bool sendPaymentReceipt = true;
  bool sendWelcomeMessage = true;

  // Master App Password Protection
  String appPassword = 'admin123';

  // Customizable WhatsApp Message Templates
  static const String defaultTemplateWelcome =
      '{Salam|Hello|Welcome} {name}! 👋\n'
      'Thank you for joining *{gym_name}*! Your *{plan}* membership pass is active and valid until *{expiry_date}*.\n'
      'Your Member ID is *{id}*.\n'
      'Scan the attached Digital Membership Pass QR code at the front desk kiosk for entry! 💪';

  static const String defaultTemplateDue =
      '{Salam|Hello|Dear} {name}! ⚠️\n'
      'Friendly reminder from *{gym_name}*.\n'
      'Your *{plan}* membership is due for renewal on *{expiry_date}*.\n'
      'Kindly visit reception to renew and keep your gym access uninterrupted. Stay strong! 🏋️';

  static const String defaultTemplateExpired =
      '{Salam|Hello|Dear} {name}!\n'
      'Your *{plan}* membership at *{gym_name}* has *expired* as of *{expiry_date}*.\n'
      'Visit reception today to reactivate your membership pass. We hope to see you back on the gym floor soon! 💪';

  static const String defaultTemplateReceipt =
      '{Salam|Hello} {name}! 🧾\n'
      'Payment confirmed at *{gym_name}*.\n'
      'Plan: *{plan}*\n'
      'Amount Paid: *Rs. {amount}* ({method})\n'
      'Valid Until: *{expiry_date}*\n'
      'Thank you for training with us! 🔥';

  String gymName = 'Lá Fitness';
  String templateWelcome = defaultTemplateWelcome;
  String templateDue = defaultTemplateDue;
  String templateExpired = defaultTemplateExpired;
  String templateReceipt = defaultTemplateReceipt;

  void notifyChanged() {
    notifyListeners();
  }

  File? _getLocalConfigFile() {
    try {
      final appData = Platform.environment['APPDATA'] ?? '';
      if (appData.isNotEmpty) {
        final dir = Directory('$appData\\LaFitnessGym');
        if (!dir.existsSync()) dir.createSync(recursive: true);
        return File('${dir.path}\\app_settings.json');
      }
    } catch (_) {}
    return null;
  }

  void _saveLocalBackup() {
    try {
      final f = _getLocalConfigFile();
      if (f != null) {
        final map = {
          'enable_joining_fee': enableJoiningFee,
          'joining_fee_amount': joiningFeeAmount,
          'plans': plans.map((p) => p.toJson()).toList(),
          'payment_methods': paymentMethods,
          'send_expiry_alert': sendExpiryAlert,
          'send_payment_receipt': sendPaymentReceipt,
          'send_welcome_message': sendWelcomeMessage,
          'template_welcome': templateWelcome,
          'template_due': templateDue,
          'template_expired': templateExpired,
          'template_receipt': templateReceipt,
          'app_password': appPassword,
        };
        f.writeAsStringSync(jsonEncode(map));
      }
    } catch (_) {}
  }

  void _loadLocalBackup() {
    try {
      final f = _getLocalConfigFile();
      if (f != null && f.existsSync()) {
        final content = f.readAsStringSync();
        if (content.isNotEmpty) {
          final map = jsonDecode(content) as Map<String, dynamic>;
          if (map['payment_methods'] is List) {
            final loaded = (map['payment_methods'] as List)
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty)
                .toList();
            if (loaded.isNotEmpty) paymentMethods = loaded;
          }
          if (map['enable_joining_fee'] != null) {
            enableJoiningFee = map['enable_joining_fee'] == true;
          }
          if (map['joining_fee_amount'] != null) {
            joiningFeeAmount = (map['joining_fee_amount'] as num).toDouble();
          }
          if (map['app_password'] != null && map['app_password'].toString().isNotEmpty) {
            appPassword = map['app_password'].toString();
          }
        }
      }
    } catch (_) {}
  }

  /// Syncs all current toggles, plans, payment methods, and templates to SQLite backend
  Future<bool> syncToServer() async {
    _saveLocalBackup();
    notifyListeners();
    try {
      return await ApiService.instance.updateWhatsAppSettings({
        'enable_joining_fee': enableJoiningFee.toString(),
        'joining_fee_amount': joiningFeeAmount.toInt().toString(),
        'plans_json': jsonEncode(plans.map((p) => p.toJson()).toList()),
        'payment_methods_json': jsonEncode(paymentMethods),
        'enable_expiry_alerts': sendExpiryAlert.toString(),
        'enable_payment_receipts': sendPaymentReceipt.toString(),
        'enable_welcome_msg': sendWelcomeMessage.toString(),
        'template_welcome': templateWelcome,
        'template_due': templateDue,
        'template_expired': templateExpired,
        'template_receipt': templateReceipt,
        'app_password': appPassword,
      });
    } catch (_) {
      return false;
    }
  }

  /// Loads persisted toggles, plans, payment methods, and templates from SQLite backend
  Future<void> loadFromServer({int retries = 4}) async {
    _loadLocalBackup();
    for (int attempt = 0; attempt <= retries; attempt++) {
      try {
        final s = await ApiService.instance.getWhatsAppSettings();
        if (s == null) {
          if (attempt < retries) {
            await Future.delayed(const Duration(milliseconds: 700));
            continue;
          }
          return;
        }

        if (s['enable_joining_fee'] != null) {
          enableJoiningFee = s['enable_joining_fee'].toString() == 'true';
        }
        if (s['joining_fee_amount'] != null) {
          final parsed = double.tryParse(s['joining_fee_amount'].toString());
          if (parsed != null && parsed >= 0) joiningFeeAmount = parsed;
        }
        if (s['plans_json'] != null && s['plans_json'].toString().isNotEmpty) {
          try {
            final decoded = jsonDecode(s['plans_json'].toString()) as List<dynamic>;
            if (decoded.isNotEmpty) {
              plans = decoded
                  .map((item) =>
                      MembershipPlanConfig.fromJson(item as Map<String, dynamic>))
                  .toList();
            }
          } catch (_) {}
        }
        if (s['payment_methods_json'] != null &&
            s['payment_methods_json'].toString().isNotEmpty) {
          try {
            final decoded =
                jsonDecode(s['payment_methods_json'].toString()) as List<dynamic>;
            final loadedMethods =
                decoded.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList();
            if (loadedMethods.isNotEmpty) {
              paymentMethods = loadedMethods;
            }
          } catch (_) {}
        }
        _saveLocalBackup();
        if (s['enable_expiry_alerts'] != null) {
          sendExpiryAlert = s['enable_expiry_alerts'].toString() == 'true';
        }
        if (s['enable_payment_receipts'] != null) {
          sendPaymentReceipt = s['enable_payment_receipts'].toString() == 'true';
        }
        if (s['enable_welcome_msg'] != null) {
          sendWelcomeMessage = s['enable_welcome_msg'].toString() == 'true';
        }
        if (s['template_welcome'] != null &&
            s['template_welcome'].toString().isNotEmpty) {
          templateWelcome = s['template_welcome'].toString();
        }
        if (s['template_due'] != null && s['template_due'].toString().isNotEmpty) {
          templateDue = s['template_due'].toString();
        }
        if (s['template_expired'] != null &&
            s['template_expired'].toString().isNotEmpty) {
          templateExpired = s['template_expired'].toString();
        }
        if (s['template_receipt'] != null &&
            s['template_receipt'].toString().isNotEmpty) {
          templateReceipt = s['template_receipt'].toString();
        }
        if (s['app_password'] != null &&
            s['app_password'].toString().isNotEmpty) {
          appPassword = s['app_password'].toString();
        }
        notifyListeners();
        return;
      } catch (_) {
        if (attempt < retries) {
          await Future.delayed(const Duration(milliseconds: 700));
        }
      }
    }
  }

  void resetTemplatesToDefault() {
    templateWelcome = defaultTemplateWelcome;
    templateDue = defaultTemplateDue;
    templateExpired = defaultTemplateExpired;
    templateReceipt = defaultTemplateReceipt;
    notifyListeners();
  }

  String renderTemplate(String template, Map<String, String> vars) {
    var out = template;
    final allVars = <String, String>{
      'gym_name': gymName,
      ...vars,
    };
    for (final entry in allVars.entries) {
      out = out.replaceAll('{${entry.key}}', entry.value);
    }
    return out;
  }

  // Security
  bool requireManagerPin = false;
  String managerPin = '1234';

  // Backend SQLite Server URL
  String backendUrl = 'http://localhost:5000';

  double getPlanPrice(String planName) {
    final clean = planName.trim().toLowerCase();
    // Visitor Pass is always FREE (Rs. 0)
    if (clean.contains('visitor') || clean.contains('guest')) return 0.0;
    for (final p in plans) {
      if (p.name.toLowerCase() == clean || clean.contains(p.id)) {
        return p.price;
      }
    }
    // Fallback matches based on fee structure
    if (clean.contains('electric') || clean.contains('treadmill')) return 4500.0;
    if (clean.contains('pt') || clean.contains('personal')) return 12000.0;
    if (clean.contains('gt') || clean.contains('general')) return 6000.0;
    if (clean.contains('zumba')) return 2500.0;
    return 3000.0;
  }

  int getPlanDurationDays(String planName) {
    final clean = planName.trim().toLowerCase();
    if (clean.contains('visitor') || clean.contains('guest')) return 1;
    for (final p in plans) {
      if (p.name.toLowerCase() == clean || clean.contains(p.id)) {
        return p.durationDays;
      }
    }
    if (clean.contains('silver')) return 90;
    if (clean.contains('gold')) return 180;
    if (clean.contains('platinum') || clean.contains('vip')) return 365;
    return 30;
  }

  /// Calculates the exact calendar expiry date for a subscription plan.
  /// If a month has 31 days (or 28/29 days in Feb), it accurately jumps
  /// to the matching day next month instead of cutting off at exactly 30 days.
  DateTime calculateExpiryDate(DateTime startDate, String planName) {
    final clean = planName.trim().toLowerCase();
    if (clean.contains('visitor') || clean.contains('guest') || clean.contains('day pass')) {
      return startDate.add(const Duration(days: 1));
    }

    int months = 1;
    if (clean.contains('silver') || clean.contains('quarter') || clean.contains('3 month')) {
      months = 3;
    } else if (clean.contains('gold') || clean.contains('half') || clean.contains('6 month')) {
      months = 6;
    } else if (clean.contains('platinum') || clean.contains('vip') || clean.contains('annual') || clean.contains('year') || clean.contains('12 month')) {
      months = 12;
    } else {
      for (final p in plans) {
        if (p.name.toLowerCase() == clean || clean.contains(p.id)) {
          if (p.durationDays >= 350) {
            months = 12;
          } else if (p.durationDays >= 170) {
            months = 6;
          } else if (p.durationDays >= 80) {
            months = 3;
          } else if (p.durationDays >= 25) {
            months = (p.durationDays / 30).round().clamp(1, 12);
          } else {
            return startDate.add(Duration(days: p.durationDays));
          }
          break;
        }
      }
    }

    // Calendar month arithmetic: preserves day-of-month and handles month boundaries
    final newYear = startDate.year + ((startDate.month + months - 1) ~/ 12);
    final newMonth = ((startDate.month + months - 1) % 12) + 1;
    final maxDaysInNewMonth = DateTime(newYear, newMonth + 1, 0).day;
    final newDay = startDate.day > maxDaysInNewMonth ? maxDaysInNewMonth : startDate.day;

    return DateTime(newYear, newMonth, newDay, startDate.hour, startDate.minute, startDate.second);
  }

  static String formatAmount(num amount) {
    final parts = amount.toInt().toString().split('');
    final buffer = StringBuffer();
    int count = 0;
    for (int i = parts.length - 1; i >= 0; i--) {
      buffer.write(parts[i]);
      count++;
      if (count % 3 == 0 && i != 0) {
        buffer.write(',');
      }
    }
    return buffer.toString().split('').reversed.join('');
  }
}
