# RIHRP 外部合成監視（Cloudflare Worker）

Cloudflare のエッジから 5 分ごとに `https://research.mirai-dx-platform.com/readyz` を確認する Worker。
Access のサービスドメインで Access を通過するため、**origin（`rihrp.service`）まで到達しているか**を
ホストの外から検証できる。ホスト全体が停止しても cron は動き続ける。

## 構成

| 項目 | 値 |
|---|---|
| Worker | `rihrp-monitor` → `https://rihrp-monitor.kensan1969.workers.dev` |
| cron | `*/5 * * * *` |
| 状態 | Workers KV `RIHRP_MONITOR.status`（`up` / `down`） |
| 通知 | メール（Email Routing `send_email`）+ ntfy（補助） |
| Access | ポリシー `rihrp-external-monitor`（`non_identity`）。既存 `rihrp-allow` は変更しない |

## 初期設定（1回だけ）

1. Cloudflare ダッシュボードで **Email Routing** を有効化し、宛先アドレスを検証する
   （送信元は `alerts@mirai-dx-platform.com`、宛先は `ALERT_EMAIL`）。
2. Access の **サービスドメイン**を作成し、アプリ `RIHRP Research Studio` に
   **Service Auth** ポリシー（`non_identity`）を追加する。
3. Worker secret を設定する（リポジトリには置かない）:

```bash
wrangler secret put CF_ACCESS_CLIENT_ID
wrangler secret put CF_ACCESS_CLIENT_SECRET
wrangler secret put NTFY_URL
```

4. デプロイ:

```bash
wrangler deploy
```

> secret の変更は**デプロイしないと反映されない**（`wrangler secret put` は新しい
> バージョンを作るだけで、稼働中のバージョンは切り替わらない）。

## 確認

```bash
# 形式チェック（秘密の値は返さない）
curl -s "https://rihrp-monitor.kensan1969.workers.dev/?diag=1"

# 通知テスト（メール・ntfy の送信結果）
curl -s "https://rihrp-monitor.kensan1969.workers.dev/?notify=1"

# 実際の疎通（ok:true / status:200 / body に "status":"ready"）
curl -s "https://rihrp-monitor.kensan1969.workers.dev/"
```

## 運用

- 通知は **障害の発生時と復旧時のみ**（KV の状態遷移で判定）。
- サービスドメインは **1 年で失効**する。再発行後は secret を更新して再デプロイ。
- ntfy は無料枠の日次上限（429）に当たることがあるため、メールを主経路とする。
- 安定後は `workers_dev = false` にして cron 専用にすることを検討する。
