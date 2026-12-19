import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'storage.dart';

/// 优化·数据卡详情：近 7 天收听趋势（对齐 iOS ListeningTrendScreen）。
class ListeningTrendScreen extends StatelessWidget {
  const ListeningTrendScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    final days = store.lastNDays(7);
    final maxMs = days.isEmpty ? 1 : days.map((e) => e.ms).reduce((a, b) => a > b ? a : b);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('收听趋势')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('近 7 天', style: theme.textTheme.labelLarge),
          const SizedBox(height: 12),
          for (final item in days)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  SizedBox(width: 52, child: Text(_shortDay(item.day))),
                  Expanded(
                    child: Container(
                      height: 14,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: maxMs > 0 ? (item.ms / maxMs).clamp(0.0, 1.0) : 0.0,
                        child: Container(
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(width: 56, child: Text(_fmt(item.ms),
                      textAlign: TextAlign.right,
                      style: theme.textTheme.bodySmall)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static String _shortDay(String day) {
    final parts = day.split('-');
    if (parts.length != 3) return day;
    return '${parts[1]}/${parts[2]}';
  }

  static String _fmt(int ms) {
    final sec = ms ~/ 1000;
    final h = sec ~/ 3600;
    final m = (sec % 3600) ~/ 60;
    return h > 0 ? '${h}h${m}m' : '${m}m';
  }
}
