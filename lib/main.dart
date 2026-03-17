import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'ui/nickname_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
    ),
  );
  runApp(const RippleApp());
}

class RippleApp extends StatelessWidget {
  const RippleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Ripple',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.dark(
          primary: const Color(0xFF38bdf8),
          surface: const Color(0xFF0a0f1a),
        ),
        scaffoldBackgroundColor: const Color(0xFF05080f),
        fontFamily: 'SF Pro Display', // falls back to system font gracefully
      ),
      home: const NicknameScreen(),
    );
  }
}