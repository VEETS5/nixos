#!/usr/bin/env bash
# Explicitly bump the pinned `nixpkgs-davinci` flake input when you actually
# want to download/rebuild a newer DaVinci Resolve (~4.5GB unfree bundle).
#
# Usage:
#   update-davinci            # sync to the currently locked `nixpkgs` rev
#   update-davinci --latest   # fetch latest `nixos-unstable` commit from GitHub
#   update-davinci <rev>      # pin to a specific 40-char nixpkgs commit rev
set -euo pipefail

NIXOS_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
FLAKE_NIX="$NIXOS_DIR/flake.nix"
FLAKE_LOCK="$NIXOS_DIR/flake.lock"
HOST=$(hostname)

arg="${1:-}"
case "$arg" in
  -h|--help)
    sed -n '2,8p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0
    ;;
  "")
    target_rev=$(python3 -c 'import json, sys; l = json.load(open(sys.argv[1])); print(l["nodes"]["nixpkgs"]["locked"]["rev"])' "$FLAKE_LOCK")
    source_desc="locked nixpkgs in flake.lock"
    ;;
  --latest)
    target_rev=$(git ls-remote https://github.com/NixOS/nixpkgs.git refs/heads/nixos-unstable | awk '{print $1}')
    if [ -z "$target_rev" ]; then
      echo "error: failed to resolve latest nixos-unstable rev from GitHub" >&2
      exit 1
    fi
    source_desc="latest nixos-unstable"
    ;;
  *)
    if [[ "$arg" =~ ^[0-9a-f]{40}$ ]]; then
      target_rev="$arg"
      source_desc="explicit rev"
    else
      echo "usage: update-davinci [--latest | <40-char-nixpkgs-rev>]" >&2
      exit 1
    fi
    ;;
esac

current_rev=$(python3 - "$FLAKE_NIX" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
m = re.search(r'nixpkgs-davinci\.url\s*=\s*"github:NixOS/nixpkgs/([0-9a-f]{40})"', text)
if not m:
    sys.exit("error: could not find pinned nixpkgs-davinci.url in flake.nix")
print(m.group(1))
PY
)

get_ver() {
  nix eval --raw "$NIXOS_DIR#nixosConfigurations.$HOST.pkgs.davinci-resolve.version" 2>/dev/null || echo "unknown"
}

old_ver=$(get_ver)

if [ "$current_rev" = "$target_rev" ]; then
  echo "nixpkgs-davinci is already pinned to ${current_rev:0:12} (davinci-resolve $old_ver)."
  if [ -z "$arg" ]; then
    echo "Run 'nix flake update' first, or pass '--latest' to pull latest nixos-unstable."
  fi
  exit 0
fi

echo "==> Updating nixpkgs-davinci (${current_rev:0:12} -> ${target_rev:0:12}, from $source_desc)..."
python3 - "$FLAKE_NIX" "$target_rev" <<'PY'
import re, sys
path, rev = sys.argv[1], sys.argv[2]
text = open(path).read()
new_text, n = re.subn(
    r'(nixpkgs-davinci\.url\s*=\s*"github:NixOS/nixpkgs/)[0-9a-f]{40}(")',
    rf'\g<1>{rev}\g<2>',
    text,
    count=1,
)
assert n == 1, "failed to update nixpkgs-davinci.url"
open(path, "w").write(new_text)
PY

nix flake update nixpkgs-davinci --flake "$NIXOS_DIR"

new_ver=$(get_ver)
echo "==> Done: davinci-resolve $old_ver -> $new_ver"
echo "Rebuild when ready (e.g. nrl / nrd / nixman), then commit flake.nix + flake.lock."
