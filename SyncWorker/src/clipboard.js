import { authenticate } from "./auth.js";
import { listFavoritesForUser } from "./favorites.js";
import {
  base64ToBytes,
  bytesToBase64,
  D1_CHUNK_RAW_BYTES,
  json,
  MAX_CLIPBOARD_BLOB_BYTES,
  MAX_CLIPBOARD_ITEMS_PER_USER,
  MAX_CLIPBOARD_TEXT_BYTES,
  randomHex,
  sha256Hex,
  sha256HexFromBytes,
} from "./shared.js";

function formatClipboardRow(row) {
  return {
    id: row.id,
    kind: row.kind,
    title: row.title || "",
    mimeType: row.mime_type || "application/octet-stream",
    textContent: row.kind === "text" ? (row.text_content || "") : null,
    sizeBytes: Number(row.size_bytes || 0),
    deviceId: row.device_id,
    deviceName: row.device_name,
    createdAt: Number(row.created_at || 0),
  };
}

async function deleteClipboardItemStorage(env, item) {
  if (item.r2_key && env.CLIPBOARD_BUCKET) {
    try {
      await env.CLIPBOARD_BUCKET.delete(item.r2_key);
    } catch {}
  }
  if (Number(item.chunk_count || 0) > 0) {
    await env.DB.prepare("DELETE FROM clipboard_chunks WHERE item_id = ?").bind(item.id).run();
  }
}

async function pruneOldClipboardItems(env, email) {
  const overflow = await env.DB.prepare(
    `SELECT id, chunk_count, r2_key FROM clipboard_items
     WHERE email = ?
     ORDER BY created_at DESC
     LIMIT -1 OFFSET ?`
  )
    .bind(email, MAX_CLIPBOARD_ITEMS_PER_USER)
    .all();

  for (const item of overflow.results || []) {
    await deleteClipboardItemStorage(env, item);
    await env.DB.prepare("DELETE FROM clipboard_items WHERE id = ?").bind(item.id).run();
  }
}

async function verifyBackingBlobExists(env, item) {
  if (item.r2_key && env.CLIPBOARD_BUCKET) {
    const head = await env.CLIPBOARD_BUCKET.head(item.r2_key);
    return Boolean(head);
  }
  if (Number(item.chunk_count || 0) > 0) {
    const row = await env.DB.prepare("SELECT COUNT(*) AS cnt FROM clipboard_chunks WHERE item_id = ?")
      .bind(item.id)
      .first();
    return Number(row?.cnt || 0) === Number(item.chunk_count);
  }
  return false;
}

export async function handleClipboardList(request, env, ctx, url) {
  const session = await authenticate(request, env, ctx);
  if (!session) return json({ error: "未登录或登录已失效" }, 401);

  const rawLimit = Number(url.searchParams.get("limit") || MAX_CLIPBOARD_ITEMS_PER_USER);
  const limit = Math.max(
    1,
    Math.min(MAX_CLIPBOARD_ITEMS_PER_USER, Number.isFinite(rawLimit) ? rawLimit : MAX_CLIPBOARD_ITEMS_PER_USER)
  );

  const [rows, favorites] = await Promise.all([
    env.DB.prepare(
      `SELECT id, kind, title, mime_type, text_content, size_bytes, device_id, device_name, created_at
       FROM clipboard_items
       WHERE email = ?
       ORDER BY created_at DESC
       LIMIT ?`
    )
      .bind(session.email, limit)
      .all(),
    listFavoritesForUser(env, session.email),
  ]);

  return json({
    ok: true,
    items: (rows.results || []).map(formatClipboardRow),
    favorites,
  });
}

export async function handleClipboardCheck(request, env, ctx) {
  const session = await authenticate(request, env, ctx);
  if (!session) return json({ error: "未登录或登录已失效" }, 401);

  const body = await request.json();
  const sha = String(body.sha256 || "").trim().toLowerCase();
  if (!/^[a-f0-9]{64}$/.test(sha)) {
    return json({ ok: true, hit: false });
  }

  const existing = await env.DB.prepare(
    `SELECT id, kind, title, mime_type, text_content, size_bytes, chunk_count, r2_key, device_id, device_name, created_at
     FROM clipboard_items
     WHERE email = ? AND content_sha256 = ?
     ORDER BY created_at DESC
     LIMIT 1`
  )
    .bind(session.email, sha)
    .first();

  if (!existing || existing.kind === "text") {
    return json({ ok: true, hit: false });
  }

  const intact = await verifyBackingBlobExists(env, existing);
  if (!intact) {
    return json({ ok: true, hit: false });
  }

  const now = Date.now();
  const nextTitle = String(body.title || existing.title || "文件").slice(0, 160);
  await env.DB.prepare(
    `UPDATE clipboard_items
     SET title = ?, device_id = ?, device_name = ?, created_at = ?
     WHERE id = ? AND email = ?`
  )
    .bind(nextTitle, session.device_id, session.device_name, now, existing.id, session.email)
    .run();

  return json({
    ok: true,
    hit: true,
    item: formatClipboardRow({
      ...existing,
      title: nextTitle,
      device_id: session.device_id,
      device_name: session.device_name,
      created_at: now,
    }),
  });
}

