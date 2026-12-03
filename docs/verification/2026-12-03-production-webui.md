# 本番 WebUI 化と AI 支援の本番実証（2026-12-03）

## 目的

- WebUI を本番向けの表示に整える（`Offline Demo` → `Production`）
- サーバー側 AI 支援（03 討論）が本番環境で動作することを実証する

## 1. WebUI の本番化（PR #69 / release `143ab3f`）

| 変更 | 内容 |
|---|---|
| トップバー | `Offline Demo` → `Production` |
| 注意書き | 本番向け文言（自動進行はルールベース、03〜05 の AI 支援は外部モデル、採用前に確認、サンプルは例示用） |
| AI ボタン | 「（試行）」→「（β）」 |
| ログイン | デモ用メール初期値 `editor@rihrp.local` を削除 |

隔離受入: `healthz` の SHA 一致 / `readyz` `0005` / `/` 200 / `auth/me` 401 / asset 200 /
バンドルに `Production`・`本番環境` を含むことを確認。activate 後、本番画面で表示を確認。

## 2. AI 討論の 411 と修正（PR #70 / release `28d0867`）

- 事象: STEP 03 の「AIで討論を生成（β）」が **411 Length Required**
- 原因: API ミドルウェア（`apps/api/rihrp/main.py`）が
  「`Transfer-Encoding` があり `Content-Length` が無い POST/PUT/PATCH/DELETE」を 411 で拒否する設計。
  フロントが**本文なし POST** を送っていたため、Cloudflare 経由で chunked と解釈された。
- 修正: `request()` で非 GET/HEAD かつ本文なしのとき空の JSON `{}` を送信（Content-Length が付く）。
- 注意: 配備後は**ハードリロード**が必要（旧タブは旧バンドルを実行し続ける）。
  修正後の配信バンドルは `index-BiaUL--j.js`。

## 3. AI 討論の実キー実行（本番）

| 項目 | 値 |
|---|---|
| エンドポイント | `POST /api/projects/68489ee7…/ai/debate` |
| HTTP | **200** |
| provider / model | `anthropic` / **`claude-opus-5-5`** |
| prompt_version | `studio-debate-v1` |
| 発言数 | 11 |
| 応答時間 | 21,239 ms |
| tokens | input 1,394 / output 2,213 |
| 監査 | `ai.debate_requested`（2026-12-03 19:47:36 JST） |

**結論**: 画面の「AIエージェント」（01〜06 の自動進行）はルールベース処理だが、
03〜05 の「AI支援」は**本物の LLM が本番で動作している**。

## 4. 監視・バックアップ（同時刻）

- バックアップ: 14 世代保持、最新 `rihrp_production-20261203T104543176885-2683821.dump`
- 復元訓練: 全 11 表の件数一致（users 2 / projects 8 / audit 195）
- 外部監視（Cloudflare Worker）: `ok: true` / 200

## 5. AI 批判・候補の実キー実行（04・05）

プロジェクト `護岸の洗掘抑制`（allowlist 対象）で実施。

| 項目 | 04 批判 | 05 候補 |
|---|---|---|
| エンドポイント | `POST …/ai/critiques` | `POST …/ai/candidates` |
| HTTP | **200** | **200** |
| model / prompt | `claude-opus-5-5` / `studio-critique-v1` | `claude-opus-5-5` / `studio-candidates-v1` |
| 生成件数 | 6 | 5 |
| 応答時間 | 23,086 ms | 16,839 ms |
| tokens | input 1,761 / output 2,102 | input 2,256 / output 1,772 |
| 監査 | `ai.critique_requested`（19:55:16） | `ai.candidate_requested`（19:57:25） |
| 採用の保存 | `PUT /research` 200、document v46・批判 10 件 | `PUT /research` 200、document v47・候補 9 件（`AI提案`） |

- 批判は採用時に「重要度：低・未対応」で追加される設計どおり。
- 候補は採用時に既存ロジックで採点される（AI は採点しない）。

## 残課題

- 異常系の検証（allowlist 外の 403、401、ログイン 429、空仮説 422、バージョン競合）
- 配備後のリロード案内を運用手順に追加するか検討（旧バンドル対策）
