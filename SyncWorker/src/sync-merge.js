import { authenticate } from "./auth.js";
import { json, safeJsonParse } from "./shared.js";

export async function readSyncState(env, email) {
  const row = await env.DB.prepare(
    `SELECT revision, installed_modules_json, module_prefs_json, module_states_json, pref_states_json, updated_at
     FROM user_sync_state WHERE email = ?`
  )
    .bind(email)
    .first();

  if (!row) {
    return {
      revision: 0,
      installedModules: [],
      modulePrefs: {},
      moduleStates: {},
      prefStates: {},
      updatedAt: 0,
    };
  }
  return {
    revision: Number(row.revision || 0),
    installedModules: safeJsonParse(row.installed_modules_json, []),
    modulePrefs: safeJsonParse(row.module_prefs_json, {}),
    moduleStates: safeJsonParse(row.module_states_json, {}),
    prefStates: safeJsonParse(row.pref_states_json, {}),
    updatedAt: Number(row.updated_at || 0),
  };
}

export function mergeSyncPayload(existing, incoming, now) {
  const mergedModuleStates = { ...(existing.moduleStates || {}) };
  for (const modId of existing.installedModules || []) {
    if (!mergedModuleStates[modId]) {
      mergedModuleStates[modId] = { installed: true, updatedAt: existing.updatedAt || 1 };
    }
  }

  if (incoming.moduleStates && typeof incoming.moduleStates === "object" && !Array.isArray(incoming.moduleStates)) {
    for (const [modId, entry] of Object.entries(incoming.moduleStates)) {
      if (!entry || typeof entry !== "object") continue;
      const incomingTs = Number(entry.updatedAt || now);
      const prevTs = Number(mergedModuleStates[modId]?.updatedAt || 0);
      if (incomingTs >= prevTs) {
        mergedModuleStates[modId] = {
          installed: Boolean(entry.installed),
          updatedAt: incomingTs,
        };
      }
    }
  } else if (Array.isArray(incoming.installedModules)) {
    const incomingSet = new Set(incoming.installedModules.map(String));
    for (const id of incomingSet) {
      mergedModuleStates[id] = { installed: true, updatedAt: now };
    }
  }

  const installedModules = Object.entries(mergedModuleStates)
    .filter(([, s]) => s && s.installed)
    .map(([id]) => id)
    .sort();

  const mergedPrefStates = {};
  for (const [modId, fields] of Object.entries(existing.prefStates || {})) {
    if (fields && typeof fields === "object") {
      mergedPrefStates[modId] = { ...fields };
    }
  }
  for (const [modId, fields] of Object.entries(existing.modulePrefs || {})) {
    if (!fields || typeof fields !== "object") continue;
    mergedPrefStates[modId] = mergedPrefStates[modId] || {};
    for (const [k, v] of Object.entries(fields)) {
      if (!mergedPrefStates[modId][k]) {
        mergedPrefStates[modId][k] = { value: String(v), updatedAt: existing.updatedAt || 1 };
      }
    }
  }

  if (incoming.prefStates && typeof incoming.prefStates === "object" && !Array.isArray(incoming.prefStates)) {
    for (const [modId, fields] of Object.entries(incoming.prefStates)) {
      if (!fields || typeof fields !== "object") continue;
      mergedPrefStates[modId] = mergedPrefStates[modId] || {};
      for (const [k, entry] of Object.entries(fields)) {
        if (!entry || typeof entry !== "object") continue;
        const incomingTs = Number(entry.updatedAt || now);
        const prevTs = Number(mergedPrefStates[modId][k]?.updatedAt || 0);
        if (incomingTs >= prevTs) {
          mergedPrefStates[modId][k] = {
            value: String(entry.value ?? ""),
            updatedAt: incomingTs,
          };
        }
      }
    }
  } else if (incoming.modulePrefs && typeof incoming.modulePrefs === "object" && !Array.isArray(incoming.modulePrefs)) {
    for (const [modId, fields] of Object.entries(incoming.modulePrefs)) {
      if (!fields || typeof fields !== "object") continue;
      mergedPrefStates[modId] = mergedPrefStates[modId] || {};
      for (const [k, v] of Object.entries(fields)) {
        mergedPrefStates[modId][k] = { value: String(v ?? ""), updatedAt: now };
      }
    }
  }

  const modulePrefs = {};
  for (const [modId, fields] of Object.entries(mergedPrefStates)) {
    modulePrefs[modId] = {};
    for (const [k, entry] of Object.entries(fields)) {
      modulePrefs[modId][k] = String(entry.value ?? "");
    }
  }

  return { installedModules, modulePrefs, moduleStates: mergedModuleStates, prefStates: mergedPrefStates };
}

export async function handleSyncPull(request, env, ctx) {
  const session = await authenticate(request, env, ctx);
  if (!session) return json({ error: "未登录或登录已失效" }, 401);
  const state = await readSyncState(env, session.email);
  return json({ ok: true, ...state });
}

export async function handleSyncPush(request, env, ctx) {
  const session = await authenticate(request, env, ctx);
  if (!session) return json({ error: "未登录或登录已失效" }, 401);

  const body = await request.json();
  const now = Date.now();
  const existing = await readSyncState(env, session.email);
  const merged = mergeSyncPayload(existing, body, now);
  const nextRevision = (existing.revision || 0) + 1;

  await env.DB.prepare(
    `INSERT INTO user_sync_state
     (email, revision, installed_modules_json, module_prefs_json, module_states_json, pref_states_json, updated_at)
     VALUES (?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(email) DO UPDATE SET
       revision = excluded.revision,
       installed_modules_json = excluded.installed_modules_json,
       module_prefs_json = excluded.module_prefs_json,
       module_states_json = excluded.module_states_json,
       pref_states_json = excluded.pref_states_json,
       updated_at = excluded.updated_at`
  )
    .bind(
      session.email,
      nextRevision,
      JSON.stringify(merged.installedModules),
      JSON.stringify(merged.modulePrefs),
      JSON.stringify(merged.moduleStates),
      JSON.stringify(merged.prefStates),
      now
    )
    .run();

  return json({
    ok: true,
    revision: nextRevision,
    installedModules: merged.installedModules,
    modulePrefs: merged.modulePrefs,
    moduleStates: merged.moduleStates,
    prefStates: merged.prefStates,
    updatedAt: now,
  });
}
