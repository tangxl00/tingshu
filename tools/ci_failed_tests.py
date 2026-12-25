#!/usr/bin/env python3
"""从 xcodebuild 测试日志提取失败用例，供 -only-testing 精准重跑。

用法：
  python3 tools/ci_failed_tests.py <test-attempt-N.log>

输出（stdout）：
  - 成功解析到失败用例：每行 ``-only-testing:<target>/<class>/<method>``。
  - 无失败用例 / 解析失败：不输出任何行，调用方应直接停止重试（--strict 下解析失败退出码 2）。

设计要点：
  - 失败行格式：``Test Case '-[tingshuUITests.BiliPlaybackUITests testG_xxx]' failed (84.038 seconds).``
    模块前缀即测试 target 名（project.yml 的 ``tingshuTests`` / ``tingshuUITests``）。
  - 先全量扫描所有 Test Case 行建立 class → target 映射，再对失败用例补 target。
    Apple 文档规定 -only-testing 标识符为 ``TestTarget[/TestClass[/TestMethod]]``，
    target 必填；两段式会在 CI 上直接空跑，故必须补成三段式。
  - 输出用 ``-only-testing:`` 冒号形式（xcodebuild 官方写法），可多次传入。
  - 同一用例多次失败去重，保持首次出现顺序。
  - 纯标准库，macOS runner 自带 python3 即可运行。
  - 只解析日志文本，不依赖 xcresulttool 的 Xcode 版本差异。
"""
import re
import sys
from pathlib import Path

# 新版并行模拟器日志省略 target，例如 Test case 'Foo.testBar()' failed on ...
PARALLEL_CASE = re.compile(
    r"Test case '(?:([A-Za-z0-9_]+)\.)?([A-Za-z0-9_]+)\.(test[A-Za-z0-9_]+)\(\)' (passed|failed|skipped)\b"
)


def normalize_cases(text: str) -> str:
    def expand(match):
        target, cls, method, status = match.groups()
        # AlbumChapterUITests 等虽以 UITests 结尾，仍属于单测 target。
        if not target:
            ui_dir = Path(__file__).resolve().parents[1] / "ios/tingshu/tingshuUITests"
            target = "tingshuUITests" if (ui_dir / f"{cls}.swift").is_file() else "tingshuTests"
        return f"Test Case '-[{target}.{cls} {method}]' {status}"

    return PARALLEL_CASE.sub(expand, text)


# Test Case '-[<target>.<class> <method>]' <status>
CASE_LINE = re.compile(
    r"Test Case '-\["
    r"(?:(?P<target>[A-Za-z0-9_]+)\.)?"
    r"(?P<cls>[A-Za-z0-9_]+)\s+(?P<method>test[A-Za-z0-9_]+)"
    r"\]'\s+(?P<status>passed|failed|skipped)"
)
# error 行（断言失败时更早出现，兜底用）：
# file.swift:158: error: -[tingshuUITests.BiliPlaybackUITests testG_xxx] : XCTAssertTrue failed
ERROR_LINE = re.compile(
    r"error:\s*-\["
    r"(?:(?P<target>[A-Za-z0-9_]+)\.)?"
    r"(?P<cls>[A-Za-z0-9_]+)\s+(?P<method>test[A-Za-z0-9_]+)\]"
)


def extract(log_text: str) -> list[str]:
    """返回失败用例的 -only-testing 三段式参数行列表。"""
    log_text = normalize_cases(log_text)
    class_to_target: dict[str, str] = {}
    for m in CASE_LINE.finditer(log_text):
        if m.group("target") and m.group("cls") not in class_to_target:
            class_to_target[m.group("cls")] = m.group("target")

    failed: list[tuple[str, str, str | None]] = []
    seen: set[tuple[str, str]] = set()
    for m in CASE_LINE.finditer(log_text):
        if m.group("status") != "failed":
            continue
        key = (m.group("cls"), m.group("method"))
        if key not in seen:
            seen.add(key)
            failed.append((m.group("cls"), m.group("method"), m.group("target")))
    if not failed:
        for m in ERROR_LINE.finditer(log_text):
            key = (m.group("cls"), m.group("method"))
            if key not in seen:
                seen.add(key)
                failed.append((m.group("cls"), m.group("method"), m.group("target")))

    out: list[str] = []
    for cls, method, target in failed:
        tgt = target or class_to_target.get(cls)
        if not tgt:
            # 日志无模块前缀（旧 Xcode）：只能给类名，交给 xcodebuild 在 scheme 内匹配。
            ident = f"{cls}/{method}"
        else:
            ident = f"{tgt}/{cls}/{method}"
        out.append(f"-only-testing:{ident}")
    return out


def main() -> int:
    import argparse
    ap = argparse.ArgumentParser(description="从 xcodebuild 日志提取失败用例")
    ap.add_argument("log", help="test-attempt-N.log 路径")
    ap.add_argument("--strict", action="store_true",
                    help="解析不到任何 Test Case 行时退出码 2（区分编译失败/进程崩溃与用例全过）")
    args = ap.parse_args()
    path = Path(args.log)
    if not path.is_file():
        print(f"missing log: {path}", file=sys.stderr)
        return 1
    # xcodebuild 日志偶有非 UTF-8 字节，用 errors=replace 容错。
    text = path.read_text(encoding="utf-8", errors="replace")
    if args.strict and not (CASE_LINE.search(text) or PARALLEL_CASE.search(text)):
        print("error: no Test Case line parsed (compile failure / process crash / timeout)",
              file=sys.stderr)
        return 2
    for line in extract(text):
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main())
