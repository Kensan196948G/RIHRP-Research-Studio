import { useEffect, useRef, useState } from "react";
import { useNavigate } from "react-router-dom";
import { useAuth } from "../auth";
import { canReview } from "../utils";
import { AuditPage } from "../pages/Audit";
import { UsersPage } from "../pages/Users";
import { studioHost } from "./api";
import { createStudio } from "./engine.js";
import studioCss from "./studio.css?inline";

type StudioHandle = {
  start: () => Promise<void>;
  destroy: () => void;
  flush: () => Promise<unknown>;
};

/**
 * RIHRP Offline Research Studio の WebUI。
 *
 * 正本（ルート直下の RIHRP_Offline_Research_Studio.html）のマークアップ・文言・
 * ルールベース処理をそのまま移植し、永続化だけをサーバー API に置き換える。
 * アプリ本体のグローバル CSS と干渉しないよう Shadow DOM に隔離する。
 */
export function StudioPage() {
  const hostRef = useRef<HTMLDivElement>(null);
  const navigate = useNavigate();
  const { user, logout } = useAuth();
  const [adminOpen, setAdminOpen] = useState(false);
  const [adminTab, setAdminTab] = useState<"audit" | "users">("audit");
  const isAdmin = user?.role === "admin";
  const canSeeAdmin = canReview(user?.role);

  useEffect(() => {
    if (!adminOpen) return;
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") setAdminOpen(false);
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [adminOpen]);

  useEffect(() => {
    const host = hostRef.current;
    if (!host) return;
    const controller = new AbortController();
    const shadow = host.shadowRoot ?? host.attachShadow({ mode: "open" });
    shadow.innerHTML = "";
    const style = document.createElement("style");
    style.textContent = studioCss;
    shadow.appendChild(style);
    const root = document.createElement("div");
    root.className = "studio-root";
    shadow.appendChild(root);

    let studio: StudioHandle | null = null;
    studio = createStudio(root, {
      ...studioHost,
      onAdmin: () => setAdminOpen(true),
      onLogout: () => {
        void (async () => {
          try {
            await studio?.flush();
          } finally {
            await logout().finally(() => navigate("/login", { replace: true }));
          }
        })();
      },
      onConflict: () => window.location.reload(),
    }, { signal: controller.signal }) as StudioHandle;

    let disposed = false;
    void studio.start().catch((error: unknown) => {
      if (disposed) return;
      const message = error instanceof Error ? error.message : "研究データを読み込めませんでした。";
      root.innerHTML = "";
      const wrap = document.createElement("div");
      wrap.style.padding = "40px";
      const card = document.createElement("div");
      card.className = "card";
      const title = document.createElement("h2");
      title.textContent = "読み込みに失敗しました";
      const detail = document.createElement("p");
      detail.className = "muted";
      detail.textContent = message;
      const retry = document.createElement("button");
      retry.className = "btn pri";
      retry.textContent = "再読み込み";
      retry.addEventListener("click", () => window.location.reload());
      card.append(title, detail, retry);
      wrap.appendChild(card);
      root.appendChild(wrap);
    });

    return () => {
      disposed = true;
      controller.abort();
      studio?.destroy();
    };
  }, [navigate, logout]);

  return (
    <>
      <div ref={hostRef} style={{ minHeight: "100vh" }} />
      {adminOpen ? (
        <aside
          aria-label="管理パネル"
          style={{
            position: "fixed",
            top: 0,
            right: 0,
            bottom: 0,
            width: "min(760px, 100vw)",
            background: "#fff",
            borderLeft: "1px solid #d8dee6",
            boxShadow: "-8px 0 24px rgba(15, 23, 42, 0.12)",
            zIndex: 1000,
            display: "flex",
            flexDirection: "column",
          }}
        >
          <div
            style={{
              display: "flex",
              alignItems: "center",
              gap: 8,
              padding: "10px 14px",
              borderBottom: "1px solid #e2e8f0",
              background: "#f8fafc",
            }}
          >
            <strong style={{ marginRight: "auto", fontSize: 14 }}>管理</strong>
            {isAdmin ? (
              <button
                type="button"
                className={`btn btn-sm${adminTab === "users" ? " btn-primary" : ""}`}
                onClick={() => setAdminTab("users")}
              >
                利用者
              </button>
            ) : null}
            <button
              type="button"
              className={`btn btn-sm${adminTab === "audit" ? " btn-primary" : ""}`}
              onClick={() => setAdminTab("audit")}
            >
              監査ログ
            </button>
            <button
              type="button"
              className="btn btn-sm"
              onClick={() => setAdminOpen(false)}
              aria-label="管理パネルを閉じる"
            >
              × 閉じる
            </button>
          </div>
          <div style={{ flex: 1, overflow: "auto", padding: "0 8px 16px" }}>
            {!canSeeAdmin ? (
              <p style={{ padding: 16, color: "#64748b" }}>管理画面を表示する権限がありません。</p>
            ) : adminTab === "users" && isAdmin ? (
              <UsersPage />
            ) : (
              <AuditPage />
            )}
          </div>
        </aside>
      ) : null}
    </>
  );
}
