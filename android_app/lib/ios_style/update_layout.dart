import 'package:flutter/material.dart';

/// 可跳过的版本提示与到期后的升级页使用同一套视觉样式。
class UpdatePalette {
  UpdatePalette(BuildContext context) : dark = Theme.of(context).brightness == Brightness.dark;

  final bool dark;
  static const blue = Color(0xFF2459C5);
  Color get background => dark ? const Color(0xFF101823) : Colors.white;
  Color get card => dark ? const Color(0xFF1C2939) : const Color(0xFFF3F6FA);
  Color get title => dark ? const Color(0xFFF1F6FF) : const Color(0xFF152D48);
  Color get secondary => dark ? const Color(0xFFBDD0E5) : const Color(0xFF536981);
  Color get link => dark ? const Color(0xFFA1C1FF) : blue;

  TextStyle get heading => TextStyle(
    fontSize: 22, height: 1.35, fontWeight: FontWeight.bold, color: title,
  );
  TextStyle get body => TextStyle(fontSize: 14, height: 1.5, color: secondary);
}

class UpdatePage extends StatelessWidget {
  const UpdatePage({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: UpdatePalette(context).background,
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: child,
          ),
        ),
      ),
    ),
  );
}

class UpdateActions extends StatelessWidget {
  const UpdateActions({
    super.key,
    required this.primaryLabel,
    required this.onInstall,
    required this.onAlternate,
    required this.finalLabel,
    required this.onFinal,
  });

  final String primaryLabel;
  final VoidCallback? onInstall;
  final VoidCallback? onAlternate;
  final String finalLabel;
  final VoidCallback? onFinal;

  @override
  Widget build(BuildContext context) {
    final colors = UpdatePalette(context);
    ButtonStyle link(Color color) => TextButton.styleFrom(
      foregroundColor: color,
      minimumSize: const Size(0, 50),
      textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.normal),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FilledButton(
            style: FilledButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: UpdatePalette.blue,
              minimumSize: const Size(0, 51),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
            onPressed: onInstall,
            child: Text(primaryLabel),
          ),
          const SizedBox(height: 7),
          TextButton(
            style: link(colors.link),
            onPressed: onAlternate,
            child: const Text('备用下载'),
          ),
          TextButton(
            style: link(colors.secondary),
            onPressed: onFinal,
            child: Text(finalLabel),
          ),
        ],
      ),
    );
  }
}
