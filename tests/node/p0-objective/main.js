const path = require("path");
const fs = require("fs");
const os = require("os");
const { EventEmitter } = require("events");
const pkg = require("./package.json");

const file = path.join(__dirname, "data", "input.txt");
const text = fs.readFileSync(file, "utf8");
const emitter = new EventEmitter();
emitter.on("ready", (value) => console.log(value, pkg.name, os.platform()));
emitter.emit("ready", text.trim());