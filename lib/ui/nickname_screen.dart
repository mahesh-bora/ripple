import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'radar_screen.dart';

// ─────────────────────────────────────────────────────────────
// NicknameScreen — shown once on first launch.
// User picks a nickname that gets advertised over BLE.
// ─────────────────────────────────────────────────────────────
class NicknameScreen extends StatefulWidget {
  const NicknameScreen({super.key});

  @override
  State<NicknameScreen> createState() => _NicknameScreenState();
}

class _NicknameScreenState extends State<NicknameScreen> {
  final _ctrl = TextEditingController();
  bool _valid = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _proceed() {
    final name = _ctrl.text.trim();
    if (name.isEmpty) return;
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => RadarScreen(nickname: name)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF05080f),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('🌊', style: TextStyle(fontSize: 56)),
              const SizedBox(height: 20),
              const Text(
                'Ripple',
                style: TextStyle(
                  fontSize: 48,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF38bdf8),
                  letterSpacing: -2,
                ),
              ),
              const SizedBox(height: 48),
              const Text(
                'Choose a nickname',
                style: TextStyle(
                  color: Color(0xFFe2e8f0),
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'This is what nearby devices will see on their radar.',
                style: TextStyle(color: Color(0xFF64748b), fontSize: 13),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _ctrl,
                autofocus: true,
                maxLength: 20,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r"[a-zA-Z0-9 _\-']")),
                ],
                style: const TextStyle(
                  color: Color(0xFFe2e8f0),
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
                decoration: InputDecoration(
                  counterText: '',
                  hintText: 'e.g. Arjun\'s Pixel',
                  hintStyle: const TextStyle(color: Color(0xFF2d3a4a)),
                  filled: true,
                  fillColor: const Color(0xFF0f1628),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(
                      color: Color(0xFF38bdf8),
                      width: 1.5,
                    ),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 14,
                  ),
                ),
                onChanged: (v) => setState(() => _valid = v.trim().isNotEmpty),
                onSubmitted: (_) => _proceed(),
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  child: ElevatedButton(
                    onPressed: _valid ? _proceed : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF38bdf8),
                      disabledBackgroundColor: const Color(0xFF1e3a4a),
                      foregroundColor: const Color(0xFF05080f),
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      elevation: 0,
                    ),
                    child: const Text(
                      'Start Ripple',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'No accounts. No servers. No internet required.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Color(0xFF374151), fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}