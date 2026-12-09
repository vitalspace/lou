function boom(): void {
  throw new Error("kaboom");
}
function middle(): void { boom(); }
try {
  middle();
} catch (e) {
  const err = e as Error;
  const lines = (err.stack ?? "").split("\n");
  const m = lines[1].match(/at (\S+) \(.*?:(\d+):\d+\)/);
  console.log("first-frame: " + (m ? m[1] + ":" + m[2] : "nomatch"));
}
const direct = new Error("direct");
const dframe = direct.stack.split("\n")[1];
const dm = dframe.match(/:(\d+):\d+/);
console.log("direct-frame: " + (dm ? dm[1] : "nomatch"));
console.log("has-file: " + direct.stack.includes("stack.ts"));
