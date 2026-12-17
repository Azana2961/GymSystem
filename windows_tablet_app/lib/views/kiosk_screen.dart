import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../models/member_item.dart';
import '../services/kiosk_sync_service.dart';
import '../services/offline_storage_service.dart';
import '../services/windows_camera_service.dart';

class KioskScreen extends StatefulWidget {
  const KioskScreen({super.key});

  @override
  State<KioskScreen> createState() => _KioskScreenState();
}

class _KioskScreenState extends State<KioskScreen> with SingleTickerProviderStateMixin {
  final KioskSyncService _sync = KioskSyncService.instance;
  final OfflineStorageService _storage = OfflineStorageService.instance;
  final GlobalKey _mobileCameraRepaintKey = GlobalKey();
  final FocusNode _keyboardFocusNode = FocusNode();
  final StringBuffer _hardwareScanBuffer = StringBuffer();
  DateTime? _lastKeyStrokeTime;

  bool get _useWindowsCamera => !kIsWeb && Platform.isWindows;

  WindowsCameraManager? _winCamera;
  MobileScannerController? _mobileCameraController;
  late AnimationController _laserController;

  bool _isProcessingScan = false;
  bool _isCapturingPhoto = false;
  int _photoCountdown = 7;
  String? _activeScanStatus; // 'paid', 'visitor', 'due', 'expired', 'already_checked_in'
  String? _activeScanName;
  ScanResultInfo? _activeResult;
  Timer? _cooldownTimer;
  String? _lastScannedQr;
  DateTime? _lastScanTime;

  // Status Color Palette:
  // Regular (Active): Green | Visitor: Blue | Due (Udhaar): Orange | Expired: Red | Connected: OG Yellow | Already: Cyan
  static const Color _bgDark = Color(0xFF07090C);
  static const Color _regularGreen = Color(0xFF00E676);
  static const Color _visitorBlue = Color(0xFF00B0FF);
  static const Color _dueOrange = Color(0xFFFF9100);
  static const Color _expiredRed = Color(0xFFFF1744);
  static const Color _ogYellow = Color(0xFFFFB703);
  static const Color _alreadyCyan = Color(0xFF00E5FF);

  Color _colorForStatus(String? status) {
    switch (status) {
      case 'already_checked_in':
        return _alreadyCyan;
      case 'expired':
      case 'unrecognized':
        return _expiredRed;
      case 'due':
        return _dueOrange;
      case 'visitor':
        return _visitorBlue;
      case 'paid':
      default:
        return _regularGreen;
    }
  }

  String _labelForStatus(String? status) {
    switch (status) {
      case 'already_checked_in':
        return 'ALREADY CHECKED IN TODAY';
      case 'expired':
        return 'MEMBERSHIP EXPIRED';
      case 'due':
        return 'UDHAAR / PAYMENT DUE';
      case 'visitor':
        return 'VISITOR PASS';
      case 'paid':
      default:
        return 'REGULAR MEMBER • ACTIVE';
    }
  }

  @override
  void initState() {
    super.initState();

    if (_useWindowsCamera) {
      _winCamera = WindowsCameraManager(
        onQrDetected: (qrValue, frameBytes) {
          if (_isProcessingScan) return;
          if (_isServerConfigQr(qrValue)) {
            _handleServerQrScanned(qrValue);
          } else {
            _triggerTokenCheckIn(qrValue, capturedImage: frameBytes);
          }
        },
      );
      _winCamera!.addListener(_onCameraUpdate);
      _winCamera!.initialize();
    } else {
      _mobileCameraController = MobileScannerController(
        facing: CameraFacing.back,
        detectionSpeed: DetectionSpeed.normal,
        torchEnabled: false,
        returnImage: true,
      );
    }

    _laserController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat(reverse: true);

    _sync.addListener(_onSyncUpdate);
  }

  void _onSyncUpdate() {
    if (mounted) setState(() {});
  }

