#!/usr/bin/env bash
# Static type-check of the herd plugin against Tern's Luau declarations.
#
#   test/typecheck.sh [--defs PATH]
#
# Downloads luau-lsp and Tern's pinned tern.d.luau into a cache, verifies both
# SHA-256 digests and runs `luau-lsp analyze` over every plugins/herd/*.luau
# module from the repository root, including helpers nothing requires yet;
# host.luau, window.luau and common.luau must exist. Exit 0 means no type
# errors; lint warnings alone do not fail the run. `--defs PATH` checks
# against a local copy, e.g. one made by `tern plugin types DIR`, instead of
# the pinned download.
#
# The cache is ${TYPECHECK_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/tern-herd-typecheck}
# (CI sets it to $RUNNER_TEMP). A cached file is reused only while its digest
# still matches, so after the first run this works offline.
#
# Both pins are deliberate: Tern is closed, so tern.d.luau comes from the
# public tern-sdk mirror at a fixed commit, and luau-lsp is pinned to the digest
# the release publishes in its asset metadata. Bump the version, URL, digest and
# the docs together; Cargo's checksum files are not published, so the digest is
# recorded here and re-verified on every run.
#
# The analyze gate uses the default formatter on purpose: `--formatter=plain`
# prints the same errors but still exits 0, so it cannot be the gate. Relative
# requires need no .luaurc or source map; luau-lsp resolves them per script.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CACHE=${TYPECHECK_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/tern-herd-typecheck}

LUAU_LSP_VERSION=1.70.1
LUAU_LSP_BASE=https://github.com/JohnnyMorganz/luau-lsp/releases/download/$LUAU_LSP_VERSION

TERN_DEFS_COMMIT=ee7f1fd6c7f55243327909ac8ad8fbbe02f22fab
TERN_DEFS_URL=https://raw.githubusercontent.com/stencil-hq/tern-sdk/$TERN_DEFS_COMMIT/plugins/tern.d.luau
TERN_DEFS_SHA256=3727f54eed543104a097fd237966803ed24e87a4005980f82dc2205337f44baf

DEFS=""
while [ $# -gt 0 ]; do
  case "$1" in
    --defs)
      [ $# -ge 2 ] || { echo "typecheck: --defs needs a path" >&2; exit 2; }
      DEFS=$2
      shift 2
      ;;
    --defs=*) DEFS=${1#--defs=}; shift ;;
    -h | --help)
      sed -n '2,26p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) echo "typecheck: unknown option $1" >&2; exit 2 ;;
  esac
done

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

# fetch URL DEST SHA256 LABEL: cache DEST while its digest matches SHA256.
fetch() {
  local url=$1 dest=$2 want=$3 label=$4 have
  if [ -f "$dest" ]; then
    have=$(sha256 "$dest")
    if [ "$have" = "$want" ]; then
      echo "typecheck: cached $label $have"
      return 0
    fi
    echo "typecheck: cached $label is $have, wanted $want; downloading again" >&2
    rm -f "$dest"
  fi
  curl -fsSL --retry 3 --retry-delay 2 -o "$dest.part" "$url"
  have=$(sha256 "$dest.part")
  if [ "$have" != "$want" ]; then
    rm -f "$dest.part"
    echo "typecheck: $label digest mismatch: got $have, expected $want" >&2
    exit 1
  fi
  mv "$dest.part" "$dest"
  echo "typecheck: downloaded $label $have"
}

