#!/usr/bin/env bash
# 異常検知時の通知。通知先が未設定でも journal とローカルログに必ず残す。
#
# 通知先（任意）:
#   RIHRP_ALERT_WEBHOOK … HTTP POST。URL に "ntfy" を含む場合は ntfy（プレーンテキスト）、
#                         それ以外は Slack 互換 JSON（{"text": ...}）で送る。
#   RIHRP_ALERT_EMAIL   … msmtp でメール送信（~/.msmtprc の既定アカウントを使用）。
#
# 使い方: alert.sh <source> <message>
set -uo pipefail
umask 077

SOURCE="${1:-unknown}"
MESSAGE="${2:-RIHRP で異常を検知しました}"
STAMP="$(date -Is)"
STATE_DIR="${RIHRP_STATE_DIR:-$HOME/.local/state/rihrp}"
mkdir -p "$STATE_DIR" || exit 1

fail=0
logger -t rihrp-alert -p user.err "[$SOURCE] $MESSAGE" || fail=1
if ! printf '[%s] [%s] %s\n' "$STAMP" "$SOURCE" "$MESSAGE" >>"$STATE_DIR/alerts.log"; then
  logger -t rihrp-alert -p user.err "alerts.log への記録に失敗しました" || true
  fail=1
fi

delivered=0

# 1. webhook（ntfy または Slack 互換）
if [[ -n "${RIHRP_ALERT_WEBHOOK:-}" ]]; then
  delivered=1
  if [[ "${RIHRP_ALERT_WEBHOOK}" == *ntfy* ]]; then
    if ! printf '[%s] %s (%s)\n' "$SOURCE" "$MESSAGE" "$STAMP" \
      | curl -fsS -m 5 \
        -H "Title: RIHRP alert" \
        -H "Priority: high" \
        -H "Tags: rotating_light" \
        --data-binary @- "$RIHRP_ALERT_WEBHOOK" >/dev/null; then
      logger -t rihrp-alert -p user.err "ntfy への通知に失敗しました" || true
      fail=1
    fi
  else
    payload="$(
      python3 -c 'import json,sys; print(json.dumps({"text": f"[RIHRP] {sys.argv[1]}: {sys.argv[2]} ({sys.argv[3]})"}))' \
        "$SOURCE" "$MESSAGE" "$STAMP"
    )" || {
      logger -t rihrp-alert -p user.err "通知 JSON の生成に失敗しました"
      fail=1
      payload=""
    }
    if [[ -n "$payload" ]] && ! curl -fsS -m 5 -H 'Content-Type: application/json' \
      -d "$payload" "$RIHRP_ALERT_WEBHOOK" >/dev/null; then
      logger -t rihrp-alert -p user.err "webhook への通知に失敗しました" || true
      fail=1
    fi
  fi
fi

# 2. メール（msmtp）
if [[ -n "${RIHRP_ALERT_EMAIL:-}" ]]; then
  delivered=1
  if command -v msmtp >/dev/null 2>&1; then
    if ! {
      printf 'To: %s\n' "$RIHRP_ALERT_EMAIL"
      printf 'Subject: [RIHRP] %s: %s\n' "$SOURCE" "$MESSAGE"
      printf 'Date: %s\n' "$(date -R)"
      printf '\n%s\n' "$MESSAGE"
    } | msmtp "$RIHRP_ALERT_EMAIL"; then
      logger -t rihrp-alert -p user.err "メール通知に失敗しました（msmtp の設定を確認）" || true
      fail=1
    fi
  else
    logger -t rihrp-alert -p user.err "msmtp が見つからないためメール通知できません" || true
    fail=1
  fi
fi

if (( delivered == 0 )); then
  logger -t rihrp-alert -p user.warning \
    'RIHRP_ALERT_WEBHOOK / RIHRP_ALERT_EMAIL 未設定のため通知先は journal と alerts.log のみです' || fail=1
fi

exit "$fail"
