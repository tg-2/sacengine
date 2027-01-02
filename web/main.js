// The page: picks the files, forwards input to the engine (worker.js), plays its sounds and stores its files.
"use strict";
const $ = id => document.getElementById(id), query = new URLSearchParams(location.search);
let canvas = $("canvas"), canvasTransferred = false;
let worker = null, audio = null, picked = [], running = false, relative = false;

// ---- files written by the engine (settings, recordings): IndexedDB ----
const database = new Promise(resolve => {
	try {
		const r = indexedDB.open("sacengine", 1);
		r.onupgradeneeded = () => r.result.createObjectStore("files");
		r.onsuccess = () => resolve(r.result); r.onerror = () => resolve(null);
	} catch (e) { resolve(null); }
});
async function savedFiles() {
	const db = await database; if (!db) return [];
	return new Promise(resolve => {
		const result = [], r = db.transaction("files").objectStore("files").openCursor();
		r.onsuccess = () => { const c = r.result; if (c) { result.push([c.key, c.value]); c.continue(); } else resolve(result); }; r.onerror = () => resolve(result);
	});
}
async function persist(path, content) {
	const db = await database; if (!db) return;
	const store = db.transaction("files", "readwrite").objectStore("files"); if (content) store.put(content, path); else store.delete(path);
}

