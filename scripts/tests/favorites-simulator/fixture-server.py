#!/usr/bin/env python3
"""Disposable loopback source metadata only; deliberately no IPA is served."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json, struct, zlib

origin="http://127.0.0.1:8765"
def png():
    width=height=32
    def chunk(kind,data):
        return struct.pack(">I",len(data))+kind+data+struct.pack(">I",zlib.crc32(kind+data)&0xffffffff)
    scanlines=b"".join(b"\x00"+bytes([25,146,139])*width for _ in range(height))
    return b"\x89PNG\r\n\x1a\n"+chunk(b"IHDR",struct.pack(">IIBBBBB",width,height,8,2,0,0,0))+chunk(b"IDAT",zlib.compress(scanlines))+chunk(b"IEND",b"")
image=png()
source={
    "name":"Favorites Smoke Source",
    "subtitle":"Local simulator metadata only",
    "identifier":"com.nightvibes33.favorites.smoke.source",
    "iconURL":origin+"/icon.png",
    "apps":[{
        "name":"Favorites Smoke App",
        "bundleIdentifier":"com.nightvibes33.favorites.synthetic",
        "developerName":"Disposable Test Fixture",
        "localizedDescription":"Synthetic metadata for Favorites UI testing. No installable IPA exists.",
        "iconURL":origin+"/icon.png",
        "category":"utilities",
        "version":"1.0.0",
        "versionDate":"2026-12-25T00:00:00Z",
        "downloadURL":origin+"/never-install.ipa",
        "size":1,
        "versions":[{"version":"1.0.0","date":"2026-12-25T00:00:00Z",
                     "downloadURL":origin+"/never-install.ipa","size":1}]
    }],
    "featuredApps":["com.nightvibes33.favorites.synthetic"],
    "news":[]
}
payload=json.dumps(source).encode()
class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        print("GET",self.path,flush=True)
        if self.path=="/health": body,ctype=b"ok","text/plain"
        elif self.path=="/fixture.json": body,ctype=payload,"application/json"
        elif self.path=="/icon.png": body,ctype=image,"image/png"
        else:
            self.send_error(404,"Metadata-only fixture")
            return
        self.send_response(200)
        self.send_header("Content-Type",ctype)
        self.send_header("Content-Length",str(len(body)))
        self.send_header("Cache-Control","no-store")
        self.end_headers();self.wfile.write(body)
    def do_HEAD(self):
        print("HEAD",self.path,flush=True)
        self.send_error(405,"Fixture serves metadata only")
    def log_message(self, *_):pass
if __name__=="__main__":
    ThreadingHTTPServer(("127.0.0.1",8765),Handler).serve_forever()