export async function handleClipboardCreateItem(request, env, ctx) {
  const session = await authenticate(request, env, ctx);
  if (!session) return json({ error: "未登录或登录已失效" }, 401);

  const contentType = (request.headers.get("Content-Type") || "").toLowerCase();
  const now = Date.now();
  const id = randomHex(12);

  if (contentType.includes("application/json")) {
    const body = await request.json();
    const textContent = String(body.textContent ?? "");
    if (!textContent.trim()) {
      return json({ error: "剪贴板文本内容不能为空" }, 400);
    }
    const sizeBytes = new TextEncoder().encode(textContent).length;
    if (sizeBytes > MAX_CLIPBOARD_TEXT_BYTES) {
      return json({ error: "文本内容过大（上限 512 KB）" }, 413);
    }
    const title = String(body.title || textContent.trim().split(/\r?\n/)[0] || "文本").slice(0, 120);
    const mimeType = String(body.mimeType || "text/plain; charset=utf-8").slice(0, 120);
    const contentSha = await sha256Hex(textContent);

    const existingText = await env.DB.prepare(
      `SELECT id FROM clipboard_items
       WHERE email = ? AND kind = 'text' AND (content_sha256 = ? OR text_content = ?)
       LIMIT 1`
    )
      .bind(session.email, contentSha, textContent)
      .first();

    const finalId = existingText ? existingText.id : id;
    if (existingText) {
      await env.DB.prepare(
        `UPDATE clipboard_items
         SET title = ?, mime_type = ?, content_sha256 = ?, size_bytes = ?, device_id = ?, device_name = ?, created_at = ?
         WHERE id = ? AND email = ?`
      )
        .bind(title, mimeType, contentSha, sizeBytes, session.device_id, session.device_name, now, finalId, session.email)
        .run();
    } else {
      await env.DB.prepare(
        `INSERT INTO clipboard_items
         (id, email, kind, title, mime_type, text_content, content_sha256, size_bytes, chunk_count, r2_key, device_id, device_name, created_at)
         VALUES (?, ?, 'text', ?, ?, ?, ?, ?, 0, NULL, ?, ?, ?)`
      )
        .bind(finalId, session.email, title, mimeType, textContent, contentSha, sizeBytes, session.device_id, session.device_name, now)
        .run();
    }

    await pruneOldClipboardItems(env, session.email);

    return json({
      ok: true,
      item: {
        id: finalId,
        kind: "text",
        title,
        mimeType,
        textContent,
        sizeBytes,
        deviceId: session.device_id,
        deviceName: session.device_name,
        createdAt: now,
      },
    });
  }

  // Binary upload for image / file
  const kindHeader = (request.headers.get("X-Clipboard-Kind") || "file").toLowerCase();
  const kind = kindHeader === "image" ? "image" : "file";
  const rawTitleHeader = request.headers.get("X-Clipboard-Title") || "";
  let title = kind === "image" ? "图片.png" : "文件";
  if (rawTitleHeader) {
    try {
      title = decodeURIComponent(rawTitleHeader).slice(0, 160);
    } catch {
      title = rawTitleHeader.slice(0, 160);
    }
  }
  const mimeType = (
    request.headers.get("X-Clipboard-Mime") ||
    (contentType && !contentType.includes("application/octet-stream") ? contentType : "") ||
    (kind === "image" ? "image/png" : "application/octet-stream")
  ).slice(0, 120);

  const buf = await request.arrayBuffer();
  const bytes = new Uint8Array(buf);
  if (bytes.byteLength === 0) {
    return json({ error: "上传内容为空" }, 400);
  }
  if (bytes.byteLength > MAX_CLIPBOARD_BLOB_BYTES) {
    return json({ error: "文件体积超出限制（最大支持 12 MB）" }, 413);
  }

  const contentSha = await sha256HexFromBytes(bytes);

  // Deduplicate in-place if the exact same binary already exists for this user
  const existingBlob = await env.DB.prepare(
    `SELECT id, chunk_count, r2_key FROM clipboard_items
     WHERE email = ? AND content_sha256 = ? AND kind != 'text'
     LIMIT 1`
  )
    .bind(session.email, contentSha)
    .first();

  if (existingBlob && (await verifyBackingBlobExists(env, existingBlob))) {
    await env.DB.prepare(
      `UPDATE clipboard_items
       SET title = ?, mime_type = ?, device_id = ?, device_name = ?, created_at = ?
       WHERE id = ? AND email = ?`
    )
      .bind(title, mimeType, session.device_id, session.device_name, now, existingBlob.id, session.email)
      .run();

    return json({
      ok: true,
      item: {
        id: existingBlob.id,
        kind,
        title,
        mimeType,
        textContent: null,
        sizeBytes: bytes.byteLength,
        deviceId: session.device_id,
        deviceName: session.device_name,
        createdAt: now,
      },
    });
  }

  let r2Key = null;
  let chunkCount = 0;

  if (env.CLIPBOARD_BUCKET) {
    r2Key = `${await sha256Hex(session.email)}/${id}`;
    await env.CLIPBOARD_BUCKET.put(r2Key, bytes, {
      httpMetadata: { contentType: mimeType },
    });
  } else {
    const statements = [];
    for (let offset = 0; offset < bytes.byteLength; offset += D1_CHUNK_RAW_BYTES) {
      const slice = bytes.subarray(offset, Math.min(offset + D1_CHUNK_RAW_BYTES, bytes.byteLength));
      const b64 = bytesToBase64(slice);
      statements.push(
        env.DB.prepare("INSERT INTO clipboard_chunks (item_id, chunk_index, data_base64) VALUES (?, ?, ?)").bind(
          id,
          chunkCount,
          b64
        )
      );
      chunkCount += 1;
    }
    if (statements.length > 0) {
      await env.DB.batch(statements);
    }
  }

  try {
    await env.DB.prepare(
      `INSERT INTO clipboard_items
       (id, email, kind, title, mime_type, text_content, content_sha256, size_bytes, chunk_count, r2_key, device_id, device_name, created_at)
       VALUES (?, ?, ?, ?, ?, NULL, ?, ?, ?, ?, ?, ?, ?)`
    )
      .bind(id, session.email, kind, title, mimeType, contentSha, bytes.byteLength, chunkCount, r2Key, session.device_id, session.device_name, now)
      .run();
  } catch (insertErr) {
    // Transactional Compensation: clean up orphan storage if metadata insert fails
    await deleteClipboardItemStorage(env, { id, chunk_count: chunkCount, r2_key: r2Key });
    throw insertErr;
  }

  await pruneOldClipboardItems(env, session.email);

  return json({
    ok: true,
    item: {
      id,
      kind,
      title,
      mimeType,
      textContent: null,
      sizeBytes: bytes.byteLength,
      deviceId: session.device_id,
      deviceName: session.device_name,
      createdAt: now,
    },
  });
}

