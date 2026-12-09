// WebSocket client against the local echo server (tests/web/ws_server.py).
const port = process.env.WS_PORT;
const out = [];
const ws = new WebSocket(`ws://127.0.0.1:${port}/echo`);
out.push("initial: " + ws.readyState + " " + ws.binaryType);
let phase = 0;
ws.addEventListener("open", () => {
  out.push("open: " + ws.readyState);
  ws.send("hello ws");
});
ws.addEventListener("message", async (ev) => {
  if (phase === 0) {
    phase = 1;
    out.push("msg1: " + typeof ev.data + " " + ev.data);
    ws.send(new Uint8Array([104, 105]));
  } else if (phase === 1) {
    phase = 2;
    out.push("msg2: " + typeof ev.data + " blob=" + (ev.data && ev.data.constructor && ev.data.constructor.name));
    const text = await ev.data.text();
    out.push("msg2 text: " + text);
    ws.close(1000, "done");
  }
});
ws.addEventListener("close", (ev) => {
  out.push("close: " + ev.code + " " + JSON.stringify(ev.reason) + " " + ev.wasClean + " readyState: " + ws.readyState);
  console.log(out.join("\n"));
});
ws.addEventListener("error", () => out.push("error event"));
