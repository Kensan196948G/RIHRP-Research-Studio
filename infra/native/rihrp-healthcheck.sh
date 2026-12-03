#!/usr/bin/env bash
# 5 分間隔の外形チェック（同一ホスト）。失敗時は alert.sh で通知し、非 0 で終了する。
# - health_check.sh: アプリの /healthz・/readyz
# - synthetic_check.sh: 公開 URL・トンネル・バックアップ鮮度・ディスク
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
ENV_FILE="${RIHRP_ENV_FILE:-$HOME/.config/rihrp/rihrp.conf}"
if [[ -f "$ENV_FILE" ]]; then
  set -a
  # shellcheck source=/dev/null
  source "$ENV_FILE"
  set +a
fi

if ! "$ROOT/infra/native/health_check.sh"; then
  "$ROOT/infra/native/alert.sh" "healthcheck" "healthz/readyz のチェックに失敗しました"
  exit 1
fi

synthetic_out=""
if ! synthetic_out="$("$ROOT/infra/native/synthetic_check.sh" 2>&1)"; then
  printf '%s\n' "$synthetic_out"
  summary="$(printf '%s\n' "$synthetic_out" | grep '^FAILED:' | head -1)"
  "$ROOT/infra/native/alert.sh" "synthetic" "${summary:-外形チェックに失敗しました}"
  exit 1
fi
printf '%s\n' "$synthetic_out"

printf '%s healthcheck OK\n' "$(date -Is)"
exit 0
