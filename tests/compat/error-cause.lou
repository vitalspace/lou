// Error cause option, Error.isError, and AggregateError.
const e1 = new Error("boom", { cause: 42 });
console.log("cause: " + e1.cause);
console.log("cause keys: " + JSON.stringify(Object.keys(e1)));
console.log("cause desc: " + JSON.stringify(Object.getOwnPropertyDescriptor(e1, "cause")));
console.log("message desc: " + JSON.stringify(Object.getOwnPropertyDescriptor(e1, "message")));
console.log("error keys: " + JSON.stringify(Object.keys(new Error("x"))));

const e2 = new TypeError("bad", { cause: "why" });
console.log("type cause: " + e2.cause + " name=" + e2.name);
console.log("no cause: " + new Error("x").cause);
console.log("empty opts cause: " + new Error("x", {}).cause);
console.log("undef cause: " + new Error("x", { cause: undefined }).cause);

console.log("isError: " + Error.isError(new Error()) + "," + Error.isError(new TypeError()) + "," +
  Error.isError(new AggregateError([])) + "," + Error.isError({}) + "," + Error.isError(null) + "," +
  Error.isError(undefined) + "," + Error.isError("x") + "," + Error.isError(Symbol("s")));
console.log("isError len/name: " + Error.isError.length + "/" + Error.isError.name);
console.log("isError typeof: " + typeof Error.isError);

const agg = new AggregateError([new Error("a"), new TypeError("b")], "many");
console.log("agg typeof: " + typeof AggregateError);
console.log("agg name/len: " + AggregateError.name + "/" + AggregateError.length);
console.log("agg errors: " + agg.errors.length + "," + agg.errors[0].message + "," + agg.errors[1].name);
console.log("agg message: " + agg.message);
console.log("agg keys: " + JSON.stringify(Object.keys(agg)));
console.log("agg errors desc: " + JSON.stringify(Object.getOwnPropertyDescriptor(agg, "errors")));
console.log("agg instanceof Error: " + (agg instanceof Error));
console.log("agg instanceof AggregateError: " + (agg instanceof AggregateError));
console.log("agg proto: " + (Object.getPrototypeOf(agg) === AggregateError.prototype));
console.log("agg proto chain: " + (Object.getPrototypeOf(AggregateError.prototype) === Error.prototype));
console.log("agg toString: " + agg.toString());

const aggStr = new AggregateError("ab");
console.log("agg string errors: " + aggStr.errors.length + "," + aggStr.errors[0] + "," + aggStr.errors[1]);

const aggCause = new AggregateError([], "with cause", { cause: e1 });
console.log("agg cause: " + aggCause.cause.message);

try { new AggregateError(42); } catch (e) { console.log("agg non-iterable throws: " + e.constructor.name); }
try { new AggregateError(); } catch (e) { console.log("agg missing throws: " + e.constructor.name); }
