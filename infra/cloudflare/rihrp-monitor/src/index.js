/**
 * RIHRP Research Studio — 外部合成監視 Worker。
 *
 * Cloudflare のエッジ（＝ホストの外）から 5 分ごとに /readyz を叩く。
 * Access のサービスドメイン（CF-Access-Client-Id / Secret）で Access を通過するため、
 * Cloudflare の前段だけでなく **origin（rihrp.service）まで** 到達していることを確認できる。
 *
 * 通知:
 *   1. メール（Cloudflare Email Routing の send_email バインディング。主経路）
 *   2. ntfy（NTFY_URL。無料枠の日次上限があるため補助）
 * 状態は KV（RIHRP_MONITOR.status）に保持し、障害の発生時と復旧時のみ通知する。
 *
 * 認証情報が未設定のあいだは何もせず "skipped" を返す（誤通知を防ぐ）。
 */

const UP = "up";
const DOWN = "down";

async function probe(env) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 10000);
  try {
    const res = await fetch(env.PROBE_URL, {
      headers: {
        "CF-Access-Client-Id": env.CF_ACCESS_CLIENT_ID,
        "CF-Access-Client-Secret": env.CF_ACCESS_CLIENT_SECRET,
        "User-Agent": "rihrp-monitor/1.0",
      },
      signal: controller.signal,
      cf: { cacheTtl: 0, cacheEverything: false },
    });
    const body = await res.text();
    const ok = res.status === 200 && body.includes('"status":"ready"');
    return { ok, status: res.status, body: body.slice(0, 300) };
  } catch (err) {
    return { ok: false, status: 0, body: String((err && err.message) || err).slice(0, 300) };
  } finally {
    clearTimeout(timer);
  }
}

async function notify(env, title, message) {
  const text = `${message} (${new Date().toISOString()})`;
  const results = { email: "skipped", ntfy: "skipped" };

  // 1. メール（主経路）
  if (env.SEND_EMAIL && env.ALERT_EMAIL) {
    try {
      await env.SEND_EMAIL.send({
        to: env.ALERT_EMAIL,
        from: { email: env.EMAIL_FROM || "alerts@mirai-dx-platform.com", name: "RIHRP Monitor" },
        subject: `[RIHRP] ${title}`,
        text,
      });
      results.email = "sent";
    } catch (err) {
      results.email = "error: " + String((err && err.message) || err).slice(0, 160);
      console.error("email notify failed", err);
    }
  }

  // 2. ntfy（補助。日次上限に当たる場合がある）
  if (env.NTFY_URL) {
    try {
      const res = await fetch(env.NTFY_URL, {
        method: "POST",
        headers: { Title: `RIHRP ${title}`, Priority: "high", Tags: "rotating_light" },
        body: text,
      });
      results.ntfy = "http:" + res.status;
    } catch (err) {
      results.ntfy = "error: " + String((err && err.message) || err).slice(0, 160);
      console.error("ntfy notify failed", err);
    }
  }

  return results;
}

async function check(env) {
  if (!env.CF_ACCESS_CLIENT_ID || !env.CF_ACCESS_CLIENT_SECRET) {
    return { skipped: "credentials not configured" };
  }

  const result = await probe(env);
  const prev = (await env.RIHRP_MONITOR.get("status")) || "unknown";
  let transition = "none";
  let notified = null;

  if (!result.ok && prev !== DOWN) {
    transition = "down";
    notified = await notify(env, "down", `外部監視: /readyz 失敗 status=${result.status} ${result.body}`);
  } else if (result.ok && prev === DOWN) {
    transition = "recovered";
    notified = await notify(env, "recovered", "外部監視: /readyz 復旧");
  }

  const next = result.ok ? UP : DOWN;
  if (prev !== next) await env.RIHRP_MONITOR.put("status", next);

  return { ok: result.ok, status: result.status, body: result.body, prev, next, transition, notified };
}

export default {
  async scheduled(event, env, ctx) {
    ctx.waitUntil(check(env));
  },
  async fetch(request, env) {
    const url = new URL(request.url);

    // 診断モード（秘密の値そのものは返さない。形式と長さのみ）
    if (url.searchParams.get("diag") === "1") {
      const id = env.CF_ACCESS_CLIENT_ID || "";
      const sec = env.CF_ACCESS_CLIENT_SECRET || "";
      const ntfy = env.NTFY_URL || "";
      let ntfyHost = "";
      try { ntfyHost = new URL(ntfy).host; } catch {}
      return new Response(JSON.stringify({
        id_len: id.length,
        id_ends_access: id.endsWith(".access"),
        id_has_whitespace: /\s/.test(id),
        secret_len: sec.length,
        secret_has_whitespace: /\s/.test(sec),
        secret_ends_access: sec.endsWith(".access"),
        ntfy_set: Boolean(ntfy),
        ntfy_len: ntfy.length,
        ntfy_host: ntfyHost,
        email_configured: Boolean(env.SEND_EMAIL && env.ALERT_EMAIL),
        alert_email: env.ALERT_EMAIL || null,
        email_from: env.EMAIL_FROM || null,
        probe_url: env.PROBE_URL,
      }, null, 2), { headers: { "content-type": "application/json; charset=utf-8" } });
    }

    // 通知テスト（メールと ntfy の結果をそのまま返す）
    if (url.searchParams.get("notify") === "1") {
      const results = await notify(env, "test", "外部監視の通知テスト");
      return new Response(JSON.stringify(results, null, 2), {
        headers: { "content-type": "application/json; charset=utf-8" },
      });
    }

    const result = await check(env);
    return new Response(JSON.stringify(result, null, 2), {
      headers: { "content-type": "application/json; charset=utf-8" },
    });
  },
};
