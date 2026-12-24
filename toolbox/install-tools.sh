#!/usr/bin/env bash
# install-tools.sh LOCKFILE DEST: download, verify and install each locked tool.
set -euo pipefail

lockfile="$1" dest="$2"
case "$(uname -m)" in
  x86_64) arch=amd64 ;;
  aarch64) arch=arm64 ;;
  *) echo "unsupported architecture: $(uname -m)" >&2 && exit 1 ;;
esac

while read -r tool tool_arch sha url; do
  [ "$tool_arch" = "$arch" ] || continue
  tmp="$(mktemp -d)"
  curl -fsSL --retry 3 -o "$tmp/download" "$url"
  echo "$sha  $tmp/download" | sha256sum -c - >/dev/null || {
    echo "checksum mismatch for $tool" >&2
    exit 1
  }
  case "$url" in
    *.zip) unzip -q "$tmp/download" -d "$tmp/out" ;;
    *.tar.gz) mkdir "$tmp/out" && tar -xzf "$tmp/download" -C "$tmp/out" ;;
    *) mkdir "$tmp/out" && mv "$tmp/download" "$tmp/out/$tool" ;;
  esac
  install -m 0755 "$(find "$tmp/out" -type f -name "$tool" | head -n1)" "$dest/$tool"
  rm -rf "$tmp"
  echo "installed $tool"
done < <(grep -v '^#' "$lockfile")
