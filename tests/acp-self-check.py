#!/usr/bin/env python3
"""Synthetic stdio Agent plus isolated app integration runner. No real accounts."""
import json
import os
import pathlib
import subprocess
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.request import Request, urlopen
from urllib.error import HTTPError


def agent():
    mode = sys.argv[2] if len(sys.argv) > 2 else "normal"
    if mode == "stdin-hang":
        time.sleep(30)
        return
    current = None
    server = None
    turns = 0
    permission_prompt = None
    fixture_root = pathlib.Path("permission-mode-fixtures") if mode == "permission-mode" else pathlib.Path(".")
    saved = fixture_root / "agent-sessions"
    saved.mkdir(parents=True, exist_ok=True)
    config_file = fixture_root / "agent-config"
    config_file.mkdir(parents=True, exist_ok=True)
    efforts = {}
    modes = {}
    previous_modes = {}
    cursors = {}

    def models():
        if mode == "rebind":
            result = [{"value": "fast", "name": "Fast"}, {"value": "smart", "name": "Smart"}]
            if pathlib.Path("agent-legacy").exists():
                result.append({"value": "legacy", "name": "Legacy"})
            return result
        result = [{"value": "fast", "name": "Fast"}, {"value": "smart", "name": "Smart"},
                  {"value": "rejected", "name": "Unavailable"}]
        if mode == "refresh":
            catalog = pathlib.Path("agent-models")
            if catalog.exists():
                result += [{"value": entry, "name": entry} for entry in catalog.read_text().splitlines() if entry]
        return result

    def options():
        if mode == "no-options":
            return []
        result = [
            {"id": "model", "name": "Model", "category": "model", "type": "select",
             "currentValue": (config_file / current).read_text() if (config_file / current).exists() else "fast",
             "options": [{"group": "fixture", "name": "Fixture provider", "options": models()}]},
            {"id": "effort", "name": "Reasoning", "category": "thought_level", "type": "select",
             "currentValue": efforts.get(current, ""), "options": [{"value": "", "name": "Default"}, {"value": "high", "name": "High"}]},
            {"id": "future", "type": "unsupported"}]
        if mode == "permission-mode":
            result.append({"id": "mode", "name": "Mode", "category": "mode", "type": "select",
                           "currentValue": modes.get(current, "default"),
                           "options": [{"value": "default", "name": "Default"}, {"value": "agent", "name": "Auto review"},
                                       {"value": "plan", "name": "Plan"}, {"value": "bypass_permissions", "name": "Full access"}]})
        return result

    def send(value):
        data = (json.dumps(dict(jsonrpc="2.0", **value), ensure_ascii=False) + "\n").encode()
        # Split frames, including multi-byte text, without relying on stdout buffering.
        for offset in range(0, len(data), 17):
            os.write(1, data[offset:offset + 17])

    def answer(request, result):
        send({"id": request["id"], "result": result})

    def update(kind, target=None, **fields):
        send({"method": "session/update", "params": {
            "sessionId": target or current, "update": dict(sessionUpdate=kind, **fields)}})

    def text(value):
        update("agent_message_chunk", content={"type": "text", "text": value})

    def mcp(method, params=None, extra=None):
        headers = {h["name"]: h["value"] for h in server["headers"]}
        headers.update({"Content-Type": "application/json", "Accept": "application/json, text/event-stream"})
        headers.update(extra or {})
        request = Request(server["url"], data=json.dumps({
            "jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}}).encode(), headers=headers)
        with urlopen(request, timeout=5) as response:
            return json.load(response)

    for line in sys.stdin:
        request = json.loads(line)
        method, params = request.get("method"), request.get("params", {})
        if method == "fixture/delayed":
            time.sleep(1.2)
            answer(request, {})
        elif method == "initialize":
            assert request["params"]["protocolVersion"] == 1
            assert request["params"]["clientCapabilities"] == {
                "subagents": {}, "session": {"cursors": {}, "rewind": {}}
            }
            if mode == "handshake-hang":
                continue
            if mode == "slow":
                time.sleep(2)
            if mode == "version":
                time.sleep(0.15)
            answer(request, {"protocolVersion": 2 if mode == "version" else 1,
                             "agentCapabilities": {
                                 "loadSession": mode != "no-resume",
                                 "sessionCapabilities": {"resume": {}} if mode == "resume" else {},
                                 "promptCapabilities": {"image": mode != "no-image"},
                                 "mcpCapabilities": {"http": mode != "no-http"}}})
        elif method in ("session/new", "session/load", "session/resume"):
            server = next((s for s in params["mcpServers"] if s.get("type") == "http"), None)
            assert pathlib.Path(params["cwd"]).is_absolute()
            assert pathlib.Path(params["cwd"]).resolve() == pathlib.Path.cwd().resolve()
            if method == "session/new":
                current, turns = str(uuid.uuid4()), 0
            else:
                current = params["sessionId"]
                if not (saved / current).exists():
                    send({"id": request["id"], "error": {"code": -32001, "message": "missing session"}})
                    continue
                if mode == "normal" and pathlib.Path(".fail-session-load").exists():
                    send({"id": request["id"], "error": {"code": -32603, "message": "temporary fixture failure"}})
                    continue
                turns = int((saved / current).read_text())
                if mode == "rebind" and (config_file / current).exists() and \
                        (config_file / current).read_text() == "legacy" and not pathlib.Path("agent-legacy").exists():
                    send({"id": request["id"], "error": {"code": -32603, "message": "Internal error"}})
                    continue
                if method == "session/load":
                    text("HISTORY_REPLAY_MUST_NOT_APPEND")
                    if mode == "children":
                        update("subagent_update", sessionId="worker", title="调查员", capabilities={"cancel": {}},
                               state={"state": "running"})
                        update("agent_message_chunk", "worker", content={"type": "text", "text": "REPLAY_DUPLICATE"})
            (saved / current).write_text(str(turns))
            if mode == "normal":
                with pathlib.Path("agent-processes").open("a") as processes:
                    processes.write(f"{current} {os.getpid()}\n")
            if mode in ("normal", "commands"):
                update("available_commands_update", "other-session",
                       availableCommands=[{"name": "foreign", "description": "Wrong session"}])
                update("available_commands_update", availableCommands=[
                    {"name": "probe", "description": "Probe advertised command", "input": {"hint": "query"}},
                    {"name": "$sample", "description": "Use sample skill", "input": None}])
            if mode == "commands" and method == "session/new":
                update("subagent_update", sessionId="early-worker", title="Early worker")
                update("agent_message_chunk", "early-worker", content={"type": "text", "text": "Early child answer"})
                update("subagent_update", "other-session", sessionId="foreign-worker", title="Foreign worker")
            answer(request, dict(configOptions=options(), **({"sessionId": current} if method == "session/new" else {})))
            if method == "session/load" and mode == "children":
                update("subagent_update", sessionId="worker", state={"state": "idle"})
            if mode == "disconnect":
                time.sleep(1)
                return
        elif method == "session/set_config_option":
            assert params["sessionId"] == current
            if params["value"] == "rejected" or (
                    params["configId"] == "model" and pathlib.Path(".reject-model-restore").exists()):
                send({"id": request["id"], "error": {"code": -32602, "message": "synthetic secret"}})
                continue
            if params["configId"] == "effort":
                assert params["value"] in ("", "high")
                efforts[current] = params["value"]
            elif mode == "permission-mode" and params["configId"] == "mode":
                selected = params["value"]
                assert selected in ("default", "agent", "plan", "bypass_permissions")
                if selected == "plan":
                    previous_modes[current] = modes.get(current, "default")
                elif modes.get(current) == "plan" and selected == "default":
                    selected = previous_modes.pop(current)
                modes[current] = selected
            else:
                assert params["configId"] == "model" and params["value"] in [m["value"] for m in models()]
                (config_file / current).write_text(params["value"])
            update("config_option_update", configOptions=options())
            answer(request, {"configOptions": options()})
        elif method == "session/rewind":
            assert params["sessionId"] == current
            turns = cursors.pop((current, params["cursorId"]))
            (saved / current).write_text(str(turns))
            answer(request, {})
        elif method == "session/prompt":
            assert params["sessionId"] == current
            turns += 1
            (saved / current).write_text(str(turns))
            prompt = "\n".join(c.get("text", "") for c in params["prompt"])
            if any(c.get("text") == "Migration followup" for c in params["prompt"]):
                assert "Chat received Agent history" in prompt, prompt
            if any(content.get("text") == "fork followup" for content in params["prompt"]):
                message_id, cursor_id = f"prompt-{turns}", f"before-{turns}"
                cursors[current, cursor_id] = turns - 1
                update("user_message_chunk", messageId=message_id, content={"type": "text", "text": "fork followup"})
                update("cursor_update", cursorId=cursor_id, capabilities={"rewind": {}},
                       anchor={"type": "user_message", "position": "before", "messageId": message_id})
            if any(content.get("text", "").startswith(value) for content in params["prompt"] for value in (
                    "later edited fixture", "explicit fork options fixture")):
                assert (config_file / current).read_text() == "smart", "prompt used default model after edit"
                assert efforts.get(current) == "high", "prompt lost reasoning after edit"
            if mode == "commands":
                blocks = params["prompt"]
                if turns == 1:
                    assert blocks[0] == {"type": "text", "text": "/probe exact argument"}, blocks
                    assert any("<quoted_response " in b.get("text", "") for b in blocks[1:]), blocks
                    assert any("Command attachment" in b.get("text", "") for b in blocks[1:]), blocks
                    update("available_commands_update", availableCommands=[
                        {"name": "replacement", "description": "Updated commands"}])
                    update("available_commands_update", "other-session", availableCommands=[])
                else:
                    assert blocks[0] == {"type": "text", "text": "/not-listed argument"}, blocks
                    update("available_commands_update", availableCommands=[])
                text("Command received")
                answer(request, {"stopReason": "end_turn"})
                continue
            if "standard subagents fixture" in prompt:
                update("agent_message_chunk", "worker", content={"type": "text", "text": "UNANNOUNCED"})
                update("subagent_update", sessionId="worker", title="调查员", capabilities={"cancel": {}},
                       state={"state": "running"})
                update("subagent_update", "worker", sessionId="nested", title="复核员", state={"state": "running"})
                update("subagent_update", "nested", sessionId="worker", title="INVALID_REPARENT")
                update("session_message", messageId="outgoing", senderSessionId=current, recipientSessionId="worker",
                       content=[{"type": "text", "text": "开始调查"}])
                update("session_message", "worker", messageId="instruction", senderSessionId=current)
                update("session_message_chunk", "worker", messageId="instruction", content={"type": "text", "text": "请核对"})
                update("session_message", "worker", messageId="instruction", content=[{"type": "text", "text": "请核对资料"}])
                update("agent_thought_chunk", "worker", content={"type": "text", "text": "独立思考"})
                update("tool_call", "worker", toolCallId="tool-1", title="读取资料", status="pending")
                update("tool_call_update", "worker", toolCallId="tool-1", status="completed")
                update("plan", "worker", entries=[{"content": "核对资料", "priority": "medium", "status": "completed"}])
                update("agent_message_chunk", "worker", content={"type": "text", "text": "子会话回答"})
                update("agent_message_chunk", "nested", content={"type": "text", "text": "嵌套回答"})
                update("subagent_update", "worker", sessionId="nested", capabilities=None)
                update("tool_call", toolCallId="tool-1", title="派发", status="completed",
                       content=[{"type": "session", "sessionId": "worker"}])
                send({"id": "child-permission", "method": "session/request_permission", "params": {
                    "sessionId": "worker", "toolCall": {"toolCallId": "tool-1"},
                    "options": [{"optionId": "allow", "name": "允许一次", "kind": "allow_once"}]}})
                text("主会话回答")
                answer(request, {"stopReason": "end_turn"})
                continue
            if "EOF fixture" in prompt:
                text("partial")
                return
            if "error fixture" in prompt:
                send({"id": request["id"], "error": {"code": -32000, "message": "synthetic secret must not display"}})
                continue
            if "limit fixture" in prompt:
                text("partial at generation limit")
                answer(request, {"stopReason": "max_tokens"})
                continue
            if "badframe fixture" in prompt:
                os.write(1, b"not-json\n")
                send({"id": request["id"] + 1000, "result": {}})
                update("agent_message_chunk")
                text("Recovered after malformed frames")
                answer(request, {"stopReason": "end_turn"})
                answer(request, {"stopReason": "end_turn"})
                continue
            if "cancel fixture" in prompt:
                permission_prompt = request
                # Intentionally no prompt result, even on cancel: exercise kill grace.
                update("agent_thought_chunk", content={"type": "text", "text": "waiting"})
                continue
            if "permission fixture" in prompt:
                permission_prompt = request
                update("tool_call", toolCallId="tool-1", title="Synthetic read", status="pending")
                send({"id": "permission-1", "method": "session/request_permission", "params": {
                    "sessionId": current, "toolCall": {"toolCallId": "tool-1",
                        "rawInput": {"path": "fixture.txt"}},
                    "options": [{"optionId": "allow", "name": "允许一次", "kind": "allow_once"},
                                {"optionId": "deny", "name": "拒绝", "kind": "reject_once"}]}})
                continue
            if "local files fixture" in prompt:
                report = pathlib.Path("reports") / "说明 file.md"
                report.parent.mkdir(exist_ok=True)
                report.write_text("Synthetic local file\n", encoding="utf-8")
                located = pathlib.Path("located") / "定位.md"
                located.parent.mkdir(exist_ok=True)
                located.write_text("Synthetic located file\n", encoding="utf-8")
                update("tool_call", toolCallId="files", title="生成文档", status="in_progress",
                       locations=[{"path": str(located.resolve()), "line": 1}])
                update("tool_call_update", toolCallId="files", status="completed")
                text(f"[相对文件](<reports/说明 file.md>) [绝对文件](<{report.resolve()}>) "
                     f"[定位文件](定位.md) [丢失文件](missing.md) "
                     "[远程文件](file://remote.invalid/report.md) [不支持](javascript:alert%281%29)\n\n")
                update("agent_message_chunk", content={"type": "resource_link", "name": "文件 URI",
                                                       "uri": report.resolve().as_uri()})
            elif "timeline fixture" in prompt:
                update("agent_thought_chunk", content={"type": "text", "text": "先检查。"})
                text("我先检查 👩🏽‍💻。\n\n")
                update("tool_call", toolCallId="read", title="读取夹具", status="in_progress",
                       rawInput={"path": "fixture.txt"})
                text("读取完成。\n\n")
                update("agent_thought_chunk", content={"type": "text", "text": "继续验证。"})
                update("tool_call", toolCallId="verify", title="验证夹具", status="pending")
                update("tool_call_update", toolCallId="read", status="completed",
                       content=[{"type": "content", "content": {"type": "text", "text": "安全的合成结果"}}])
                text("最终回答。")
                update("tool_call_update", toolCallId="verify", status="completed")
            elif "snapshot fixture" in prompt:
                assert server is None and "Synthetic browser content" in prompt
                text("Snapshot verified")
            elif "retained-reference fixture" in prompt or "empty-reference fixture" in prompt:
                available = json.loads(prompt.rsplit("available_pages: ", 1)[1].splitlines()[0])
                result = mcp("tools/call", {"name": "get_page_html", "arguments": {"reference_id": 1}})["result"]
                decoded = json.loads(result["content"][0]["text"])
                if "empty-reference fixture" in prompt:
                    assert available == [] and result["isError"] and decoded["available_reference_ids"] == []
                    assert "重新引用" in decoded["error"] and "html" not in decoded
                    assert "<saved_page_context>" in prompt and "Synthetic browser content" in prompt.split("<saved_page_context>", 1)[1]
                    text("Unavailable reference verified")
                else:
                    assert [entry["reference_id"] for entry in available] == [1] and not result["isError"]
                    assert "<saved_page_context>" not in prompt
                    assert "Synthetic browser content" in decoded["html"]
                    text("Retained reference verified")
            elif "browser fixture" in prompt:
                assert server
                assert mcp("initialize", {"protocolVersion": "2025-03-26"})["result"]["capabilities"]["tools"] == {}
                assert [tool["name"] for tool in mcp("tools/list")["result"]["tools"]] == [
                    "get_page_html", "open_page", "read_page", "scroll_page", "close_page"]
                good = mcp("tools/call", {"name": "get_page_html", "arguments": {"reference_id": 1}})
                assert not good["result"]["isError"] and "Synthetic browser content" in good["result"]["content"][0]["text"]
                address = json.loads(prompt.split("available_pages: ", 1)[1].splitlines()[0])[0]["url"]
                original = mcp("tools/call", {"name": "open_page", "arguments": {"url": address}})
                assert "已引用的页面" in original["result"]["content"][0]["text"]
                opened = mcp("tools/call", {"name": "open_page", "arguments": {"url": address.rstrip("/") + "/linked"}})
                page = json.loads(opened["result"]["content"][0]["text"])
                assert page["status"] == "ready" and "Synthetic browser content" in page["text"], page
                scrolled = mcp("tools/call", {"name": "scroll_page", "arguments": {
                    "page_id": page["page_id"], "direction": "down"}})
                assert json.loads(scrolled["result"]["content"][0]["text"])["scroll"]["at_bottom"]
                closed = mcp("tools/call", {"name": "close_page", "arguments": {"page_id": page["page_id"]}})
                assert json.loads(closed["result"]["content"][0]["text"])["status"] == "closed"
                unknown = mcp("tools/call", {"name": "get_page_html", "arguments": {"reference_id": 999}})
                assert unknown["result"]["isError"] and json.loads(unknown["result"]["content"][0]["text"])["available_reference_ids"] == [1]
                for headers in [{"Authorization": "Bearer wrong"}, {"Origin": "https://fixture.invalid"}]:
                    try:
                        mcp("tools/list", extra=headers)
                        raise AssertionError("unauthorized MCP allowed")
                    except HTTPError as error:
                        assert error.code == 403
                text("Browser verified")
            else:
                send({"method": "session/update", "params": {"sessionId": "wrong-session",
                    "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "WRONG"}}}})
                update("agent_thought_chunk", content={"type": "text", "text": "检查合成输入。"})
                update("tool_call", toolCallId="tool-1", title="合成工具", status="in_progress")
                update("tool_call_update", toolCallId="tool-1", status="completed")
                update("plan", entries=[{"content": "完成验证", "priority": "medium", "status": "completed"}])
                text(f"Agent turn {turns} verified")
                if "<conversation_reference>" in prompt:
                    text(" · copied context")
            answer(request, {"stopReason": "end_turn"})
        elif method == "session/cancel":
            if params["sessionId"] != current:
                assert params["sessionId"] == "worker"
                update("subagent_update", sessionId="worker", state={"state": "idle", "stopReason": "cancelled"})
        elif request.get("id") == "child-permission":
            assert request["result"]["outcome"] == {"outcome": "selected", "optionId": "allow"}
            update("agent_message_chunk", "worker", content={"type": "text", "text": " · 授权成功"})
        elif request.get("id") == "permission-1" and permission_prompt:
            outcome = request["result"]["outcome"]
            text("Permission " + outcome["outcome"] + " " + outcome.get("optionId", ""))
            answer(permission_prompt, {"stopReason": "end_turn"})
            permission_prompt = None
        elif "id" in request:
            send({"id": request["id"], "error": {"code": -32601, "message": "unknown"}})


class Page(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != "/v1/chat/completions":
            self.send_error(404)
            return
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        assert request["model"] == "migration-fixture", request["model"]
        assert any(m["role"] == "assistant" and "Agent turn 3 verified" in m["content"]
                   for m in request["messages"]), request["messages"]
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        for event in ({"choices": [{"delta": {"content": "Chat received Agent history"}}]},
                      {"choices": [{"delta": {}, "finish_reason": "stop"}]}):
            self.wfile.write(("data: " + json.dumps(event) + "\n\n").encode())
        self.wfile.write(b"data: [DONE]\n\n")

    def do_GET(self):
        body = b"<html><title>Synthetic page</title><body>Synthetic browser content</body></html>"
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--agent":
        agent()
    else:
        server = ThreadingHTTPServer(("127.0.0.1", 0), Page)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            result = subprocess.run([sys.argv[1], "--acp-self-test", sys.executable,
                                     str(pathlib.Path(__file__).resolve()),
                                     f"http://127.0.0.1:{server.server_port}"] + sys.argv[2:], timeout=180)
            sys.exit(result.returncode)
        finally:
            server.shutdown()
