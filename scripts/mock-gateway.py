from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import sys
from pathlib import Path
class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_GET(self):
        if self.path.startswith('/legacy/') or self.path.startswith('/off/'):
            self.send_response(404); self.end_headers(); return
        if self.path.startswith('/auth/'):
            self.send_response(401); self.end_headers(); return
        if self.path.startswith('/html/'):
            self.send_response(200); self.send_header('Content-Type','text/html'); self.end_headers(); self.wfile.write(b'<html>Control UI</html>'); return
        assert self.path == '/v1/models' 
        assert self.headers.get('Authorization') == 'Bearer local-test-only'
        self.send_response(200); self.send_header('Content-Type','application/json'); self.end_headers()
        self.wfile.write(b'{"data":[{"id":"openclaw/default"}]}')
    def do_POST(self):
        if self.path.startswith('/legacy/'):
            self.send_response(400); self.send_header('Content-Type','application/json'); self.end_headers(); self.wfile.write(b'{"error":{"message":"messages must not be empty","type":"invalid_request_error"}}'); return
        if self.path.startswith('/off/'):
            self.send_response(404); self.end_headers(); return
        if self.path.startswith('/html/'):
            self.send_response(200); self.end_headers(); self.wfile.write(b'<html>Control UI</html>'); return
        assert self.path == '/v1/chat/completions' 
        assert self.headers.get('Authorization') == 'Bearer local-test-only'
        body=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        if body['model'] == 'compatible-test': assert 'user' not in body
        else: assert body['user'].startswith('topmeeting:') and body['user'].endswith(':notes')
        assert '晓艾' in body['messages'][0]['content']
        if body['model'] in ('one-shot', 'empty'):
            parts = [{'type':'reasoning', 'text':'private'}, {'type':'text', 'text':'  一句话。\n\n'},
                     {'type':'text', 'text':'| 名称 | 值 |\n| --- | --- |\n| 试验 | 3 |\n'}]
            content = parts if body['model'] == 'one-shot' else ' \n '
            self.send_response(200); self.send_header('Content-Type','application/json; charset=utf-8'); self.end_headers()
            self.wfile.write(json.dumps({'choices':[{'message':{'content':content}}]},ensure_ascii=False).encode())
            return
        self.send_response(200); self.send_header('Content-Type','text/event-stream'); self.end_headers()
        for text in ['## 决策','\n尚未决定']:
            payload=json.dumps({'choices':[{'delta':{'content':text}}]},ensure_ascii=False)
            self.wfile.write(('data: '+payload+'\n\n').encode()); self.wfile.flush()
        if body['model'] == 'limited':
            self.wfile.write(b'data: {"choices":[{"delta":{},"finish_reason":"length"}]}\n\n')
        if body['model'] != 'fail': self.wfile.write(b'data: [DONE]\n\n')
server = HTTPServer(('127.0.0.1',0 if len(sys.argv) > 1 else 19876),Handler)
if len(sys.argv) > 1: Path(sys.argv[1]).write_text(str(server.server_port))
server.serve_forever()
