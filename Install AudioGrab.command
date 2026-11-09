#!/bin/bash
# AudioGrab installer: double-click this file in Finder.
#
# It builds AudioGrab on this Mac, downloads the two free tools it needs
# (yt-dlp and ffmpeg), puts the app in Applications and opens it.
# Nothing is installed system-wide; the tools go to
# ~/Library/Application Support/AudioGrab/bin.

cd "$(dirname "$0")" || exit 1
PROJECT_DIR="$(pwd)"
APP_NAME="AudioGrab"
TOOLS_DIR="$HOME/Library/Application Support/AudioGrab/bin"
LOG="$PROJECT_DIR/AudioGrab-install-log.txt"

exec > >(tee "$LOG") 2>&1

step() { printf '\n\033[1;35m▸ %s\033[0m\n' "$*"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
info() { printf '  %s\n' "$*"; }
fail() {
  printf '\n\033[1;31m✗ %s\033[0m\n' "$1"
  [ -n "${2:-}" ] && printf '\n%s\n' "$2"
  printf '\nA log of everything above was saved to:\n  %s\nSend that file to whoever gave you AudioGrab.\n' "$LOG"
  printf '\nPress Return to close this window.'
  read -r _ </dev/tty
  exit 1
}

printf '\033[1m\n  AudioGrab installer\n\033[0m'
printf '  This takes about 5 minutes (up to 30 if Apple'\''s developer tools are needed).\n'

# ---------------------------------------------------------------- checks
step "Checking this Mac"
MACOS_VERSION="$(sw_vers -productVersion)"
if [ "${MACOS_VERSION%%.*}" -lt 13 ]; then
  fail "AudioGrab needs macOS 13 Ventura or newer (this Mac has $MACOS_VERSION)."
fi
if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = "1" ]; then
  FF_ARCH="arm64"; ARCH_LABEL="Apple Silicon"
else
  FF_ARCH="amd64"; ARCH_LABEL="Intel"
fi
ok "macOS $MACOS_VERSION on $ARCH_LABEL"

if ! curl -fsS --max-time 15 -o /dev/null https://github.com; then
  fail "No internet connection." "Connect to the internet and double-click the installer again."
fi
ok "Internet connection"

# ---------------------------------------------------- Apple developer tools
step "Checking Apple's Command Line Tools (needed to build the app)"
if ! xcode-select -p >/dev/null 2>&1; then
  info "A window will pop up: click “Install”, then “Agree”."
  info "Apple downloads the tools (5–20 minutes). This installer waits until they're done."
  xcode-select --install >/dev/null 2>&1
  waited=0
  until xcode-select -p >/dev/null 2>&1; do
    sleep 10
    waited=$((waited + 10))
    printf '.'
    if [ "$waited" -ge 3600 ]; then
      fail "The Command Line Tools still aren't installed after an hour." \
           "Install them from Terminal with:  xcode-select --install   and then run this installer again."
    fi
  done
  echo
fi

SWIFT_OUTPUT="$(swift --version 2>&1)"
if echo "$SWIFT_OUTPUT" | grep -qi "license"; then
  fail "Xcode's license hasn't been accepted yet." \
       "Open Terminal, run:  sudo xcodebuild -license  and accept it, then run this installer again."
fi
SWIFT_VERSION="$(echo "$SWIFT_OUTPUT" | sed -n 's/.*Swift version \([0-9][0-9]*\.[0-9][0-9]*\).*/\1/p' | head -n 1)"
if [ -z "$SWIFT_VERSION" ]; then
  fail "Swift isn't working on this Mac." "$SWIFT_OUTPUT"
fi
SWIFT_MAJOR="${SWIFT_VERSION%%.*}"
SWIFT_MINOR="${SWIFT_VERSION#*.}"
if [ "$SWIFT_MAJOR" -lt 5 ] || { [ "$SWIFT_MAJOR" -eq 5 ] && [ "$SWIFT_MINOR" -lt 9 ]; }; then
  fail "The developer tools on this Mac are too old (Swift $SWIFT_VERSION, need 5.9 or newer)." \
       "Update them in System Settings › General › Software Update (look for “Command Line Tools”), then run this installer again."
fi
ok "Swift $SWIFT_VERSION"

# ------------------------------------------------------------------ build
step "Building AudioGrab (this takes a few minutes the first time)"
if ! bash "$PROJECT_DIR/scripts/build_app.sh"; then
  fail "Building AudioGrab failed."
fi
ok "Built $APP_NAME.app"

# ------------------------------------------------------------------ tools
mkdir -p "$TOOLS_DIR"

# Makes sure a downloaded binary can run (Apple Silicon refuses unsigned code).
prepare_binary() {
  chmod 755 "$1"
  xattr -d com.apple.quarantine "$1" 2>/dev/null
  codesign -v "$1" >/dev/null 2>&1 || codesign --force --sign - "$1" >/dev/null 2>&1
}

