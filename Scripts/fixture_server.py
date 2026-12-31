#!/usr/bin/env python3
"""Deterministic local HTTP fixtures for ReaderApp's WebKit capture prototype."""

from __future__ import annotations

import argparse
from email.utils import formatdate
import time
import json
import threading
from collections import Counter
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from socketserver import TCPServer
from urllib.parse import parse_qs, urlsplit
from uuid import UUID


ARTICLE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta property="article:published_time" content="2026-10-14T12:00:00Z">
<title>The Last Light at Harbor Point</title><link rel="stylesheet" href="/assets/publisher.css"></head>
<body><header class="masthead">THE NORTH COAST JOURNAL <span>Longform</span></header>
<main><article id="article"><p class="eyebrow">FIELD NOTES · COAST</p>
<h1 id="article-title">The Last Light at Harbor Point</h1>
<p class="dek">A weather station, a stubborn keeper, and the slow work of watching a changing shore.</p>
<p class="byline">By Mira Ellery · October 14, 2026</p>
<figure class="hero"><img id="hero-image" loading="lazy" src="/assets/harbor.svg?view=wide#art"
 srcset="/assets/harbor.svg?view=small 480w, /assets/harbor.svg?view=wide 1200w" sizes="(max-width: 700px) 100vw, 900px"
 alt="A red beacon above the harbor at dusk"><figcaption>The western beacon at the end of the breakwater. Photograph by Ivo Lane.</figcaption></figure>
