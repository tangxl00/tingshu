import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Run the service contracts from the existing GitHub job, without live credentials.
void main() {
  test('device counts, usage and dashboard contracts', () async {
    final result = await Process.run(
      'node',
      [
        '--test',
        'test/statistics.test.cjs',
        'dashboard/test/dashboard.test.mjs',
        'dashboard/test/dashboard-ui.test.mjs',
      ],
      workingDirectory: '../tingyou-update-proxy',
      environment: {
        'GITHUB_TOKEN': '',
        'GH_TOKEN': '',
        'STATS_REPOSITORY': '',
        'STATS_GITHUB_TOKEN': '',
      },
    );
    // Preserve the Node test totals in the CI log.
    stdout.write(result.stdout);
    expect(result.exitCode, 0, reason: '${result.stderr}\n${result.stdout}');
  }, skip: Platform.environment['GITHUB_ACTIONS'] != 'true',
      timeout: const Timeout(Duration(minutes: 2)));
}
