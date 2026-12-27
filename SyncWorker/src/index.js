// JoshBox Sync Worker (Cloudflare Workers + D1 + R2 + Resend Email OTP)
// Architecture: Zero-bloat edge state merge (LWW + Tombstone), throttled D1 session writes,
// SHA-256 instant clipboard deduplication, and multi-device favorite snippets sync.

import {
  handleAuthLinkConfirm,
  handleAuthLinkInfo,
  handleAuthLogout,
  handleAuthMe,
  handleAuthRequestCode,
  handleAuthVerifyCode,
} from "./auth.js";
import {
  handleClipboardCheck,
  handleClipboardClearAll,
  handleClipboardCreateItem,
  handleClipboardDeleteItem,
  handleClipboardGetBlob,
  handleClipboardList,
} from "./clipboard.js";
import {
  handleFavoritesCreate,
  handleFavoritesDelete,
  handleFavoritesList,
  handleFavoritesUpdate,
} from "./favorites.js";
import { ensureAdditiveSchema, json, SESSION_STALE_TTL_MS } from "./shared.js";
import { renderConfirmPage } from "./email-link.js";
import { handleOwnerMetrics } from "./owner-metrics.js";
import { handleSyncPull, handleSyncPush, readSyncState } from "./sync-merge.js";

export default {
  async fetch(request, env, ctx) {
    if (request.method === "OPTIONS") {
      return json({ ok: true });
    }

    const url = new URL(request.url);
    const path = url.pathname;

    try {
      if (path === "/v1/health" && request.method === "GET") {
        return json({ ok: true, service: "joshbox-sync", r2Enabled: Boolean(env.CLIPBOARD_BUCKET) });
      }

      if (path === "/api/owner/metrics" && request.method === "GET") {
        return handleOwnerMetrics(request, env, url);
      }

      await ensureAdditiveSchema(env);

      if (path === "/v1/auth/request-code" && request.method === "POST") {
        return handleAuthRequestCode(request, env);
      }

      if (path === "/v1/auth/verify-code" && request.method === "POST") {
        return handleAuthVerifyCode(request, env, readSyncState);
      }

      if (path === "/v1/auth/confirm" && request.method === "GET") {
        return renderConfirmPage();
      }

      if (path === "/v1/auth/link-info" && request.method === "POST") {
        return handleAuthLinkInfo(request, env);
      }

      if (path === "/v1/auth/link-confirm" && request.method === "POST") {
        return handleAuthLinkConfirm(request, env);
      }

      if (path === "/v1/auth/me" && request.method === "GET") {
        return handleAuthMe(request, env, ctx);
      }

      if (path === "/v1/auth/logout" && request.method === "POST") {
        return handleAuthLogout(request, env, ctx);
      }

      if (path === "/v1/sync/pull" && request.method === "GET") {
        return handleSyncPull(request, env, ctx);
      }

      if (path === "/v1/sync/push" && request.method === "POST") {
        return handleSyncPush(request, env, ctx);
      }

      if (path === "/v1/clipboard/list" && request.method === "GET") {
        return handleClipboardList(request, env, ctx, url);
      }

      if (path === "/v1/clipboard/check" && request.method === "POST") {
        return handleClipboardCheck(request, env, ctx);
      }

      if (path === "/v1/clipboard/items" && request.method === "POST") {
        return handleClipboardCreateItem(request, env, ctx);
      }

      const blobMatch = path.match(/^\/v1\/clipboard\/items\/([a-zA-Z0-9_-]+)\/blob$/);
      if (blobMatch && request.method === "GET") {
        return handleClipboardGetBlob(request, env, ctx, blobMatch[1]);
      }

      const itemDeleteMatch = path.match(/^\/v1\/clipboard\/items\/([a-zA-Z0-9_-]+)$/);
      if (itemDeleteMatch && request.method === "DELETE") {
        return handleClipboardDeleteItem(request, env, ctx, itemDeleteMatch[1]);
      }

      if (path === "/v1/clipboard/items" && request.method === "DELETE") {
        return handleClipboardClearAll(request, env, ctx);
      }

      if (path === "/v1/clipboard/favorites" && request.method === "GET") {
        return handleFavoritesList(request, env, ctx);
      }

      if (path === "/v1/clipboard/favorites" && request.method === "POST") {
        return handleFavoritesCreate(request, env, ctx);
      }

      const favMatch = path.match(/^\/v1\/clipboard\/favorites\/([a-zA-Z0-9_-]+)$/);
      if (favMatch && (request.method === "PUT" || request.method === "PATCH" || request.method === "POST")) {
        return handleFavoritesUpdate(request, env, ctx, favMatch[1]);
      }

      if (favMatch && request.method === "DELETE") {
        return handleFavoritesDelete(request, env, ctx, favMatch[1]);
      }

      return json({ error: "Not Found" }, 404);
    } catch (err) {
      return json({ error: err?.message || "Internal Server Error" }, 500);
    }
  },

  async scheduled(_event, env) {
    await ensureAdditiveSchema(env);
    const now = Date.now();
    await env.DB.prepare("DELETE FROM otp_codes WHERE expires_at < ?").bind(now).run();
    await env.DB.prepare("DELETE FROM email_link_logins WHERE expires_at < ?").bind(now).run().catch(() => {});
    await env.DB.prepare("DELETE FROM sessions WHERE last_seen_at < ?").bind(now - SESSION_STALE_TTL_MS).run();
    await env.DB.prepare(
      "DELETE FROM clipboard_chunks WHERE item_id NOT IN (SELECT id FROM clipboard_items)"
    ).run();
  },
};
