#!/bin/sh
# The MetalGraphics MCP server for an app built on the library. It builds the library's
# MetalGraphicsMCP inside the app's own package, so the server always matches the library version
# the app uses (a no-op build when nothing changed). Its output is JSON-RPC only; build output
# goes to stderr.
root="${CLAUDE_PROJECT_DIR:-$PWD}"
cd "$root" || exit 1
if [ ! -f Package.swift ]; then
  echo "metalgraphics MCP: no Package.swift in $root; open the app's package folder" >&2
  exit 1
fi
if ! swift build --product MetalGraphicsMCP >&2; then
  echo "metalgraphics MCP: 'swift build --product MetalGraphicsMCP' failed in $root. Does the package depend on MetalGraphics?" >&2
  exit 1
fi
exec "$(swift build --show-bin-path)/MetalGraphicsMCP"
