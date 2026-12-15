import importlib.util
import json
import os
import subprocess
import sys
from pathlib import Path
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("bridge", Path(__file__).parents[1] / "tools/comic-viewer-mcp.py")
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)


class DebugMCPTests(unittest.TestCase):
    def test_stdio_process(self):
        messages = [
            {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-11-25"}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "unknown"}},
        ]
        process = subprocess.run([sys.executable, str(Path(__file__).parents[1] / "tools/comic-viewer-mcp.py")],
            input="\n".join(json.dumps(message) for message in messages) + "\n", text=True,
            capture_output=True, timeout=5, check=True)
        replies = [json.loads(line) for line in process.stdout.splitlines()]
        self.assertEqual([reply["id"] for reply in replies], [1, 2, 3])
        self.assertEqual(len(replies[1]["result"]["tools"]), 3)
        self.assertTrue(replies[2]["result"]["isError"])
        self.assertEqual(process.stderr, "")

    def test_handshake_and_tool_discovery(self):
        result = bridge.handle({"id": 1, "method": "initialize", "params": {"protocolVersion": "2025-11-25"}})
        self.assertEqual(result["result"]["protocolVersion"], "2025-11-25")
        self.assertIsNone(bridge.handle({"method": "notifications/initialized"}))
        self.assertEqual(len(bridge.handle({"id": 2, "method": "tools/list"})["result"]["tools"]), 3)

    def test_tool_errors_and_image_response(self):
        self.assertTrue(bridge.handle({"id": 1, "method": "tools/call", "params": {"name": "get_state", "arguments": {"bad": True}}})["result"]["isError"])
        with patch.object(bridge, "inspect", return_value={"mimeType": "image/png", "data": "cG5n"}):
            result = bridge.handle({"id": 2, "method": "tools/call", "params": {"name": "capture_window"}})
        self.assertEqual(result["result"]["content"][0]["type"], "image")

    def test_request_response_and_cleanup(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(bridge, "ROOT", Path(folder)):
            root = Path(folder)
            (root / "connection.json").write_text(json.dumps({"pid": os.getpid(), "session": "test-session"}))
            def peer():
                for _ in range(100):
                    requests = list(root.glob("request-*.json"))
                    if requests:
                        request = requests[0]
                        data = json.loads(request.read_text())
                        self.assertEqual(data["session"], "test-session")
                        request.unlink()
                        response = root / request.name.replace("request-", "response-")
                        response.write_text(json.dumps({"result": {"route": "reader", "page": 7}}))
                        return
                    time.sleep(0.01)
            thread = threading.Thread(target=peer)
            thread.start()
            self.assertEqual(bridge.inspect("get_state"), {"route": "reader", "page": 7})
            thread.join()
            self.assertEqual([file.name for file in root.iterdir()], ["connection.json"])

    def test_private_directory_and_timeout(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(bridge, "ROOT", Path(folder)):
            root = Path(folder)
            root.chmod(0o755)
            with self.assertRaises(ValueError):
                bridge.inspect("get_state")
            root.chmod(0o700)
            (root / "connection.json").write_text(json.dumps({"pid": os.getpid(), "session": "test"}))
            with self.assertRaises(TimeoutError):
                bridge.inspect("get_state", timeout=0.05)
            self.assertEqual([file.name for file in root.iterdir()], ["connection.json"])


if __name__ == "__main__":
    unittest.main()
