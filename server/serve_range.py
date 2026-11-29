#!/usr/bin/env python3
"""Minimal HTTP file server with Range support — for serving a *growing*
fragmented-MP4 while it is being converted. Serves a directory read-only."""
import html
import http.server
import os
import re
import sys
import time

RANGE = re.compile(r"bytes=(\d*)-(\d*)")


class Handler(http.server.SimpleHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def serve_live(self, rel):
        """Chunked stream of a file that is still growing (conversion in
        progress). Ends when the .done marker appears."""
        root = os.path.realpath(os.getcwd())
        path = os.path.realpath(os.path.join(root, rel))
        # 只允许串流目录内的文件，防止 /live/../ 读到目录外的内容。
        if path != root and not path.startswith(root + os.sep):
            self.send_error(404)
            return
        if not os.path.isfile(path):
            self.send_error(404)
            return
        done = path + ".done"
        self.send_response(200)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        pos = 0
        last_size, last_change = -1, time.time()
        try:
            # 整个播放过程持有同一个文件句柄：完成后服务端会原子替换成
            # faststart MP4，已开始的播放器仍读旧 inode，不会读到错位数据。
            with open(path, "rb") as f:
                while True:
                    size = os.fstat(f.fileno()).st_size
                    if size != last_size:
                        last_size, last_change = size, time.time()
                    elif not os.path.exists(done) and time.time() - last_change > 30:
                        break      # stalled conversion: end the stream cleanly
                    while pos < size:
                        f.seek(pos)
                        data = f.read(min(1 << 20, size - pos))
                        if not data:
                            break
                        self.wfile.write(b"%x\r\n" % len(data) + data + b"\r\n")
                        self.wfile.flush()
                        pos += len(data)
                    if os.path.exists(done):
                        break
                    time.sleep(0.15)
            self.wfile.write(b"0\r\n\r\n")
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, FileNotFoundError):
            pass

    def index_page(self):
        rows = []
        for name in sorted(os.listdir(".")):
            if not name.endswith(".mp4"):
                continue
            done = os.path.exists(name + ".done")
            finalizing = os.path.exists(name + ".finalizing")
            fragmented = os.path.exists(name + ".fragmented")
            try:
                stale = time.time() - os.path.getmtime(name) > 60
                size = os.path.getsize(name) / 1e6
            except OSError:
                continue  # 文件刚好被重命名/删除
            if done:
                if fragmented:
                    href, tag, color = "/" + name, "已完成 · 分片 MP4（浏览器可看）", "#e67e22"
                else:
                    href, tag, color = "/" + name, "已完成 · 可拖动", "#2ecc71"
            elif finalizing:
                href, tag, color = "/live/" + name, "整理中 · 马上完成", "#3498db"
            elif stale:
                href, tag, color = "/live/" + name, "部分可看 · 转换已停止", "#e67e22"
            else:
                href, tag, color = "/live/" + name, "转换中 · 边转边播", "#f39c12"
            rows.append(
                f'<a class="item" href="{html.escape(href)}">'
                f'<div class="name">{html.escape(name)}</div>'
                f'<div class="meta" style="color:{color}">{tag} · {size:.0f} MB</div>'
                f'</a>')
        body = "".join(rows) or '<p class="empty">还没有文件。请先在 Movie3D Studio 里用「Quest 边转边播」预设转换视频，或把视频放进串流目录。</p>'
        page = f"""<!doctype html><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Movie3D Studio 串流</title>
<style>
body{{margin:0;background:#111;color:#eee;font:16px -apple-system}}
h1{{font-size:20px;padding:16px}}
.item{{display:block;margin:12px 16px;padding:16px;border-radius:12px;
background:#222;color:#eee;text-decoration:none}}
.item:active{{background:#333}}
.name{{font-size:17px;word-break:break-all}}
.meta{{margin-top:6px;font-size:14px}}
.empty{{padding:16px;color:#888}}
.tip{{padding:0 16px 24px;color:#888;font-size:13px;line-height:1.5}}
</style>
<h1>Movie3D Studio 串流</h1>
{body}
<p class="tip">打开后：全屏页面 → 全屏视频 → 浏览器屏幕图标 → Display Mode → 3D Side-by-Side</p>
"""
        data = page.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def do_HEAD(self):
        if self.path in ("/", "/index.html"):
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            return
        if self.path.startswith("/live/"):
            root = os.path.realpath(os.getcwd())
            path = os.path.realpath(os.path.join(root, self.path[len("/live/"):]))
            if path != root and not path.startswith(root + os.sep):
                self.send_error(404)
                return
            if not os.path.isfile(path):
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Type", "video/mp4")
            self.end_headers()
            return
        super().do_HEAD()

    def do_GET(self):
        if self.path in ("/", "/index.html"):
            return self.index_page()
        if self.path.startswith("/live/"):
            return self.serve_live(self.path[len("/live/"):])
        path = self.translate_path(self.path)
        if not os.path.isfile(path):
            return super().do_GET()
        size = os.path.getsize(path)
        rng = self.headers.get("Range")
        start, end = 0, size - 1
        status = 200
        if rng:
            m = RANGE.match(rng.strip())
            if m:
                a, b = m.group(1), m.group(2)
                if a:
                    start = int(a)
                    end = int(b) if b else size - 1
                elif b:                      # suffix range
                    start = max(0, size - int(b))
                end = min(end, size - 1)
                if start > end:
                    self.send_response(416)
                    self.send_header("Content-Range", f"bytes */{size}")
                    self.end_headers()
                    return
                status = 206
        self.send_response(status)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        if status == 206:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        try:
            with open(path, "rb") as f:
                f.seek(start)
                remaining = end - start + 1
                while remaining > 0:
                    chunk = f.read(min(1 << 20, remaining))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    remaining -= len(chunk)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def log_message(self, fmt, *args):
        sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))


def main():
    root = sys.argv[1]
    port = int(sys.argv[2]) if len(sys.argv) > 2 else 8081
    bind = sys.argv[3] if len(sys.argv) > 3 else "127.0.0.1"
    os.chdir(root)
    http.server.ThreadingHTTPServer.allow_reuse_address = True
    with http.server.ThreadingHTTPServer((bind, port), Handler) as srv:
        print(f"serving {root} at http://{bind}:{port}/", flush=True)
        srv.serve_forever()


if __name__ == "__main__":
    main()
