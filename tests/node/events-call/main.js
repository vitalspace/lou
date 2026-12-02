const { EventEmitter } = require("events");
const emitter = EventEmitter();
const listener = function () {};
emitter.on("x", listener);
console.log(emitter.listenerCount("x"), typeof emitter.on);
try {
  emitter.emit("error", "plain");
} catch (err) {
  console.log(err.name, err.message, err.err);
}