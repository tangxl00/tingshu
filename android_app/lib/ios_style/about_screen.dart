import 'package:flutter/material.dart';

import 'disclaimer_screen.dart';

/// 优化·免责声明收进关于子页（对齐 iOS AboutScreen）。
class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('关于')),
      body: ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.gavel),
            title: const Text('免责声明'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const DisclaimerScreen()),
            ),
          ),
        ],
      ),
    );
  }
}
