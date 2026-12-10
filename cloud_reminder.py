#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
唔语 Token 云端到期提醒（GitHub Actions 部署版）
==============================================
纯标准库，无需 frida、无需本地 token 文件。只根据"到期时间戳 exp"
判断剩余天数，剩余 <= 阈值时通过 Telegram Bot 发提醒。

【安全设计】
  - 云端不存完整 JWT，只存一个到期时间戳 exp（整数）。
  - Bot token / chat id 全部从环境变量读取，脚本内无任何硬编码凭据。
    本文件可直接放进公开仓库。

环境变量：
  WUYU_TOKEN_EXP   到期 Unix 时间戳（整数）
  WUYU_TG_TOKEN    Telegram Bot token（必填）
  WUYU_TG_CHAT     接收提醒的 chat id（必填）
  WUYU_ALERT_DAYS  提前多少天提醒，默认 7
  WUYU_STATE_FILE  去重状态文件（可选；有文件系统时可给可写路径）

CLI：
  python cloud_reminder.py check      检查一次并按需发提醒
  python cloud_reminder.py status     只打印状态，不发消息
  python cloud_reminder.py selftest   离线自测（不联网）
"""
from __future__ import annotations

import json
import os
import sys
import time
import urllib.request
from pathlib import Path

API = "https://api.telegram.org/bot"
ALERT_DAYS = int(os.environ.get("WUYU_ALERT_DAYS", "7"))
STATE_FILE = Path(os.environ.get("WUYU_STATE_FILE", "")) if os.environ.get("WUYU_STATE_FILE") else None


def _opener():
    return urllib.request.build_opener(urllib.request.ProxyHandler({}))


def get_exp() -> tuple[int | None, str]:
    """返回 (exp, 来源说明)。"""
    env_exp = os.environ.get("WUYU_TOKEN_EXP", "").strip()
    if env_exp.isdigit():
        return int(env_exp), "ENV_EXP"
    jwt = os.environ.get("WUYU_JWT_CLOUD", "").strip()
    if jwt.count(".") == 2:
        try:
            seg = jwt.split(".")[1]
            seg += "=" * (-len(seg) % 4)
            payload = json.loads(__import__("base64").urlsafe_b64decode(seg))
            return int(payload["exp"]), "ENV_JWT"
        except Exception as e:
            print(f"[cloud] JWT 解析失败: {e}", file=sys.stderr)
    return None, "无"


def send_tg(text: str) -> bool:
    token = os.environ.get("WUYU_TG_TOKEN", "").strip()
    chat = os.environ.get("WUYU_TG_CHAT", "").strip()
    if not token or not chat:
        print("[cloud] 未配置 WUYU_TG_TOKEN / WUYU_TG_CHAT，无法发送", file=sys.stderr)
        return False
    url = f"{API}{token}/sendMessage"
    import urllib.parse as up
    data = up.urlencode({
        "chat_id": chat, "text": text, "parse_mode": "HTML",
        "disable_web_page_preview": "true",
    }).encode()
    req = urllib.request.Request(url, data=data,
                                 headers={"Content-Type": "application/x-www-form-urlencoded"})
    try:
        with _opener().open(req, timeout=15) as r:
            resp = json.loads(r.read().decode("utf-8"))
        return bool(resp.get("ok"))
    except Exception as e:
        print(f"[cloud] TG 发送失败: {e}", file=sys.stderr)
        return False


def _today() -> str:
    return time.strftime("%Y-%m-%d", time.localtime())


def already_sent_today() -> bool:
    if not STATE_FILE:
        return False
    try:
        return json.loads(STATE_FILE.read_text(encoding="utf-8")).get("date") == _today()
    except Exception:
        return False


def mark_sent_today() -> None:
    if not STATE_FILE:
        return
    try:
        STATE_FILE.parent.mkdir(parents=True, exist_ok=True)
        STATE_FILE.write_text(json.dumps({"date": _today()}), encoding="utf-8")
    except Exception as e:
        print(f"[cloud] 状态写入失败: {e}", file=sys.stderr)


def build_message(days: float, exp: int, source: str) -> str:
    expire_date = time.strftime("%Y-%m-%d %H:%M", time.localtime(exp))
    if days <= 0:
        head = f"🔴 唔语 token 已过期 {abs(days):.1f} 天"
        action = "请在唔语 App 重新登录，然后双击「一键抓token全自动.bat」"
    else:
        head = f"🟠 唔语 token 剩余 {days:.1f} 天，快到期了"
        action = "请在唔语 App 保持登录，双击「一键抓token全自动.bat」抓取新 token"
    return (f"{head}\n\n到期时间：{expire_date}\n来源：{source}\n\n"
            f"👉 {action}\n\n抓到后机器人会自动回执并把新的到期时间发给你。")


def check(send: bool = True) -> dict:
    exp, source = get_exp()
    if exp is None:
        print("[cloud] 未配置任何 exp 来源，跳过", file=sys.stderr)
        return {"status": "no_source"}
    left = exp - int(time.time())
    days = left / 86400
    result = {"exp": exp, "source": source, "days": round(days, 2)}
    print(f"[cloud] exp={exp} 来源={source} 剩余={days:.1f}天")
    if days > ALERT_DAYS:
        result["status"] = "ok"
        return result
    if already_sent_today():
        print("[cloud] 今天已提醒过，跳过", file=sys.stderr)
        result["status"] = "dup"
        return result
    msg = build_message(days, exp, source)
    if send:
        ok = send_tg(msg)
        result["status"] = "sent" if ok else "send_failed"
        if ok:
            mark_sent_today()
    else:
        result["status"] = "would_send"
        result["message"] = msg
    return result


def main() -> int:
    cmd = sys.argv[1] if len(sys.argv) > 1 else "check"
    if cmd == "selftest":
        exp = int(time.time()) + 3 * 86400
        print("=== 模拟剩余 3 天 ===")
        print(build_message(3.0, exp, "selftest"))
        print("\n=== 模拟已过期 ===")
        print(build_message(-1.5, exp - 5 * 86400, "selftest"))
        print("\nselftest OK")
        return 0
    if cmd == "status":
        exp, source = get_exp()
        if exp is None:
            print("未配置 exp 来源")
            return 1
        days = (exp - time.time()) / 86400
        print(f"exp={exp}  来源={source}  剩余={days:.1f}天  到期={time.strftime('%Y-%m-%d', time.localtime(exp))}")
        return 0
    if cmd == "check":
        r = check(send=True)
        return 0 if r.get("status") in ("ok", "sent", "dup", "no_source") else 1
    print(__doc__)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
