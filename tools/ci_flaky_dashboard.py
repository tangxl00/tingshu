#!/usr/bin/env python3
"""按用例名统计 iOS 模拟器测试的 flaky 率，输出 Markdown 看板。

数据源：GitHub Actions 上 iOS workflow 的 test job 日志（本地 xcodebuild 日志也可）。
解析 xcodebuild 的用例结束行：
  Test Case '-[<Class> <method>]' passed (12.34 seconds).
  Test Case '-[<Class> <method>]' failed (84.00 seconds).
  Test Case '-[<Class> <method>]' skipped (0.01 seconds).

用法：
  # 本地已下载日志（最常用）
  python3 tools/ci_flaky_dashboard.py --logs path/to/test-attempt-1.log path/to/test-attempt-2.log
  python3 tools/ci_flaky_dashboard.py --logs-dir ./logs --out flaky.md

  # 拉远端最近 N 次 iOS workflow 的 test job 日志（需 GITHUB_TOKEN）
  GITHUB_TOKEN=xxx python3 tools/ci_flaky_dashboard.py --repo tangxl00/tingshu --runs 20

输出：按失败率降序的 Markdown 表格，字段：用例 / 通过 / 失败 / 跳过 / 失败率 / 建议。
失败率 > 5% 标记「优先治理」，> 0% 标记「观察」，0% 标记「稳定」。
"""
import argparse
import json
import os
import re
import sys
import urllib.request
from collections import defaultdict
from ci_failed_tests import normalize_cases
from pathlib import Path

CASE_END = re.compile(
    r"Test Case '-\[(?:(?:[A-Za-z0-9_]+\.)?([A-Za-z0-9_]+))\s+"
    r"(test[A-Za-z0-9_]+)\]' (passed|failed|skipped)"
)
API = "https://api.github.com"
UA = {"User-Agent": "tingshu-ci-flaky-dashboard", "Accept": "application/vnd.github+json"}


def parse_log(text: str, counts: dict[str, dict[str, int]]) -> None:
    for cls, method, status in CASE_END.findall(normalize_cases(text)):
        key = f"{cls}/{method}"
        counts[key][status] += 1


def local_logs(paths: list[str]) -> dict[str, dict[str, int]]:
    counts: dict[str, dict[str, int]] = defaultdict(lambda: {"passed": 0, "failed": 0, "skipped": 0})
    for raw in paths:
        p = Path(raw)
        if p.is_dir():
            files = sorted(p.glob("*.log")) + sorted(p.glob("*.txt"))
            if any(f.name.startswith("test-attempt-") for f in files):
                files = [f for f in files if f.name != "test.log"]
        else:
            files = [p]
        for f in files:
            if not f.is_file():
                print(f"warn: skip missing {f}", file=sys.stderr)
                continue
            parse_log(f.read_text(encoding="utf-8", errors="replace"), counts)
    return counts


class _RedirectNoAuth(urllib.request.HTTPRedirectHandler):
    """GitHub logs 会 302 到 Azure Blob；跨主机时不得转发 Authorization。"""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        new_headers = {k: v for k, v in req.headers.items() if k.lower() != "authorization"}
        return urllib.request.Request(newurl, headers=new_headers)


_OPENER = urllib.request.build_opener(_RedirectNoAuth)


def _get(url: str, headers: dict[str, str], raw: bool = False):
    req = urllib.request.Request(url, headers=headers)
    with _OPENER.open(req, timeout=60) as resp:
        data = resp.read()
    return data if raw else json.loads(data)


def remote_logs(repo: str, runs: int, token: str) -> dict[str, dict[str, int]]:
    """拉取最近 N 次 workflow run 的 logs.zip，解压后解析全部 txt 日志。"""
    import io
    import zipfile

    headers = dict(UA)
    headers["Authorization"] = f"Bearer {token}"
    counts: dict[str, dict[str, int]] = defaultdict(lambda: {"passed": 0, "failed": 0, "skipped": 0})

    workflows = _get(f"{API}/repos/{repo}/actions/workflows", headers)["workflows"]
    ios_ids = [w["id"] for w in workflows if w.get("name", "").lower().startswith("ios")]
    if not ios_ids:
        raise RuntimeError("no iOS workflow found")

    seen = 0
    for wid in ios_ids:
        Listing = _get(f"{API}/repos/{repo}/actions/workflows/{wid}/runs?per_page={runs}", headers)
        for run in Listing.get("workflow_runs", [])[:runs]:
            if seen >= runs:
                break
            rid = run["id"]
            try:
                blob = _get(f"{API}/repos/{repo}/actions/runs/{rid}/logs", headers, raw=True)
            except Exception as exc:
                print(f"warn: logs of run {rid}: {exc}", file=sys.stderr)
                continue
            seen += 1
            try:
                with zipfile.ZipFile(io.BytesIO(blob)) as zf:
                    for name in zf.namelist():
                        if not name.endswith(".txt"):
                            continue
                        parse_log(zf.read(name).decode("utf-8", "replace"), counts)
            except zipfile.BadZipFile:
                print(f"warn: bad logs zip of run {rid}", file=sys.stderr)
    return counts


def render(counts: dict[str, dict[str, int]]) -> str:
    rows = []
    for key, c in counts.items():
        total = c["passed"] + c["failed"] + c["skipped"]
        if total == 0:
            continue
        rate = c["failed"] / total
        advice = "优先治理" if rate > 0.05 else ("观察" if rate > 0 else "稳定")
        rows.append((rate, key, c, total, advice))
    rows.sort(key=lambda r: (-r[0], -r[2]["failed"], r[1]))

    out = [
        "# iOS 模拟器测试 Flaky 看板",
        "",
        f"统计用例数：{len(rows)}",
        "",
        "| 用例 | 通过 | 失败 | 跳过 | 失败率 | 建议 |",
        "|---|---:|---:|---:|---:|---|",
    ]
    for rate, key, c, total, advice in rows:
        out.append(
            f"| {key} | {c['passed']} | {c['failed']} | {c['skipped']} | {rate:.1%} ({c['failed']}/{total}) | {advice} |"
        )
    return "\n".join(out) + "\n"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--logs", nargs="*", default=[], help="本地日志文件列表")
    ap.add_argument("--logs-dir", help="本地日志目录（扫描 *.log/*.txt）")
    ap.add_argument("--repo", help="远端仓库 owner/repo（需 --runs 与 GITHUB_TOKEN）")
    ap.add_argument("--runs", type=int, default=20, help="远端拉取最近 N 次 workflow run")
    ap.add_argument("--token", help="GitHub token；缺省读 GITHUB_TOKEN 环境变量")
    ap.add_argument("--out", help="输出 Markdown 文件；缺省打印到 stdout")
    args = ap.parse_args()

    paths = list(args.logs)
    if args.logs_dir:
        paths.append(args.logs_dir)
    if paths:
        counts = local_logs(paths)
    elif args.repo:
        token = args.token or os.environ.get("GITHUB_TOKEN", "")
        if not token:
            print("error: --repo 模式需要 GITHUB_TOKEN 或 --token", file=sys.stderr)
            return 2
        counts = remote_logs(args.repo, args.runs, token)
    else:
        ap.print_help(sys.stderr)
        return 2

    md = render(counts)
    if args.out:
        Path(args.out).write_text(md, encoding="utf-8")
        print(f"written: {args.out}")
    else:
        print(md)
    return 0


if __name__ == "__main__":
    sys.exit(main())
