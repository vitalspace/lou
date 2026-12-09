const base = "http://127.0.0.1:" + process.env.PORT;

(async () => {
  const hello = await fetch(base + "/hello");
  console.log("hello:", hello.status, hello.ok, hello.statusText, hello.headers.get("x-test"));
  console.log("text:", (await hello.text()).trim());

  const json = await (await fetch(base + "/json")).json();
  console.log("json:", json.a, json.b.join(","));

  const echo = await (await fetch(base + "/echo", {
    method: "post",
    headers: { "Content-Type": "text/plain", "X-Custom": "abc" },
    body: "payload",
  })).json();
  console.log("echo:", echo.method, echo.body, echo.contentType, echo.custom);

  const redirect = await fetch(base + "/redirect");
  console.log("redirect:", redirect.status, redirect.redirected, redirect.url.endsWith("/hello"));
  console.log("redirect text:", (await redirect.text()).trim());

  const missing = await fetch(base + "/status/404");
  console.log("404:", missing.status, missing.ok);

  const gzip = await fetch(base + "/gzip");
  console.log("gzip:", (await gzip.text()).trim());

  const original = await fetch(base + "/hello");
  const copy = original.clone();
  console.log("clone:", (await original.text()).trim(), (await copy.text()).trim());

  try { await fetch("ftp://example.com/x"); } catch (e) { console.log("bad url:", e.name); }

  const controller = new AbortController();
  controller.abort();
  try { await fetch(base + "/slow", { signal: controller.signal }); } catch (e) { console.log("abort:", e.name); }
})();
