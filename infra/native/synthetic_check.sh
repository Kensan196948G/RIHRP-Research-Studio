#!/usr/bin/env bash
# 外形合成チェック（同一ホストからの簡易監視）。
#
# 対象:
#   1. 公開 URL が Cloudflare Access の 302（または 200）を返すか … DNS/TLS/エッジ/Access
#   2. cloudflared が稼働し、HA 接続が 1 本以上あるか … トンネル
#   3. 最新バックアップが指定時間以内か … バックアップ停止の検知
#   4. ルート FS の使用率が閾値未満か … ディスク枯渇
#
# アプリ本体の /healthz・/readyz は health_check.sh が担当する（このスクリプトは重複確認しない）。
# 失敗時は非 0 で終了し、呼び出し側（rihrp-healthcheck.sh）が alert.sh で通知する。
#
# 注意: ここでの「外部」は公開 URL への実リクエストであり、監視プロセス自体は同一ホストで動く。
# ホスト全体の停止を検知するには、別ホスト/外部サービスからの監視が別途必要。
set -uo pipefail

PUBLIC_URL="${RIHRP_PUBLIC_URL:-https://research.mirai-dx-platform.com/}"
BACKUP_DIR="${RIHRP_BACKUP_DIR:-$HOME/.local/state/rihrp/backups}"
MAX_BACKUP_AGE_H="${RIHRP_MAX_BACKUP_AGE_HOURS:-36}"
MAX_DISK_PCT="${RIHRP_MAX_DISK_PCT:-90}"

fail=0
failed=()

note() { printf '%s\n' "$*"; }
ng() { printf 'NG %s\n' "$*" >&2; fail=1; failed+=("$*"); }

# 1. 公開 URL（未認証で 302 → Access。200 も許容）
code="$(curl -sS --noproxy '*' -m 10 -o /dev/null -w '%{http_code}' "$PUBLIC_URL" 2>/dev/null || true)"
[[ -n "$code" ]] || code=000
case "$code" in
  302|200) note "OK public: HTTP $code" ;;
  *) ng "public: HTTP $code ($PUBLIC_URL)" ;;
esac

# 2. トンネル（unit 稼働 + HA 接続数）
if systemctl --user is-active --quiet rihrp-cloudflared.service; then
  port="$(journalctl --user -u rihrp-cloudflared.service -n 300 --no-pager -o cat 2>/dev/null \
    | grep -o '127\.0\.0\.1:[0-9]*/metrics' | tail -1 | sed -E 's#127\.0\.0\.1:([0-9]+)/metrics#\1#')"
  if [[ -n "$port" ]]; then
    conns="$(curl -sS --noproxy '*' -m 5 "http://127.0.0.1:${port}/metrics" 2>/dev/null \
      | awk '$1=="cloudflared_tunnel_ha_connections"{print $2; exit}')"
    if [[ -n "$conns" && "$conns" -ge 1 ]]; then
      note "OK tunnel: ha_connections=$conns"
    else
      ng "tunnel: ha_connections=${conns:-unknown}"
    fi
  else
    ng "tunnel: metrics port not found in journal"
  fi
else
  ng "tunnel: rihrp-cloudflared.service is not active"
fi

# 3. バックアップ鮮度（manifest を完成の印として使う）
newest="$(ls -1t "$BACKUP_DIR"/*.dump.manifest.json 2>/dev/null | head -1)"
if [[ -n "$newest" ]]; then
  age_h=$(( ( $(date +%s) - $(stat -c %Y "$newest") ) / 3600 ))
  if (( age_h <= MAX_BACKUP_AGE_H )); then
    note "OK backup: newest manifest is ${age_h}h old"
  else
    ng "backup: newest manifest is ${age_h}h old (> ${MAX_BACKUP_AGE_H}h)"
  fi
else
  ng "backup: no manifest found in $BACKUP_DIR"
fi

# 4. ディスク
pct="$(df -P / | awk 'NR==2{gsub("%","",$5); print $5}')"
if [[ -n "$pct" && "$pct" -lt "$MAX_DISK_PCT" ]]; then
  note "OK disk: ${pct}% used"
else
  ng "disk: ${pct:-unknown}% used (>= ${MAX_DISK_PCT}%)"
fi

if (( fail != 0 )); then
  printf 'FAILED: %s\n' "${failed[*]}" >&2
fi
exit "$fail"
