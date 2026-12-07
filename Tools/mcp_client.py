#!/usr/bin/env python3
"""Persistent stdio MCP client for local app workflows and protocol smoke tests.

Import MCPClient, or pipe newline-delimited {"tool": ..., "arguments": {...}}
requests to this script. The server path defaults to .build/debug/MetalGraphicsMCP.
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys


class MCPClient:
    def __init__(self, executable=None):
        server = executable or Path(__file__).resolve().parents[1] / ".build/debug/MetalGraphicsMCP"
        self.process = subprocess.Popen(
            [str(server)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            text=True, bufsize=1,
        )
        self.sequence = 0
        self.rpc("initialize", {
            "protocolVersion": "2025-11-25", "capabilities": {},
            "clientInfo": {"name": "MetalGraphics workflow client", "version": "1"},
        })
        self._send({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def _send(self, message):
        self.process.stdin.write(json.dumps(message) + "\n")
        self.process.stdin.flush()

    def rpc(self, method, params):
        self.sequence += 1
        self._send({"jsonrpc": "2.0", "id": self.sequence, "method": method, "params": params})
        line = self.process.stdout.readline()
        if not line:
            raise RuntimeError("MCP server disconnected")
        response = json.loads(line)
        if response.get("id") != self.sequence:
            raise RuntimeError("Unexpected MCP response ID")
        if "error" in response:
            raise RuntimeError(response["error"])
        return response["result"]

    def call(self, tool, **arguments):
        """Return full MCP result, including image content and structured errors."""
        return self.rpc("tools/call", {"name": tool, "arguments": arguments})

    def close(self):
        if self.process.poll() is None:
            self.process.stdin.close()
            try:
                self.process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                self.process.terminate()
                self.process.wait(timeout=5)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--server", type=Path)
    args = parser.parse_args()
    with MCPClient(args.server) as client:
        for line in sys.stdin:
            request = json.loads(line)
            result = client.call(request["tool"], **request.get("arguments", {}))
            print(json.dumps(result), flush=True)


if __name__ == "__main__":
    main()