// ---- files of the game ----
// where the engine expects a file: names in data in lower case (except Daniel.wad), local as data/local
function enginePath(path) {
	let parts = path.split("/"), low = parts.map(p => p.toLowerCase());
	if (["lokal", "local"].includes(low[0])) { parts = ["data", "local", ...parts.slice(1)]; low = parts.map(p => p.toLowerCase()); }
	if (low[0] === "data" && low[1] === "lokal") { parts[1] = "local"; low[1] = "local"; }
	if (low[0] === "data") return low.map(p => p === "daniel.wad" ? "Daniel.wad" : p).join("/");
	if (["maps", "fonts", "languages", "extracted"].includes(low[0]) || parts.length === 1 && /^(settings|hotkeys)\.txt$/.test(low[0])) return [low[0], ...parts.slice(1)].join("/");
	return null;
}
function useFiles(list) { // [[path relative to the picked folder, File]]
	const files = new Map(), folder = list.map(([p]) => p.split("/")).find(p => p.length > 1 && p[p.length - 2].toLowerCase() === "data" && p[p.length - 1].toLowerCase() === "main.wad");
	const prefix = folder ? folder.slice(0, -2).join("/") : null;
	if (prefix !== null) for (const [path, file] of list) {
		if (prefix && !path.startsWith(prefix + "/")) continue;
		const p = enginePath(prefix ? path.slice(prefix.length + 1) : path);
		if (p && (!files.has(p.toLowerCase()) || /^data\//i.test(path.slice(prefix.length ? prefix.length + 1 : 0)))) files.set(p.toLowerCase(), [p, file]);
	}
	picked = [...files.values()];
	const maps = picked.filter(([p]) => /^maps\/.*\.sc[ps]$/i.test(p)).length, sounds = files.has("data/local/sfx_english.wad");
	$("found").className = picked.length ? "" : "error";
	$("found").textContent = picked.length ? `Found the game: ${maps} maps${sounds ? "" : ", no speech (Lokal/Sfx_english.wad)"}.` : "This folder does not contain data/main.wad. Choose the folder where Sacrifice is installed.";
	$("start").disabled = !picked.length;
}
$("pick").onclick = () => $("files").click();
$("files").onchange = () => useFiles([...$("files").files].map(f => [f.webkitRelativePath.split("/").slice(1).join("/"), f]));

function print(line, error) {
	(error ? console.warn : console.log)(line);
	const log = $("log"); log.textContent = (log.textContent + line + "\n").slice(-6000); log.scrollTop = log.scrollHeight;
}
function message(text, error) { $("message").textContent = text; $("message").className = error ? "error" : ""; }

const size = () => { const r = window.devicePixelRatio || 1; return [Math.max(1, Math.round(innerWidth * r)), Math.max(1, Math.round(innerHeight * r))]; };
async function start() {
	if (worker) { worker.terminate(); worker = null; } // a new game gets a clean WASM instance (the previous worker is stopped)
	held.clear(); relative = lockDeferred = edgeDrag = false;
	$("setup").hidden = true; message("Loading. This can take a minute.");
	try { localStorage.setItem("options", $("options").value); } catch (e) { }
	audio = makeAudio(); audio.context.resume();
	const [width, height] = size(), files = [...picked];
	// FreeType fonts: prefer fonts/ from the picked game folder (also data/fonts/), then a fonts/ subfolder
	// next to index.html on the server. If a font is unavailable, leave it out so the bitmap font is used.
	for (const f of ["verdana.ttf", "bookA.ttf", "elgar.ttf"]) {
		const dest = "fonts/" + f, dl = dest.toLowerCase();
		const hit = files.findIndex(([p]) => { const pl = p.toLowerCase(); return pl === dl || pl === "data/" + dl; });
		let source = null;
		if (hit >= 0) {
			const [p, file] = files.splice(hit, 1)[0]; // canonical path so the engine's lowercase name matches
			files.push([dest, file]); source = "picked folder (" + p + ")";
		} else {
			const r = await fetch(dest).catch(() => null);
			if (r && r.ok) { files.push([dest, await r.blob()]); source = dest + " on server"; }
		}
		// print("font " + dest + ": " + (source || "not found, using bitmap font"), !source);
	}
	const list = await fetch("languages/list").then(r => r.ok ? r.text() : "").catch(() => "");
	for (const f of list.split("\n").map(s => s.trim()).filter(s => /^[^\/\\]+\.txt$/.test(s))) if (!picked.some(([p]) => p.toLowerCase() === "languages/" + f.toLowerCase())) { // (translations of the engine's own texts)
		const r = await fetch("languages/" + encodeURIComponent(f)).catch(() => null); if (r && r.ok) files.push(["languages/" + f, await r.blob()]);
	}
	const args = $("options").value.split("\n").map(s => s.trim()).filter(s => s && !s.startsWith("#"));
	worker = new Worker("worker.js");
	worker.onerror = e => { message("The engine stopped: " + e.message, true); };
	worker.onmessage = ({ data: [type, data] }) => {
		if (type === "audio") { for (const c of data) audio.run(c); }
		else if (type === "print") print(...data);
		else if (type === "persist") persist(...data);
		else if (type === "running") { running = true; $("panel").hidden = true; canvas.focus(); }
		else if (type === "relative") setRelative(data);
		else if (type === "status") { window.engineStatus = data; if (query.has("debug")) { $("status").hidden = false; $("status").textContent = `${data.fps.toFixed(0)} fps, ${data.ms.toFixed(1)} ms, ${(data.memory / 1048576).toFixed(0)} MB${data.problems ? `, ${data.problems} GL problems` : ""}`; } }
		else if (type === "quit" || type === "failed") {
			running = false; relative = lockDeferred = edgeDrag = false; if (document.pointerLockElement) document.exitPointerLock(); if (document.fullscreenElement) document.exitFullscreen(); audio.context.close(); $("panel").hidden = false; canvas.style.cursor = "auto";
			$("setup").hidden = false; $("start").disabled = !picked.length;
			message(type === "quit" ? "The game has ended. Click Start to play again." : "The engine stopped because of an error:\n" + data, type === "failed");
		}
	};
	if (canvasTransferred) { // an OffscreenCanvas can only be transferred once: give the new worker a fresh canvas
		const next = canvas.cloneNode(false); next.style.cursor = ""; // clone keeps id, tabindex and size
		canvas.replaceWith(next); canvas = next; attachCanvasEvents();
	}
	canvasTransferred = true;
	const offscreen = canvas.transferControlToOffscreen();
	worker.postMessage(["start", { canvas: offscreen, width, height, files, saved: await savedFiles(), args, debug: query.get("debug") === "gl", socketURL: query.get("socket") }], [offscreen]);
}
$("start").onclick = () => {
	if ($("options").value.split("\n").some(s => s.trim() === "--fullscreen")) enterFullscreen(); // (synchronous click: allowed by browser user activation)
	start().catch(e => message(String(e), true));
};

// ---- input ----
const send = (name, ...a) => { if (running) worker.postMessage(["input", [name, a]]); };
addEventListener("resize", () => send("resize", ...size()));
document.addEventListener("fullscreenchange", () => send("resize", ...size()));
addEventListener("focus", () => send("focus", true)); addEventListener("blur", () => { send("focus", false); for (const k of held) send("key", 0, k, 0); held.clear(); });
const scancodes = { Enter: 40, Escape: 41, Backspace: 42, Tab: 43, Space: 44, Minus: 45, Equal: 46, BracketLeft: 47, BracketRight: 48, Backslash: 49, Semicolon: 51, Quote: 52, Backquote: 53, Comma: 54, Period: 55, Slash: 56, CapsLock: 57,
	PrintScreen: 70, ScrollLock: 71, Pause: 72, Insert: 73, Home: 74, PageUp: 75, Delete: 76, End: 77, PageDown: 78, ArrowRight: 79, ArrowLeft: 80, ArrowDown: 81, ArrowUp: 82, NumLock: 83, NumpadDivide: 84, NumpadMultiply: 85, NumpadSubtract: 86, NumpadAdd: 87, NumpadEnter: 88, NumpadDecimal: 99, IntlBackslash: 100, ContextMenu: 101,
	ControlLeft: 224, ShiftLeft: 225, AltLeft: 226, MetaLeft: 227, ControlRight: 228, ShiftRight: 229, AltRight: 230, MetaRight: 231 };
for (let i = 0; i < 26; i++) scancodes["Key" + String.fromCharCode(65 + i)] = 4 + i;
for (let i = 1; i <= 10; i++) { scancodes["Digit" + i % 10] = 29 + i; scancodes["Numpad" + i % 10] = 88 + i; }
for (let i = 1; i <= 12; i++) scancodes["F" + i] = 57 + i;
const held = new Set();
addEventListener("keydown", e => {
	if (!running) return;
	const code = scancodes[e.code];
	if ((e.ctrlKey || e.altKey) && e.code === "Enter") { e.preventDefault(); fullscreen(); return; }
	if (!["F5", "F11", "F12"].includes(e.code)) e.preventDefault();
	const press = () => { if (code) { held.add(code); send("key", 1, code, e.repeat ? 1 : 0); } if ([...e.key].length === 1 && !(e.ctrlKey && !e.altKey) && !e.metaKey) send("text", e.key.codePointAt(0)); };
	if (e.ctrlKey && e.code === "KeyV" && navigator.clipboard) navigator.clipboard.readText().then(t => send("clipboard", t), () => { }).then(press); else press();
});
addEventListener("keyup", e => { const code = scancodes[e.code]; if (running && code) { e.preventDefault(); held.delete(code); send("key", 0, code, 0); } });
const position = e => { // (with display scaling, the last position that the browser reports is before the last pixel, but the view scrolls only there)
	const r = canvas.getBoundingClientRect(), [w, h] = size(), k = w / r.width, last = devicePixelRatio % 1 ? 3 : 1, pixel = (at, page, pixels) => at >= page - last ? pixels - 1 : Math.floor(at * k);
	return [pixel(e.clientX - r.left, innerWidth, w), pixel(e.clientY - r.top, innerHeight, h)];
};
let where = [0, 0];
const buttons = { 0: 1, 1: 2, 2: 3, 3: 4, 4: 5 };
let wheel = 0;
function attachCanvasEvents() {
	canvas.addEventListener("mousemove", e => {
		const k = devicePixelRatio || 1; if (document.pointerLockElement !== canvas) { where = position(e); outside = false; }
		send("move", ...where, Math.round(e.movementX * k), Math.round(e.movementY * k));
		if (!lockDeferred) return;
		if (atEdge()) awaySince = 0;
		else if (!awaySince) awaySince = performance.now();
		else if (performance.now() - awaySince > 150) lockMouse(); // (still wanted away from the edge: not for the edge, e.g. an observer who looks around)
	});
	canvas.addEventListener("mouseleave", () => { outside = true; if (lockDeferred) lockMouse(); });
	canvas.addEventListener("mousedown", e => {
		e.preventDefault(); canvas.focus(); if (document.pointerLockElement !== canvas) where = position(e); send("button", 1, buttons[e.button], ...where);
		if (lockDeferred && (e.button === 1 || e.button === 0 && e.ctrlKey)) { lockMouse(); edgeDrag = true; } // (the camera is dragged)
	});
	canvas.addEventListener("wheel", e => { e.preventDefault(); wheel -= e.deltaY * [1, 33, 800][e.deltaMode] / 100; const n = Math.trunc(wheel); if (n) { wheel -= n; send("wheel", 0, n); } }, { passive: false });
	canvas.addEventListener("contextmenu", e => e.preventDefault());
}
attachCanvasEvents();
addEventListener("mouseup", e => {
	if (!running) return;
	if (document.pointerLockElement !== canvas) where = position(e);
	send("button", 0, buttons[e.button], ...where);
	if (edgeDrag) { edgeDrag = false; if (relative) { lockDeferred = true; awaySince = 0; if (document.pointerLockElement === canvas) document.exitPointerLock(); } }
	else if (relative && document.pointerLockElement !== canvas) setRelative(true);
});
// The engine turns the camera with the mouse: the cursor stays where it is. It also wants this while the cursor is at an edge (the view
// scrolls), but a locked cursor cannot move along the edge. So there the mouse is only locked once the cursor leaves the page.
let lockDeferred = false, awaySince = 0, outside = false, edgeDrag = false;
const atEdge = () => { const [w, h] = size(), last = Math.ceil(devicePixelRatio || 1) + 1; return where[0] <= 0 || where[1] <= 0 || where[0] >= w - last || where[1] >= h - last; };
function lockMouse() {
	lockDeferred = false;
	if (document.pointerLockElement !== canvas) { const p = canvas.requestPointerLock(); if (p) p.catch(() => { }); }
}
function setRelative(on) {
	relative = on; awaySince = 0; lockDeferred = on && atEdge() && !outside && document.pointerLockElement !== canvas;
	if (!on) { edgeDrag = false; if (document.pointerLockElement === canvas) document.exitPointerLock(); }
	else if (!lockDeferred) lockMouse();
}
document.addEventListener("pointerlockchange", () => { // (the browser answers a request later: the engine may not want the mouse anymore)
	if ((!relative || lockDeferred) && document.pointerLockElement) document.exitPointerLock();
});
function fullscreen() {
	if (document.fullscreenElement) document.exitFullscreen();
	else enterFullscreen();
}
function enterFullscreen() {
	if (document.fullscreenElement) return Promise.resolve();
	return document.documentElement.requestFullscreen().then(() => {
		if (navigator.keyboard && navigator.keyboard.lock) navigator.keyboard.lock().catch(() => { }); // (Esc and Ctrl+W reach the game)
	}).catch(() => {
		print("Fullscreen request was not allowed by the browser; press Ctrl+Return to enter fullscreen.", true);
	});
}
addEventListener("beforeunload", e => { if (running && !query.has("debug")) e.preventDefault(); });
try { $("options").value = localStorage.getItem("options") || ""; } catch (e) { }
