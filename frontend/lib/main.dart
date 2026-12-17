import 'package:flutter/material.dart';
import 'package:gym_system/core/theme/app_theme.dart';
import 'package:gym_system/core/widgets/app_startup_gate.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const GymSystemApp());
}

class GymSystemApp extends StatelessWidget {
  const GymSystemApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: appNavigatorKey,
      title: 'Lá Fitness',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(accessibleNavigation: false),
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: const AppStartupGate(),
    );
  }
}
