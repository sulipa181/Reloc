#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="Release"
OUTPUT="$ROOT_DIR/build/Reloc-unsigned.ipa"
SKIP_BUILD=0

usage() {
  cat <<'EOF'
Usage: ./scripts/package-ipa.sh [options]

Options:
  -c, --configuration <Debug|Release>  Build configuration (default: Release)
  -o, --output <path>                  Output IPA path (default: build/Reloc-unsigned.ipa)
      --skip-build                     Reuse the existing .app; do not rebuild
  -h, --help                           Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -c|--configuration) CONFIG="${2:?missing value}"; shift 2 ;;
    -o|--output)        OUTPUT="${2:?missing value}"; shift 2 ;;
    --skip-build)       SKIP_BUILD=1; shift ;;
    -h|--help)          usage; exit 0 ;;
    *) printf 'Unknown option: %s\n' "$1" >&2; usage; exit 2 ;;
  esac
done

case "$CONFIG" in
  Debug|Release) ;;
  *) printf 'Invalid configuration: %s\n' "$CONFIG" >&2; exit 2 ;;
esac

cd "$ROOT_DIR"

if [[ "$SKIP_BUILD" -eq 0 ]]; then
  ./scripts/build.sh -c "$CONFIG" -s iphoneos
fi

APP_PATH="$ROOT_DIR/build/DerivedData/Build/Products/${CONFIG}-iphoneos/Reloc.app"
if [[ ! -d "$APP_PATH" ]]; then
  printf 'App bundle not found: %s\n' "$APP_PATH" >&2
  printf 'Run ./scripts/build.sh -c %s -s iphoneos first.\n' "$CONFIG" >&2
  exit 1
fi

STAGE="$ROOT_DIR/build/ipa-stage"
rm -rf "$STAGE"
mkdir -p "$STAGE/Payload"
cp -R "$APP_PATH" "$STAGE/Payload/Reloc.app"

mkdir -p "$(dirname "$OUTPUT")"
rm -f "$OUTPUT"
(
  cd "$STAGE"
  /usr/bin/zip -qry "$OUTPUT" Payload
)

printf 'IPA: %s\n' "$OUTPUT"
printf 'Note: this IPA is unsigned and cannot be installed on a non-jailbroken device as-is.\n'
