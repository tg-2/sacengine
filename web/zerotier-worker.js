// Runs the ZeroTier node (zerotier.wasm, see zerotier/zerotier.cpp) beside the engine, so that connections stay alive while the engine
// loads a map. Its packets go to a relay over a WebSocket, with the protocol of ZeroTier's own TCP relay. See zerotier.js for the messages.
"use strict";
importScripts("wasi.js");
let zt = null, files = null, folder = "", relay = "", networkID = 0n, events = [], failure = null, inbox = [];
const memory = () => zt.memory, bytes = () => new Uint8Array(zt.memory.buffer);
const copy = (p, n) => bytes().slice(p >>> 0, (p >>> 0) + n);
const event = (...e) => { events.push(e); };
function flush() {
	if (outgoing.length) sendOutgoing();
	if (!events.length) return;
	const all = events; events = [];
	postMessage(all, all.flatMap(e => e.filter(d => d instanceof Uint8Array).map(d => d.buffer)));
}
const print = (line, error) => event("print", "zerotier: " + line, !!error);

// ---- relay ----
// packets in both directions: 17 03 03, length (2 bytes), 4, IPv4 address, port (2 bytes), data. After a lost connection, sacserver
// sends a greeting (length 4) if this node still has the same UDP port (zerotierrelay.d). Otherwise the node starts again.
const HELLO = new Uint8Array([0x17, 3, 3, 0, 4, 1, 12, 0, 0]), MAX_WAITING = 1 << 19;
const session = [...crypto.getRandomValues(new Uint8Array(16))].map(b => b.toString(16).padStart(2, "0")).join("");
let socket = null, connected = false, lost = false, checking = null, delay = 1000, received = new Uint8Array(0), outgoing = [], outgoingSize = 0, complained = false, relayReady = null;
const relayFound = new Promise(resolve => { relayReady = resolve; });
function connect() {
	received = new Uint8Array(0); connected = false;
	const retry = () => { if (socket !== s) return; socket = null; connected = false; lost = true; clearTimeout(checking); if (!complained) { print("no connection to the relay " + relay + ", trying again", true); complained = true; } setTimeout(connect, delay); delay = Math.min(delay * 2, 15000); flush(); };
	let s = null;
	try { s = new WebSocket(relay + (relay.includes("?") ? "&" : "?") + "session=" + session, "binary"); } catch (e) { print(String(e), true); return flush(); } // (e.g. ws from a page with https)
	socket = s; s.binaryType = "arraybuffer";
	s.onopen = () => { connected = true; s.send(HELLO); relayReady(); if (lost && zt) checking = setTimeout(() => guard(renew), 2000); if (complained) print("connected to the relay"); complained = false; delay = 1000; };
	s.onclose = retry;
	s.onmessage = e => { guard(() => receive(new Uint8Array(e.data))); };
}
function renew() { clearTimeout(checking); if (!lost) return; lost = false; print("new connection"); zt.zt_renew(); }
function receive(data) {
	if (received.length) { const all = new Uint8Array(received.length + data.length); all.set(received); all.set(data, received.length); data = all; }
	let i = 0;
	while (data.length - i >= 5) {
		const n = data[i + 3] << 8 | data[i + 4]; if (data.length - i < 5 + n) break;
		if (n === 4 && lost) { lost = false; clearTimeout(checking); }
		if (n > 7 && data[i + 5] === 4) withBytes(data.subarray(i + 12, i + 5 + n), (p, size) => zt.zt_wire(data[i + 6] | data[i + 7] << 8 | data[i + 8] << 16 | data[i + 9] << 24, data[i + 10] << 8 | data[i + 11], p, size));
		i += 5 + n;
	}
	received = data.slice(i);
}
function sendOutgoing() {
	const all = new Uint8Array(outgoingSize); let i = 0; for (const d of outgoing) { all.set(d, i); i += d.length; }
	outgoing = []; outgoingSize = 0;
	if (connected && socket.bufferedAmount < MAX_WAITING) socket.send(all); // (otherwise lost, as with UDP)
}

