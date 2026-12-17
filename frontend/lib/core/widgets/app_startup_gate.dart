import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:gym_system/core/constants/app_settings.dart';
import 'package:gym_system/core/services/api_service.dart';
import 'package:gym_system/core/theme/colors.dart';
import 'package:gym_system/core/widgets/main_layout.dart';

final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

class AppStartupGate extends StatefulWidget {
  const AppStartupGate({super.key});

  @override
  State<AppStartupGate> createState() => _AppStartupGateState();
}

class _AppStartupGateState extends State<AppStartupGate> with SingleTickerProviderStateMixin {
  bool _isBackendReady = false;
  bool _isAuthenticated = false;
  final TextEditingController _passwordController = TextEditingController();
  String? _passwordError;
  bool _obscurePassword = true;

  String _statusMessage = 'Starting local gym database...';
  bool _showTroubleshooting = false;
  Timer? _startupTimer;
  Timer? _heartbeatTimer;
  int _consecutiveHeartbeatFailures = 0;
  bool _isTerminationDialogShowing = false;
  int _startupAttempts = 0;

  late AnimationController _pulseController;
  late Animation<double> _pulseAnimation;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);
    _pulseAnimation = Tween<double>(begin: 0.92, end: 1.08).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );

    _beginStartupSequence();
  }

  @override
  void dispose() {
    _startupTimer?.cancel();
    _heartbeatTimer?.cancel();
    _pulseController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _beginStartupSequence() {
    setState(() {
      _showTroubleshooting = false;
      _statusMessage = 'Connecting to local database engine...';
      _startupAttempts = 0;
    });

    _startupTimer?.cancel();
    _startupTimer = Timer.periodic(const Duration(milliseconds: 500), (timer) async {
      _startupAttempts++;

      if (_startupAttempts > 40 && !_showTroubleshooting) {
        if (mounted) {
          setState(() {
            _showTroubleshooting = true;
            _statusMessage = 'Backend is taking longer than expected...';
          });
        }
      }

      final isHealthy = await ApiService.instance.checkHealth(
        timeout: const Duration(seconds: 1),
      );

      if (isHealthy) {
        timer.cancel();
        if (mounted) {
          setState(() {
            _statusMessage = 'Loading gym settings and fee plans...';
          });
        }

        try {
          await AppSettings.instance.loadFromServer(retries: 2);
        } catch (_) {}

        if (mounted) {
          final requiredPassword = AppSettings.instance.appPassword;
          setState(() {
            _isBackendReady = true;
            _isAuthenticated = requiredPassword.isEmpty;
          });
          _startHeartbeatMonitor();
        }
      }
    });
  }

  void _unlockWithPassword() {
    final entered = _passwordController.text.trim();
    final expected = AppSettings.instance.appPassword.trim();

    if (entered == expected) {
      setState(() {
        _isAuthenticated = true;
        _passwordError = null;
      });
    } else {
      setState(() {
        _passwordError = 'Incorrect master password. Please try again.';
      });
    }
  }

  void _startHeartbeatMonitor() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 3), (timer) async {
      if (!_isBackendReady || _isTerminationDialogShowing) return;

      final isHealthy = await ApiService.instance.checkHealth(
        timeout: const Duration(seconds: 2),
      );

      if (!isHealthy) {
        _consecutiveHeartbeatFailures++;
        if (_consecutiveHeartbeatFailures >= 2 && !_isTerminationDialogShowing) {
          _isTerminationDialogShowing = true;
          timer.cancel();
          _showServerStoppedTerminationDialog();
        }
      } else {
        _consecutiveHeartbeatFailures = 0;
      }
    });
  }

  void _showServerStoppedTerminationDialog() {
    final targetContext = appNavigatorKey.currentContext ?? context;

    showDialog(
      context: targetContext,
      barrierDismissible: false,
      builder: (dialogCtx) => PopScope(
        canPop: false,
        child: AlertDialog(
          backgroundColor: AppColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: AppColors.error, width: 1.5),
          ),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.error.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.warning_amber_rounded,
                  color: AppColors.error,
                  size: 30,
                ),
              ),
              const SizedBox(width: 14),
              const Expanded(
                child: Text(
                  'Backend Server Stopped',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: 18,
                  ),
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'The local gym database server has stopped or is no longer responding.',
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'To safeguard your data, click OK below to terminate the software. You can then restart the system fresh from your desktop shortcut.',
                style: TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 13,
                  height: 1.4,
                ),
              ),
            ],
          ),
          actionsPadding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
          actions: [
            SizedBox(
              width: double.infinity,
              height: 46,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.error,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                icon: const Icon(Icons.power_settings_new_rounded, size: 20),
                label: const Text(
                  'OK - Terminate Application',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
                onPressed: () {
                  exit(0);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isBackendReady && _isAuthenticated) {
      return const MainLayout();
    }

    if (_isBackendReady && !_isAuthenticated) {
      return _buildPasswordScreen();
    }

    return Scaffold(
      backgroundColor: AppColors.background,
      body: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 480),
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // Animated Gym Logo
              ScaleTransition(
                scale: _pulseAnimation,
                child: Container(
                  width: 110,
                  height: 110,
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: AppColors.primary.withValues(alpha: 0.4), width: 2),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.primary.withValues(alpha: 0.2),
                        blurRadius: 24,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Image.asset(
                    'assets/images/la_fitness_logo.png',
                    fit: BoxFit.cover,
                    errorBuilder: (context, error, stackTrace) => const Center(
                      child: Icon(Icons.fitness_center_rounded, color: AppColors.primary, size: 54),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 28),

              // Title
              const Text(
                'LÁ FITNESS',
                style: TextStyle(
                  color: AppColors.primary,
                  fontSize: 26,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 2.5,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'MANAGEMENT SYSTEM',
                style: TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 3,
                ),
              ),
              const SizedBox(height: 36),

              // Progress Indicator
              SizedBox(
                width: 36,
                height: 36,
                child: CircularProgressIndicator(
                  strokeWidth: 3,
                  valueColor: const AlwaysStoppedAnimation<Color>(AppColors.primary),
                  backgroundColor: AppColors.surfaceLight,
                ),
              ),
              const SizedBox(height: 20),

              // Status message
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                child: Text(
                  _statusMessage,
                  key: ValueKey<String>(_statusMessage),
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),

              // Troubleshooting actions if timeout is reached
              if (_showTroubleshooting) ...[
                const SizedBox(height: 28),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Column(
                    children: [
                      const Text(
                        'The database server is still initializing. If you launched the app directly, please launch via LaFitnessGym.exe shortcut.',
                        style: TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 12,
                          height: 1.4,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: AppColors.primary,
                              side: const BorderSide(color: AppColors.primary),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                            ),
                            icon: const Icon(Icons.refresh_rounded, size: 16),
                            label: const Text('Retry Connection'),
                            onPressed: _beginStartupSequence,
                          ),
                          const SizedBox(width: 12),
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              foregroundColor: AppColors.error,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                            ),
                            icon: const Icon(Icons.close_rounded, size: 16),
                            label: const Text('Exit App'),
                            onPressed: () => exit(0),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPasswordScreen() {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 440),
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 36),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppColors.border),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.35),
                  blurRadius: 30,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Gym Logo with Lock Badge
                Stack(
                  alignment: Alignment.bottomRight,
                  children: [
                    Container(
                      width: 90,
                      height: 90,
                      decoration: BoxDecoration(
                        color: AppColors.surfaceLight,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: AppColors.primary.withValues(alpha: 0.4), width: 2),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Image.asset(
                        'assets/images/la_fitness_logo.png',
                        fit: BoxFit.cover,
                        errorBuilder: (context, error, stackTrace) => const Center(
                          child: Icon(Icons.fitness_center_rounded, color: AppColors.primary, size: 44),
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: const BoxDecoration(
                        color: AppColors.primary,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.lock_rounded, size: 16, color: Colors.black),
                    ),
                  ],
                ),
                const SizedBox(height: 22),

                const Text(
                  'LÁ FITNESS',
                  style: TextStyle(
                    color: AppColors.primary,
                    fontSize: 22,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 2,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'ADMINISTRATOR ACCESS REQUIRED',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.5,
                  ),
                ),
                const SizedBox(height: 24),

                const Divider(color: AppColors.border, height: 1),
                const SizedBox(height: 24),

                // Password input field
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Master Password',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: _passwordError != null ? AppColors.error : AppColors.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _passwordController,
                  obscureText: _obscurePassword,
                  autofocus: true,
                  onSubmitted: (_) => _unlockWithPassword(),
                  style: const TextStyle(fontSize: 15, letterSpacing: 1.5),
                  decoration: InputDecoration(
                    hintText: 'Enter admin password...',
                    hintStyle: const TextStyle(color: AppColors.textMuted, letterSpacing: 0),
                    prefixIcon: const Icon(Icons.lock_outline_rounded, size: 20, color: AppColors.primary),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscurePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                        size: 20,
                        color: AppColors.textMuted,
                      ),
                      onPressed: () {
                        setState(() {
                          _obscurePassword = !_obscurePassword;
                        });
                      },
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: const BorderSide(color: AppColors.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(
                        color: _passwordError != null ? AppColors.error : AppColors.border,
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(
                        color: _passwordError != null ? AppColors.error : AppColors.primary,
                        width: 1.5,
                      ),
                    ),
                    filled: true,
                    fillColor: AppColors.surfaceLight,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                  ),
                ),

                if (_passwordError != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const Icon(Icons.error_outline_rounded, size: 16, color: AppColors.error),
                      const SizedBox(width: 6),
                      Text(
                        _passwordError!,
                        style: const TextStyle(color: AppColors.error, fontSize: 12),
                      ),
                    ],
                  ),
                ],

                const SizedBox(height: 24),

                // Unlock Button
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: ElevatedButton.icon(
                    onPressed: _unlockWithPassword,
                    icon: const Icon(Icons.lock_open_rounded, size: 20),
                    label: const Text(
                      'Unlock Gym System',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ),

                const SizedBox(height: 14),

                // Exit App button
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Default: admin123',
                      style: TextStyle(color: AppColors.textMuted, fontSize: 11),
                    ),
                    TextButton.icon(
                      onPressed: () => exit(0),
                      icon: const Icon(Icons.power_settings_new_rounded, size: 16, color: AppColors.textMuted),
                      label: const Text(
                        'Exit',
                        style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

