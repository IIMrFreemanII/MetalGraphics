#!/bin/sh
# Starts the MetalGraphics MCP server for an agent (Claude Code reads .mcp.json): builds it
# first when it is missing. Its output is JSON-RPC only; build output goes to stderr.
cd "$(dirname "$0")/.." || exit 1
if [ ! -x .build/debug/MetalGraphicsMCP ]; then
  swift build --product MetalGraphicsMCP >&2 || exit 1
fi
exec .build/debug/MetalGraphicsMCP
