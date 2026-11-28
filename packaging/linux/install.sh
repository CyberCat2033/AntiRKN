#!/bin/sh
# Install AntiRKN from the release tar.gz for the current user, on any
# distribution (Arch, Fedora, openSUSE, Ubuntu...):
#   ./install.sh               install or upgrade into ~/.local/opt/antirkn
#   ./install.sh --uninstall   remove the program, menu entry and command
# Everything stays owned by the user, so the app keeps updating itself in
# place. Workspace data lives in the XDG config/data directories and is never
# touched by this script. Set ANTIRKN_PREFIX to install elsewhere.
set -eu

APP_ID=org.antirkn.antirkn_manager
EXECUTABLE=antirkn_manager
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
PREFIX="${ANTIRKN_PREFIX:-$HOME/.local/opt/antirkn}"
BIN_DIR="$HOME/.local/bin"
DESKTOP_FILE="$DATA_HOME/applications/$APP_ID.desktop"
ICON_FILE="$DATA_HOME/icons/hicolor/256x256/apps/$APP_ID.png"
SOURCE="$(cd "$(dirname "$0")" && pwd -P)"

say() { printf '%s\n' "$*"; }
fail() { printf 'install.sh: %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" != 0 ] || fail "run as your own user, not root: a root-owned copy cannot update itself"
case "$PREFIX" in
  *'"'* | *'|'* | *'\'*) fail "ANTIRKN_PREFIX must not contain quotes, | or a backslash" ;;
  /*) ;;
  *) fail "ANTIRKN_PREFIX must be an absolute path" ;;
esac

refresh_caches() {
  command -v update-desktop-database > /dev/null 2>&1 &&
    update-desktop-database -q "$DATA_HOME/applications" 2> /dev/null || true
  command -v gtk-update-icon-cache > /dev/null 2>&1 &&
    gtk-update-icon-cache -q -t "$DATA_HOME/icons/hicolor" 2> /dev/null || true
}

is_antirkn() {
  [ -f "$1/$EXECUTABLE" ] && [ "$(cat "$1/install-kind" 2> /dev/null)" = linux-tarball ]
}

if [ "${1:-}" = --uninstall ]; then
  [ "$#" -eq 1 ] || fail "usage: $0 [--uninstall]"
  if [ -e "$PREFIX" ]; then
    is_antirkn "$PREFIX" || fail "$PREFIX does not look like an AntiRKN install; nothing removed"
    rm -rf -- "$PREFIX" "$PREFIX.old" "$PREFIX.new"
  fi
  [ ! -L "$BIN_DIR/$EXECUTABLE" ] || rm -f -- "$BIN_DIR/$EXECUTABLE"
  rm -f -- "$DESKTOP_FILE" "$ICON_FILE"
  refresh_caches
  say "AntiRKN removed. Your workspace data was kept."
  exit 0
fi
[ "$#" -eq 0 ] || fail "usage: $0 [--uninstall]"
is_antirkn "$SOURCE" || fail "run install.sh from the unpacked AntiRKN-vX.Y.Z-linux-x64 directory"

if [ "$SOURCE" != "$PREFIX" ]; then
  if [ -e "$PREFIX" ] && ! is_antirkn "$PREFIX"; then
    fail "$PREFIX exists and is not an AntiRKN install"
  fi
  if pgrep -x "$EXECUTABLE" > /dev/null 2>&1; then
    fail "close AntiRKN first"
  fi
  mkdir -p -- "$(dirname "$PREFIX")"
  rm -rf -- "$PREFIX.new"
  cp -R -- "$SOURCE" "$PREFIX.new"
  # Swap whole directories so a failed copy never leaves a half-installed app.
  if [ -e "$PREFIX" ]; then
    rm -rf -- "$PREFIX.old"
    mv -- "$PREFIX" "$PREFIX.old"
  fi
  mv -- "$PREFIX.new" "$PREFIX"
  rm -rf -- "$PREFIX.old"
fi
chmod 0755 "$PREFIX/$EXECUTABLE" "$PREFIX/lib/antirkn-mihomo"

mkdir -p -- "$BIN_DIR" "$(dirname "$DESKTOP_FILE")" "$(dirname "$ICON_FILE")"
ln -sfn -- "$PREFIX/$EXECUTABLE" "$BIN_DIR/$EXECUTABLE"
cp -- "$PREFIX/$APP_ID.png" "$ICON_FILE"
# Absolute Exec: ~/.local/bin is not on PATH in every desktop session.
sed -e "s|^Exec=.*|Exec=\"$PREFIX/$EXECUTABLE\"|" -e "s|^Icon=.*|Icon=$APP_ID|" \
  "$PREFIX/$APP_ID.desktop" > "$DESKTOP_FILE.part"
mv -- "$DESKTOP_FILE.part" "$DESKTOP_FILE"
refresh_caches

say "AntiRKN installed in $PREFIX"
say "Menu: AntiRKN. Command: $EXECUTABLE"
case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) say "Note: $BIN_DIR is not on PATH; start it from the menu or add it to PATH." ;;
esac
