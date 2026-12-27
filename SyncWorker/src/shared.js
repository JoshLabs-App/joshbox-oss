// Shared constants, additive schema migrations, JSON CORS helper, and crypto/encoding primitives

export const OTP_TTL_MS = 10 * 60 * 1000;
export const OTP_COOLDOWN_MS = 45 * 1000;
export const MAX_OTP_ATTEMPTS = 5;
export const SESSION_TOUCH_INTERVAL_MS = 60 * 60 * 1000; // Throttle D1 last_seen_at writes to at most once/hour
export const SESSION_STALE_TTL_MS = 90 * 24 * 60 * 60 * 1000;
export const MAX_CLIPBOARD_ITEMS_PER_USER = 20;
export const MAX_CLIPBOARD_FAVORITES_PER_USER = 200;
export const MAX_CLIPBOARD_TEXT_BYTES = 512 * 1024;
export const MAX_CLIPBOARD_BLOB_BYTES = 12 * 1024 * 1024;
export const D1_CHUNK_RAW_BYTES = 480 * 1024; // ~640KB base64 fallback when R2 is unbound

let schemaReadyPromise = null;

export async function ensureAdditiveSchema(env) {
  if (!schemaReadyPromise) {
    schemaReadyPromise = (async () => {
      const ddl = [
        `CREATE TABLE IF NOT EXISTS clipboard_favorites (
          id TEXT PRIMARY KEY,
          email TEXT NOT NULL,
          title TEXT NOT NULL DEFAULT '',
          text_content TEXT NOT NULL DEFAULT '',
          sort_order INTEGER NOT NULL DEFAULT 0,
          created_at INTEGER NOT NULL,
          updated_at INTEGER NOT NULL
        )`,
        `CREATE INDEX IF NOT EXISTS idx_clipboard_favorites_email_order
          ON clipboard_favorites(email, sort_order DESC, updated_at DESC)`,
        `ALTER TABLE user_sync_state ADD COLUMN module_states_json TEXT NOT NULL DEFAULT '{}'`,
        `ALTER TABLE user_sync_state ADD COLUMN pref_states_json TEXT NOT NULL DEFAULT '{}'`,
        `ALTER TABLE clipboard_items ADD COLUMN content_sha256 TEXT`,
        `CREATE INDEX IF NOT EXISTS idx_clipboard_items_email_sha256
          ON clipboard_items(email, content_sha256)`,
      ];
      for (const sql of ddl) {
        try {
          await env.DB.prepare(sql).run();
        } catch {
          // Ignore duplicate column errors when already migrated
        }
      }
    })();
  }
  return schemaReadyPromise;
}

export function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Methods": "GET, POST, PUT, PATCH, DELETE, OPTIONS",
      "Access-Control-Allow-Headers":
        "Content-Type, Authorization, X-Clipboard-Kind, X-Clipboard-Title, X-Clipboard-Mime, X-Clipboard-SHA256",
    },
  });
}

export function bytesToBase64(bytes) {
  let binary = "";
  const step = 0x8000;
  for (let i = 0; i < bytes.length; i += step) {
    const slice = bytes.subarray(i, Math.min(i + step, bytes.length));
    binary += String.fromCharCode.apply(null, slice);
  }
  return btoa(binary);
}

export function base64ToBytes(b64) {
  const binary = atob(b64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

export function safeJsonParse(raw, fallback) {
  if (!raw || typeof raw !== "string") return fallback;
  try {
    const parsed = JSON.parse(raw);
    return parsed ?? fallback;
  } catch {
    return fallback;
  }
}

export async function sha256HexFromBytes(bytes) {
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export async function sha256Hex(text) {
  return sha256HexFromBytes(new TextEncoder().encode(text));
}

export function randomHex(byteLength = 32) {
  const buf = new Uint8Array(byteLength);
  crypto.getRandomValues(buf);
  return [...buf].map((b) => b.toString(16).padStart(2, "0")).join("");
}
