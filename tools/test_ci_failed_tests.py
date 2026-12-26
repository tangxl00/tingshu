import unittest

from ci_failed_tests import extract


class RetryTargetTests(unittest.TestCase):
    def test_missing_module_uses_ui_source_directory_for_both_formats(self):
        for cls, target in [
            ("BiliPlaybackUITests", "tingshuUITests"),
            ("AlbumChapterUITests", "tingshuTests"),
        ]:
            for line in [
                f"Test Case '-[{cls} testExample]' failed (1.0 seconds).",
                f"Test case '{cls}.testExample()' failed on 'iPhone'",
            ]:
                with self.subTest(line=line):
                    self.assertEqual(extract(line), [f"-only-testing:{target}/{cls}/testExample"])

    def test_explicit_module_and_later_class_mapping_override_inference(self):
        log = """Test case 'SharedTests.testFirst()' failed on 'iPhone'
Test Case '-[SharedTests testSecond]' failed
Test Case '-[OtherTarget.SharedTests testPassed]' passed
Test case 'ExplicitTarget.SharedTests.testThird()' failed on 'iPhone'"""
        self.assertEqual(extract(log), [
            "-only-testing:OtherTarget/SharedTests/testFirst",
            "-only-testing:OtherTarget/SharedTests/testSecond",
            "-only-testing:ExplicitTarget/SharedTests/testThird",
        ])

    def test_duplicates_preserve_first_failure_order(self):
        log = """Test Case '-[BiliPlaybackUITests testSecond]' failed
Test Case '-[AlbumChapterUITests testFirst]' failed
Test case 'BiliPlaybackUITests.testSecond()' failed on 'iPhone'"""
        self.assertEqual(extract(log), [
            "-only-testing:tingshuUITests/BiliPlaybackUITests/testSecond",
            "-only-testing:tingshuTests/AlbumChapterUITests/testFirst",
        ])

    def test_error_fallback_also_emits_a_target(self):
        log = "File.swift:15: error: -[BiliPlaybackUITests testExample] : XCTAssertTrue failed"
        self.assertEqual(extract(log), [
            "-only-testing:tingshuUITests/BiliPlaybackUITests/testExample",
        ])

    def test_passed_and_skipped_cases_do_not_trigger_retries(self):
        log = """Test Case '-[AlbumChapterUITests testFirst]' passed
Test case 'BiliPlaybackUITests.testSecond()' skipped on 'iPhone'"""
        self.assertEqual(extract(log), [])
