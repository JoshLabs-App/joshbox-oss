#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MODULES_DIR="$ROOT_DIR/Modules"
DIST_DIR="$ROOT_DIR/dist"
PKG_DIR="$DIST_DIR/packages"
BASE_URL="${1:-}"
HOST_VER="${2:-0.3.0}"

# 公钥护栏：签名用的公钥必须等于客户端里写死的那一把，不等就中止，任何文件都不改。
# 写死的位置：Mac Sources/JoshBox/Services/CatalogSignatureVerifier.swift、Windows/src/updater.rs（OFFICIAL_PUBKEY）、Scripts/catalog_pubkey.txt。
MAC_PUBKEY_FILE="$ROOT_DIR/Sources/JoshBox/Services/CatalogSignatureVerifier.swift"
WIN_PUBKEY_FILE="$ROOT_DIR/Windows/src/updater.rs"
TXT_PUBKEY_FILE="$ROOT_DIR/Scripts/catalog_pubkey.txt"
PINNED_MAC="$(grep -oE 'officialCatalogPublicKeyHex = "[0-9a-f]{64}"' "$MAC_PUBKEY_FILE" 2>/dev/null | grep -oE '[0-9a-f]{64}' | head -1 || true)"
PINNED_WIN="$(grep -oE 'OFFICIAL_PUBKEY: &str = "[0-9a-f]{64}"' "$WIN_PUBKEY_FILE" 2>/dev/null | grep -oE '[0-9a-f]{64}' | head -1 || true)"
PINNED_TXT="$(tr -d '[:space:]' < "$TXT_PUBKEY_FILE" 2>/dev/null || true)"
if [[ -z "$PINNED_MAC" || "$PINNED_MAC" != "$PINNED_WIN" || "$PINNED_MAC" != "$PINNED_TXT" ]]; then
  echo "错误：客户端写死的公钥读不到或三处不一致，已中止（未改任何文件）。" >&2
  echo "  Mac    : ${PINNED_MAC:-<读不到>}" >&2
  echo "  Windows: ${PINNED_WIN:-<读不到>}" >&2
  echo "  txt    : ${PINNED_TXT:-<读不到>}" >&2
  exit 5
fi
if ! SIGN_PUBKEY="$(swift "$ROOT_DIR/Scripts/sign_catalog.swift" pubkey)"; then
  echo "错误：取不到签名公钥（私钥缺失或损坏），已中止（未改任何文件）。" >&2
  exit 5
fi
if [[ "$SIGN_PUBKEY" != "$PINNED_MAC" ]]; then
  echo "错误：签名用的公钥与客户端写死的公钥不一致，已中止（未改任何文件）。换钥匙会让所有已装客户端拒收更新。" >&2
  echo "  签名公钥: $SIGN_PUBKEY" >&2
  echo "  客户端内: $PINNED_MAC" >&2
  exit 5
fi
export JOSHBOX_PINNED_PUBKEY="$PINNED_MAC"

if [[ -L "$DIST_DIR" ]]; then
  mkdir -p "${DIST_DIR:P}"
else
  mkdir -p "$DIST_DIR"
fi
mkdir -p "$PKG_DIR"

TMP_PREV_PKG="$(mktemp -d "${TMPDIR:-/tmp}/joshbox-prev-pkg.XXXXXX")"
TMP_MSG_FILE="$TMP_PREV_PKG/canonical.txt"
trap 'rm -rf "$TMP_PREV_PKG"' EXIT