LUAU_LSP_BIN=luau-lsp
IS_WINDOWS=0
case "$(uname -s)/$(uname -m)" in
  Linux/x86_64 | Linux/amd64)
    LUAU_LSP_ASSET=luau-lsp-linux-x86_64.zip
    LUAU_LSP_SHA256=1a2ea1ae4f98f8946cefd970a4b54853e11ab4775e6932faa7f60cf920346567
    ;;
  Linux/aarch64 | Linux/arm64)
    LUAU_LSP_ASSET=luau-lsp-linux-arm64.zip
    LUAU_LSP_SHA256=6062345b95124ca937b8c324b74bc3fddb1d6919ba133c58f8b17945ce1acbc2
    ;;
  Darwin/*)
    LUAU_LSP_ASSET=luau-lsp-macos.zip
    LUAU_LSP_SHA256=7d3936e8dec6dc77547abd061d2e950da392562a5f94858b880f23dba50d84cd
    ;;
  MINGW*/x86_64 | MSYS*/x86_64 | CYGWIN*/x86_64)
    LUAU_LSP_ASSET=luau-lsp-win64.zip
    LUAU_LSP_SHA256=64225b9738102a30de6ee09fb28e5a3827edc402ecf2a6364af570312468159f
    LUAU_LSP_BIN=luau-lsp.exe
    IS_WINDOWS=1
    ;;
  *)
    echo "typecheck: unsupported platform $(uname -s)/$(uname -m)" >&2
    exit 1
    ;;
esac
LUAU_LSP_URL=$LUAU_LSP_BASE/$LUAU_LSP_ASSET

mkdir -p "$CACHE"
ZIP=$CACHE/$LUAU_LSP_ASSET
LSP=$CACHE/luau-lsp-$LUAU_LSP_VERSION
fetch "$LUAU_LSP_URL" "$ZIP" "$LUAU_LSP_SHA256" "luau-lsp $LUAU_LSP_VERSION ($LUAU_LSP_ASSET)"
if [ ! -x "$LSP/$LUAU_LSP_BIN" ]; then
  rm -rf "$LSP" "$LSP.tmp"
  mkdir -p "$LSP.tmp"
  if command -v unzip >/dev/null 2>&1; then
    unzip -q -o "$ZIP" -d "$LSP.tmp"
  else
    ZIP_WIN=$(cygpath -w "$ZIP")
    TMP_WIN=$(cygpath -w "$LSP.tmp")
    powershell.exe -NoProfile -NonInteractive -Command "Expand-Archive -LiteralPath '$ZIP_WIN' -DestinationPath '$TMP_WIN' -Force"
  fi
  chmod +x "$LSP/$LUAU_LSP_BIN" 2>/dev/null || chmod +x "$LSP.tmp/$LUAU_LSP_BIN" 2>/dev/null || true
  mv "$LSP.tmp" "$LSP"
  echo "typecheck: unpacked luau-lsp $LUAU_LSP_VERSION"
fi

if [ -n "$DEFS" ]; then
  [ -f "$DEFS" ] || { echo "typecheck: no definitions file at $DEFS" >&2; exit 1; }
  DEFS=$(cd "$(dirname "$DEFS")" && pwd)/$(basename "$DEFS")
  echo "typecheck: local definitions $DEFS $(sha256 "$DEFS"); pinned $TERN_DEFS_SHA256"
else
  DEFS=$CACHE/tern.d.luau
  fetch "$TERN_DEFS_URL" "$DEFS" "$TERN_DEFS_SHA256" "tern.d.luau@${TERN_DEFS_COMMIT:0:12}"
fi

DEFS_ARG=$DEFS
if [ "$IS_WINDOWS" -eq 1 ] && command -v cygpath >/dev/null 2>&1; then
  DEFS_ARG=$(cygpath -m "$DEFS")
fi

cd "$REPO"
for f in plugins/herd/host.luau plugins/herd/window.luau plugins/herd/common.luau; do
  [ -f "$f" ] || { echo "typecheck: missing $f" >&2; exit 1; }
done
# Every module in the plugin directory, referenced or not: a new half or helper
# joins the gate without editing this script.
mapfile -t FILES < <(printf '%s\n' plugins/herd/*.luau | LC_ALL=C sort)

echo "typecheck: $("$LSP/$LUAU_LSP_BIN" --version) analyze --platform=standard --definitions=@tern=$DEFS_ARG ${FILES[*]}"
status=0
"$LSP/$LUAU_LSP_BIN" analyze --platform=standard --definitions="@tern=$DEFS_ARG" "${FILES[@]}" || status=$?
if [ "$status" -ne 0 ]; then
  echo "typecheck: FAILED (luau-lsp exited $status)" >&2
fi
exit "$status"
