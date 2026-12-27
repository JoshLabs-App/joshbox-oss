#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WIN_DIR="$ROOT_DIR/Windows"
BUILD_DIR="$ROOT_DIR/build"
OUT_EXE="$BUILD_DIR/JoshBox-Windows.exe"

ensure_dir_preserve_symlink() {
  local d="$1"
  if [[ -L "$d" ]]; then
    mkdir -p "${d:P}"
  else
    mkdir -p "$d"
  fi
}

# 用已测过的现成程序（可选）：
#   JOSHBOX_WIN_PREBUILT_EXE=/path/to/真机测过的.exe  JOSHBOX_WIN_PREBUILT_SHA256=<64 位十六进制指纹>
# 两个都设：不编译，指纹对上才使用该文件，产物位置与文件名不变；指纹不符、文件不存在或只设其一一律报错退出，不产出。
# 两个都不设：与以前完全一样，重新编译。
PREBUILT_EXE="${JOSHBOX_WIN_PREBUILT_EXE:-}"
PREBUILT_SHA="${JOSHBOX_WIN_PREBUILT_SHA256:-}"

sha256_of() { shasum -a 256 "$1" | cut -d' ' -f1; }

if [[ -n "$PREBUILT_EXE" || -n "$PREBUILT_SHA" ]]; then
  if [[ -z "$PREBUILT_EXE" || -z "$PREBUILT_SHA" ]]; then
    echo "错误：JOSHBOX_WIN_PREBUILT_EXE 与 JOSHBOX_WIN_PREBUILT_SHA256 必须同时设置（现成程序必须带期望指纹）。" >&2
    exit 6
  fi
  PREBUILT_SHA="${(L)PREBUILT_SHA// /}"
  if [[ ! "$PREBUILT_SHA" =~ ^[0-9a-f]{64}$ ]]; then
    echo "错误：JOSHBOX_WIN_PREBUILT_SHA256 不是 64 位十六进制 sha256。" >&2
    exit 6
  fi
  if [[ ! -f "$PREBUILT_EXE" ]]; then
    echo "错误：找不到现成的 Windows 程序 $PREBUILT_EXE" >&2
    exit 6
  fi
  ACTUAL_SHA="$(sha256_of "$PREBUILT_EXE")"
  if [[ "$ACTUAL_SHA" != "$PREBUILT_SHA" ]]; then
    echo "错误：现成程序指纹不符，已中止、不产出。期望 $PREBUILT_SHA，实际 $ACTUAL_SHA" >&2
    exit 6
  fi
  ensure_dir_preserve_symlink "$BUILD_DIR"
  echo "==> [1/2] 使用已测过的现成程序（不编译）：$PREBUILT_EXE  sha256=${ACTUAL_SHA:0:16}…"
  SRC_EXE="$PREBUILT_EXE"
else
LLVM_BIN="$(brew --prefix llvm)/bin"
RUST_BIN="$(rustc --print sysroot)/lib/rustlib/aarch64-apple-darwin/bin"
export PATH="$HOME/.cargo/bin:$LLVM_BIN:$RUST_BIN:$PATH"
export CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER="$RUST_BIN/rust-lld"

ensure_dir_preserve_symlink "$WIN_DIR/target"
ensure_dir_preserve_symlink "$BUILD_DIR"

echo "==> [1/2] 交叉编译原生 Windows 64位可执行文件 (x86_64-pc-windows-msvc)..."
cd "$WIN_DIR"
cargo xwin build --release --target x86_64-pc-windows-msvc

SRC_EXE="$WIN_DIR/target/x86_64-pc-windows-msvc/release/joshbox-windows.exe"
if [[ ! -f "$SRC_EXE" ]]; then
  echo "错误：未找到编译产物 $SRC_EXE" >&2
  exit 1
fi
fi

echo "==> [2/2] 输出单文件可执行程序并清理过期临时项..."
cp -f "$SRC_EXE" "$OUT_EXE"
if [[ -n "$PREBUILT_EXE" && "$(sha256_of "$OUT_EXE")" != "$PREBUILT_SHA" ]]; then
  rm -f "$OUT_EXE"
  echo "错误：拷贝后的产物指纹与期望不符，已删除本次产物并中止。" >&2
  exit 6
fi

if command -v node >/dev/null 2>&1 && [[ -f "$ROOT_DIR/Scripts/clean-temp.mjs" ]]; then
  node "$ROOT_DIR/Scripts/clean-temp.mjs"
fi

EXE_SIZE="$(du -sh "$OUT_EXE" | cut -f1)"
echo "==> Windows 构建完成：$OUT_EXE（体积：${EXE_SIZE}）"
