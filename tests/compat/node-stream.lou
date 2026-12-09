// Node stream module: Readable/Writable/Transform/PassThrough,
// pipe/pipeline/finished/compose/duplexPair, async iteration vs Node.

const s = require("stream");
const { Readable, Writable, Transform, PassThrough, pipeline, finished, compose, duplexPair } = s;
const out = [];
function show(label, fn) { try { out.push(label + " " + fn()); } catch(e){ out.push(label + " THROW " + e.name); } }
show("types", () => [typeof Readable, typeof Writable, typeof PassThrough].join(","));
show("isReadable", () => { const r = new Readable({read(){}}); const w = new Writable({write(c,e,cb){cb();}}); return [s.isReadable(r), s.isReadable(w), s.isWritable(w), s.isWritable(r), s.isReadable({}), s.isDestroyed(r), s.isDisturbed(r), s.isErrored(r)].join(","); });

async function main() {
  // PassThrough data/end
  {
    const pt = new PassThrough();
    const got = [];
    pt.on("data", c => got.push(String(c)));
    const ended = new Promise(res => pt.on("end", res));
    pt.write("hello");
    pt.write(" world");
    pt.end();
    await ended;
    out.push("pt: " + got.join("|"));
  }
  // Readable.from + async iteration
  {
    const got = [];
    for await (const chunk of Readable.from(["a", "b", "c"])) got.push(String(chunk));
    out.push("from: " + got.join(","));
  }
  // Writable custom _write + finish
  {
    const chunks = [];
    const w = new Writable({ write(chunk, enc, cb) { chunks.push(String(chunk)); cb(); } });
    const done = new Promise(res => w.on("finish", res));
    w.write("one");
    w.write("two");
    w.end("three");
    await done;
    out.push("writable: " + chunks.join("|"));
  }
  // Transform subclass _transform
  {
    class Upper extends Transform {
      _transform(chunk, enc, cb) { cb(null, String(chunk).toUpperCase()); }
    }
    const t = new Upper();
    const got = [];
    t.on("data", c => got.push(String(c)));
    const ended = new Promise(res => t.on("end", res));
    t.write("abc");
    t.end("def");
    await ended;
    out.push("transform: " + got.join("|"));
  }
  // pipe chain
  {
    const src = new PassThrough();
    const up = new Transform({ transform(chunk, enc, cb) { cb(null, String(chunk).toUpperCase()); } });
    const sink = [];
    const w = new Writable({ write(chunk, enc, cb) { sink.push(String(chunk)); cb(); } });
    const done = new Promise(res => w.on("finish", res));
    src.pipe(up).pipe(w);
    src.end("hello pipe");
    await done;
    out.push("pipe: " + sink.join("|"));
  }
  // paused read()
  {
    const r = new Readable({
      read() {
        this.push("chunk1");
        this.push(null);
      }
    });
    out.push("read1: " + String(r.read()));
    out.push("read2: " + String(r.read()));
  }
  // pipeline callback
  {
    const parts = [];
    const src = Readable.from(["x", "y"]);
    const pt = new PassThrough();
    pt.on("data", c => parts.push(String(c)));
    await new Promise((resolve) => {
      pipeline(src, pt, (err) => { out.push("pipeline: " + (err ? err.name : "ok") + " " + parts.join(",")); resolve(); });
    });
  }
  // promises.pipeline
  {
    const parts = [];
    const sink = new Writable({ write(c, e, cb) { parts.push(String(c)); cb(); } });
    await s.promises.pipeline(Readable.from(["p", "q"]), sink);
    out.push("promises.pipeline: " + parts.join(","));
  }
  
  // compose through two transforms
  {
    const up1 = new Transform({ transform(c, e, cb) { cb(null, String(c).toUpperCase()); } });
    const up2 = new Transform({ transform(c, e, cb) { cb(null, String(c) + "!"); } });
    const composed = compose(up1, up2);
    const got = [];
    composed.on("data", c => got.push(String(c)));
    const ended = new Promise(r => composed.on("end", r));
    composed.write("hi");
    composed.end();
    await ended;
    out.push("compose: " + got.join("|")); 
  }
  // duplexPair
  {
    const [a, b] = duplexPair();
    const gotA = [], gotB = [];
    a.on("data", c => gotA.push(String(c)));
    b.on("data", c => gotB.push(String(c)));
    a.write("for-b");
    b.write("for-a");
    a.end();
    await new Promise(r => setTimeout(r, 10));
    out.push("pair: a=" + gotA.join(",") + " b=" + gotB.join(",")); 
  }
  // finished callback + promises.finished
  {
    const pt = new PassThrough();
    pt.on("data", () => {});
    const finRes = { v: null };
    finished(pt, (err) => { finRes.v = err ? err.name : "ok"; });
    const pFin = s.promises.finished(pt).then(() => "p-ok", (e) => "p-err:" + e.name);
    pt.end("x");
    const v = await pFin;
    out.push("finished: " + finRes.v + " " + v); 
  }
  // write after end -> callback error
  {
    const w = new Writable({ write(c, e, cb) { cb(); } });
    w.end();
    await new Promise(r => setTimeout(r, 5));
    const errName = await new Promise(res => { w.write("late", (e) => res(e ? e.code || e.name : "no-err")); });
    out.push("write-after-end: " + errName);
  }
  // error propagation through pipeline
  {
    const bad = new Readable({ read() { this.destroy(new Error("boom")); } });
    const errName = await new Promise(res => {
      pipeline(bad, new PassThrough(), (e) => res(e ? e.message : "no-err"));
    });
    out.push("pipeline-error: " + errName);
  }
  // cork/uncork buffering
  {
    const chunks = [];
    const w = new Writable({ write(c, e, cb) { chunks.push(String(c)); cb(); } });
    w.cork();
    w.write("a");
    w.write("b");
    const during = chunks.length;
    w.uncork();
    out.push("cork: during=" + during + " after=" + chunks.join(","));
  }
  // unpipe stops flow
  {
    const src = new PassThrough();
    const sink = [];
    const w = new Writable({ write(c, e, cb) { sink.push(String(c)); cb(); } });
    src.pipe(w);
    src.write("one");
    src.unpipe(w);
    src.write("two");
    src.end();
    await new Promise(r => setTimeout(r, 10));
    out.push("unpipe: " + sink.join(","));
  }
  // setEncoding
  {
    const r = Readable.from([new Uint8Array([104, 105])]);
    const got = [];
    r.setEncoding("utf8");
    for await (const c of r) got.push(typeof c + ":" + String(c));
    out.push("setEncoding: " + got.join(","));
  }
  console.log(out.join("\n"));
}
main();