# 备份现有 .zip，当外部独立 .app 不在当前构建机路径时可安全复用已校验归档，绝不误丢目录条目
cp -f "$PKG_DIR"/*.zip "$TMP_PREV_PKG/" 2>/dev/null || true
rm -rf "$PKG_DIR"
mkdir -p "$PKG_DIR"

echo "==> 正在切包并签名 JoshBox 功能模块..."

/usr/bin/python3 - "$MODULES_DIR" "$DIST_DIR" "$PKG_DIR" "$TMP_PREV_PKG" "$TMP_MSG_FILE" "$BASE_URL" "$HOST_VER" "$ROOT_DIR/Scripts/sign_catalog.swift" "$ROOT_DIR/build" "${JOSHBOX_SKIP_HOST_HASH:-0}" <<'PY'
import datetime
import hashlib
import json
import os
import shutil
import subprocess
import sys

modules_dir, dist_dir, pkg_dir, prev_pkg_dir, msg_file, base_url, host_ver, sign_script, build_dir, skip_host_hash = sys.argv[1:11]
root_dir = os.path.dirname(modules_dir)
tools = []
_published = None


def _open(url, timeout):
    import urllib.request
    req = urllib.request.Request(url, headers={"User-Agent": "JoshBox-packager/1.0"})  # 默认 Python UA 会被 Cloudflare 403
    return urllib.request.urlopen(req, timeout=timeout)


def published_catalog():
    """已上线目录（只读），用来在本机没有子应用源 .app 时取回同版本归档并核对哈希。"""
    global _published
    if _published is None:
        _published = {}
        if base_url:
            try:
                with _open(f"{base_url.rstrip('/')}/catalog.json", 30) as r:
                    for t in json.load(r).get("tools", []):
                        _published[t["id"]] = t
            except Exception as e:  # 网络不通时只是少了兜底，不影响其余条目
                print(f"  [提示] 读取线上目录失败，无法兜底取回子应用归档：{e}")
    return _published


def fetch_published_zip(tool_id, version, dest):
    t = published_catalog().get(tool_id)
    if not t or t.get("version") != version:
        return False
    try:
        with _open(t["downloadURL"], 120) as r:
            data = r.read()
    except Exception as e:
        print(f"  [提示] 下载线上归档失败 {tool_id}: {e}")
        return False
    if hashlib.sha256(data).hexdigest() != t.get("sha256"):
        print(f"  [拦截] {tool_id} 线上归档哈希与线上目录不符，不使用")
        return False
    with open(dest, "wb") as f:
        f.write(data)
    return True

for entry in sorted(os.listdir(modules_dir)):
    mod_path = os.path.join(modules_dir, entry)
    manifest_path = os.path.join(mod_path, "tool.json")
    if not os.path.isfile(manifest_path):
        continue

    with open(manifest_path, "r", encoding="utf-8") as f:
        meta = json.load(f)

    tool_id = meta["id"]
    version = meta["version"]
    audience = (meta.get("audience") or "public").strip().lower()
    if audience == "retired":
        print(f"  [下架·不进目录] {tool_id}")
        continue
    kind = meta["kind"]
    runtime = meta.get("runtime", kind)
    zip_name = f"{tool_id}-{version}.zip"
    zip_path = os.path.join(pkg_dir, zip_name)
    prev_zip_path = os.path.join(prev_pkg_dir, zip_name)

    if kind == "app":
        src_app = meta.get("sourceAppPath")
        if src_app and not os.path.isabs(src_app):
            src_app = os.path.join(root_dir, src_app)  # 相对路径按 JoshBox 仓库根解析（build/apps/...）
        if src_app and os.path.isdir(src_app):
            subprocess.run(
                ["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", src_app, zip_path],
                check=True,
            )
        elif os.path.isfile(prev_zip_path):
            shutil.copy2(prev_zip_path, zip_path)
            print(f"  [复用已有归档] {tool_id} -> {zip_name}")
        elif fetch_published_zip(tool_id, version, zip_path):
            print(f"  [取回线上同版本归档·哈希已核对] {tool_id} -> {zip_name}")
        else:
            print(f"  [跳过] {tool_id}: 未找到源应用 {src_app}")
            continue
    else:
        index_html_src = os.path.join(mod_path, "index.html")
        tokens_css_src = os.path.join(root_dir, "Windows", "src", "tokens.css")
        if os.path.isfile(index_html_src) and os.path.isfile(tokens_css_src):
            stage_dir = os.path.join(prev_pkg_dir, f"stage-{tool_id}")
            if os.path.exists(stage_dir):
                shutil.rmtree(stage_dir)
            shutil.copytree(mod_path, stage_dir)
            shutil.copy2(tokens_css_src, os.path.join(stage_dir, "tokens.css"))
            stage_index = os.path.join(stage_dir, "index.html")
            with open(stage_index, "r", encoding="utf-8") as hf:
                html_src = hf.read()
            html_out = html_src.replace("../../Windows/src/tokens.css", "./tokens.css")
            with open(stage_index, "w", encoding="utf-8") as hf:
                hf.write(html_out)
            subprocess.run(
                ["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", stage_dir, zip_path],
                check=True,
            )
        else:
            subprocess.run(
                ["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", mod_path, zip_path],
                check=True,
            )

    with open(zip_path, "rb") as zf:
        data = zf.read()
    size_bytes = len(data)
    sha256 = hashlib.sha256(data).hexdigest()

    if base_url:
        download_url = f"{base_url.rstrip('/')}/packages/{zip_name}"
    else:
        download_url = f"packages/{zip_name}"

    item = {
        "id": tool_id,
        "name": meta["name"],
        "summary": meta.get("summary", ""),
        "description": meta.get("description", meta.get("summary", "")),
        "category": meta.get("category", "通用"),
        "kind": kind,
        "runtime": runtime,
        "icon": meta.get("icon", "cube.box"),
        "version": version,
        "sizeBytes": size_bytes,
        "downloadURL": download_url,
        "sha256": sha256,
        "source": meta.get("source", "official"),
        "homepage": meta.get("homepage"),
        "minMacOS": meta.get("minMacOS", "14.0"),
        "appBundleName": meta.get("appBundleName"),
    }
    if audience != "public":
        item["audience"] = audience  # 不进签名原文（签名格式冻结）；旧主壳不认识此字段，按原样显示
    if meta.get("eyebrow"):
        item["eyebrow"] = meta["eyebrow"]
    if meta.get("links"):
        item["links"] = meta["links"]
    if meta.get("highlights"):
        item["highlights"] = meta["highlights"]

    tools.append(item)
    print(f"  [完成] {tool_id} v{version} ({runtime}) -> {zip_name} ({size_bytes / 1024:.1f} KB)")

# 查重：同一个工具 id 只允许出现一次。重复 id 会让 Mac 客户端用字典构造时启动即崩（且目录有本地缓存，会每次启动都崩），所以在签名前中止，不产出目录。
_seen = {}
for _t in tools:
    _seen.setdefault(_t["id"], []).append(_t["version"])
_dups = {k: v for k, v in _seen.items() if len(v) > 1}
if _dups:
    for _id, _vers in sorted(_dups.items()):
        print(f"错误：工具 id 重复：{_id}（出现 {len(_vers)} 次，版本 {', '.join(_vers)}），请检查 Modules/*/tool.json", file=sys.stderr)
    sys.exit("错误：目录里有重复的工具 id，已中止（未签名、未写 catalog.json）。")

