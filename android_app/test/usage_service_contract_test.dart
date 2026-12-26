import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Run the service contracts from the existing GitHub job, without live credentials.
void main() {
  test('device counts and usage contracts', () async {
    final result = await Process.run(
      'node',
      ['--test', 'test/statistics.test.cjs'],
      workingDirectory: '../tingyou-update-proxy',
      environment: {'GITHUB_TOKEN': '', 'GH_TOKEN': ''},
    );
    // Preserve the Node test totals in the CI log.
    stdout.write(result.stdout);
    expect(result.exitCode, 0, reason: '${result.stderr}\n${result.stdout}');
  }, skip: Platform.environment['GITHUB_ACTIONS'] != 'true');
}
