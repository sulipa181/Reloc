#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FAIL=0

ok()   { printf '  [ok]    %s\n' "$*"; }
warn() { printf '  [warn]  %s\n' "$*"; }
err()  { printf '  [error] %s\n' "$*"; FAIL=1; }

printf 'Reloc maintenance environment check\n'
printf 'Repo: %s\n\n' "$ROOT_DIR"

GIT_BIN=""
if command -v git >/dev/null 2>&1 && git --version >/dev/null 2>&1; then
  GIT_BIN="$(command -v git)"
elif [[ -x /Library/Developer/CommandLineTools/usr/bin/git ]]; then
  GIT_BIN="/Library/Developer/CommandLineTools/usr/bin/git"
  warn "system git is blocked until the Xcode license is accepted; using Command Line Tools git"
fi

if [[ -n "$GIT_BIN" ]]; then
  ok "git $("$GIT_BIN" --version | awk '{print $3}')"
else
  err "git not found"
fi

if command -v xcode-select >/dev/null 2>&1; then
  DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
  if [[ "$DEV_DIR" == *"Xcode.app"* ]]; then
    ok "developer dir: $DEV_DIR"
  else
    err "active developer dir is not Xcode: ${DEV_DIR:-unknown}"
    printf '          fix: sudo xcode-select -s /Applications/Xcode.app\n'
  fi
else
  err "xcode-select not found"
fi

XB_FULL="/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild"

if command -v xcodebuild >/dev/null 2>&1 || [[ -x "$XB_FULL" ]]; then
  XB="$XB_FULL"
  command -v xcodebuild >/dev/null 2>&1 && XB="$(command -v xcodebuild)"

  XCODE_OUTPUT="$("$XB" -version 2>&1 || true)"
  SDK_OUTPUT="$("$XB" -showsdks 2>&1 || true)"

  if printf '%s' "$SDK_OUTPUT" | grep -qi "license"; then
    err "Xcode license has not been accepted"
    printf '          fix: sudo %s -license accept\n' "$XB"
    printf '               sudo %s -runFirstLaunch\n' "$XB"
  elif printf '%s' "$XCODE_OUTPUT" | grep -q "Xcode"; then
    ok "$(printf '%s' "$XCODE_OUTPUT" | tr '\n' ' ')"
  else
    err "xcodebuild cannot run (full Xcode is required)"
    printf '          fix: install Xcode, then sudo xcode-select -s /Applications/Xcode.app/Contents/Developer\n'
  fi

  if "$XB" -checkFirstLaunchStatus >/dev/null 2>&1; then
    ok "Xcode first-launch tasks completed"
  else
    err "Xcode first-launch tasks are incomplete (license may also be pending)"
    printf '          fix: sudo %s -license accept && sudo %s -runFirstLaunch\n' "$XB" "$XB"
  fi
else
  err "xcodebuild not found"
fi

if command -v xcodegen >/dev/null 2>&1; then
  ok "xcodegen $(xcodegen --version 2>/dev/null | head -n 1)"
else
  warn "xcodegen not found (optional if Reloc.xcodeproj is current)"
  printf '          install: brew install xcodegen\n'
fi

if [[ -f "$ROOT_DIR/Reloc.xcodeproj/project.pbxproj" ]]; then
  ok "Xcode project present"
  SCHEME_COUNT=0
  for candidate in "$ROOT_DIR"/Reloc.xcodeproj/xcshareddata/xcschemes/*.xcscheme \
                   "$ROOT_DIR"/Reloc.xcodeproj/xcuserdata/*/xcschemes/*.xcscheme; do
    [[ -f "$candidate" ]] && SCHEME_COUNT=$((SCHEME_COUNT + 1))
  done
  if [[ "$SCHEME_COUNT" -gt 0 ]]; then
    ok "scheme found ($SCHEME_COUNT)"
  else
    warn "no .xcscheme in project; build.sh will use -target Reloc"
    printf '          to get shared schemes: brew install xcodegen && xcodegen generate\n'
  fi
else
  err "Reloc.xcodeproj missing"
  printf '          fix: xcodegen generate\n'
fi

if [[ -f "$ROOT_DIR/Reloc/Resources/MFi/certificate.p7b" && -f "$ROOT_DIR/Reloc/Resources/MFi/identity.pk8" ]]; then
  ok "MFi credentials present"
else
  warn "MFi credentials missing"
  printf '          place certificate.p7b and identity.pk8 in Reloc/Resources/MFi/\n'
fi

printf '\n'
if [[ "$FAIL" -ne 0 ]]; then
  printf 'Environment is not ready. Fix the errors above.\n'
  exit 1
fi

printf 'Environment looks ready. Warnings are non-blocking.\n'
