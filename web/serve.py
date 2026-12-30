#!/usr/bin/env python3
# Serves this folder on http://localhost:8000/ (any other web server works, too). Browsers do not run the engine from file://.
import functools, http.server, os, sys, webbrowser
class Handler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map, ".js": "text/javascript", ".wasm": "application/wasm", ".html": "text/html"}
    def end_headers(self):
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()
port = int(sys.argv[1]) if len(sys.argv) > 1 else 8000
server = http.server.ThreadingHTTPServer(("127.0.0.1", port), functools.partial(Handler, directory=os.path.dirname(os.path.abspath(__file__))))
print(f"http://localhost:{port}/ (Ctrl+C: stop)")
webbrowser.open(f"http://localhost:{port}/")
try: server.serve_forever()
except KeyboardInterrupt: pass
