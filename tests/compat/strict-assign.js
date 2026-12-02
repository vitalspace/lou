"use strict";
try { eval("eval = 1"); } catch (e) { console.log("eval", e.name); }
try { eval("arguments = 1"); } catch (e) { console.log("arguments", e.name); }
try { eval("++eval"); } catch (e) { console.log("inc", e.name); }
try { eval("try {} catch (eval) {}"); } catch (e) { console.log("catch", e.name); }
try { eval("function f(eval) {}"); } catch (e) { console.log("param", e.name); }
try { eval("var arguments"); } catch (e) { console.log("var", e.name); }