  void _onCameraUpdate() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _sync.removeListener(_onSyncUpdate);
    _winCamera?.removeListener(_onCameraUpdate);
    _winCamera?.dispose();
    _mobileCameraController?.dispose();
    _laserController.dispose();
    _cooldownTimer?.cancel();
    _keyboardFocusNode.dispose();
    super.dispose();
  }

  void _handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent || _isProcessingScan) return;
    final now = DateTime.now();
    if (_lastKeyStrokeTime != null &&
        now.difference(_lastKeyStrokeTime!).inMilliseconds > 350) {
      _hardwareScanBuffer.clear();
    }
    _lastKeyStrokeTime = now;

    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      final scanned = _hardwareScanBuffer.toString().trim();
      _hardwareScanBuffer.clear();
      if (scanned.length >= 3) {
        if (_isServerConfigQr(scanned)) {
          _handleServerQrScanned(scanned);
        } else {
          _triggerTokenCheckIn(scanned);
        }
      }
      return;
    }

    final char = event.character;
    if (char != null && char.isNotEmpty && char.codeUnitAt(0) >= 32) {
      _hardwareScanBuffer.write(char);
    }
  }

  Future<Uint8List?> _captureVerificationFrame() async {
    if (_useWindowsCamera && _winCamera != null) {
      return await _winCamera!.captureVerificationPhoto();
    }
    try {
      await WidgetsBinding.instance.endOfFrame;
      final boundary =
          _mobileCameraRepaintKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return null;
      final ui.Image image = await boundary.toImage(pixelRatio: 1.2);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      return byteData?.buffer.asUint8List();
    } catch (_) {
      return null;
    }
  }

  Future<void> _switchCamera() async {
    if (_useWindowsCamera) {
      await _winCamera?.switchCamera();
    } else {
      await _mobileCameraController?.switchCamera();
    }
  }

  Future<void> _toggleTorch() async {
    if (_useWindowsCamera) {
      await _winCamera?.toggleTorch();
    } else {
      await _mobileCameraController?.toggleTorch();
    }
  }

  Future<void> _triggerTokenCheckIn(String rawValue, {Uint8List? capturedImage}) async {
    if (_isProcessingScan) return;
    final clean = rawValue.trim();
    if (clean.isEmpty) return;

    final now = DateTime.now();
    if (_lastScannedQr == clean && _lastScanTime != null) {
      final elapsed = now.difference(_lastScanTime!).inSeconds;
      if (elapsed < 12) {
        // Prevent continuous repeated scans of the same QR if left in front of the camera
        return;
      }
    }
    _lastScannedQr = clean;
    _lastScanTime = now;

    final previewStatus = _sync.previewMemberStatus(clean);
    final cachedMember = _sync.findMember(clean);
    final isAlreadyChecked = previewStatus == 'already_checked_in' || _sync.isCheckedInToday(clean);
    final needsPhoto = !isAlreadyChecked &&
        (previewStatus == 'visitor' || previewStatus == 'due' || previewStatus == 'expired');

    setState(() {
      _isProcessingScan = true;
      _activeScanStatus = isAlreadyChecked ? 'already_checked_in' : previewStatus;
      _activeScanName = cachedMember?.name ??
          (previewStatus == 'visitor' ? 'Visitor Pass' : clean);
    });

    Uint8List? verificationPhotoBytes;

    // For Due (Orange), Visitor (Blue), and Expired (Red):
    // Show status screen & wait 7 seconds with countdown before taking verification photo!
    if (needsPhoto) {
      setState(() {
        _isCapturingPhoto = true;
        _photoCountdown = 7;
      });
      for (int i = 7; i >= 1; i--) {
        if (!mounted) return;
        setState(() => _photoCountdown = i);
        await Future.delayed(const Duration(seconds: 1));
      }
      if (!mounted) return;

      // Capture live frame after 7 seconds wait
      verificationPhotoBytes = await _captureVerificationFrame() ?? capturedImage;
      if (mounted) {
        setState(() => _isCapturingPhoto = false);
      }
    }

    final result = await _sync.processScan(clean, visitorPhotoBytes: verificationPhotoBytes);

    if (mounted) {
      setState(() {
        _activeScanStatus = result.status;
        _activeResult = result;
      });

      _cooldownTimer?.cancel();
      _cooldownTimer = Timer(const Duration(milliseconds: 3500), () {
        if (mounted) {
          setState(() {
            _activeResult = null;
            _activeScanStatus = null;
            _activeScanName = null;
            _isCapturingPhoto = false;
            _isProcessingScan = false;
          });
        }
      });
    }
  }

  void _dismissResultModal() {
    _cooldownTimer?.cancel();
    setState(() {
      _activeResult = null;
      _activeScanStatus = null;
      _activeScanName = null;
      _isCapturingPhoto = false;
      _isProcessingScan = false;
    });
  }

  bool _isServerConfigQr(String raw) {
    final clean = raw.trim();
    if (clean.contains('"serverUrl"') || clean.contains('"tabletUrl"')) return true;
    if (clean.contains('/tablet') && clean.contains('http')) return true;
    return false;
  }

  Future<void> _handleBarcode(BarcodeCapture capture) async {
    if (_isProcessingScan) return;
    final barcodes = capture.barcodes;
    if (barcodes.isEmpty) return;

    final rawValue = barcodes.first.rawValue;
    if (rawValue == null || rawValue.trim().isEmpty) return;

    if (_isServerConfigQr(rawValue)) {
      await _handleServerQrScanned(rawValue);
      return;
    }

    await _triggerTokenCheckIn(rawValue, capturedImage: capture.image);
  }

  void _openManualAndRosterSheet() {
    final tokenCtrl = TextEditingController();
    String searchQuery = '';

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: const Color(0xFF0F1318),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) {
          final media = MediaQuery.of(ctx);
          final screenW = media.size.width;
          final screenH = media.size.height;
          final shortest = math.min(screenW, screenH);
          final hPad = screenW * 0.035;
          final vPad = screenH * 0.025;

          final allMembers = _sync.cachedMembers;
          final filtered = searchQuery.isEmpty
              ? allMembers
              : allMembers.where((m) {
                  final q = searchQuery.toLowerCase();
                  return m.name.toLowerCase().contains(q) ||
                      m.qrToken.toLowerCase().contains(q) ||
                      m.id.toLowerCase().contains(q) ||
                      (m.phone?.toLowerCase().contains(q) ?? false);
                }).toList();

          return Padding(
            padding: EdgeInsets.only(
              left: hPad,
              right: hPad,
              top: vPad,
              bottom: media.viewInsets.bottom + vPad,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: screenH * 0.84,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Manual Check-In & Offline Roster',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: shortest * 0.026,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              '${allMembers.length} synced members available offline',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: shortest * 0.018,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(ctx),
                        icon: const Icon(Icons.close_rounded, color: Colors.white70),
                      ),
                    ],
                  ),
                  SizedBox(height: screenH * 0.018),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: tokenCtrl,
                          style: TextStyle(color: Colors.white, fontSize: shortest * 0.021),
                          onChanged: (val) => setModalState(() => searchQuery = val.trim()),
                          onSubmitted: (val) {
                            if (val.trim().isNotEmpty) {
                              Navigator.pop(ctx);
                              _triggerTokenCheckIn(val.trim());
                            }
                          },
                          decoration: InputDecoration(
                            filled: true,
                            fillColor: Colors.white.withValues(alpha: 0.06),
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: screenW * 0.018,
                              vertical: screenH * 0.018,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(shortest * 0.018),
                              borderSide: const BorderSide(color: Colors.white12),
                            ),
                            prefixIcon: Icon(
                              Icons.search_rounded,
                              color: _visitorBlue,
                              size: shortest * 0.028,
                            ),
                            hintText: 'Search name or enter QR token (e.g. GYM-... / VIS-...)',
                            hintStyle: TextStyle(
                              color: Colors.white38,
                              fontSize: shortest * 0.019,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: screenW * 0.012),
                      ElevatedButton(
                        onPressed: () {
                          final txt = tokenCtrl.text.trim();
                          if (txt.isNotEmpty) {
                            Navigator.pop(ctx);
                            _triggerTokenCheckIn(txt);
                          }
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _regularGreen,
                          foregroundColor: Colors.black,
                          padding: EdgeInsets.symmetric(
                            horizontal: screenW * 0.022,
                            vertical: screenH * 0.02,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(shortest * 0.018),
                          ),
                        ),
                        child: Text(
                          'Check In',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: shortest * 0.02,
                          ),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: screenH * 0.02),
                  Flexible(
                    child: filtered.isEmpty
                        ? Padding(
                            padding: EdgeInsets.symmetric(vertical: screenH * 0.04),
                            child: Center(
                              child: Text(
                                allMembers.isEmpty
                                    ? 'No cached members yet. Connect to PC server to sync roster.'
                                    : 'No matching member in local cache. Tap "Check In" to scan raw token.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: Colors.white54,
                                  fontSize: shortest * 0.02,
                                ),
                              ),
                            ),
                          )
                        : ListView.separated(
                            shrinkWrap: true,
                            itemCount: filtered.length,
                            separatorBuilder: (_, _) =>
                                const Divider(color: Colors.white10, height: 1),
                            itemBuilder: (context, index) {
                              final MemberItem m = filtered[index];
                              final isVis = m.isVisitor;
                              final Color badgeColor = isVis
                                  ? _visitorBlue
                                  : (m.isExpired
                                      ? _expiredRed
                                      : (m.isDue ? _dueOrange : _regularGreen));
                              final String badgeLabel = isVis
                                  ? 'VISITOR'
                                  : (m.isExpired
                                      ? 'EXPIRED'
                                      : (m.isDue
                                          ? (m.dueAmount > 0
                                              ? 'DUE Rs.${m.dueAmount.toInt()}'
                                              : 'DUE')
                                          : 'ACTIVE'));

                              return ListTile(
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: screenW * 0.01,
                                  vertical: screenH * 0.005,
                                ),
                                leading: CircleAvatar(
                                  backgroundColor: badgeColor.withValues(alpha: 0.15),
                                  child: Icon(
                                    isVis
                                        ? Icons.camera_alt_rounded
                                        : Icons.person_rounded,
                                    color: badgeColor,
                                    size: shortest * 0.026,
                                  ),
                                ),
                                title: Text(
                                  m.name,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                    fontSize: shortest * 0.021,
                                  ),
                                ),
                                subtitle: Text(
                                  '${m.qrToken} • ${m.plan ?? "Member"} • Exp: ${m.expiryDate}',
                                  style: TextStyle(
                                    color: Colors.white54,
                                    fontSize: shortest * 0.017,
                                  ),
                                ),
                                trailing: Container(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: screenW * 0.012,
                                    vertical: screenH * 0.006,
                                  ),
                                  decoration: BoxDecoration(
                                    color: badgeColor.withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(shortest * 0.018),
                                    border: Border.all(
                                        color: badgeColor.withValues(alpha: 0.45)),
                                  ),
                                  child: Text(
                                    badgeLabel,
                                    style: TextStyle(
                                      color: badgeColor,
                                      fontSize: shortest * 0.016,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                onTap: () {
                                  Navigator.pop(ctx);
                                  _triggerTokenCheckIn(m.qrToken);
                                },
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  String? _parseServerUrl(String raw) {
    try {
      final clean = raw.trim();
      if (clean.isEmpty) return null;

      if (clean.startsWith('{') && clean.endsWith('}')) {
        final decoded = jsonDecode(clean);
        if (decoded is Map) {
          if (decoded['serverUrl'] != null && decoded['serverUrl'].toString().isNotEmpty) {
            return _normalizeUrl(decoded['serverUrl'].toString());
          }
          if (decoded['tabletUrl'] != null && decoded['tabletUrl'].toString().isNotEmpty) {
            return _normalizeUrl(decoded['tabletUrl'].toString().replaceAll(RegExp(r'/tablet/?$'), ''));
          }
          if (decoded['primaryIp'] != null && decoded['primaryIp'].toString().isNotEmpty) {
            return 'http://${decoded['primaryIp']}:5000';
          }
        }
      }

      if (clean.contains('/tablet')) {
        return _normalizeUrl(clean.replaceAll(RegExp(r'/tablet/?$'), ''));
      }

      if (clean.startsWith('http://') || clean.startsWith('https://')) {
        return _normalizeUrl(clean);
      }

      if (RegExp(r'^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}(:\d+)?$').hasMatch(clean)) {
        return clean.contains(':') ? 'http://$clean' : 'http://$clean:5000';
      }

      return _normalizeUrl(clean);
    } catch (_) {
      return null;
    }
  }

  String _normalizeUrl(String url) {
    var u = url.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'http://$u';
    }
    return u;
  }

  Future<void> _handleServerQrScanned(String raw) async {
    final parsed = _parseServerUrl(raw);
    if (parsed == null || parsed.isEmpty) return;

    setState(() {
      _isProcessingScan = true;
    });

    await _storage.setServerUrl(parsed);
    final isConnected = await _sync.connect();

    if (mounted) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.clearSnackBars();
      messenger?.showSnackBar(
        SnackBar(
          backgroundColor: isConnected ? _ogYellow : _expiredRed,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 4),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          content: Row(
            children: [
              Icon(
                isConnected ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                color: isConnected ? Colors.black : Colors.white,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  isConnected
                      ? 'Connected to Dashboard ($parsed)!\nSynced ${_sync.cachedMembersCount} members.'
                      : 'Saved $parsed, but could not reach PC.\nEnsure both devices are on the same Wi-Fi.',
                  style: TextStyle(
                    color: isConnected ? Colors.black : Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    await Future.delayed(const Duration(seconds: 2));
    if (mounted) {
      setState(() {
        _isProcessingScan = false;
      });
    }
  }

  Future<void> _openServerQrScanner(
    TextEditingController hostCtrl,
    StateSetter setModalState,
  ) async {
    try {
      if (_useWindowsCamera) {
        await _winCamera?.stop();
      } else {
        await _mobileCameraController?.stop();
      }
    } catch (_) {}

    if (!mounted) return;

    final scannedUrl = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (ctx) => _ServerQrScannerScreen(
          initialUrl: hostCtrl.text,
          useWindowsCamera: _useWindowsCamera,
        ),
        fullscreenDialog: true,
      ),
    );

    try {
      if (_useWindowsCamera) {
        await _winCamera?.start();
      } else {
        await _mobileCameraController?.start();
      }
    } catch (_) {}

    if (!mounted) return;

    if (scannedUrl != null && scannedUrl.isNotEmpty) {
      hostCtrl.text = scannedUrl;
      await _storage.setServerUrl(scannedUrl);
      setModalState(() {});

      final isConnected = await _sync.connect();
      if (!mounted) return;
      setModalState(() {});

      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.clearSnackBars();
      messenger?.showSnackBar(
        SnackBar(
          backgroundColor: isConnected ? _ogYellow : _expiredRed,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          content: Row(
            children: [
              Icon(
                isConnected ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                color: isConnected ? Colors.black : Colors.white,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  isConnected
                      ? 'Connected to Dashboard ($scannedUrl)!\nSynced ${_sync.cachedMembersCount} members.'
                      : 'Saved $scannedUrl, but could not reach PC.\nEnsure both devices are on the same Wi-Fi.',
                  style: TextStyle(
                    color: isConnected ? Colors.black : Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
  }

  void _openSettingsDialog() {
    final hostCtrl = TextEditingController(text: _storage.serverUrl);
    final nameCtrl = TextEditingController(text: _storage.deviceName);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: const Color(0xFF0F1318),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) {
          final media = MediaQuery.of(ctx);
          final screenW = media.size.width;
          final screenH = media.size.height;
          final shortest = math.min(screenW, screenH);
          final viewInsets = media.viewInsets;

          return SingleChildScrollView(
            padding: EdgeInsets.only(
              left: screenW * 0.035,
              right: screenW * 0.035,
              top: screenH * 0.025,
              bottom: viewInsets.bottom + (screenH * 0.03),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: Text(
                        'Kiosk Connection & Settings',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: shortest * 0.026,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(ctx),
                      icon: const Icon(Icons.close_rounded, color: Colors.white70),
                    ),
                  ],
                ),
                SizedBox(height: screenH * 0.018),

                // 1. Live Connection Status Banner
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: screenW * 0.02,
                    vertical: screenH * 0.018,
                  ),
                  decoration: BoxDecoration(
                    color: _sync.isOnline
                        ? _ogYellow.withValues(alpha: 0.12)
                        : _expiredRed.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(shortest * 0.02),
                    border: Border.all(
                      color: _sync.isOnline ? _ogYellow : _expiredRed,
                      width: 1.5,
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: EdgeInsets.all(shortest * 0.012),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: (_sync.isOnline ? _ogYellow : _expiredRed).withValues(alpha: 0.2),
                        ),
                        child: Icon(
                          _sync.isOnline ? Icons.wifi_rounded : Icons.wifi_off_rounded,
                          color: _sync.isOnline ? _ogYellow : _expiredRed,
                          size: shortest * 0.03,
                        ),
                      ),
                      SizedBox(width: screenW * 0.015),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _sync.isOnline ? 'CONNECTED TO DASHBOARD' : 'NOT CONNECTED (OFFLINE)',
                              style: TextStyle(
                                color: _sync.isOnline ? _ogYellow : _expiredRed,
                                fontWeight: FontWeight.bold,
                                fontSize: shortest * 0.02,
                                letterSpacing: 0.5,
                              ),
                            ),
                            SizedBox(height: screenH * 0.004),
                            Text(
                              _sync.isOnline
                                  ? '${_sync.serverUrl} • ${_sync.cachedMembersCount} cached members'
                                  : 'Scan the dashboard QR code or enter Server IP below to connect over Wi-Fi',
                              style: TextStyle(
                                color: _sync.isOnline ? Colors.white70 : Colors.white60,
                                fontSize: shortest * 0.017,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: screenH * 0.018),

                // 2. Scan Dashboard QR to Connect Button
                ElevatedButton.icon(
                  onPressed: () => _openServerQrScanner(hostCtrl, setModalState),
                  icon: Icon(Icons.qr_code_scanner_rounded, color: Colors.black, size: shortest * 0.032),
                  label: Text(
                    'Scan Dashboard QR Code to Connect',
                    style: TextStyle(
                      color: Colors.black,
                      fontWeight: FontWeight.bold,
                      fontSize: shortest * 0.021,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _ogYellow,
                    foregroundColor: Colors.black,
                    minimumSize: Size.fromHeight(screenH * 0.068),
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(shortest * 0.018),
                    ),
                  ),
                ),
                SizedBox(height: screenH * 0.02),

                // Server URL / IP Input (helpful on Windows tablets)
                Text(
                  'Dashboard Server URL / IP (e.g. http://192.168.1.10:5000)',
                  style: TextStyle(color: Colors.white70, fontSize: shortest * 0.018),
                ),
                SizedBox(height: screenH * 0.008),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: hostCtrl,
                        style: TextStyle(color: Colors.white, fontSize: shortest * 0.02),
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: Colors.white.withValues(alpha: 0.05),
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: screenW * 0.016,
                            vertical: screenH * 0.016,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(shortest * 0.015),
                          ),
                          hintText: 'http://192.168.1.100:5000',
                          hintStyle: const TextStyle(color: Colors.white38),
                        ),
                      ),
                    ),
                    SizedBox(width: screenW * 0.012),
                    ElevatedButton(
                      onPressed: () async {
                        final parsed = _parseServerUrl(hostCtrl.text);
                        if (parsed != null && parsed.isNotEmpty) {
                          hostCtrl.text = parsed;
                          await _storage.setServerUrl(parsed);
                          await _sync.connect();
                          setModalState(() {});
                        }
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _regularGreen,
                        foregroundColor: Colors.black,
                        padding: EdgeInsets.symmetric(
                          horizontal: screenW * 0.02,
                          vertical: screenH * 0.018,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(shortest * 0.015),
                        ),
                      ),
                      child: Text(
                        'Connect',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: shortest * 0.019,
                        ),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: screenH * 0.018),

                Text(
                  'Kiosk Device Name',
                  style: TextStyle(color: Colors.white70, fontSize: shortest * 0.018),
                ),
                SizedBox(height: screenH * 0.008),
                TextField(
                  controller: nameCtrl,
                  style: TextStyle(color: Colors.white, fontSize: shortest * 0.02),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.05),
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: screenW * 0.016,
                      vertical: screenH * 0.016,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(shortest * 0.015),
                    ),
                    hintText: 'Front Desk Windows Tablet',
                    hintStyle: const TextStyle(color: Colors.white38),
                  ),
                ),
                SizedBox(height: screenH * 0.018),
                Wrap(
                  spacing: screenW * 0.012,
                  runSpacing: screenH * 0.012,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        final sm = ScaffoldMessenger.of(context);
                        final n = await _sync.syncMembersRoster();
                        setModalState(() {});
                        sm.showSnackBar(
                          SnackBar(
                            content: Text('Synced $n members to offline cache!'),
                          ),
                        );
                      },
                      icon: Icon(Icons.sync_rounded, size: shortest * 0.024),
                      label: Text('Sync Roster (${_sync.cachedMembersCount})'),
                      style: OutlinedButton.styleFrom(foregroundColor: _regularGreen),
                    ),
                    if (_sync.pendingScansCount > 0)
                      OutlinedButton.icon(
                        onPressed: () async {
                          final sm = ScaffoldMessenger.of(context);
                          final flushed = await _sync.flushOfflineScans();
                          setModalState(() {});
                          sm.showSnackBar(
                            SnackBar(
                              content: Text(
                                flushed > 0
                                    ? 'Uploaded $flushed queued offline scans to PC!'
                                    : 'Still offline — ${_sync.pendingScansCount} scans safely queued.',
                              ),
                            ),
                          );
                        },
                        icon: Icon(Icons.cloud_upload_rounded, size: shortest * 0.024),
                        label: Text('Upload Queued (${_sync.pendingScansCount})'),
                        style: OutlinedButton.styleFrom(foregroundColor: _dueOrange),
                      ),
                  ],
                ),
                SizedBox(height: screenH * 0.022),
                ElevatedButton.icon(
                  onPressed: () async {
                    final nav = Navigator.of(ctx);
                    if (hostCtrl.text.trim().isNotEmpty) {
                      final parsed = _parseServerUrl(hostCtrl.text);
                      if (parsed != null && parsed.isNotEmpty) {
                        await _storage.setServerUrl(parsed);
                        unawaited(_sync.connect());
                      }
                    }
                    await _storage.setDeviceName(nameCtrl.text);
                    nav.pop();
                  },
                  icon: const Icon(Icons.check_rounded, color: Colors.black),
                  label: Text(
                    'Done',
                    style: TextStyle(
                      color: Colors.black,
                      fontWeight: FontWeight.bold,
                      fontSize: shortest * 0.021,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _ogYellow,
                    minimumSize: Size.fromHeight(screenH * 0.065),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(shortest * 0.016),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildCameraViewportContent() {
    if (_useWindowsCamera) {
      final cam = _winCamera;
      if (cam == null || cam.isInitializing) {
        return Container(
          color: const Color(0xFF141922),
          alignment: Alignment.center,
          child: const CircularProgressIndicator(color: _ogYellow),
        );
      }
      if (!cam.isInitialized || cam.controller == null) {
        return Container(
          color: const Color(0xFF141922),
          padding: const EdgeInsets.all(16.0),
          alignment: Alignment.center,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.videocam_off_rounded,
                color: _expiredRed,
                size: 38,
              ),
              const SizedBox(height: 8),
              Text(
                cam.errorMessage ?? 'Camera Inactive',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () => cam.initialize(),
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('Retry Camera'),
                style: OutlinedButton.styleFrom(foregroundColor: _ogYellow),
              ),
            ],
          ),
        );
      }
      return RepaintBoundary(
        key: cam.previewRepaintKey,
        child: SizedBox.expand(
          child: FittedBox(
            fit: BoxFit.cover,
            clipBehavior: Clip.hardEdge,
            child: SizedBox(
              width: cam.controller!.value.previewSize?.width ?? 640,
              height: cam.controller!.value.previewSize?.height ?? 480,
              child: CameraPreview(cam.controller!),
            ),
          ),
        ),
      );
    }

    return RepaintBoundary(
      key: _mobileCameraRepaintKey,
      child: MobileScanner(
        controller: _mobileCameraController!,
        fit: BoxFit.cover,
        onDetect: _handleBarcode,
        errorBuilder: (ctx, err) => Container(
          color: const Color(0xFF141922),
          padding: const EdgeInsets.all(16.0),
          alignment: Alignment.center,
          child: const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.videocam_off_rounded,
                color: _expiredRed,
                size: 38,
              ),
              SizedBox(height: 8),
              Text(
                'Camera Inactive',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeThemeColor = _colorForStatus(_activeScanStatus);

    return KeyboardListener(
      focusNode: _keyboardFocusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: Scaffold(
        backgroundColor: _bgDark,
        resizeToAvoidBottomInset: false,
        body: LayoutBuilder(
          builder: (context, screenConstraints) {
            final screenW = screenConstraints.maxWidth;
            final screenH = screenConstraints.maxHeight;
            final shortest = math.min(screenW, screenH);
            final isHorizontal = screenW >= screenH;

            return Stack(
              fit: StackFit.expand,
              children: [
                // 1. Sleek Web App Background Theme (Graphite Gradient)
                Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color(0xFF0F141C),
                        Color(0xFF0A0D12),
                      ],
                    ),
                  ),
                ),

                // 1b. Status-Colored Frame Glow when active scan triggers (Red/Orange/Blue/Green)
                if (_activeScanStatus != null)
                  IgnorePointer(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      decoration: BoxDecoration(
                        border: Border.all(
                          color: activeThemeColor.withValues(alpha: 0.8),
                          width: shortest * 0.012,
                        ),
                      ),
                    ),
                  ),

                // 2. Main Content: Top HUD + Dynamic Horizontal Body
                SafeArea(
                  child: Column(
                    children: [
                      // Top HUD Status Bar (Lá Fitness Logo & Connection Badge)
                      _buildTopHudBar(screenW, screenH, shortest),

                      // Middle Section: Dynamic Horizontal Layout for Windows Tablet
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, middleConstraints) {
                            final availW = middleConstraints.maxWidth;
                            final availH = middleConstraints.maxHeight;
                            final midShortest = math.min(availW, availH);

                            // Dynamic scanner viewport dimensions without hardcoded caps
                            final double scannerSide = isHorizontal
                                ? math.min(availW * 0.48, availH * 0.84)
                                : math.min(availW * 0.82, availH * 0.58);

                            final scannerCard = Container(
                              width: scannerSide,
                              height: scannerSide,
                              decoration: BoxDecoration(
                                color: const Color(0xFF141922),
                                borderRadius: BorderRadius.circular(scannerSide * 0.065),
                                border: Border.all(
                                  color: activeThemeColor.withValues(alpha: 0.85),
                                  width: (scannerSide * 0.009).clamp(2.0, 6.0),
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: activeThemeColor.withValues(alpha: 0.22),
                                    blurRadius: scannerSide * 0.07,
                                    spreadRadius: scannerSide * 0.008,
                                  ),
                                ],
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(scannerSide * 0.058),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    // Live Camera Feed strictly confined to this window
                                    _buildCameraViewportContent(),

                                    // Corner reticle guides
                                    CustomPaint(
                                      size: Size(scannerSide, scannerSide),
                                      painter: _ReticlePainter(color: activeThemeColor),
                                    ),

                                    // Photo verification 5-second countdown overlay
                                    if (_isCapturingPhoto)
                                      Container(
                                        color: Colors.black.withValues(alpha: 0.5),
                                        alignment: Alignment.center,
                                        padding: EdgeInsets.all(scannerSide * 0.05),
                                        child: FittedBox(
                                          fit: BoxFit.scaleDown,
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Container(
                                                width: scannerSide * 0.22,
                                                height: scannerSide * 0.22,
                                                decoration: BoxDecoration(
                                                  shape: BoxShape.circle,
                                                  color: Colors.black.withValues(alpha: 0.7),
                                                  border: Border.all(
                                                    color: activeThemeColor,
                                                    width: scannerSide * 0.01,
                                                  ),
                                                  boxShadow: [
                                                    BoxShadow(
                                                      color: activeThemeColor.withValues(alpha: 0.4),
                                                      blurRadius: scannerSide * 0.04,
                                                      spreadRadius: 2,
                                                    ),
                                                  ],
                                                ),
                                                alignment: Alignment.center,
                                                child: Text(
                                                  '$_photoCountdown',
                                                  style: TextStyle(
                                                    color: activeThemeColor,
                                                    fontWeight: FontWeight.w900,
                                                    fontSize: scannerSide * 0.1,
                                                  ),
                                                ),
                                              ),
                                              SizedBox(height: scannerSide * 0.035),
                                              Container(
                                                padding: EdgeInsets.symmetric(
                                                  horizontal: scannerSide * 0.04,
                                                  vertical: scannerSide * 0.015,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: activeThemeColor,
                                                  borderRadius: BorderRadius.circular(scannerSide * 0.04),
                                                ),
                                                child: Text(
                                                  _labelForStatus(_activeScanStatus),
                                                  style: TextStyle(
                                                    color: Colors.black,
                                                    fontWeight: FontWeight.w900,
                                                    fontSize: scannerSide * 0.036,
                                                    letterSpacing: 0.6,
                                                  ),
                                                ),
                                              ),
                                              SizedBox(height: scannerSide * 0.02),
                                              if (_activeScanName != null) ...[
                                                Text(
                                                  _activeScanName!,
                                                  style: TextStyle(
                                                    color: Colors.white,
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: scannerSide * 0.05,
                                                  ),
                                                ),
                                                SizedBox(height: scannerSide * 0.015),
                                              ],
                                              Text(
                                                'HOLD STILL • PHOTO IN ${_photoCountdown}s',
                                                textAlign: TextAlign.center,
                                                style: TextStyle(
                                                  color: activeThemeColor,
                                                  fontWeight: FontWeight.w900,
                                                  fontSize: scannerSide * 0.048,
                                                  letterSpacing: 0.8,
                                                ),
                                              ),
                                              SizedBox(height: scannerSide * 0.01),
                                              Text(
                                                'Taking verification photo...',
                                                style: TextStyle(
                                                  color: Colors.white70,
                                                  fontSize: scannerSide * 0.036,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      )
                                    else
                                      AnimatedBuilder(
                                        animation: _laserController,
                                        builder: (context, child) {
                                          final minTop = scannerSide * 0.06;
                                          final maxTravel = scannerSide * 0.86;
                                          return Positioned(
                                            top: minTop + (_laserController.value * maxTravel),
                                            left: scannerSide * 0.04,
                                            right: scannerSide * 0.04,
                                            child: Container(
                                              height: (scannerSide * 0.009).clamp(2.5, 5.0),
                                              decoration: BoxDecoration(
                                                gradient: LinearGradient(
                                                  colors: [
                                                    Colors.transparent,
                                                    activeThemeColor,
                                                    Colors.white,
                                                    activeThemeColor,
                                                    Colors.transparent,
                                                  ],
                                                ),
                                                boxShadow: [
                                                  BoxShadow(
                                                    color: activeThemeColor.withValues(alpha: 0.8),
                                                    blurRadius: 10,
                                                    spreadRadius: 2,
                                                  ),
                                                ],
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                  ],
                                ),
                              ),
                            );

                            final promptWidget = Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: availW * 0.022,
                                vertical: availH * 0.018,
                              ),
                              decoration: BoxDecoration(
                                color: _isCapturingPhoto
                                    ? activeThemeColor.withValues(alpha: 0.9)
                                    : const Color(0xFF141922),
                                borderRadius: BorderRadius.circular(midShortest * 0.05),
                                border: Border.all(
                                  color: _isCapturingPhoto
                                      ? Colors.white
                                      : activeThemeColor.withValues(alpha: 0.45),
                                  width: 1.5,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _isCapturingPhoto
                                        ? Icons.camera_front_rounded
                                        : Icons.qr_code_scanner_rounded,
                                    color: _isCapturingPhoto ? Colors.black : activeThemeColor,
                                    size: midShortest * 0.036,
                                  ),
                                  SizedBox(width: availW * 0.01),
                                  Flexible(
                                    child: Text(
                                      _isCapturingPhoto
                                          ? 'LOOK AT CAMERA — PHOTO IN ${_photoCountdown}s...'
                                          : 'Align Member / Visitor Pass QR in Frame',
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: _isCapturingPhoto ? Colors.black : Colors.white,
                                        fontWeight: FontWeight.w800,
                                        fontSize: midShortest * 0.026,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );

                            // Horizontal screen layout: Camera Viewport on Left, Prompt + Status + Controls on Right
                            if (isHorizontal) {
                              return Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: availW * 0.035,
                                  vertical: availH * 0.025,
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    Expanded(
                                      flex: 6,
                                      child: Center(child: scannerCard),
                                    ),
                                    SizedBox(width: availW * 0.03),
                                    Expanded(
                                      flex: 5,
                                      child: Center(
                                        child: SingleChildScrollView(
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            crossAxisAlignment: CrossAxisAlignment.stretch,
                                            children: [
                                              Center(child: promptWidget),
                                              SizedBox(height: availH * 0.035),
                                              _buildHorizontalStatusPanel(availW, availH, midShortest),
                                              SizedBox(height: availH * 0.035),
                                              _buildControlsPanel(availW, availH, midShortest),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }

                            // Fallback if window is resized vertically
                            return Column(
                              children: [
                                Expanded(
                                  child: Center(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        promptWidget,
                                        SizedBox(height: availH * 0.03),
                                        scannerCard,
                                      ],
                                    ),
                                  ),
                                ),
                                Padding(
                                  padding: EdgeInsets.fromLTRB(
                                    availW * 0.03,
                                    availH * 0.01,
                                    availW * 0.03,
                                    availH * 0.025,
                                  ),
                                  child: _buildControlsPanel(availW, availH, midShortest),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),

                // 3. Adaptive Scan Result Card Modal (Green / Blue / Orange / Red)
                if (_activeResult != null) _buildResultModal(_activeResult!),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildHorizontalStatusPanel(double availW, double availH, double midShortest) {
    return Container(
      padding: EdgeInsets.all(midShortest * 0.035),
      decoration: BoxDecoration(
        color: const Color(0xFF10151E),
        borderRadius: BorderRadius.circular(midShortest * 0.035),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                _sync.isOnline ? Icons.cloud_done_rounded : Icons.cloud_off_rounded,
                color: _sync.isOnline ? _ogYellow : _expiredRed,
                size: midShortest * 0.038,
              ),
              SizedBox(width: availW * 0.01),
              Expanded(
                child: Text(
                  _sync.isOnline ? 'Live Dashboard Sync Active' : 'Offline Mode (Auto-Queue Active)',
                  style: TextStyle(
                    color: _sync.isOnline ? _ogYellow : _expiredRed,
                    fontWeight: FontWeight.bold,
                    fontSize: midShortest * 0.025,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: availH * 0.015),
          Text(
            'Hold your Member QR Pass or Visitor Pass in front of the camera for instant verification.',
            style: TextStyle(
              color: Colors.white70,
              fontSize: midShortest * 0.021,
              height: 1.35,
            ),
          ),
          SizedBox(height: availH * 0.02),
          Wrap(
            spacing: availW * 0.012,
            runSpacing: availH * 0.01,
            children: [
              _buildLegendChip('Active', _regularGreen, midShortest),
              _buildLegendChip('Visitor', _visitorBlue, midShortest),
              _buildLegendChip('Due', _dueOrange, midShortest),
              _buildLegendChip('Expired', _expiredRed, midShortest),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLegendChip(String label, Color color, double midShortest) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: midShortest * 0.022,
        vertical: midShortest * 0.01,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(midShortest * 0.025),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: midShortest * 0.016,
            height: midShortest * 0.016,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          SizedBox(width: midShortest * 0.012),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.bold,
              fontSize: midShortest * 0.019,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopHudBar(double screenW, double screenH, double shortest) {
    final pendingCount = _sync.pendingScansCount;
    final iconBoxSize = (shortest * 0.058).clamp(32.0, 64.0);

    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: screenW * 0.022,
        vertical: screenH * 0.016,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFF10151E),
        border: Border(
          bottom: BorderSide(
            color: Colors.white.withValues(alpha: 0.08),
            width: 1,
          ),
        ),
      ),
      child: Row(
        children: [
          // Brand Logo & Title: Lá Fitness
          Expanded(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: iconBoxSize,
                  height: iconBoxSize,
                  decoration: BoxDecoration(
                    color: _ogYellow.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(iconBoxSize * 0.28),
                    border: Border.all(color: _ogYellow, width: 1.5),
                    boxShadow: [
                      BoxShadow(
                        color: _ogYellow.withValues(alpha: 0.2),
                        blurRadius: 8,
                        spreadRadius: 1,
                      ),
                    ],
                  ),
                  child: Icon(
                    Icons.fitness_center_rounded,
                    color: _ogYellow,
                    size: iconBoxSize * 0.52,
                  ),
                ),
                SizedBox(width: screenW * 0.012),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'LÁ FITNESS',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w900,
                          fontSize: shortest * 0.026,
                          letterSpacing: 0.8,
                        ),
                      ),
                      Text(
                        'ATTENDANCE KIOSK',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: _ogYellow.withValues(alpha: 0.9),
                          fontSize: shortest * 0.015,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.6,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: screenW * 0.01),

          // Status Badges & Action Buttons
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Online / Offline Status Pill
              GestureDetector(
                onTap: () => _sync.connect(),
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: screenW * 0.014,
                    vertical: screenH * 0.01,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141922),
                    borderRadius: BorderRadius.circular(shortest * 0.03),
                    border: Border.all(
                      color: _sync.isOnline
                          ? _ogYellow.withValues(alpha: 0.75)
                          : _expiredRed.withValues(alpha: 0.75),
                      width: 1.5,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _sync.isOnline ? Icons.wifi_rounded : Icons.wifi_off_rounded,
                        color: _sync.isOnline ? _ogYellow : _expiredRed,
                        size: shortest * 0.022,
                      ),
                      SizedBox(width: screenW * 0.006),
                      Container(
                        width: shortest * 0.011,
                        height: shortest * 0.011,
                        decoration: BoxDecoration(
                          color: _sync.isOnline ? _ogYellow : _expiredRed,
                          shape: BoxShape.circle,
                        ),
                      ),
                      SizedBox(width: screenW * 0.006),
                      Text(
                        _sync.isOnline ? 'Connected' : 'Not Connected',
                        style: TextStyle(
                          color: _sync.isOnline ? _ogYellow : _expiredRed,
                          fontSize: shortest * 0.018,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(width: screenW * 0.008),

              // Cached Members Count (Tap to view offline roster)
              GestureDetector(
                onTap: _openManualAndRosterSheet,
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: screenW * 0.012,
                    vertical: screenH * 0.01,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141922),
                    borderRadius: BorderRadius.circular(shortest * 0.03),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.15)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.people_alt_rounded, color: _visitorBlue, size: shortest * 0.022),
                      SizedBox(width: screenW * 0.005),
                      Text(
                        '${_sync.cachedMembersCount}',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: shortest * 0.018,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // Pending Offline Queue Badge
              if (pendingCount > 0) ...[
                SizedBox(width: screenW * 0.008),
                GestureDetector(
                  onTap: () => _sync.flushOfflineScans(),
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: screenW * 0.012,
                      vertical: screenH * 0.01,
                    ),
                    decoration: BoxDecoration(
                      color: _dueOrange.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(shortest * 0.03),
                      border: Border.all(color: _dueOrange.withValues(alpha: 0.7)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.cloud_upload_rounded,
                          color: _dueOrange,
                          size: shortest * 0.022,
                        ),
                        SizedBox(width: screenW * 0.005),
                        Text(
                          '$pendingCount',
                          style: TextStyle(
                            color: _dueOrange,
                            fontSize: shortest * 0.018,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],

              SizedBox(width: screenW * 0.008),

              // Settings Icon
              IconButton(
                onPressed: _openSettingsDialog,
                icon: Icon(
                  Icons.settings_rounded,
                  color: _sync.isOnline ? _ogYellow : _expiredRed,
                  size: shortest * 0.03,
                ),
                style: IconButton.styleFrom(
                  backgroundColor: const Color(0xFF141922),
                  side: BorderSide(
                    color: (_sync.isOnline ? _ogYellow : _expiredRed).withValues(alpha: 0.5),
                    width: 1.2,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildControlsPanel(double availW, double availH, double midShortest) {
    final btnPadding = EdgeInsets.symmetric(
      horizontal: availW * 0.02,
      vertical: availH * 0.018,
    );
    final labelStyle = TextStyle(
      fontSize: midShortest * 0.022,
      fontWeight: FontWeight.w600,
    );
    final iconSize = midShortest * 0.028;

    return Wrap(
      alignment: WrapAlignment.center,
      spacing: availW * 0.014,
      runSpacing: availH * 0.014,
      children: [
        OutlinedButton.icon(
          onPressed: _switchCamera,
          icon: Icon(Icons.cameraswitch_rounded, size: iconSize),
          label: Text('Flip Camera', style: labelStyle),
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.white,
            backgroundColor: Colors.black.withValues(alpha: 0.65),
            side: const BorderSide(color: Colors.white24),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(midShortest * 0.04),
            ),
            padding: btnPadding,
          ),
        ),
        OutlinedButton.icon(
          onPressed: _toggleTorch,
          icon: Icon(Icons.flash_on_rounded, size: iconSize),
          label: Text('Flashlight', style: labelStyle),
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.white,
            backgroundColor: Colors.black.withValues(alpha: 0.65),
            side: const BorderSide(color: Colors.white24),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(midShortest * 0.04),
            ),
            padding: btnPadding,
          ),
        ),
        OutlinedButton.icon(
          onPressed: _openManualAndRosterSheet,
          icon: Icon(Icons.fact_check_rounded, size: iconSize, color: _visitorBlue),
          label: Text('Manual / Roster', style: labelStyle),
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.white,
            backgroundColor: Colors.black.withValues(alpha: 0.65),
            side: BorderSide(color: _visitorBlue.withValues(alpha: 0.45)),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(midShortest * 0.04),
            ),
            padding: btnPadding,
          ),
        ),
      ],
    );
  }

  Widget _buildResultModal(ScanResultInfo res) {
    Color themeColor = _regularGreen;
    String bannerText = 'REGULAR MEMBER • ACCESS GRANTED';
    IconData icon = Icons.check_circle_rounded;

    if (res.isAlreadyCheckedIn) {
      themeColor = _alreadyCyan;
      bannerText = 'ALREADY CHECKED IN TODAY';
      icon = Icons.verified_user_rounded;
    } else if (res.isVisitor) {
      themeColor = _visitorBlue;
      bannerText = 'VISITOR PASS • PHOTO CAPTURED';
      icon = Icons.camera_alt_rounded;
    } else if (res.isDue) {
      themeColor = _dueOrange;
      bannerText = res.dueAmount > 0
          ? 'UDHAAR DUE (Rs. ${res.dueAmount.toInt()}) • PHOTO CAPTURED'
          : 'PAYMENT DUE • PHOTO CAPTURED';
      icon = Icons.warning_amber_rounded;
    } else if (res.isExpired) {
      themeColor = _expiredRed;
      bannerText = 'MEMBERSHIP EXPIRED • PHOTO CAPTURED';
      icon = Icons.cancel_rounded;
    } else if (!res.isRecognized) {
      themeColor = _expiredRed;
      bannerText = 'UNRECOGNIZED PASS';
      icon = Icons.help_outline_rounded;
    }

    return GestureDetector(
      onTap: _dismissResultModal,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxW = constraints.maxWidth;
          final maxH = constraints.maxHeight;
          final shortest = math.min(maxW, maxH);
          final cardMaxW = maxW * 0.52;

          return Container(
            decoration: BoxDecoration(
              color: themeColor.withValues(alpha: 0.28),
              border: Border.all(color: themeColor, width: shortest * 0.015),
            ),
            alignment: Alignment.center,
            padding: EdgeInsets.all(shortest * 0.03),
            child: SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: cardMaxW),
                child: Container(
                  padding: EdgeInsets.all(shortest * 0.045),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0E131A),
                    borderRadius: BorderRadius.circular(shortest * 0.04),
                    border: Border.all(
                      color: themeColor,
                      width: 2.5,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: themeColor.withValues(alpha: 0.45),
                        blurRadius: 45,
                        spreadRadius: 6,
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (res.visitorPhotoBytes != null) ...[
                        Container(
                          width: shortest * 0.18,
                          height: shortest * 0.18,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: themeColor, width: 3),
                            boxShadow: [
                              BoxShadow(
                                color: themeColor.withValues(alpha: 0.4),
                                blurRadius: 16,
                              ),
                            ],
                          ),
                          child: ClipOval(
                            child: Image.memory(
                              res.visitorPhotoBytes!,
                              fit: BoxFit.cover,
                            ),
                          ),
                        ),
                      ] else
                        Icon(icon, color: themeColor, size: shortest * 0.11),
                      SizedBox(height: shortest * 0.022),
                      Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: shortest * 0.025,
                          vertical: shortest * 0.01,
                        ),
                        decoration: BoxDecoration(
                          color: themeColor.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(shortest * 0.03),
                          border: Border.all(color: themeColor.withValues(alpha: 0.5)),
                        ),
                        child: Text(
                          bannerText,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: themeColor,
                            fontWeight: FontWeight.w900,
                            fontSize: shortest * 0.022,
                            letterSpacing: 0.7,
                          ),
                        ),
                      ),
                      SizedBox(height: shortest * 0.022),
                      if (!res.isOnline)
                        Container(
                          margin: EdgeInsets.only(bottom: shortest * 0.016),
                          padding: EdgeInsets.symmetric(
                            horizontal: shortest * 0.018,
                            vertical: shortest * 0.008,
                          ),
                          decoration: BoxDecoration(
                            color: _dueOrange.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(shortest * 0.02),
                          ),
                          child: Text(
                            'Offline Check-in Queued (${_sync.pendingScansCount} pending)',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: _dueOrange,
                              fontSize: shortest * 0.019,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      Text(
                        res.memberName,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: shortest * 0.038,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      SizedBox(height: shortest * 0.01),
                      Text(
                        '${res.plan}${res.expiryDate.isNotEmpty ? " • Valid: ${res.expiryDate}" : ""}',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: shortest * 0.022,
                        ),
                      ),
                      if (res.isAlreadyCheckedIn) ...[
                        SizedBox(height: shortest * 0.015),
                        Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: shortest * 0.022,
                            vertical: shortest * 0.01,
                          ),
                          decoration: BoxDecoration(
                            color: _alreadyCyan.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(shortest * 0.018),
                            border: Border.all(color: _alreadyCyan.withValues(alpha: 0.45)),
                          ),
                          child: Text(
                            'Daily attendance already marked! Have a great workout.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: _alreadyCyan,
                              fontWeight: FontWeight.bold,
                              fontSize: shortest * 0.021,
                            ),
                          ),
                        ),
                      ],
                      if (res.dueAmount > 0) ...[
                        SizedBox(height: shortest * 0.015),
                        Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: shortest * 0.022,
                            vertical: shortest * 0.01,
                          ),
                          decoration: BoxDecoration(
                            color: _dueOrange.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(shortest * 0.018),
                            border: Border.all(color: _dueOrange.withValues(alpha: 0.45)),
                          ),
                          child: Text(
                            'Pending Udhaar: Rs. ${res.dueAmount.toInt()}',
                            style: TextStyle(
                              color: _dueOrange,
                              fontWeight: FontWeight.bold,
                              fontSize: shortest * 0.021,
                            ),
                          ),
                        ),
                      ],
                      SizedBox(height: shortest * 0.03),
                      LinearProgressIndicator(
                        backgroundColor: Colors.white10,
                        color: themeColor,
                        minHeight: shortest * 0.007,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _ReticlePainter extends CustomPainter {
  final Color color;
  _ReticlePainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = (size.width * 0.014).clamp(3.0, 6.0)
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    final cornerLength = size.width * 0.12;

    // Top Left
    canvas.drawLine(const Offset(0, 0), Offset(cornerLength, 0), paint);
    canvas.drawLine(const Offset(0, 0), Offset(0, cornerLength), paint);

    // Top Right
    canvas.drawLine(Offset(size.width, 0), Offset(size.width - cornerLength, 0), paint);
    canvas.drawLine(Offset(size.width, 0), Offset(size.width, cornerLength), paint);

    // Bottom Left
    canvas.drawLine(Offset(0, size.height), Offset(cornerLength, size.height), paint);
    canvas.drawLine(Offset(0, size.height), Offset(0, size.height - cornerLength), paint);

    // Bottom Right
    canvas.drawLine(
        Offset(size.width, size.height), Offset(size.width - cornerLength, size.height), paint);
    canvas.drawLine(
        Offset(size.width, size.height), Offset(size.width, size.height - cornerLength), paint);
  }

  @override
  bool shouldRepaint(covariant _ReticlePainter oldDelegate) => oldDelegate.color != color;
}

/// Dedicated Scanner Screen to auto-pair with the Dashboard Tablet Kiosk QR Code
class _ServerQrScannerScreen extends StatefulWidget {
  final String initialUrl;
  final bool useWindowsCamera;

  const _ServerQrScannerScreen({
    required this.initialUrl,
    required this.useWindowsCamera,
  });

  @override
  State<_ServerQrScannerScreen> createState() => _ServerQrScannerScreenState();
}

class _ServerQrScannerScreenState extends State<_ServerQrScannerScreen> {
  WindowsCameraManager? _winCamera;
  MobileScannerController? _mobileController;
  bool _scanned = false;

  @override
  void initState() {
    super.initState();
    if (widget.useWindowsCamera) {
      _winCamera = WindowsCameraManager(
        onQrDetected: (raw, _) {
          if (_scanned) return;
          final parsed = _parseUrl(raw);
          if (parsed != null && parsed.isNotEmpty) {
            _scanned = true;
            Navigator.pop(context, parsed);
          }
        },
      );
      _winCamera!.addListener(_onUpdate);
      _winCamera!.initialize();
    } else {
      _mobileController = MobileScannerController(
        detectionSpeed: DetectionSpeed.normal,
        facing: CameraFacing.back,
        torchEnabled: false,
      );
    }
  }

  void _onUpdate() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _winCamera?.removeListener(_onUpdate);
    _winCamera?.dispose();
    _mobileController?.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_scanned) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue?.trim() ?? '';
      if (raw.isNotEmpty) {
        final parsed = _parseUrl(raw);
        if (parsed != null && parsed.isNotEmpty) {
          _scanned = true;
          Navigator.pop(context, parsed);
          break;
        }
      }
    }
  }

  String? _parseUrl(String raw) {
    try {
      final clean = raw.trim();
      if (clean.isEmpty) return null;
      if (clean.startsWith('{') && clean.endsWith('}')) {
        final decoded = jsonDecode(clean);
        if (decoded is Map) {
          if (decoded['serverUrl'] != null && decoded['serverUrl'].toString().isNotEmpty) {
            return _normalize(decoded['serverUrl'].toString());
          }
          if (decoded['tabletUrl'] != null && decoded['tabletUrl'].toString().isNotEmpty) {
            return _normalize(decoded['tabletUrl'].toString().replaceAll(RegExp(r'/tablet/?$'), ''));
          }
          if (decoded['primaryIp'] != null && decoded['primaryIp'].toString().isNotEmpty) {
            return 'http://${decoded['primaryIp']}:5000';
          }
        }
      }
      if (clean.contains('/tablet')) {
        return _normalize(clean.replaceAll(RegExp(r'/tablet/?$'), ''));
      }
      if (clean.startsWith('http://') || clean.startsWith('https://')) {
        return _normalize(clean);
      }
      if (RegExp(r'^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}(:\d+)?$').hasMatch(clean)) {
        return clean.contains(':') ? 'http://$clean' : 'http://$clean:5000';
      }
      return _normalize(clean);
    } catch (_) {
      return null;
    }
  }

  String _normalize(String url) {
    var u = url.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'http://$u';
    }
    return u;
  }

  @override
  Widget build(BuildContext context) {
    const ogYellow = Color(0xFFFFB703);

    return Scaffold(
      backgroundColor: Colors.black,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final maxW = constraints.maxWidth;
          final maxH = constraints.maxHeight;
          final shortest = math.min(maxW, maxH);
          final reticleSize = shortest * 0.52;

          return Stack(
            fit: StackFit.expand,
            children: [
              if (widget.useWindowsCamera)
                (_winCamera != null && _winCamera!.isInitialized && _winCamera!.controller != null)
                    ? RepaintBoundary(
                        key: _winCamera!.previewRepaintKey,
                        child: SizedBox.expand(
                          child: FittedBox(
                            fit: BoxFit.cover,
                            clipBehavior: Clip.hardEdge,
                            child: SizedBox(
                              width: _winCamera!.controller!.value.previewSize?.width ?? 640,
                              height: _winCamera!.controller!.value.previewSize?.height ?? 480,
                              child: CameraPreview(_winCamera!.controller!),
                            ),
                          ),
                        ),
                      )
                    : const Center(child: CircularProgressIndicator(color: ogYellow))
              else
                MobileScanner(
                  controller: _mobileController!,
                  fit: BoxFit.cover,
                  onDetect: _onDetect,
                ),

              // Center Reticle Viewport
              Center(
                child: Container(
                  width: reticleSize,
                  height: reticleSize,
                  decoration: BoxDecoration(
                    border: Border.all(color: ogYellow, width: 3),
                    borderRadius: BorderRadius.circular(reticleSize * 0.08),
                    boxShadow: [
                      BoxShadow(
                        color: ogYellow.withValues(alpha: 0.25),
                        blurRadius: 24,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Icon(
                        Icons.qr_code_scanner_rounded,
                        color: ogYellow.withValues(alpha: 0.35),
                        size: reticleSize * 0.32,
                      ),
                    ],
                  ),
                ),
              ),

              // Top Navigation Bar
              SafeArea(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: maxW * 0.025,
                      vertical: maxH * 0.02,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        IconButton(
                          icon: Icon(Icons.arrow_back_rounded, color: Colors.white, size: shortest * 0.04),
                          style: IconButton.styleFrom(
                            backgroundColor: Colors.black.withValues(alpha: 0.6),
                          ),
                          onPressed: () => Navigator.pop(context),
                        ),
                        Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: maxW * 0.02,
                            vertical: maxH * 0.012,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.75),
                            borderRadius: BorderRadius.circular(shortest * 0.03),
                            border: Border.all(color: ogYellow.withValues(alpha: 0.5)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.qr_code_rounded, color: ogYellow, size: shortest * 0.026),
                              SizedBox(width: maxW * 0.01),
                              Text(
                                'Scan Dashboard QR',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: shortest * 0.022,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.flip_camera_android_rounded, color: Colors.white),
                              style: IconButton.styleFrom(
                                backgroundColor: Colors.black.withValues(alpha: 0.6),
                              ),
                              onPressed: () {
                                if (widget.useWindowsCamera) {
                                  _winCamera?.switchCamera();
                                } else {
                                  _mobileController?.switchCamera();
                                }
                              },
                            ),
                            SizedBox(width: maxW * 0.01),
                            IconButton(
                              icon: const Icon(Icons.flash_on_rounded, color: Colors.white),
                              style: IconButton.styleFrom(
                                backgroundColor: Colors.black.withValues(alpha: 0.6),
                              ),
                              onPressed: () {
                                if (widget.useWindowsCamera) {
                                  _winCamera?.toggleTorch();
                                } else {
                                  _mobileController?.toggleTorch();
                                }
                              },
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // Bottom Explanation Box
              SafeArea(
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: Container(
                    margin: EdgeInsets.all(shortest * 0.03),
                    padding: EdgeInsets.symmetric(
                      horizontal: maxW * 0.03,
                      vertical: maxH * 0.02,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.88),
                      borderRadius: BorderRadius.circular(shortest * 0.025),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.15)),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Point camera at the Tablet Kiosk QR code on PC Dashboard',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: shortest * 0.021,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        SizedBox(height: maxH * 0.006),
                        Text(
                          'Both devices must be connected to the SAME Wi-Fi or hotspot',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.65),
                            fontSize: shortest * 0.017,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
