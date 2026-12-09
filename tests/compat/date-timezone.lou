// Date local-time behavior — depends on the system zone (TZ env or
// /etc/localtime), so every value here is derived from the zone both
// engines share. The parenthesized zone name in toString() is ICU
// version-dependent, so only the part before it is compared.

const d = new Date(0);
console.log(d.getHours(), d.getTimezoneOffset());
console.log(d.toString().split(" (")[0]);
console.log(d.toDateString());
console.log(d.toTimeString().split(" (")[0]);

// Local constructor components and zone-less ISO parsing are local time.
const local = new Date(2024, 0, 15, 10, 30, 0);
console.log(local.toISOString());
console.log(new Date("2024-01-15T10:30:00").toISOString());
// Explicit Z and date-only forms are UTC.
console.log(new Date("2024-01-15T10:30:00Z").toISOString());
console.log(new Date("2024-01-15").toISOString());

// UTC setters stay in UTC.
const su = new Date(Date.UTC(2024, 0, 15, 10, 30, 0));
su.setUTCHours(5);
console.log(su.toISOString());

// Local setters round-trip through local components.
const sl = new Date(Date.UTC(2024, 0, 15, 10, 30, 0));
sl.setHours(5);
console.log(sl.getHours(), sl.getTimezoneOffset());

// DST edges: a spring-forward gap wall time and a fall-back ambiguous
// wall time, constructed from local components. In zones without DST
// these are ordinary times; both engines must still agree.
const gap = new Date(2024, 2, 31, 2, 30, 0);
console.log(gap.getHours(), gap.toISOString());
const amb = new Date(2024, 9, 27, 2, 30, 0);
console.log(amb.getHours(), amb.toISOString());

console.log(typeof d.getTimezoneOffset());