// ---- node ----
function withBytes(data, f) { const p = zt.zt_alloc(data.length); bytes().set(data, p >>> 0); try { return f(p, data.length); } finally { zt.zt_free(p); } }
const hex = (id, digits) => id.toString(16).padStart(digits, "0");
function stateFile(type, id) { // (names as in the identity folder of the other versions, so that it can be copied)
	id = BigInt.asUintN(64, id);
	switch (type) {
		case 1: return "identity.public"; case 2: return "identity.secret"; case 3: return "roots"; // (ZT_StateObjectType)
		case 6: return "networks.d/" + hex(id, 16) + ".conf";
		default: return null;
	}
}
const STATUS = ["waiting for the network", null, "no access: the owner of the network has to authorize this node", "the network does not exist", "error of the network port", "ZeroTier is too old for this network", "this network needs a login"];
let status = null;
const imports = {
	wire(ip, port, p, n) {
		const d = new Uint8Array(12 + n), size = 7 + n; d.set([0x17, 3, 3, size >> 8, size & 255, 4, ip & 255, ip >> 8 & 255, ip >> 16 & 255, ip >>> 24, port >> 8, port & 255]);
		d.set(bytes().subarray(p >>> 0, (p >>> 0) + n), 12); outgoing.push(d); outgoingSize += d.length;
	},
	state_put(type, id, p, n) { const f = stateFile(type, id); if (!f) return; if (n < 0) { files.delete(f); event("file", f, null); } else { const d = copy(p, n), old = files.get(f); if (old && old.length === d.length && old.every((b, i) => b === d[i])) return; files.set(f, d); event("file", f, d.slice()); } },
	state_get(type, id, p, max) { const f = stateFile(type, id), d = f && files.get(f); if (!d || d.length > max) return -1; bytes().set(d, p >>> 0); return d.length; },
	online(state) { event("online", state === 1); if (state === -1) print("the identity is already used by another computer", true); },
	network(state, ip, prefix, mtu, broadcast) {
		if (state !== status) { status = state; if (STATUS[state]) print(STATUS[state], state > 1); }
		event("network", state === 1, ip >>> 0, prefix, mtu, broadcast);
	},
	connected: id => event("connected", id), accepted: (listener, id, ip, port) => event("accepted", listener, id, ip >>> 0, port),
	received: (id, p, n) => event("received", id, copy(p, n)), datagram: (id, ip, port, p, n) => event("datagram", id, ip >>> 0, port, copy(p, n)),
	written: (id, n) => event("written", id, n), closed: (id, error) => event("closed", id, error),
};
const commands = {
	join(id) { networkID = id; if (!zt.zt_join(id)) print("cannot join the network", true); },
	connect(id, ip, port) { if (!zt.zt_connect(id, ip, port)) event("closed", id, -4); },
	listen(id, port) { if (!zt.zt_listen(id, port)) { print("cannot listen on port " + port, true); event("closed", id, -8); } },
	udp(id, port) { if (!zt.zt_udp(id, port)) { print("cannot use UDP port " + port, true); event("closed", id, -8); } },
	write(id, data) { withBytes(data, (p, n) => zt.zt_write(id, p, n)); },
	sendTo(id, ip, port, data) { withBytes(data, (p, n) => zt.zt_send_to(id, ip, port, p, n)); },
	taken(id, n) { zt.zt_taken(id, n); }, close(id) { zt.zt_close(id); },
};
function guard(f) { // (after a crash the node does nothing anymore)
	if (failure) return;
	try { f(); } catch (e) { failure = e; console.error(e); print("the node has stopped: " + (e && e.stack || e), true); event("failed"); if (socket) { const s = socket; socket = null; s.close(); } }
	flush();
}
async function start(data) {
	relay = data.relay; folder = data.folder; files = new Map(data.files);
	// two nodes with the same identity (e.g. in two tabs) disturb each other
	if (navigator.locks) navigator.locks.request("sacengine-zerotier/" + folder, { ifAvailable: true }, lock => { if (lock) return new Promise(() => { }); print("another tab uses the identity in " + folder + ", choose another folder with --zerotier-identity", true); flush(); }).catch(() => { });
	const wasi = makeWASI({ memory, args: ["zerotier"], print, persist: () => { } });
	const response = await fetch("zerotier.wasm"); if (!response.ok) throw new Error("zerotier.wasm is not on the server");
	const { instance } = await WebAssembly.instantiate(await response.arrayBuffer(), { wasi_snapshot_preview1: wasi.imports, zt: imports });
	zt = instance.exports; zt._initialize();
	connect();
	flush(); await relayFound; // (the first packets of the node would be lost, and it only tries again after some seconds)
	const id = zt.zt_start(); if (!id) throw new Error("the node cannot start");
	event("started", BigInt.asUintN(64, id)); lost = false;
	setInterval(() => guard(() => zt.zt_step()), 50);
	const waiting = inbox; inbox = null; guard(() => { for (const [name, ...a] of waiting) commands[name](...a); zt.zt_step(); });
}
onmessage = ({ data }) => {
	if (data[0] === "start") { start(data[1]).catch(e => { failure = e; print(String(e && e.message || e), true); event("failed"); flush(); }); return; }
	if (inbox) { inbox.push(data); return; }
	guard(() => commands[data[0]](...data.slice(1)));
};