updated_at = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
host_base = base_url.rstrip("/") if base_url else "https://joshlabs.app/joshbox"

latest_host = {
    "version": host_ver,
    "macDownloadURL": f"{host_base}/download/JoshBox-{host_ver}.dmg",
    "winDownloadURL": f"{host_base}/download/JoshBox-Windows.exe",
}

mac_sha256 = ""
win_sha256 = ""
if skip_host_hash != "1":
    mac_zip_file = os.path.join(build_dir, "JoshBox-macOS.app.zip")
    win_exe_file = os.path.join(build_dir, "JoshBox-Windows.exe")
    if os.path.isfile(mac_zip_file):
        with open(mac_zip_file, "rb") as mf_in:
            mac_sha256 = hashlib.sha256(mf_in.read()).hexdigest()
        latest_host["macAppZipURL"] = f"{host_base}/download/JoshBox-macOS.app.zip"
        latest_host["macSha256"] = mac_sha256
    if os.path.isfile(win_exe_file):
        with open(win_exe_file, "rb") as wf_in:
            win_sha256 = hashlib.sha256(wf_in.read()).hexdigest()
        latest_host["winSha256"] = win_sha256

# Canonical message for Ed25519 signature verification (deterministic across Swift & Rust & Python)
lines = [f"joshbox-catalog-v2|{updated_at}"]
if mac_sha256 or win_sha256:
    lines.append(
        f"host|{host_ver}|{latest_host.get('macAppZipURL', '')}|{mac_sha256}|{latest_host.get('winDownloadURL', '')}|{win_sha256}"
    )
for t in sorted(tools, key=lambda x: x["id"]):
    lines.append(
        f"{t['id']}|{t['kind']}|{t.get('runtime', t['kind'])}|{t['version']}|{t['sizeBytes']}|{t['sha256']}|{t['downloadURL']}|{t.get('homepage') or ''}"
    )
canonical_payload = "\n".join(lines) + "\n"
with open(msg_file, "w", encoding="utf-8") as mf:
    mf.write(canonical_payload)

sig_out = subprocess.check_output(["swift", sign_script, "sign", msg_file], text=True).strip()
pub_hex, sig_hex = sig_out.split(":", 1)
if pub_hex != os.environ.get("JOSHBOX_PINNED_PUBKEY", ""):
    sys.exit("错误：签名公钥与客户端写死的公钥不一致，已中止（不写目录、不改 catalog_pubkey.txt）")

catalog = {
    "schemaVersion": 2,
    "name": "JoshBox 官方精选目录",
    "updatedAt": updated_at,
    "publicKey": pub_hex,
    "signature": sig_hex,
    "latestHost": latest_host,
    "tools": tools,
}

catalog_path = os.path.join(dist_dir, "catalog.json")
with open(catalog_path, "w", encoding="utf-8") as f:
    json.dump(catalog, f, ensure_ascii=False, indent=2)

print(f"==> 已生成 Ed25519 签名目录清单: {catalog_path}（共 {len(tools)} 个条目，公钥前缀 {pub_hex[:12]}…）")
PY
