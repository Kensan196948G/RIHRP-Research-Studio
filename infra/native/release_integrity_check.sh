#!/usr/bin/env bash
# 稼働中 release の整合性チェック（読み取りのみ・ネットワーク不要・副作用なし）。
#
# 背景: release の manifest.json はソースとビルド成果物だけを対象にしており、
# `.venv` を含まない。そのためホーム復元などで release 配下の `.venv` が消えても
# 配備前検査では検知できず、`systemctl --user start` 時の 203/EXEC で初めて判明する。
# 復元後・再起動前にこのスクリプトを実行し、venv と manifest の両方を確認する。
#
# 使い方:
#   infra/native/release_integrity_check.sh                    # current を検査
#   RIHRP_RELEASE_DIR=/path/to/release .../release_integrity_check.sh
#   infra/native/release_integrity_check.sh --quiet            # 失敗時のみ出力
#
# 終了コード: 0=健全 / 1=異常（理由を stderr に出力）
set -uo pipefail

QUIET=false
if [[ "${1:-}" == "--quiet" ]]; then
  QUIET=true
fi

say() {
  if [[ "$QUIET" == false ]]; then
    printf '%s\n' "$*"
  fi
}

fail() {
  printf 'NG: %s\n' "$*" >&2
  exit 1
}

RELEASE="${RIHRP_RELEASE_DIR:-}"
if [[ -z "$RELEASE" ]]; then
  CURRENT="$HOME/.local/share/rihrp/current"
  [[ -L "$CURRENT" ]] || fail "current シンボリックリンクがありません: $CURRENT"
  RELEASE="$(readlink -f "$CURRENT")"
fi

[[ -d "$RELEASE" ]] || fail "release ディレクトリがありません: $RELEASE"
RELEASE="$(cd "$RELEASE" && pwd -P)"
say "release: $RELEASE"

# 1. manifest の存在と SHA 一致（manifest は release の完成マーカー）
MANIFEST="$RELEASE/manifest.json"
[[ -f "$MANIFEST" ]] || fail "manifest.json がありません（ビルド未完了か部分復元）: $MANIFEST"

python3 - "$MANIFEST" "$RELEASE" <<'PY' || exit 1
import hashlib
import json
import os
import sys

manifest_path, release = sys.argv[1], sys.argv[2]
try:
    with open(manifest_path, "rb") as fh:
        raw = fh.read()
    manifest = json.loads(raw)
except (OSError, ValueError) as exc:
    print(f"NG: manifest.json を読めません: {exc}", file=sys.stderr)
    sys.exit(1)

expected_sha = manifest.get("sha")
actual_sha = os.path.basename(release)
if expected_sha != actual_sha:
    print(
        f"NG: manifest の sha が不一致です（manifest={expected_sha} dir={actual_sha}）",
        file=sys.stderr,
    )
    sys.exit(1)

missing, mismatched = [], []
for relative, expected in manifest.get("files", {}).items():
    path = os.path.join(release, relative)
    try:
        with open(path, "rb") as fh:
            digest = hashlib.sha256(fh.read()).hexdigest()
    except OSError:
        missing.append(relative)
        continue
    if digest != expected:
        mismatched.append(relative)

if missing:
    print(f"NG: manifest 記載ファイルが欠落しています: {', '.join(missing[:5])}", file=sys.stderr)
    sys.exit(1)
if mismatched:
    print(f"NG: 内容が manifest と不一致です: {', '.join(mismatched[:5])}", file=sys.stderr)
    sys.exit(1)

print(f"OK: manifest 一致（{len(manifest.get('files', {}))} files, sha={actual_sha[:12]}…）")
PY

# 2. venv の実体（203/EXEC の直接原因。manifest 対象外なのでここで検査する）
VENV="$RELEASE/.venv"
[[ -d "$VENV" ]] || fail "release の .venv がありません（ホーム復元等で欠落）: $VENV"
for binary in python uvicorn; do
  path="$VENV/bin/$binary"
  [[ -f "$path" ]] || fail ".venv/bin/$binary がありません: $path"
  [[ -x "$path" ]] || fail ".venv/bin/$binary に実行権限がありません: $path"
done
say "OK: .venv/bin/{python,uvicorn} 存在・実行可能"

# 3. venv の python が起動し、アプリを import できる（依存関係の完全性）
"$VENV/bin/python" - "$RELEASE" <<'PY' || exit 1
import sys

release = sys.argv[1]
sys.path.insert(0, f"{release}/apps/api")
try:
    import rihrp.main  # noqa: F401
except Exception as exc:  # noqa: BLE001 - 依存欠落をそのまま報告する
    print(f"NG: rihrp.main を import できません（依存関係の欠落）: {exc}", file=sys.stderr)
    sys.exit(1)
print("OK: rihrp.main import 成功")
PY

# 4. 稼働 unit の ExecStart がこの release を指しているか（切替漏れの検出）
UNIT="$HOME/.config/systemd/user/rihrp.service"
if [[ -f "$UNIT" ]]; then
  if grep -qF "$RELEASE" "$UNIT"; then
    say "OK: rihrp.service の ExecStart はこの release を指しています"
  else
    fail "rihrp.service がこの release を指していません（activate 未完了の可能性）"
  fi
fi

say "OK: release 整合性チェック完了"
