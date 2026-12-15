#!/usr/bin/env bash
# Usage: bash tests/check-login.sh ./result
# Noctalia's fallback lookup must work even when login replaces XDG_DATA_DIRS.
set -euo pipefail
system="${1:?Pass a built NixOS system path}"
session="$system/sw/share/wayland-sessions/hyprland.desktop"
test -r "$session"
grep -qx 'Name=Hyprland' "$session"
grep -qE '^Exec=.*start-hyprland$' "$session"
test -x "$system/sw/bin/start-hyprland"
test -x "$system/sw/bin/noctalia-greeter-session"
echo 'PASS: Noctalia can discover Hyprland in the system profile and its session command exists.'
