#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="Debug"
SDK="iphoneos"
DERIVED="$ROOT_DIR/build/DerivedData"
CLEAN=0
REGENERATE=0
SIGNED=0
QUIET=0
MACRO_SANDBOX=1

usage() {
  cat <<'EOF'
Usage: ./scripts/build.sh [options]

Options:
  -c, --configuration <Debug|Release>   Build configuration (default: Debug)
  -s, --sdk <iphoneos|iphonesimulator>  SDK (default: iphoneos)
  -d, --derived-data <path>             DerivedData path (default: build/DerivedData)
      --clean                           Clean before build
      --regenerate                      Run xcodegen generate first
      --signed                          Keep code signing enabled
      --no-macro-sandbox                Run macro plugins without sandbox-exec
      --quiet                           Pass -quiet to xcodebuild
  -h, --help                            Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -c|--configuration) CONFIG="${2:?missing value}"; shift 2 ;;
    -s|--sdk)           SDK="${2:?missing value}"; shift 2 ;;
    -d|--derived-data)  DERIVED="${2:?missing value}"; shift 2 ;;
    --clean)            CLEAN=1; shift ;;
    --regenerate)       REGENERATE=1; shift ;;
    --signed)           SIGNED=1; shift ;;
    --no-macro-sandbox) MACRO_SANDBOX=0; shift ;;
    --quiet)            QUIET=1; shift ;;
    -h|--help)          usage; exit 0 ;;
    *) printf 'Unknown option: %s\n' "$1" >&2; usage; exit 2 ;;
  esac
done

case "$CONFIG" in
  Debug|Release) ;;
  *) printf 'Invalid configuration: %s\n' "$CONFIG" >&2; exit 2 ;;
esac

case "$SDK" in
  iphoneos|iphonesimulator) ;;
  *) printf 'Invalid SDK: %s\n' "$SDK" >&2; exit 2 ;;
esac

cd "$ROOT_DIR"

# Resolve xcodebuild. The /usr/bin shim can fail if xcode-select points at the
# Command Line Tools, so fall back to the app bundle explicitly.
XCODEBUILD=""
if command -v xcodebuild >/dev/null 2>&1 && xcodebuild -version >/dev/null 2>&1; then
  XCODEBUILD="$(command -v xcodebuild)"
elif [[ -x /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild ]] \
  && /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -version >/dev/null 2>&1; then
  XCODEBUILD="/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild"
fi

if [[ -z "$XCODEBUILD" ]]; then
  printf 'xcodebuild is not usable. Install full Xcode and run:\n' >&2
  printf '  sudo xcode-select -s /Applications/Xcode.app\n' >&2
  exit 1
fi

if ! "$XCODEBUILD" -showsdks >/dev/null 2>&1; then
  printf 'xcodebuild cannot list SDKs yet. Most often the license is not accepted:\n' >&2
  printf '  sudo %s -license accept\n' "$XCODEBUILD" >&2
  printf '  sudo %s -runFirstLaunch\n' "$XCODEBUILD" >&2
  exit 1
fi

if [[ "$REGENERATE" -eq 1 || ! -f "$ROOT_DIR/Reloc.xcodeproj/project.pbxproj" ]]; then
  if ! command -v xcodegen >/dev/null 2>&1; then
    printf 'xcodegen is required to generate Reloc.xcodeproj.\n' >&2
    printf 'Install it with: brew install xcodegen\n' >&2
    exit 1
  fi
  printf '==> Generating Xcode project\n'
  xcodegen generate
fi

if [[ "$SDK" == "iphonesimulator" ]]; then
  DESTINATION="generic/platform=iOS Simulator"
else
  DESTINATION="generic/platform=iOS"
fi

ACTIONS=()
if [[ "$CLEAN" -eq 1 ]]; then
  ACTIONS+=(clean)
fi
ACTIONS+=(build)

# xcodegen writes shared schemes, but the checked-in project has none. Without a
# scheme xcodebuild must fall back to -target, which does not accept -destination.
SCHEME=""
for candidate in "$ROOT_DIR"/Reloc.xcodeproj/xcshareddata/xcschemes/*.xcscheme \
                 "$ROOT_DIR"/Reloc.xcodeproj/xcuserdata/*/xcschemes/*.xcscheme; do
  if [[ -f "$candidate" ]]; then
    SCHEME="$(basename "$candidate" .xcscheme)"
    break
  fi
done

ARGS=(
  "${ACTIONS[@]}"
  -project Reloc.xcodeproj
  -configuration "$CONFIG"
  -sdk "$SDK"
)

if [[ -n "$SCHEME" ]]; then
  ARGS+=(-scheme "$SCHEME" -destination "$DESTINATION" -derivedDataPath "$DERIVED")
else
  # -derivedDataPath is only accepted together with -scheme, so aim the target
  # build at the same output layout through SYMROOT/OBJROOT instead.
  ARGS+=(-target Reloc
         "SYMROOT=$DERIVED/Build/Products"
         "OBJROOT=$DERIVED/Build/Intermediates.noindex")
  printf 'Note: no shared scheme found, building -target Reloc instead.\n'
fi

if [[ "$SIGNED" -eq 0 ]]; then
  ARGS+=(CODE_SIGNING_ALLOWED=NO)
fi

# Swift macro plugins are launched through sandbox-exec. When the build itself
# already runs inside a sandbox (CI containers, restricted terminals, agent
# runners), that nested apply fails and every @State/@Observable expansion breaks
# with "swift-plugin-server produced malformed response". Detect it and opt out.
if [[ "$MACRO_SANDBOX" -eq 1 ]] && [[ "${RELOC_NO_MACRO_SANDBOX:-0}" == "1" ]]; then
  MACRO_SANDBOX=0
fi
if [[ "$MACRO_SANDBOX" -eq 1 ]] \
  && ! sandbox-exec -p '(version 1)(allow default)' /usr/bin/true >/dev/null 2>&1; then
  MACRO_SANDBOX=0
  printf 'Note: nested sandbox unavailable; disabling macro plugin sandbox automatically.\n'
fi
if [[ "$MACRO_SANDBOX" -eq 0 ]]; then
  ARGS+=("OTHER_SWIFT_FLAGS=\$(inherited) -Xfrontend -disable-sandbox")
fi

if [[ "$QUIET" -eq 1 ]]; then
  ARGS+=(-quiet)
fi

printf '==> xcodebuild %s\n' "${ARGS[*]}"
"$XCODEBUILD" "${ARGS[@]}"

APP_PATH="$DERIVED/Build/Products/${CONFIG}-${SDK}/Reloc.app"
printf '\n==> Build finished\n'
printf 'App: %s\n' "$APP_PATH"
if [[ ! -d "$APP_PATH" ]]; then
  printf 'Warning: expected app bundle not found at the path above.\n' >&2
  printf 'Check the xcodebuild output for the actual TARGET_BUILD_DIR.\n' >&2
fi
