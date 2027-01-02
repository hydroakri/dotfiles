// Fetches DuckDuckGo's html results over Tor and returns the HTML unchanged.
// A second route, /sp, fetches pages from www.startpage.com over Tor for one
// session at a time: all requests with the same session id share a circuit.
// Run it on any machine that has `tor` and `curl` (node >= 18 or bun):
//
//   RELAY_SECRET=<long random string> node relay/ddg-relay.mjs
//
// then, for the worker:
//   wrangler secret put DDG_RELAY_URL      # e.g. https://ddg-relay.example.com/ddg
//   wrangler secret put DDG_RELAY_SECRET   # the same string as RELAY_SECRET
//
// Destinations are fixed. Put the authenticated endpoints behind TLS.

import { execFile } from "node:child_process";
import { randomBytes, timingSafeEqual } from "node:crypto";
import { createServer } from "node:http";

const SECRET = process.env.RELAY_SECRET;
const PORT = Number(process.env.PORT || 8788);
const TOR = process.env.TOR_SOCKS || "127.0.0.1:9050";
const TRIES = 3;

if (!SECRET || SECRET.length < 16) {
  console.error("RELAY_SECRET must be set (16+ characters)");
  process.exit(1);
}

const same = (a, b) => {
  const x = Buffer.from(a);
  const y = Buffer.from(b);
  return x.length === y.length && timingSafeEqual(x, y);
};

// a fresh SOCKS username makes Tor use a new circuit, hence a new exit
const fetchViaTor = (query, signal) =>
  new Promise((resolve, reject) => {
    const proxy = `socks5h://${randomBytes(6).toString("hex")}:x@${TOR}`;
    execFile(
      "curl",
      [
        "-sS",
        "-m",
        "25",
        "-x",
        proxy,
        "-A",
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/133.0.0.0 Safari/537.36",
        // only `q`: adding l=us-en (as other scrapers do) gets the request a
        // captcha even from Tor exits (0 of 10 passed, against 10 of 10 with q only)
        "--data-urlencode",
        `q=${query}`,
        "https://html.duckduckgo.com/html/",
      ],
      { signal, maxBuffer: 4 * 1024 * 1024 },
      (err, stdout) => (err ? reject(err) : resolve(stdout)),
    );
  });

// Startpage: the same circuit for every request of a session (its pass is
// bound to the exit address), named by the session id in the SOCKS login.
const SP_PATH =
  /^\/(?:do\/search\?|sp\/search\?|\.within\.website\/x\/cmd\/anubis\/api\/pass-challenge\?)?[\x21-\x7e]*$/;

const startpageViaTor = (session, path, cookie, signal) =>
  new Promise((resolve, reject) => {
    const args = [
      "-sS",
      "-i",
      "-m",
      "12",
      "-x",
      `socks5h://sp${session}:x@${TOR}`,
      "-A",
      "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/133.0.0.0 Safari/537.36",
    ];
    if (cookie) args.push("-H", `cookie: ${cookie}`);
    args.push(`https://www.startpage.com${path}`);
    execFile(
      "curl",
      args,
      { signal, maxBuffer: 6 * 1024 * 1024, encoding: "utf8" },
      (err, out) => {
        if (err) return reject(err);
        const cut = out.indexOf("\r\n\r\n");
        if (cut < 0) return reject(new Error("no headers"));
        const head = out.slice(0, cut).split("\r\n");
        const status = Number(head[0].split(" ")[1]);
        const cookies = [];
        let location;
        for (const line of head.slice(1)) {
          const i = line.indexOf(":");
          if (i < 0) continue;
          const name = line.slice(0, i).toLowerCase();
          const value = line.slice(i + 1).trim();
          if (name === "set-cookie") cookies.push(value);
          else if (name === "location") location = value;
        }
        resolve({ status, cookies, location, body: out.slice(cut + 4) });
      },
    );
  });

const blocked = (html) => /anomaly-modal|challenge-form|anomaly\.js/.test(html);

createServer(async (req, res) => {
  const end = (code, body = "", type = "text/plain") => {
    res.writeHead(code, { "content-type": type });
    res.end(body);
  };
  if (req.method !== "POST" || (req.url !== "/ddg" && req.url !== "/sp"))
    return end(404);
  if (!same(String(req.headers["x-relay-secret"] || ""), SECRET))
    return end(401);
  const controller = new AbortController();
  // A tunnel may delay disconnects. Bound the whole retry loop as well.
  const deadline = setTimeout(() => controller.abort(), 12_000);
  res.once("close", () => {
    clearTimeout(deadline);
    controller.abort();
  });
  const { signal } = controller;
  let raw = "";
  for await (const chunk of req) {
    raw += chunk;
    if (raw.length > 8192) return end(413);
  }
  if (req.url === "/sp") {
    let body;
    try {
      body = JSON.parse(raw);
    } catch {
      return end(400);
    }
    const session = String(body.session || "");
    const path = String(body.path || "");
    const cookie = String(body.cookie || "");
    if (
      !/^[0-9a-f]{8,32}$/.test(session) ||
      path.length > 1500 ||
      !SP_PATH.test(path) ||
      !/^[\x20-\x7e]{0,4096}$/.test(cookie)
    )
      return end(400);
    try {
      return end(
        200,
        JSON.stringify(await startpageViaTor(session, path, cookie, signal)),
        "application/json",
      );
    } catch {
      return end(502);
    }
  }
  let query;
  try {
    query = String(JSON.parse(raw).query || "").trim();
  } catch {
    return end(400);
  }
  if (!query || query.length > 500) return end(400);
  for (let i = 0; i < TRIES && !signal.aborted; i++) {
    try {
      const html = await fetchViaTor(query, signal);
      if (!blocked(html) && html.includes("result__a"))
        return end(200, html, "text/html; charset=utf-8");
    } catch {}
  }
  end(502);
}).listen(PORT, "127.0.0.1", () =>
  console.log(`ddg relay on 127.0.0.1:${PORT} via ${TOR}`),
);
