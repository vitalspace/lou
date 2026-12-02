const fs = require("fs");
const os = require("os");
const path = require("path");

const dir = path.join(os.tmpdir(), "lou-node-fs-fixture");
fs.rmSync(dir, { recursive: true, force: true });
fs.mkdirSync(path.join(dir, "a", "b"), { recursive: true });
console.log(fs.statSync(dir).isDirectory(), fs.statSync(path.join(dir, "a", "b")).isDirectory());

const textFile = path.join(dir, "text.txt");
fs.writeFileSync(textFile, "hello");
fs.appendFileSync(textFile, " world");
console.log(fs.readFileSync(textFile, "utf8"));
console.log(fs.readFileSync(textFile, { encoding: "hex" }));

const binFile = path.join(dir, "bin.dat");
fs.writeFileSync(binFile, Buffer.from([0, 1, 255]));
const binary = fs.readFileSync(binFile);
console.log(Buffer.isBuffer(binary), binary.length, binary[2]);

const viewFile = path.join(dir, "view.dat");
const raw = new Uint8Array([7, 8, 9, 10]);
fs.writeFileSync(viewFile, raw.subarray(1, 3));
const viewBytes = fs.readFileSync(viewFile);
console.log(viewBytes.length, viewBytes[0], viewBytes[1]);

fs.copyFileSync(textFile, path.join(dir, "copy.txt"));
fs.renameSync(path.join(dir, "copy.txt"), path.join(dir, "moved.txt"));
console.log(fs.existsSync(path.join(dir, "copy.txt")), fs.readFileSync(path.join(dir, "moved.txt"), "utf8"));
console.log(fs.readdirSync(dir).sort().join(","));
console.log(fs.realpathSync(textFile).endsWith("text.txt"));
console.log(fs.constants.F_OK, fs.constants.R_OK, fs.constants.W_OK, fs.constants.X_OK);
const st = fs.statSync(textFile);
console.log(st.isFile(), st.isDirectory(), st.size, st.mtimeMs > 0, (st.mode & 0o777).toString(8));

try { fs.readFileSync(path.join(dir, "missing.txt")); } catch (e) { console.log(e.name, e.code, typeof e.errno, e.syscall, path.basename(e.path)); }
try { fs.mkdirSync(path.join(dir, "a")); } catch (e) { console.log(e.code); }
try { fs.unlinkSync(path.join(dir, "a")); } catch (e) { console.log(e.code); }
try { fs.rmSync(path.join(dir, "a")); } catch (e) { console.log(e.code === "EISDIR" || e.code === "ERR_FS_EISDIR"); }

fs.rmSync(dir, { recursive: true, force: true });
console.log(fs.existsSync(dir));