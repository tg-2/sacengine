// Runs the engine. The page (main.js) sends the picked files and the input, and plays the sound.
"use strict";
importScripts("gl.js", "al.js", "wasi.js", "zerotier.js");
let instance = null, canvas = null, running = false, GL = null, frames = 0, pending = [];
const memory = () => instance.exports.memory;
const post = (type, data, transfer) => postMessage([type, data], transfer || []);
let relative = false, relativeSent = false;
let sound = []; let soundTransfer = [];
const flushSound = () => { if (!sound.length) return; postMessage(["audio", sound], soundTransfer); sound = []; soundTransfer = []; };

// WebSockets for websocket_.d
const sockets = [];
let socketURL = null;
const web = {
	set_window_size() { }, // (the page decides)
	create_context: () => GL.create(canvas) ? 1 : 0,
	set_relative_mouse(r) { relative = !!r; }, // (sent after the frame: the engine can switch it on and off in one frame, e.g. between the main menu and the lobby)
	set_text_input: a => post("textInput", !!a),
	main_loop_started() { running = true; },
	quit() { running = false; flushSound(); post("quit"); },
	ws_connect(p, n, port) {
		const host = new TextDecoder().decode(new Uint8Array(memory().buffer).slice(p >>> 0, (p >>> 0) + n));
		const secure = self.location.protocol === "https:" || port === 443; // port 443 (e.g. an HTTPS tunnel) needs wss even if the page is on http:
		const url = socketURL ? socketURL.replace("{host}", host).replace("{port}", port) : `${secure ? "wss" : "ws"}://${host}:${port}/`;
		try {
			const s = new WebSocket(url, "binary"), o = { socket: s, received: [], state: 0 }; s.binaryType = "arraybuffer";
			s.onopen = () => { o.state = 1; }; s.onclose = s.onerror = () => { o.state = 2; }; s.onmessage = e => { if (e.data.byteLength) o.received.push(new Uint8Array(e.data)); };
			return sockets.push(o) - 1;
		} catch (e) { console.error(e); return -1; }
	},
	ws_state: id => sockets[id] ? sockets[id].state === 2 && sockets[id].received.length ? 1 : sockets[id].state : 2,
	ws_receive(id, p, n) {
		const o = sockets[id]; if (!o) return 0; if (!n) return 0; if (!o.received.length) return o.state === 2 ? 0 : -1;
		const heap = new Uint8Array(memory().buffer); let done = 0;
		while (done < n && o.received.length) { const d = o.received[0], k = Math.min(n - done, d.length); heap.set(d.subarray(0, k), (p >>> 0) + done); done += k; if (k === d.length) o.received.shift(); else o.received[0] = d.subarray(k); }
		return done;
	},
	ws_send(id, p, n) { const o = sockets[id]; if (!o || o.state === 2) return -2; if (o.state === 0 || o.socket.bufferedAmount > 1 << 22) return -1; if (n) o.socket.send(new Uint8Array(memory().buffer).slice(p >>> 0, (p >>> 0) + n)); return n; },
	ws_close(id) { const o = sockets[id]; if (!o) return; sockets[id] = null; o.socket.close(); },
};

const input = {
	resize(w, h) { canvas.width = w; canvas.height = h; instance.exports.web_window(w, h); },
	focus(f) { instance.exports.web_focus(f ? 1 : 0); },
	key(down, code, repeat) { instance.exports.web_key(down, code, repeat); },
	text(c) { instance.exports.web_text(c); },
	move(x, y, dx, dy) { instance.exports.web_mouse_move(x, y, dx, dy); },
	button(down, b, x, y) { instance.exports.web_mouse_button(down, b, x, y); },
	wheel(x, y) { instance.exports.web_wheel(x, y); },
	clipboard(text) { const b = new TextEncoder().encode(text), p = instance.exports.web_alloc(b.length + 1); new Uint8Array(memory().buffer).set(b, p >>> 0); instance.exports.web_clipboard(p, b.length); instance.exports.web_free(p); },
};
function failed(e) { running = false; flushSound(); console.error(e); post("failed", String(e && e.stack || e)); }
let last = 0, busy = 0;
function frame() {
	if (!running) return;
	requestAnimationFrame(frame);
	const t = performance.now();
	try {
		for (const [name, a] of pending) input[name](...a);
		pending = [];
		if (!instance.exports.web_frame()) return;
	} catch (e) { return failed(e); }
	if (relative !== relativeSent) { relativeSent = relative; post("relative", relative); }
	flushSound(); frames++; busy += performance.now() - t;
	if (t - last > 1000) { post("status", { fps: frames * 1000 / (t - last), ms: busy / frames, memory: memory().buffer.byteLength, problems: GL.problems.length }); last = t; frames = 0; busy = 0; }
}
onmessage = async ({ data: [type, data] }) => {
	if (type === "input") { pending.push(data); return; }
	if (type !== "start") return;
	canvas = data.canvas; canvas.width = data.width; canvas.height = data.height; socketURL = data.socketURL;
	GL = makeGL(memory, n => instance.exports.web_alloc(n), p => instance.exports.web_free(p), data.debug);
	const al = makeAL(memory, (c, transfer) => { sound.push(c); if (transfer) soundTransfer.push(...transfer); if (sound.length > 500) flushSound(); });
	const wasi = makeWASI({ memory, args: ["sacengine", ...data.args], print: (l, error) => post("print", [l, error]), persist: (path, content) => post("persist", [path, content]) });
	for (const [path, file] of data.files) wasi.addFile(path, file);
	for (const [path] of data.saved) if (path.endsWith("/")) wasi.addDir(path.slice(0, -1));
	for (const [path, content] of data.saved) if (!path.endsWith("/")) wasi.addFile(path, content, true);
	const zt = makeZeroTier({ memory, readFolder: wasi.readFolder, saveFile: wasi.saveFile, print: (l, error) => post("print", [l, error]) });
	try {
		const url = "sacengine.wasm", response = await fetch(url); if (!response.ok) throw new Error("cannot load " + url);
		const module = await WebAssembly.compileStreaming(response).catch(async () => WebAssembly.compile(await (await fetch(url)).arrayBuffer()));
		const imports = { wasi_snapshot_preview1: wasi.imports, gl: GL.imports, al, web, zt };
		for (const i of WebAssembly.Module.imports(module)) if (!(imports[i.module] ||= {})[i.name]) { console.warn("missing import", i.module, i.name); imports[i.module][i.name] = () => { throw new Error("not available: " + i.name); }; }
		instance = await WebAssembly.instantiate(module, imports);
		post("loaded");
		instance.exports._start();
		post("quit");
	} catch (e) {
		if (running && e instanceof WebAssembly.RuntimeError) { // (the main loop has started, see web_run_main_loop)
			instance.exports.web_window(canvas.width, canvas.height);
			post("running"); last = performance.now(); requestAnimationFrame(frame);
		} else if (e.exitCode === 0) post("quit"); else failed(e);
	}
};
self.engine = { get GL() { return GL; }, get instance() { return instance; } };
