function show(s, r, l) { try { console.log(JSON.stringify(s.split(r, l))); } catch (e) { console.log(e.name); } }
show("a1b2c", /(\d)/);
show("a1b", /(\d)(x)?/);
show("ab", /(?:)/);
show("", /(?:)/);
show("abc", /x?/);
show("a1b2c", /(\d)/, 3);
show("a1b2c", /(\d)/, 0);
show("a1b2c", /(\d)/, 1);
show("a/b/c", "/");
show("abc", /b/);
show("abc", /(b)/);
show("a1b2", /(\d)/g);
show("", /,/);
show("", /(?:)/);
show("", /x/);
