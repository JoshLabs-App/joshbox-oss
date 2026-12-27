import { authenticate } from "./auth.js";
import {
  json,
  MAX_CLIPBOARD_FAVORITES_PER_USER,
  MAX_CLIPBOARD_TEXT_BYTES,
  randomHex,
} from "./shared.js";

export function formatFavoriteRow(row) {
  return {
    id: row.id,
    title: row.title || "",
    textContent: row.text_content || "",
    isPinned: Number(row.sort_order || 0) > 0,
    sortOrder: Number(row.sort_order || 0),
    createdAt: Number(row.created_at || 0),
    updatedAt: Number(row.updated_at || 0),
  };
}

export async function listFavoritesForUser(env, email) {
  const rows = await env.DB.prepare(
    `SELECT id, title, text_content, sort_order, created_at, updated_at
     FROM clipboard_favorites
     WHERE email = ?
     ORDER BY sort_order DESC, updated_at DESC
     LIMIT ?`
  )
    .bind(email, MAX_CLIPBOARD_FAVORITES_PER_USER)
    .all();
  return (rows.results || []).map(formatFavoriteRow);
}

export async function handleFavoritesList(request, env, ctx) {
  const session = await authenticate(request, env, ctx);
  if (!session) return json({ error: "未登录或登录已失效" }, 401);
  const favorites = await listFavoritesForUser(env, session.email);
  return json({ ok: true, favorites });
}

export async function handleFavoritesCreate(request, env, ctx) {
  const session = await authenticate(request, env, ctx);
  if (!session) return json({ error: "未登录或登录已失效" }, 401);

  const body = await request.json();
  const textContent = String(body.textContent ?? "");
  if (!textContent.trim()) {
    return json({ error: "常用调用句内容不能为空" }, 400);
  }
  const sizeBytes = new TextEncoder().encode(textContent).length;
  if (sizeBytes > MAX_CLIPBOARD_TEXT_BYTES) {
    return json({ error: "文本内容过大（上限 512 KB）" }, 413);
  }

  const rawTitle = String(body.title ?? "").trim();
  const defaultTitle = textContent.trim().split(/\r?\n/)[0] || "常用调用句";
  const title = (rawTitle || defaultTitle).slice(0, 120);
  const sortOrder = body.isPinned ? 1 : Number(body.sortOrder || 0);
  const now = Date.now();

  const existing = await env.DB.prepare(
    `SELECT id, title, text_content, sort_order, created_at, updated_at
     FROM clipboard_favorites
     WHERE email = ? AND text_content = ?
     LIMIT 1`
  )
    .bind(session.email, textContent)
    .first();

  if (existing) {
    const nextTitle = rawTitle ? title : (existing.title || title);
    const nextOrder = typeof body.isPinned === "boolean" ? (body.isPinned ? 1 : 0) : Number(existing.sort_order || 0);
    await env.DB.prepare(
      `UPDATE clipboard_favorites
       SET title = ?, sort_order = ?, updated_at = ?
       WHERE id = ? AND email = ?`
    )
      .bind(nextTitle, nextOrder, now, existing.id, session.email)
      .run();

    return json({
      ok: true,
      favorite: formatFavoriteRow({
        ...existing,
        title: nextTitle,
        sort_order: nextOrder,
        updated_at: now,
      }),
    });
  }

  const countRow = await env.DB.prepare(
    "SELECT COUNT(*) AS cnt FROM clipboard_favorites WHERE email = ?"
  )
    .bind(session.email)
    .first();
  if (Number(countRow?.cnt || 0) >= MAX_CLIPBOARD_FAVORITES_PER_USER) {
    return json({ error: `常用调用句已达上限（最多 ${MAX_CLIPBOARD_FAVORITES_PER_USER} 条）` }, 400);
  }

  const clientId = String(body.id || "").trim();
  const id = /^[a-zA-Z0-9_-]{8,48}$/.test(clientId) ? clientId : randomHex(12);

  await env.DB.prepare(
    `INSERT INTO clipboard_favorites
     (id, email, title, text_content, sort_order, created_at, updated_at)
     VALUES (?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(id) DO UPDATE SET
       title = excluded.title,
       text_content = excluded.text_content,
       sort_order = excluded.sort_order,
       updated_at = excluded.updated_at
     WHERE clipboard_favorites.email = excluded.email`
  )
    .bind(id, session.email, title, textContent, sortOrder, now, now)
    .run();

  return json({
    ok: true,
    favorite: {
      id,
      title,
      textContent,
      isPinned: sortOrder > 0,
      sortOrder,
      createdAt: now,
      updatedAt: now,
    },
  });
}

export async function handleFavoritesUpdate(request, env, ctx, favId) {
  const session = await authenticate(request, env, ctx);
  if (!session) return json({ error: "未登录或登录已失效" }, 401);

  const existing = await env.DB.prepare(
    `SELECT id, title, text_content, sort_order, created_at, updated_at
     FROM clipboard_favorites
     WHERE id = ? AND email = ?`
  )
    .bind(favId, session.email)
    .first();

  if (!existing) return json({ error: "常用调用句不存在" }, 404);

  const body = await request.json();
  const nextText =
    body.textContent !== undefined ? String(body.textContent) : String(existing.text_content || "");
  if (!nextText.trim()) {
    return json({ error: "常用调用句内容不能为空" }, 400);
  }
  const sizeBytes = new TextEncoder().encode(nextText).length;
  if (sizeBytes > MAX_CLIPBOARD_TEXT_BYTES) {
    return json({ error: "文本内容过大（上限 512 KB）" }, 413);
  }

  const defaultTitle = nextText.trim().split(/\r?\n/)[0] || "常用调用句";
  const nextTitle =
    body.title !== undefined
      ? (String(body.title).trim() || defaultTitle).slice(0, 120)
      : String(existing.title || defaultTitle).slice(0, 120);
  const nextOrder =
    typeof body.isPinned === "boolean"
      ? (body.isPinned ? 1 : 0)
      : body.sortOrder !== undefined
        ? Number(body.sortOrder || 0)
        : Number(existing.sort_order || 0);
  const now = Date.now();

  await env.DB.prepare(
    `UPDATE clipboard_favorites
     SET title = ?, text_content = ?, sort_order = ?, updated_at = ?
     WHERE id = ? AND email = ?`
  )
    .bind(nextTitle, nextText, nextOrder, now, favId, session.email)
    .run();

  return json({
    ok: true,
    favorite: formatFavoriteRow({
      ...existing,
      title: nextTitle,
      text_content: nextText,
      sort_order: nextOrder,
      updated_at: now,
    }),
  });
}

export async function handleFavoritesDelete(request, env, ctx, favId) {
  const session = await authenticate(request, env, ctx);
  if (!session) return json({ error: "未登录或登录已失效" }, 401);

  await env.DB.prepare("DELETE FROM clipboard_favorites WHERE id = ? AND email = ?")
    .bind(favId, session.email)
    .run();

  return json({ ok: true, deletedId: favId });
}
