// The functions of libzt that are used by the engine (zerotier.d, network.d), on the side of the engine. The node runs in its own worker
// (zerotier-worker.js). Messages only arrive between two frames, so the state of the sockets is kept here and nothing blocks.
"use strict";
function makeZeroTier({ memory, readFolder, saveFile, print }) {
	const AF_INET = 2, OK = 0, ERR_SOCKET = -1, ERR_SERVICE = -2, ERR_ARG = -3;
	const EAGAIN = 11, ECONNRESET = 104, ENOTCONN = 128, ECONNREFUSED = 111, EINPROGRESS = 115;
	const POLLIN = 1, POLLOUT = 2, POLLERR = 4, POLLNVAL = 8, POLLHUP = 0x200;
	const SEND_BUFFER = 1 << 20, MAX_DATAGRAMS = 1024;
	let worker = null, relay = "", folder = "", online = false, nodeID = 0n, network = null;
	const sockets = new Map(); let nextFD = 1;
	const view = () => new DataView(memory().buffer), bytes = () => new Uint8Array(memory().buffer);
	const string = p => { const b = bytes(); let e = p >>>= 0; while (b[e]) e++; return new TextDecoder().decode(b.slice(p, e)); };
	const send = (...message) => { const last = message[message.length - 1]; worker.postMessage(message, last instanceof Uint8Array ? [last.buffer] : []); };
	const events = {
		print, file: (name, data) => saveFile(folder + "/" + name, data),
		started(id) { nodeID = id; }, online(state) { online = state; },
		failed() { online = false; network = null; for (const s of sockets.values()) fail(s, ECONNRESET); },
		network(ready, ip, prefix, mtu, broadcast) { network = { ready, ip, prefix, mtu, broadcast }; },
		connected(id) { const s = sockets.get(id); if (s) s.state = "open"; },
		accepted(listener, id, ip, port) {
			const s = sockets.get(listener); if (!s) return send("close", id);
			const socket = newSocket("tcp", "open"); socket.remote = [ip, port]; sockets.set(id, socket); s.accepted.push(id);
		},
		received(id, data) { const s = sockets.get(id); if (s) s.received.push(data); else send("taken", id, data.length); },
		datagram(id, ip, port, data) { const s = sockets.get(id); if (s && s.received.length < MAX_DATAGRAMS) s.received.push({ ip, port, data }); },
		written(id, n) { const s = sockets.get(id); if (s) s.unsent -= n; },
		closed(id, error) { const s = sockets.get(id); if (!s) return; if (error) fail(s, s.state === "connecting" ? ECONNREFUSED : ECONNRESET); else s.ended = true; },
	};
	const newSocket = (type, state) => ({ type, state, received: [], accepted: [], unsent: 0, ended: false, error: 0, port: 0 });
	const fail = (s, error) => { s.state = "failed"; s.error = error; };
	function readAddress(p) { p >>>= 0; const v = view(); return [v.getUint32(p + 4, true), v.getUint16(p + 2)]; }
	function writeAddress(p, size, ip, port) { p >>>= 0; if (!p) return; const v = view(); bytes().fill(0, p, p + 16); v.setUint8(p, 16); v.setUint8(p + 1, AF_INET); v.setUint16(p + 2, port); v.setUint32(p + 4, ip, true); if (size >>> 0) v.setUint32(size >>> 0, 16, true); }
	const dotted = ip => [ip & 255, ip >> 8 & 255, ip >> 16 & 255, ip >>> 24].join(".");
	function result(s, value, error) { s.error = error || 0; return value; }
	return {
		zts_web_relay(p) { // host[:port] (as --server) or an address with http, https, ws or wss
			let s = string(p).trim(); if (!s) { relay = ""; return; }
			if (!/^[a-z]+:\/\//i.test(s)) s = (self.location.protocol === "https:" ? "wss://" : "ws://") + (/:\d+(\/|$)/.test(s) ? s : s.replace(/^[^\/]*/, "$&:9117"));
			try { const url = new URL(s.replace(/^http/i, "ws")); if (url.pathname === "/") url.pathname = "/zerotier"; relay = url.href; } catch (e) { print("zerotier: bad relay address " + s, true); relay = ""; }
		},
		zts_init_from_storage(p) {
			if (worker) return ERR_SERVICE;
			if (!relay) { print("zerotier: browsers need a relay for ZeroTier (option --zerotier-relay)", true); return ERR_ARG; }
			folder = string(p).replace(/^\.?\/+|\/+$/g, ""); return OK;
		},
		zts_node_start() {
			worker = new Worker("zerotier-worker.js");
			worker.onmessage = ({ data }) => { for (const [name, ...a] of data) events[name](...a); };
			worker.onerror = e => { print("zerotier: " + e.message, true); events.failed(); };
			send("start", { relay, folder, files: readFolder(folder) }); return OK;
		},
		zts_node_stop() { if (worker) worker.terminate(); worker = null; events.failed(); return OK; },
		zts_node_is_online: () => online ? 1 : 0,
		zts_node_get_id: () => nodeID,
		zts_net_join(id) { send("join", BigInt.asUintN(64, id)); return OK; },
		zts_net_leave: () => ERR_SERVICE,
		zts_net_transport_is_ready: () => network && network.ready ? 1 : 0,
		zts_net_get_broadcast: () => network ? network.broadcast : 0,
		zts_net_get_mtu: () => network ? network.mtu : 0,
		zts_addr_is_assigned: (id, family) => family === AF_INET && network && network.ip ? 1 : 0,
		zts_addr_get(id, family, p) { if (family !== AF_INET || !network || !network.ip) return ERR_SERVICE; writeAddress(p, 0, network.ip, 0); return OK; },
		zts_addr_get_str(id, family, p, n) {
			if (family !== AF_INET || !network || !network.ip) return ERR_SERVICE;
			const text = new TextEncoder().encode(dotted(network.ip) + "\0"); if (text.length > n) return ERR_ARG; bytes().set(text, p >>> 0); return OK;
		},
		zts_util_ipstr_to_saddr(p, port, to, size) {
			const parts = string(p).trim().split("."); if (parts.length !== 4 || !parts.every(s => /^\d{1,3}$/.test(s) && +s < 256)) return ERR_ARG;
			writeAddress(to, size, (parts[0] | parts[1] << 8 | parts[2] << 16 | parts[3] << 24) >>> 0, port & 0xffff); return OK;
		},
		zts_bsd_socket(family, type) { if (!worker) return ERR_SERVICE; const fd = nextFD++; sockets.set(fd, newSocket(type === 2 ? "udp" : "tcp", "new")); return fd; },
		zts_set_blocking: fd => sockets.has(fd) ? OK : ERR_ARG, // (they never block)
		zts_bsd_setsockopt: fd => sockets.has(fd) ? OK : ERR_ARG, // (what network.d wants is always set, see zerotier.cpp)
		zts_bsd_getsockopt: () => ERR_ARG,
		zts_bsd_connect(fd, address) { const s = sockets.get(fd); if (!s || s.state !== "new") return ERR_ARG; s.state = "connecting"; send("connect", fd, ...readAddress(address)); return result(s, ERR_SOCKET, EINPROGRESS); },
		zts_bsd_bind(fd, address) { const s = sockets.get(fd); if (!s) return ERR_ARG; s.port = readAddress(address)[1]; if (s.type === "udp") { s.state = "open"; send("udp", fd, s.port); } return OK; },
		zts_bsd_listen(fd) { const s = sockets.get(fd); if (!s) return ERR_ARG; s.state = "listening"; send("listen", fd, s.port); return OK; },
		zts_bsd_accept(fd, address, size) {
			const s = sockets.get(fd); if (!s) return ERR_ARG; if (!s.accepted.length) return result(s, ERR_SOCKET, EAGAIN);
			const id = s.accepted.shift(); writeAddress(address, size, ...sockets.get(id).remote); return id;
		},
		zts_bsd_read(fd, p, n) {
			const s = sockets.get(fd); if (!s) return ERR_ARG; if (!n) return result(s, 0);
			if (!s.received.length) return s.state === "failed" ? result(s, ERR_SOCKET, s.error || ECONNRESET) : !s.ended ? result(s, ERR_SOCKET, EAGAIN) : s.told ? result(s, ERR_SOCKET, ENOTCONN) : (s.told = true, result(s, 0)); // (as lwIP: the end is reported once)
			const to = bytes(); let done = 0; p >>>= 0;
			while (done < n && s.received.length) { const d = s.received[0], k = Math.min(n - done, d.length); to.set(d.subarray(0, k), p + done); done += k; if (k === d.length) s.received.shift(); else s.received[0] = d.subarray(k); }
			send("taken", fd, done); return s.state === "failed" ? done : result(s, done);
		},
		zts_bsd_write(fd, p, n) {
			const s = sockets.get(fd); if (!s) return ERR_ARG; if (s.state === "failed") return result(s, ERR_SOCKET, s.error || ECONNRESET); if (s.state !== "open") return result(s, ERR_SOCKET, s.state === "connecting" ? EAGAIN : ENOTCONN);
			n = Math.min(n, SEND_BUFFER - s.unsent); if (n <= 0) return result(s, ERR_SOCKET, EAGAIN);
			s.unsent += n; p >>>= 0; send("write", fd, bytes().slice(p, p + n)); return result(s, n);
		},
		zts_bsd_sendto(fd, p, n, flags, address) { const s = sockets.get(fd); if (!s || s.type !== "udp") return ERR_ARG; if (s.state === "new") { s.state = "open"; send("udp", fd, 0); } p >>>= 0; send("sendTo", fd, ...readAddress(address), bytes().slice(p, p + n)); return result(s, n); },
		zts_bsd_recvfrom(fd, p, n, flags, address, size) {
			const s = sockets.get(fd); if (!s) return ERR_ARG; if (!s.received.length) return result(s, ERR_SOCKET, s.state === "failed" ? s.error : EAGAIN);
			const { ip, port, data } = s.received.shift(); n = Math.min(n, data.length); bytes().set(data.subarray(0, n), p >>> 0); writeAddress(address, size, ip, port); return result(s, n);
		},
		zts_bsd_poll(p, count) {
			const v = view(); let ready = 0; p >>>= 0;
			for (let i = 0; i < count; i++, p += 8) {
				const s = sockets.get(v.getInt32(p, true)), wanted = v.getInt16(p + 4, true); let r = 0;
				if (!s) r = POLLNVAL;
				else if (s.state === "failed") r = POLLERR | POLLHUP;
				else { if (s.received.length || s.accepted.length || s.ended) r |= POLLIN; if (s.state === "open" && s.unsent < SEND_BUFFER) { r |= POLLOUT; if (s.error === EINPROGRESS) s.error = 0; } r &= wanted; }
				v.setInt16(p + 6, r, true); if (r) ready++;
			}
			return ready;
		},
		zts_bsd_shutdown: fd => sockets.has(fd) ? OK : ERR_ARG, // (always followed by close)
		zts_bsd_close(fd) { const s = sockets.get(fd); if (!s) return ERR_ARG; sockets.delete(fd); for (const id of s.accepted) { sockets.delete(id); send("close", id); } if (worker && s.state !== "new") send("close", fd); return OK; },
		zts_get_last_socket_error: fd => { const s = sockets.get(fd); return s ? s.error : ERR_ARG; },
	};
}
