// Node http module: server + client over loopback.
const http = require("http");
const https = require("https");
const out = [];

function collect(res, cb) {
  const chunks = [];
  res.on("data", c => chunks.push(String(c)));
  res.on("end", () => cb(chunks.join("")));
}

const server = http.createServer((req, res) => {
  if (req.url === "/hello") {
    res.writeHead(200, { "Content-Type": "text/plain" });
    res.end("hello http");
  } else if (req.url === "/echo") {
    const chunks = [];
    req.on("data", c => chunks.push(String(c)));
    req.on("end", () => {
      res.setHeader("x-method", req.method);
      res.statusCode = 201;
      res.end("echo:" + chunks.join(""));
    });
  } else if (req.url === "/headers") {
    res.end(JSON.stringify({ m: req.method, v: req.httpVersion, h: req.headers["x-test"] }));
  } else {
    res.writeHead(404);
    res.end("not found");
  }
});

const steps = [];
function step(fn) { steps.push(fn); }
function run(i) {
  if (i >= steps.length) {
    server.close(() => { out.push("closed ok"); console.log(out.join("\n")); });
    return;
  }
  steps[i](() => run(i + 1));
}

let port = 0;
step(next => {
  server.listen(0, "127.0.0.1", () => {
    port = server.address().port;
    out.push("listening: " + (port > 0) + " " + server.address().address);
    next();
  });
});
step(next => {
  http.get(`http://127.0.0.1:${port}/hello`, (res) => {
    collect(res, body => { out.push("get1: " + res.statusCode + " " + body); next(); });
  }).on("error", e => { out.push("get1 error: " + e.code); next(); });
});
step(next => {
  const req = http.request({ hostname: "127.0.0.1", port, path: "/echo", method: "POST" }, (res) => {
    collect(res, body => { out.push("post: " + res.statusCode + " " + body + " x-method=" + res.headers["x-method"]); next(); });
  });
  req.on("error", e => { out.push("post error: " + e.code); next(); });
  req.end("payload-123");
});
step(next => {
  http.get({ hostname: "127.0.0.1", port, path: "/headers", headers: { "x-test": "abc" } }, (res) => {
    collect(res, body => { out.push("headers: " + body); next(); });
  }).on("error", e => { out.push("headers error: " + e.code); next(); });
});
step(next => {
  http.get(`http://127.0.0.1:${port}/missing`, (res) => {
    collect(res, body => { out.push("404: " + res.statusCode + " " + body); next(); });
  }).on("error", e => { out.push("404 error: " + e.code); next(); });
});
step(next => {
  out.push("types: " + [typeof http.createServer, typeof http.request, typeof http.get, typeof https.request, typeof http.Server].join(","));
  out.push("methods has GET: " + http.METHODS.includes("GET") + " status404: " + http.STATUS_CODES[404]);
  next();
});
run(0);