<section class="story" id="story"><p>At the edge of Harbor Point, the old beacon still turns its patient circle across the water. The keeper's log is full of small observations: wind from the northwest, gulls gathering before rain, a new line of stones exposed at low tide.</p>
<p>For thirty years, Mara Venn has made those notes before sunrise. She says the coast announces its changes quietly, one familiar detail at a time.</p>
<h2>A record made by hand</h2><p>Inside the station, paper charts curl beside the radio. Each mark carries the date, the height of the tide, and the color of the horizon. Scientists now compare those pages with satellite readings, but the keeper still trusts the view from her narrow window.</p>
<p>“The numbers tell you how much,” she says. “The place tells you what it means.”</p>
<button id="reveal-detail" type="button" aria-expanded="false">Read the keeper's note</button>
<div id="extra-detail" hidden><p class="revealed-copy">After the winter storm, Mara found a brass compass in the wrack line and added one final note: the beach had moved, but the light still reached home.</p></div>
<p class="late-copy">In the village, the beam has become a quiet promise. At night it sweeps over roofs and moored boats, then returns to the open sea.</p>
<p class="end-marker" id="article-end">END OF ARTICLE · The last light remains on.</p>
<p class="related">Continue reading: <a id="related-link" href="../related/shore?edition=evening&amp;source=harbor#field-notes">How the Shore Remembers</a></p>
</section></article></main>
<script>document.getElementById('reveal-detail').addEventListener('click',function(){var d=document.getElementById('extra-detail');d.hidden=false;this.setAttribute('aria-expanded','true');this.textContent='Keeper’s note revealed';});</script>
</body></html>"""

LAZY_MEDIA = """<figure style="margin:110vh 0 0">
<img id="lazy-detail" width="300" height="200" alt="The harbor from the keeper's station">
<figcaption>A second view from the keeper's station.</figcaption>
</figure>
<script>
const detail = document.getElementById('lazy-detail');
const observer = new IntersectionObserver(([entry]) => {
    if (entry.isIntersecting) {
        observer.disconnect();
        setTimeout(() => { detail.src = '/assets/harbor.svg?view=detail'; }, 100);
    }
});
observer.observe(detail);
</script>
"""
SESSION_ARTICLE = ARTICLE.replace('<main>', '<main><a href="/feature">Read the chart</a>', 1)
SESSION_ARTICLE = SESSION_ARTICLE.replace('<p class="end-marker"', LAZY_MEDIA + '<p class="end-marker"', 1)
# The live preview must observe a title published after initial navigation.
SESSION_DELAYED_TITLE_ARTICLE = SESSION_ARTICLE.replace(
    '<main>', '<main><button onclick="this.textContent=&quot;Preview state retained&quot;">Mark preview</button>', 1
).replace(
    "<title>The Last Light at Harbor Point</title>",
    "<title>North Coast Journal</title><script>setTimeout(() => { document.title = 'The Last Light at Harbor Point'; }, 1200)</script>",
)
SESSION_GATE_ARTICLE = ARTICLE.split("<script>", 1)[0] + "</body></html>"

FEATURE = """<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Charting the harbor</title>
<link rel="stylesheet" href="{asset_origin}/assets/feature.css" media="{media}">
<style id="generated-styles" media="(max-width: 600px)"></style></head>
<body><main><article><h1>Charting the harbor</h1><p>Small boats hug the harbor wall as the tide goes out.</p>
<figure class="chart"><figcaption>Depth of the harbor</figcaption><button type="button">Show key</button></figure>
</article></main>
<script>
document.querySelector('#generated-styles').sheet.insertRule('figure.chart {{ padding-left: 42px; }}');
const button = document.querySelector('button');
button.addEventListener('click', () => button.textContent = 'Hide key');
</script></body></html>"""

TEASER = """<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Notes from the Inlet</title></head>
<body><main><article><h1>Notes from the Inlet</h1>
<p>The morning ferry was delayed by the fog, so the dockworkers made another pot of coffee.</p>
</article><section><h2>Subscribe to continue reading</h2><a href="/plans">See plans</a></section>
</main></body></html>"""

ACCESS_FIXTURES = {
    "/access/teaser": TEASER,
    "/access/login": """<!doctype html><html lang="en"><head><meta charset="utf-8">
    <title>Account access</title></head><body><main><h1>Account access</h1>
    <form method="post"><label>Email <input type="email"></label>
    <label>Password <input type="password"></label><button>Sign in</button></form>
    </main></body></html>""",
    "/access/overlay": ARTICLE.replace("</body>", """
    <dialog id="member-access"><h2>Sign in to read this article</h2>
    <a href="/login">Sign in</a></dialog>
    <script>setTimeout(() => document.getElementById('member-access').showModal(), 550)</script>
    </body>"""),
    "/access/editorial": ARTICLE.replace('<section class="story" id="story">',
        """<section class="story" id="story"><p>The editor pointed to the words
        “subscription required” on an obsolete poster and asked for a photograph.</p>""")
        .replace("</body>", """<footer><p>Subscribe to continue reading</p>
        <a href="/plans">Subscribe</a></footer>
        <section class="paywall" style="opacity:0"><p>Subscription required</p>
        <a href="/plans">See plans</a></section></body>"""),
    "/access/newsletter-offer": TEASER.replace(
        '<section><h2>Subscribe to continue reading</h2><a href="/plans">See plans</a></section>',
        '<dialog open><h2>Join our mailing list</h2><p>Get the morning headlines by email.</p>'
        '<button>Subscribe to the newsletter</button></dialog>'
    ),
}

EMBEDDED_SIGN_IN = """
<section id="{dialog_id}" role="dialog" aria-modal="true" aria-label="{label}">
<iframe title="Account" src="{asset_origin}/auth/iframe/enter-email"></iframe>
</section>
"""

STEP = """<!doctype html><html><head><meta charset="utf-8"><title>Continuing…</title></head>
<body><p>Preparing the feature…</p><script>location.replace('/article?edition=evening#story');</script>
<noscript><a href="/article?edition=evening#story">Continue to the article</a></noscript></body></html>"""

CSS = """@charset 'utf-8';
*{box-sizing:border-box}body{margin:0;color:#202d32;background:#f7f5ef url('/assets/paper.svg') repeat;font:19px/1.72 Georgia,serif}
.masthead{padding:18px 5vw;border-bottom:1px solid #aeb7b4;font:700 14px/1.2 Arial,sans-serif;letter-spacing:.12em;color:#16444b}
.masthead span{float:right;color:#a55237}main{max-width:900px;margin:48px auto;padding:0 26px}.eyebrow{font:700 12px Arial,sans-serif;letter-spacing:.16em;color:#a55237}
h1{max-width:760px;margin:8px 0;font-size:clamp(38px,7vw,68px);line-height:1.04;letter-spacing:-.035em}.dek{font-size:23px;line-height:1.4;color:#58676a;max-width:730px}.byline{font:14px Arial,sans-serif;color:#657275}
.hero{margin:32px 0 12px}.hero img{display:block;width:100%;height:auto;aspect-ratio:3/2;object-fit:cover}.hero figcaption{font:12px Arial,sans-serif;color:#697477;padding-top:8px}
.story{max-width:660px;margin:35px auto}.story h2{font-size:30px;margin-top:38px}.story button{font:600 15px Arial,sans-serif;padding:11px 16px;border:1px solid #16444b;background:#fff;color:#16444b;border-radius:3px;cursor:pointer}
.revealed-copy{padding:15px 18px;background:#e6efeb;border-left:4px solid #28706f}.end-marker{margin-top:46px;font:700 13px Arial,sans-serif;letter-spacing:.1em;color:#a55237}.related{padding:28px 0;border-top:1px solid #c9cfcb;font-size:16px}
@media(max-width:600px){main{margin:25px auto;padding:0 18px}.story{margin:24px auto}.hero{margin-left:-18px;margin-right:-18px}.hero figcaption{padding:8px 18px}}
"""

SVG_HARBOR = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1200 800"><defs><linearGradient id="sky" x2="0" y2="1"><stop stop-color="#263e57"/><stop offset=".58" stop-color="#e09268"/><stop offset="1" stop-color="#f1ca91"/></linearGradient></defs><rect width="1200" height="800" fill="url(#sky)"/><circle cx="850" cy="350" r="88" fill="#ffe6aa" opacity=".9"/><path d="M0 520 Q260 480 500 535 T1200 500 V800 H0Z" fill="#294f5d"/><path d="M0 620 Q280 585 580 630 T1200 600 V800 H0Z" fill="#163641"/><path d="M700 530 L760 290 L820 530Z" fill="#eee6d5"/><path d="M735 386h51v25h-51z" fill="#b64535"/><path d="M730 290h60v22h-60z" fill="#87392f"/><path d="M760 274v-40" stroke="#463b37" stroke-width="8"/><path d="M840 470l180-18" stroke="#f0d7a8" stroke-width="7" opacity=".55"/><text x="52" y="735" fill="#fff" font-family="sans-serif" font-size="22">HARBOR POINT · 05:42</text></svg>"""
SVG_PAPER = """<svg xmlns="http://www.w3.org/2000/svg" width="180" height="180"><rect width="180" height="180" fill="#f7f5ef"/><path d="M12 28h1M88 119h1M151 54h1M41 163h1" stroke="#ddd8ca" stroke-width="2"/></svg>"""


class FixtureServer(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, address):
        super().__init__(address, FixtureHandler)
        self.hits = Counter()
        self.hits_lock = threading.Lock()

    def server_bind(self):
        # HTTPServer normally performs a reverse DNS lookup during startup.
        TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address


class FixtureHandler(BaseHTTPRequestHandler):
    server: FixtureServer

    def log_message(self, fmt, *args):
        # Keep fixture output useful when launched from Xcode or a terminal.
        if args and str(args[1]) not in ("200", "301", "302", "304"):
            super().log_message(fmt, *args)

    def send_body(self, status, body, content_type, *, cookie=None):
        data = body.encode("utf-8") if isinstance(body, str) else body
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        if cookie:
            self.send_header("Set-Cookie", cookie)
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        parsed = urlsplit(self.path)
        path = parsed.path
        if path == "/reset":
            with self.server.hits_lock:
                self.server.hits.clear()
            self.send_body(200, '{"reset":true}', "application/json; charset=utf-8")
            return

        with self.server.hits_lock:
            self.server.hits[path] += 1

        if path == "/health":
            self.send_body(200, '{"status":"ok"}', "application/json; charset=utf-8")
        elif path == "/bulletin.xml":
            now = time.time()
            feed = f"""<rss version="2.0"><channel><title>Harbor Dispatch</title>
            <item><title>Field Notes: Tidal pools</title><link>/article?pool</link><guid>pool</guid>
            <pubDate>{formatdate(now - 86400, usegmt=True)}</pubDate></item>
            <item><title>Field Notes: Seabirds</title><link>/article?birds</link><guid>birds</guid>
            <pubDate>{formatdate(now - 20 * 86400, usegmt=True)}</pubDate></item></channel></rss>"""
            self.send_body(200, feed, "application/rss+xml")
        elif path == "/hits":
            with self.server.hits_lock:
                counts = dict(sorted(self.server.hits.items()))
            self.send_body(200, json.dumps({"total": sum(counts.values()), "paths": counts}), "application/json; charset=utf-8")
        elif path == "/start":
            self.send_response(302)
            self.send_header("Location", "/step")
            self.send_header("Content-Length", "0")
            self.end_headers()
        elif path == "/step":
            self.send_body(200, STEP, "text/html; charset=utf-8")
        elif path == "/article":
            self.send_body(200, ARTICLE, "text/html; charset=utf-8")
        elif path == "/feature":
            media = "print" if parse_qs(parsed.query).get("media") == ["print"] else "all"
            self.send_body(200, FEATURE.format(asset_origin=self.server.asset_origin, media=media), "text/html; charset=utf-8")
        elif path in ACCESS_FIXTURES:
            self.send_body(200, ACCESS_FIXTURES[path], "text/html; charset=utf-8")
        elif path in ("/access/embedded-gate", "/access/embedded-gateway", "/access/embedded-offer"):
            labels = {"/access/embedded-gate": "Continue reading",
                      "/access/embedded-gateway": "Log in or create an account",
                      "/access/embedded-offer": "Sign in for newsletters"}
            dialog_id = "gateway-content" if path != "/access/embedded-offer" else "optional-offer"
            sign_in = EMBEDDED_SIGN_IN.format(
                label=labels[path], dialog_id=dialog_id, asset_origin=self.server.asset_origin
            )
            self.send_body(200, ARTICLE.replace("</body>", sign_in + "</body>"), "text/html; charset=utf-8")
        elif path == "/auth/iframe/enter-email":
            self.send_body(200, "<title>Account</title><p>Enter your email address.</p>", "text/html; charset=utf-8")
        elif path in ("/session/login", "/session/index", "/session/redirect", "/session/article"):
            # A per-test token prevents a prior simulator run's cookie from
            # satisfying a new test. No accounts or credentials are involved.
            query = parse_qs(parsed.query)
            try:
                trial = str(UUID(query.get("trial", [""])[0]))
            except ValueError:
                self.send_body(400, "missing trial\n", "text/plain; charset=utf-8")
                return
            if path == "/session/redirect":
                gate = f"&mode={query['mode'][0]}" if query.get("mode", [""])[0] in ("gate", "generic") else ""
                self.send_response(302)
                self.send_header("Location", f"http://127.0.0.1:{self.server.server_port}/session/article?trial={trial}{gate}")
                self.send_header("Content-Length", "0")
                self.end_headers()
            elif path == "/session/index":
                index = f"""<!doctype html><html><head><meta charset="utf-8">
                <meta name="viewport" content="width=device-width,initial-scale=1"><style>a{{display:block;padding:16px}}</style>
                <title>Fixture Reading List</title></head><body><main><h1>Fixture Reading List</h1>
                <p><a href="http://localhost:{self.server.server_port}/session/redirect?trial={trial}&amp;mode=generic">Protected story link</a></p>
                <p><a href="http://127.0.0.1:{self.server.server_port}/track/story?uid=42">Public story link</a></p>
                </main></body></html>"""
                self.send_body(200, index, "text/html; charset=utf-8",
                    cookie=f"pelican_fixture_auth={trial}; Path=/session; Max-Age=300; HttpOnly; SameSite=Strict")
            elif path == "/session/login":
                self.send_body(
                    200, "<title>Fixture session started</title><p>Signed in for this test.</p>",
                    "text/html; charset=utf-8",
                    cookie=f"pelican_fixture_auth={trial}; Path=/session; Max-Age=300; HttpOnly; SameSite=Lax",
                )
            else:
                cookie = SimpleCookie(self.headers.get("Cookie", "")).get("pelican_fixture_auth")
                if cookie is not None and cookie.value == trial:
                    mode = query.get("mode", [""])[0]
                    article = (SESSION_GATE_ARTICLE if mode == "gate" else
                               SESSION_DELAYED_TITLE_ARTICLE if mode == "generic" else SESSION_ARTICLE)
                    self.send_body(200, article, "text/html; charset=utf-8")
                elif query.get("mode", [""])[0] in ("gate", "generic"):
                    self.send_body(200, TEASER, "text/html; charset=utf-8")
                else:
                    self.send_body(401, "<title>Sign in</title><p>Sign in to read.</p>", "text/html; charset=utf-8")
        elif path == "/track/story" and parsed.query == "uid=42":
            self.send_response(302)
            self.send_header("Location", "/public-preview")
            self.send_header("Content-Length", "0")
            self.end_headers()
        elif path == "/public-preview":
            self.send_body(200, "<html><head><title>Public Harbor Preview</title></head><body><h1>Public Harbor Preview</h1><p>A public story for link previews.</p><a href='/feature'>Explore the chart</a></body></html>", "text/html; charset=utf-8")
        elif path == "/assets/publisher.css":
            self.send_body(200, CSS, "text/css; charset=utf-8")
        elif path == "/assets/feature.css":
            self.send_body(200, "figure.chart { display: grid; padding: 24px; }", "text/css; charset=utf-8")
        elif path == "/assets/harbor.svg":
            self.send_body(200, SVG_HARBOR, "image/svg+xml; charset=utf-8")
        elif path == "/assets/paper.svg":
            self.send_body(200, SVG_PAPER, "image/svg+xml; charset=utf-8")
        elif path == "/canary":
            self.send_body(200, "CANARY REQUESTED", "text/plain; charset=utf-8")
        elif path == "/canary.png":
            self.send_body(200, SVG_HARBOR, "image/svg+xml; charset=utf-8")
        else:
            self.send_body(404, "not found\n", "text/plain; charset=utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    args = parser.parse_args()
    server = FixtureServer((args.host, args.port))
    # Reuse the loopback IP on a second port for WebKit's cross-origin fixtures.
    assets = FixtureServer((args.host, 0))
    assets.hits, assets.hits_lock = server.hits, server.hits_lock
    assets.asset_origin = server.asset_origin = f"http://{args.host}:{assets.server_port}"
    threading.Thread(target=assets.serve_forever, daemon=True).start()
    print(f"Pelican Reader fixtures listening on http://{args.host}:{args.port}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("Stopping fixture server", flush=True)
    finally:
        assets.shutdown()
        assets.server_close()
        server.server_close()


if __name__ == "__main__":
    main()