step "Getting yt-dlp (the download engine)"
if "$TOOLS_DIR/yt-dlp" --version >/dev/null 2>&1; then
  ok "Already installed (AudioGrab keeps it up to date)"
else
  if ! curl -fL --progress-bar -o "$TOOLS_DIR/yt-dlp" \
       "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos"; then
    fail "Couldn't download yt-dlp from GitHub."
  fi
  prepare_binary "$TOOLS_DIR/yt-dlp"
  info "Starting yt-dlp for the first time (can take a moment)…"
  YTDLP_VERSION="$("$TOOLS_DIR/yt-dlp" --version 2>&1)" || fail "yt-dlp was downloaded but won't run." "$YTDLP_VERSION"
  ok "yt-dlp $YTDLP_VERSION"
fi

# Static ffmpeg builds from ffmpeg.martin-riedl.de (listed on ffmpeg.org's download page).
fetch_ffmpeg_tool() {
  local name="$1" tmp channel final expected actual
  tmp="$(mktemp -d)"
  for channel in release snapshot; do
    final="$(curl -fsSL -o "$tmp/$name.zip" -w '%{url_effective}' \
      "https://ffmpeg.martin-riedl.de/redirect/latest/macos/$FF_ARCH/$channel/$name.zip")" || continue
    expected="$(curl -fsSL "$final.sha256" 2>/dev/null | awk '{print $1}')"
    actual="$(shasum -a 256 "$tmp/$name.zip" | awk '{print $1}')"
    if [ -n "$expected" ] && [ "$expected" != "$actual" ]; then
      info "Checksum mismatch for the $channel build of $name, trying another…"
      continue
    fi
    unzip -oq "$tmp/$name.zip" -d "$tmp/unpacked" && [ -f "$tmp/unpacked/$name" ] || continue
    mv -f "$tmp/unpacked/$name" "$TOOLS_DIR/$name"
    prepare_binary "$TOOLS_DIR/$name"
    rm -rf "$tmp"
    return 0
  done
  rm -rf "$tmp"
  return 1
}

step "Getting ffmpeg (converts audio to MP3 and other formats)"
FFMPEG_FOUND=""
for dir in "$TOOLS_DIR" /opt/homebrew/bin /usr/local/bin; do
  if [ -x "$dir/ffmpeg" ] && [ -x "$dir/ffprobe" ] && "$dir/ffmpeg" -version >/dev/null 2>&1; then
    FFMPEG_FOUND="$dir"
    break
  fi
done
if [ -n "$FFMPEG_FOUND" ]; then
  ok "Already installed in $FFMPEG_FOUND"
else
  info "Downloading ffmpeg and ffprobe (about 90 MB)…"
  if fetch_ffmpeg_tool ffmpeg && fetch_ffmpeg_tool ffprobe; then
    FFMPEG_VERSION="$("$TOOLS_DIR/ffmpeg" -version 2>/dev/null | head -n 1 | awk '{print $3}')"
    [ -n "$FFMPEG_VERSION" ] || fail "ffmpeg was downloaded but won't run."
    ok "ffmpeg $FFMPEG_VERSION"
  elif command -v brew >/dev/null 2>&1 || [ -x /opt/homebrew/bin/brew ] || [ -x /usr/local/bin/brew ]; then
    info "Direct download failed, using Homebrew instead…"
    BREW="$(command -v brew || ls /opt/homebrew/bin/brew /usr/local/bin/brew 2>/dev/null | head -n 1)"
    "$BREW" install ffmpeg || fail "Couldn't install ffmpeg with Homebrew."
    ok "ffmpeg installed with Homebrew"
  else
    fail "Couldn't download ffmpeg." \
         "Install Homebrew from https://brew.sh, run  brew install ffmpeg  and then run this installer again."
  fi
fi

# ---------------------------------------------------------------- install
step "Installing AudioGrab"
DEST="/Applications"
if [ ! -w "$DEST" ]; then
  DEST="$HOME/Applications"
  mkdir -p "$DEST"
fi
if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
  osascript -e "quit app \"$APP_NAME\"" >/dev/null 2>&1
  sleep 2
fi
rm -rf "$DEST/$APP_NAME.app"
cp -R "$PROJECT_DIR/dist/$APP_NAME.app" "$DEST/" || fail "Couldn't copy AudioGrab into $DEST."
xattr -dr com.apple.quarantine "$DEST/$APP_NAME.app" 2>/dev/null
ok "Installed to $DEST/$APP_NAME.app"

open "$DEST/$APP_NAME.app"

printf '\n\033[1;32m✓ AudioGrab is installed and open.\033[0m\n'
printf '  Find it any time in %s or with Spotlight (⌘ Space, type AudioGrab).\n' "$DEST"
printf '  You can delete this folder now and close this window.\n\n'
