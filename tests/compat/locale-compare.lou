const pairs = [["a","A"],["a","b"],["e","é"],["resume","résumé"],["a10","a2"],["a-b","ab"],["ä","z"]];
const options = [undefined,{sensitivity:"base"},{sensitivity:"accent"},{sensitivity:"case"},{sensitivity:"variant"},{numeric:true},{ignorePunctuation:true}];
for (const o of options) {
  console.log(JSON.stringify(o), pairs.map(([x,y]) => Math.sign(x.localeCompare(y, "en-US", o))).join(","));
}
