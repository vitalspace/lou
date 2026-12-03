const b = new ArrayBuffer(8);
const dv = new DataView(b);
const ta = new Uint8Array(b);
b.transfer();
try { console.log("byteLength", dv.byteLength); } catch (e) { console.log("byteLength", e.name); }
try { console.log("ta.length", ta.length); } catch (e) { console.log("ta.length", e.name); }
try { dv.getUint8(0); } catch (e) { console.log("get", e.name); }
try { dv.setUint8(0, 1); } catch (e) { console.log("set", e.name); }
try { console.log("ta read", ta[0]); } catch (e) { console.log("ta read", e.name); }
try { ta[0] = 1; console.log("ta write ok"); } catch (e) { console.log("ta write", e.name); }
