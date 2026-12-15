#!/usr/bin/env python3
"""Dependency-free local MCP inspection server for ComicViewer debug builds."""
import argparse
import base64
import json
import os
from pathlib import Path
import stat
import sys
import time
import uuid

ROOT = Path(f"/tmp/comicviewer-debug-{os.getuid()}")
TOOLS = [
    {"name": name, "description": description,
     "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
     "annotations": {"readOnlyHint": True, "destructiveHint": False, "openWorldHint": False}}
    for name, description in [
        ("get_state", "Inspect the running ComicViewer screen, reader, settings and download progress."),
        ("get_recent_errors", "Read the last 100 observed reader/download errors since debug startup."),
        ("capture_window", "Capture only ComicViewer's active window as a PNG image. No desktop capture."),
    ]
]


def inspect(tool, timeout=10):
    if tool not in {item["name"] for item in TOOLS}:
        raise ValueError("Unknown inspection tool")
    try:
        metadata = ROOT.lstat()
        if not stat.S_ISDIR(metadata.st_mode) or metadata.st_uid != os.getuid() or metadata.st_mode & 0o077:
            raise ValueError("Debug directory must be owned by you and private (0700)")
        connection = json.loads((ROOT / "connection.json").read_text())
        os.kill(connection["pid"], 0)
    except (FileNotFoundError, ProcessLookupError):
        raise RuntimeError("ComicViewer debug bridge is offline. Launch a Debug build with --debug-bridge.") from None
    identifier = uuid.uuid4().hex
    request = ROOT / f"request-{identifier}.json"
    response = ROOT / f"response-{identifier}.json"
    temporary = ROOT / f"pending-{identifier}.json"
    try:
        with temporary.open("x") as stream:
            json.dump({"tool": tool, "session": connection["session"]}, stream)
        temporary.replace(request)
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if response.exists():
                result = json.loads(response.read_text())
                if "error" in result:
                    raise RuntimeError(result["error"])
                return result["result"]
            time.sleep(0.05)
        raise TimeoutError("ComicViewer did not answer within 10 seconds")
    finally:
        for file in (temporary, request, response):
            file.unlink(missing_ok=True)


def handle(message):
    method = message.get("method")
    if "id" not in message:
        return None
    response = {"jsonrpc": "2.0", "id": message["id"]}
    if method == "initialize":
        # Standard newline-delimited stdio MCP; support common client protocol versions.
        version = message.get("params", {}).get("protocolVersion", "2024-11-05")
        supported = {"2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"}
        response["result"] = {"protocolVersion": version if version in supported else "2025-11-25",
                              "capabilities": {"tools": {}},
                              "serverInfo": {"name": "comic-viewer", "version": "1.0.0"}}
    elif method == "ping":
        response["result"] = {}
    elif method == "tools/list":
        response["result"] = {"tools": TOOLS}
    elif method == "tools/call":
        try:
            params = message.get("params", {})
            if params.get("arguments", {}):
                raise ValueError("Inspection tools take no arguments")
            result = inspect(params.get("name"))
            content = ([{"type": "image", "mimeType": result["mimeType"], "data": result["data"]}]
                       if params["name"] == "capture_window"
                       else [{"type": "text", "text": json.dumps(result, indent=2)}])
            response["result"] = {"content": content, "isError": False}
        except Exception as error:
            response["result"] = {"content": [{"type": "text", "text": str(error)}], "isError": True}
    else:
        response["error"] = {"code": -32601, "message": "Method not found"}
    return response


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--call", choices=[tool["name"] for tool in TOOLS], help="Inspect directly without an MCP client")
    parser.add_argument("--output", type=Path, help="Save a capture PNG (with --call capture_window)")
    args = parser.parse_args()
    if args.call:
        try:
            result = inspect(args.call)
            if args.call == "capture_window" and args.output:
                args.output.write_bytes(base64.b64decode(result["data"], validate=True))
                print(json.dumps({"path": str(args.output), "width": result["width"], "height": result["height"]}))
            else:
                print(json.dumps(result, indent=2))
        except Exception as error:
            print(str(error), file=sys.stderr)
            return 1
        return 0
    for line in sys.stdin:
        try:
            response = handle(json.loads(line))
        except (ValueError, TypeError) as error:
            response = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": str(error)}}
        if response is not None:
            print(json.dumps(response), flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
