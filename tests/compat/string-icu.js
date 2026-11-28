console.log("ä".localeCompare("z", "de"));
console.log("a".localeCompare("ä", "de"));
console.log("z".localeCompare("ä", "de"));
console.log("é".normalize("NFD") === "e\u0301");
console.log("e\u0301".normalize("NFC") === "é");
console.log("I".toLocaleLowerCase("tr"));
console.log("i".toLocaleUpperCase("tr"));
console.log("ß".toLocaleUpperCase("de"));
console.log("Σ".toLocaleLowerCase("el"));