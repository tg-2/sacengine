// wasi_snapshot_preview1 for the engine: a virtual file system with the files that the user has picked (read on demand) and files
// written by the engine (settings, recordings: kept in memory and handed to persist)
"use strict";
function makeWASI({ memory, args, print, persist }) {
	const E = { OK: 0, BADF: 8, EXIST: 20, INVAL: 28, ISDIR: 31, NOENT: 44, NOSYS: 52, NOTDIR: 54, NOTEMPTY: 55, SPIPE: 70 };
	const enc = new TextEncoder(), dec = new TextDecoder();
	const directory = name => ({ name, entries: new Map(), id: ids++, time: Date.now() });
	let ids = 1;
	const root = directory("");
	const view = () => new DataView(memory().buffer), bytes = () => new Uint8Array(memory().buffer);
	const string = (p, n) => dec.decode(bytes().slice(p >>> 0, (p >>> 0) + n));
	// case is ignored, as on Windows
	const split = path => { const r = []; for (const p of path.split("/")) { if (!p || p === ".") continue; if (p === "..") r.pop(); else r.push(p); } return r; };
	function lookup(base, path) { let n = base; for (const p of split(path)) { if (!n || !n.entries) return null; n = n.entries.get(p.toLowerCase()); } return n || null; }
	function parent(base, path, create) {
		const parts = split(path), name = parts.pop(); let n = base;
		for (const p of parts) {
			let m = n.entries.get(p.toLowerCase());
			if (!m && create) { m = directory(p); m.parent = n; n.entries.set(p.toLowerCase(), m); }
			if (!m || !m.entries) return [null, name];
			n = m;
		}
		return [n, name];
	}
	const pathOf = n => n.parent ? (pathOf(n.parent) + "/" + n.name).replace(/^\//, "") : "";
	function addFile(path, content, own = false) { // content: File or Uint8Array
		const [d, name] = parent(root, path, true); if (!d || !name) return;
		const file = { name, id: ids++, parent: d, time: content.lastModified || Date.now(), own };
		if (content instanceof Uint8Array) { file.data = content; file.size = content.length; } else { file.blob = content; file.size = content.size; }
		d.entries.set(name.toLowerCase(), file);
	}
	function addDir(path) { // creates directories (and parents) without marking files dirty; used for persisted empty folders
		const [d, name] = parent(root, path, true); if (!d || !name) return;
		let dir = d.entries.get(name.toLowerCase());
		if (!dir) { dir = directory(name); dir.parent = d; d.entries.set(name.toLowerCase(), dir); }
		return dir;
	}
	const reader = typeof FileReaderSync !== "undefined" ? new FileReaderSync() : null, BLOCK = 1 << 18;
	function read(file, position, target, offset, length) {
		length = Math.min(length, file.size - position); if (length <= 0) return 0;
		if (file.data) { target.set(file.data.subarray(position, position + length), offset); return length; }
		if (length >= BLOCK) { target.set(new Uint8Array(reader.readAsArrayBuffer(file.blob.slice(position, position + length))), offset); return length; }
		let done = 0;
		while (done < length) { // (small reads, e.g. music, through one cached block)
			const block = Math.floor((position + done) / BLOCK);
			if (file.block !== block) { file.cache = new Uint8Array(reader.readAsArrayBuffer(file.blob.slice(block * BLOCK, (block + 1) * BLOCK))); file.block = block; }
			const from = position + done - block * BLOCK, n = Math.min(length - done, file.cache.length - from);
			target.set(file.cache.subarray(from, from + n), offset + done); done += n;
		}
		return done;
	}
	function write(file, position, source) {
		if (!file.data) { const all = new Uint8Array(file.size); read(file, 0, all, 0, file.size); file.data = all; file.blob = null; }
		const end = position + source.length;
		if (end > file.data.length) { const more = new Uint8Array(Math.max(end, file.data.length * 2, 4096)); more.set(file.data.subarray(0, file.size)); file.data = more; }
		file.data.set(source, position); file.size = Math.max(file.size, end); file.time = Date.now(); file.dirty = true;
	}
	function flush(file) { if (!file.dirty) return; file.dirty = false; file.own = true; persist(pathOf(file), file.data.slice(0, file.size)); }

	const fds = [{ tty: 0 }, { tty: 1, line: "" }, { tty: 2, line: "" }, { node: root, preopen: "/" }];
	const open = f => { let i = 4; while (fds[i]) i++; fds[i] = f; return i; };
	const filetype = n => n.entries ? 3 : 4;
	function filestat(p, n) {
		const v = view(), t = BigInt(Math.floor(n.time || 0)) * 1000000n; p >>>= 0;
		v.setBigUint64(p, 1n, true); v.setBigUint64(p + 8, BigInt(n.id || 0), true); v.setUint32(p + 16, 0, true); v.setUint8(p + 16, n.tty !== undefined ? 2 : filetype(n));
		v.setBigUint64(p + 24, 1n, true); v.setBigUint64(p + 32, BigInt(n.size || 0), true);
		for (const o of [40, 48, 56]) v.setBigUint64(p + o, t, true);
	}
	function iovs(p, n) { const v = view(), r = []; p >>>= 0; for (let i = 0; i < n; i++) r.push([v.getUint32(p + 8 * i, true), v.getUint32(p + 8 * i + 4, true)]); return r; }
	const setSize = (p, n) => view().setUint32(p >>> 0, n, true);
	const at = (fd, path, length) => { const f = fds[fd]; return f && f.node ? [f.node, string(path, length)] : null; };
	const argv = args.map(a => enc.encode(a + "\0"));
	const W = {
		args_sizes_get(n, size) { setSize(n, argv.length); setSize(size, argv.reduce((t, a) => t + a.length, 0)); return 0; },
		args_get(p, data) { data >>>= 0; argv.forEach((a, i) => { view().setUint32((p >>> 0) + 4 * i, data, true); bytes().set(a, data); data += a.length; }); return 0; },
		environ_sizes_get(n, size) { setSize(n, 0); setSize(size, 0); return 0; },
		environ_get() { return 0; },
		clock_res_get(id, p) { view().setBigUint64(p >>> 0, 1000n, true); return 0; },
		clock_time_get(id, precision, p) {
			const ms = id === 0 ? performance.timeOrigin + performance.now() : performance.now();
			view().setBigUint64(p >>> 0, BigInt(Math.floor(ms * 1000)) * 1000n, true); return 0;
		},
		random_get(p, n) { p >>>= 0; for (let i = 0; i < n; i += 65536) crypto.getRandomValues(bytes().subarray(p + i, p + Math.min(n, i + 65536))); return 0; },
		sched_yield() { return 0; },
		proc_exit(code) { const e = new Error("exit " + code); e.exitCode = code; throw e; },
		proc_raise() { return E.NOSYS; },
		poll_oneoff(subscriptions, events, n, count) { // (sleep: wait actively, nothing else can run here)
			const v = view(); let written = 0; subscriptions >>>= 0; events >>>= 0;
			for (let i = 0; i < n; i++) {
				const s = subscriptions + 48 * i, type = v.getUint8(s + 8);
				if (type === 0) {
					const absolute = v.getUint16(s + 40, true) & 1, t = Number(v.getBigUint64(s + 24, true)) / 1e6;
					const end = absolute ? t : performance.now() + t; while (performance.now() < end);
				}
				const e = events + 32 * written++;
				v.setBigUint64(e, v.getBigUint64(s, true), true); v.setUint16(e + 8, 0, true); v.setUint8(e + 10, type); v.setBigUint64(e + 16, 0n, true); v.setUint16(e + 24, 0, true);
			}
			setSize(count, written); return 0;
		},
		fd_prestat_get(fd, p) { const f = fds[fd]; if (!f || !f.preopen) return E.BADF; view().setUint32(p >>> 0, 0, true); setSize(p + 4, f.preopen.length); return 0; },
		fd_prestat_dir_name(fd, p, n) { bytes().set(enc.encode(fds[fd].preopen).subarray(0, n), p >>> 0); return 0; },
		fd_fdstat_get(fd, p) {
			const f = fds[fd]; if (!f) return E.BADF; const v = view(); p >>>= 0;
			v.setUint8(p, f.tty !== undefined ? 2 /* (a terminal: line buffered, without the rights to seek) */ : filetype(f.node)); v.setUint16(p + 2, f.append ? 1 : 0, true); v.setBigUint64(p + 8, f.node ? 0x3fffffffn : 0x3fffffdbn, true); v.setBigUint64(p + 16, 0x3fffffffn, true); return 0;
		},
		fd_fdstat_set_flags() { return 0; },
		fd_filestat_get(fd, p) { const f = fds[fd]; if (!f) return E.BADF; filestat(p, f.node || f); return 0; },
		fd_filestat_set_size(fd, size) { const f = fds[fd]; if (!f || !f.node) return E.BADF; size = Number(size); write(f.node, size, new Uint8Array(0)); f.node.size = size; f.node.data = f.node.data.slice(0, size); return 0; },
		fd_filestat_set_times() { return 0; },
		fd_advise() { return 0; }, fd_allocate() { return 0; }, fd_sync(fd) { const f = fds[fd]; if (f && f.node && !f.node.entries) flush(f.node); return 0; }, fd_datasync(fd) { return W.fd_sync(fd); },
		fd_close(fd) { const f = fds[fd]; if (!f) return E.BADF; if (f.node && !f.node.entries) flush(f.node); fds[fd] = undefined; return 0; },
		fd_seek(fd, offset, whence, p) {
			const f = fds[fd]; if (!f) return E.BADF; if (!f.node) return E.SPIPE;
			const position = Number(offset) + (whence === 0 ? 0 : whence === 1 ? f.position : f.node.size); if (position < 0) return E.INVAL;
			f.position = position; view().setBigUint64(p >>> 0, BigInt(position), true); return 0;
		},
		fd_tell(fd, p) { const f = fds[fd]; if (!f || !f.node) return E.BADF; view().setBigUint64(p >>> 0, BigInt(f.position), true); return 0; },
		fd_read(fd, p, n, count) {
			const f = fds[fd]; if (!f) return E.BADF; if (!f.node) { setSize(count, 0); return 0; } if (f.node.entries) return E.ISDIR;
			let t = 0; for (const [q, length] of iovs(p, n)) { const k = read(f.node, f.position, bytes(), q, length); f.position += k; t += k; if (k < length) break; }
			setSize(count, t); return 0;
		},
		fd_pread(fd, p, n, offset, count) {
			const f = fds[fd]; if (!f || !f.node) return E.BADF; let position = Number(offset), t = 0;
			for (const [q, length] of iovs(p, n)) { const k = read(f.node, position, bytes(), q, length); position += k; t += k; if (k < length) break; }
			setSize(count, t); return 0;
		},
		fd_write(fd, p, n, count) {
			const f = fds[fd]; if (!f) return E.BADF; let t = 0;
			for (const [q, length] of iovs(p, n)) {
				const data = bytes().slice(q, q + length); t += length;
				if (f.node) { if (f.append) f.position = f.node.size; write(f.node, f.position, data); f.position += length; }
				else { f.line += dec.decode(data, { stream: true }); const lines = f.line.split("\n"); f.line = lines.pop(); for (const l of lines) print(l, fd === 2); if (f.line.length > 2000) { print(f.line, fd === 2); f.line = ""; } }
			}
			setSize(count, t); return 0;
		},
		fd_pwrite() { return E.NOSYS; }, fd_renumber() { return E.NOSYS; },
		fd_readdir(fd, p, length, cookie, used) {
			const f = fds[fd]; if (!f || !f.node) return E.BADF; if (!f.node.entries) return E.NOTDIR;
			const list = [[".", f.node], ["..", f.node.parent || f.node], ...[...f.node.entries.values()].map(n => [n.name, n])]; let q = 0; p >>>= 0;
			for (let i = Number(cookie); i < list.length && q < length; i++) {
				const name = enc.encode(list[i][0]), entry = new Uint8Array(24 + name.length), v = new DataView(entry.buffer);
				v.setBigUint64(0, BigInt(i + 1), true); v.setBigUint64(8, BigInt(list[i][1].id), true); v.setUint32(16, name.length, true); v.setUint8(20, filetype(list[i][1])); entry.set(name, 24);
				const part = entry.subarray(0, length - q); bytes().set(part, p + q); q += part.length;
			}
			setSize(used, q); return 0;
		},
		path_open(fd, lookupFlags, path, length, flags, rights, inheriting, fdflags, p) {
			const a = at(fd, path, length); if (!a) return E.BADF; let n = lookup(a[0], a[1]);
			if (n && (flags & 5) === 5) return E.EXIST; // O_CREAT|O_EXCL
			if (!n) {
				if (!(flags & 1)) return E.NOENT;
				const [d, name] = parent(a[0], a[1]); if (!d) return E.NOENT;
				n = { name, id: ids++, parent: d, time: Date.now(), data: new Uint8Array(0), size: 0, own: true, dirty: true }; d.entries.set(name.toLowerCase(), n);
			}
			if (flags & 2 && !n.entries) return E.NOTDIR;
			if (flags & 8 && !n.entries) { n.data = new Uint8Array(0); n.blob = null; n.size = 0; n.dirty = true; }
			setSize(p, open({ node: n, position: 0, append: !!(fdflags & 1) })); return 0;
		},
		path_filestat_get(fd, flags, path, length, p) { const a = at(fd, path, length); if (!a) return E.BADF; const n = lookup(a[0], a[1]); if (!n) return E.NOENT; filestat(p, n); return 0; },
		path_filestat_set_times() { return 0; },
		path_create_directory(fd, path, length) { const a = at(fd, path, length); if (lookup(a[0], a[1])) return E.EXIST; const [d, name] = parent(a[0], a[1]); if (!d) return E.NOENT; const n = directory(name); n.parent = d; d.entries.set(name.toLowerCase(), n); persist(pathOf(n) + "/", new Uint8Array(0)); return 0; },
		path_remove_directory(fd, path, length) { const a = at(fd, path, length), n = lookup(a[0], a[1]); if (!n) return E.NOENT; if (!n.entries) return E.NOTDIR; if (n.entries.size) return E.NOTEMPTY; persist(pathOf(n) + "/", null); n.parent.entries.delete(n.name.toLowerCase()); return 0; },
		path_unlink_file(fd, path, length) { const a = at(fd, path, length), n = lookup(a[0], a[1]); if (!n) return E.NOENT; if (n.entries) return E.ISDIR; if (n.own) persist(pathOf(n), null); n.parent.entries.delete(n.name.toLowerCase()); return 0; },
		path_rename(fd, path, length, to, toPath, toLength) {
			const a = at(fd, path, length), b = at(to, toPath, toLength), n = lookup(a[0], a[1]); if (!n) return E.NOENT; const [d, name] = parent(b[0], b[1]); if (!d) return E.NOENT;
			if (n.own) persist(pathOf(n), null);
			n.parent.entries.delete(n.name.toLowerCase()); n.parent = d; n.name = name; d.entries.set(name.toLowerCase(), n); if (n.data) { n.dirty = true; flush(n); } return 0;
		},
		path_link() { return E.NOSYS; }, path_symlink() { return E.NOSYS; }, path_readlink() { return E.INVAL; },
		sock_accept() { return E.NOSYS; }, sock_recv() { return E.NOSYS; }, sock_send() { return E.NOSYS; }, sock_shutdown() { return E.NOSYS; },
	};
	function readFolder(path, prefix = "") { // [[name, Uint8Array]], with the files in its folders
		const d = lookup(root, path), r = []; if (!d || !d.entries) return r;
		for (const f of d.entries.values()) {
			if (f.entries) { r.push(...readFolder(path + "/" + f.name, prefix + f.name + "/")); continue; }
			const data = new Uint8Array(f.size); read(f, 0, data, 0, f.size); r.push([prefix + f.name, data]);
		}
		return r;
	}
	function saveFile(path, data) { // (null: remove it)
		if (data) { addFile(path, data, true); persist(path, data); return; }
		const f = lookup(root, path); if (f && !f.entries) { f.parent.entries.delete(f.name.toLowerCase()); persist(path, null); }
	}
	return { imports: W, addFile, addDir, readFolder, saveFile, root, exists: p => !!lookup(root, p) };
}