export async function handleClipboardGetBlob(request, env, ctx, itemId) {
  const session = await authenticate(request, env, ctx);
  if (!session) return json({ error: "未登录或登录已失效" }, 401);

  const item = await env.DB.prepare(
    "SELECT id, email, kind, title, mime_type, size_bytes, chunk_count, r2_key FROM clipboard_items WHERE id = ? AND email = ?"
  )
    .bind(itemId, session.email)
    .first();

  if (!item) return json({ error: "剪贴板记录不存在" }, 404);

  const headers = {
    "Content-Type": item.mime_type || "application/octet-stream",
    "Cache-Control": "private, max-age=86400, immutable",
    "Access-Control-Allow-Origin": "*",
  };

  if (item.r2_key && env.CLIPBOARD_BUCKET) {
    const obj = await env.CLIPBOARD_BUCKET.get(item.r2_key);
    if (!obj) return json({ error: "文件存储对象不存在" }, 404);
    return new Response(obj.body, { status: 200, headers });
  }

  const chunksRes = await env.DB.prepare(
    "SELECT data_base64 FROM clipboard_chunks WHERE item_id = ? ORDER BY chunk_index ASC"
  )
    .bind(item.id)
    .all();

  const parts = (chunksRes.results || []).map((r) => base64ToBytes(r.data_base64));
  const total = parts.reduce((acc, p) => acc + p.byteLength, 0);
  const merged = new Uint8Array(total);
  let offset = 0;
  for (const p of parts) {
    merged.set(p, offset);
    offset += p.byteLength;
  }
  return new Response(merged, { status: 200, headers });
}

export async function handleClipboardDeleteItem(request, env, ctx, itemId) {
  const session = await authenticate(request, env, ctx);
  if (!session) return json({ error: "未登录或登录已失效" }, 401);

  const item = await env.DB.prepare(
    "SELECT id, chunk_count, r2_key FROM clipboard_items WHERE id = ? AND email = ?"
  )
    .bind(itemId, session.email)
    .first();

  if (!item) return json({ error: "记录不存在" }, 404);
  await deleteClipboardItemStorage(env, item);
  await env.DB.prepare("DELETE FROM clipboard_items WHERE id = ? AND email = ?")
    .bind(itemId, session.email)
    .run();

  return json({ ok: true, deletedId: itemId });
}

export async function handleClipboardClearAll(request, env, ctx) {
  const session = await authenticate(request, env, ctx);
  if (!session) return json({ error: "未登录或登录已失效" }, 401);

  const allItems = await env.DB.prepare(
    "SELECT id, chunk_count, r2_key FROM clipboard_items WHERE email = ?"
  )
    .bind(session.email)
    .all();

  for (const item of allItems.results || []) {
    await deleteClipboardItemStorage(env, item);
  }
  await env.DB.prepare("DELETE FROM clipboard_items WHERE email = ?")
    .bind(session.email)
    .run();

  return json({ ok: true, cleared: (allItems.results || []).length });
}
