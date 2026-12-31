// File browser for the persisted virtual file system (IndexedDB store "files" in database "sacengine").
// Shown before starting the game and refreshed when the game closes (panel becomes visible again).
(() => {
	"use strict";
	const $ = id => document.getElementById(id);
	const panel = $("panel"), box = $("fsbrowser");
	if (!panel || !box) return;
	const crumbs = $("fs-crumbs"), list = $("fs-list"), statusEl = $("fs-status");
	const upBtn = $("fs-up"), newName = $("fs-newname"), newBtn = $("fs-newdir");
	const uploadBtn = $("fs-upload"), uploadInput = $("fs-upload-input");
	let cwd = ""; // current directory relative to the virtual FS root (no trailing slash)

	let dbPromise = null;
	function db() {
		if (!dbPromise) dbPromise = new Promise(resolve => {
			try {
				const r = indexedDB.open("sacengine", 1);
				r.onupgradeneeded = () => { const d = r.result; if (!d.objectStoreNames.contains("files")) d.createObjectStore("files"); };
				r.onsuccess = () => resolve(r.result); r.onerror = () => resolve(null);
			} catch (e) { resolve(null); }
		});
		return dbPromise;
	}
	function readAll() {
		return db().then(d => new Promise(resolve => {
			if (!d) return resolve(null);
			const result = [], r = d.transaction("files").objectStore("files").openCursor();
			r.onsuccess = () => { const c = r.result; if (c) { result.push([c.key, c.value]); c.continue(); } else resolve(result); };
			r.onerror = () => resolve(null);
		}));
	}
	function writeChanges(puts, deletes) {
		return db().then(d => new Promise((resolve, reject) => {
			if (!d) return reject(new Error("IndexedDB is not available"));
			const tx = d.transaction("files", "readwrite"), store = tx.objectStore("files");
			for (const k of deletes) store.delete(k);
			for (const [k, v] of puts) store.put(v, k);
			tx.oncomplete = () => resolve();
			tx.onerror = () => reject(tx.error || new Error("IndexedDB write failed"));
			tx.onabort = () => reject(tx.error || new Error("IndexedDB write aborted"));
		}));
	}

	// Directory markers in IndexedDB have keys ending with "/"; all other keys are files.
	const isMarker = key => key.endsWith("/");
	const stripKey = key => isMarker(key) ? key.slice(0, -1) : key;
	const join = (a, b) => a ? a + "/" + b : b;
	const sizeText = n => n < 1024 ? n + " B" : n < 1048576 ? (n / 1024).toFixed(1) + " KiB" : (n / 1048576).toFixed(1) + " MiB";

	function setStatus(text, isError) {
		statusEl.textContent = text || "";
		statusEl.className = isError ? "error" : "";
	}

	function renderCrumb(label, target, current) {
		if (current) { const s = document.createElement("span"); s.textContent = label; crumbs.appendChild(s); }
		else {
			const b = document.createElement("button");
			b.type = "button"; b.className = "fsbtn fslink"; b.textContent = label;
			b.onclick = () => { cwd = target; render(); };
			crumbs.appendChild(b);
		}
	}

	async function render() {
		const all = await readAll();
		if (!all) { setStatus("IndexedDB is not available in this browser.", true); return; }
		crumbs.textContent = "";
		const cwdParts = cwd ? cwd.split("/") : [];
		renderCrumb("/", "", cwdParts.length === 0);
		for (let i = 0; i < cwdParts.length; i++) {
			crumbs.appendChild(document.createTextNode("/"));
			renderCrumb(cwdParts[i], cwdParts.slice(0, i + 1).join("/"), i === cwdParts.length - 1);
		}
		upBtn.disabled = !cwd;

		const folders = new Map(), files = new Map(); // keyed by lowercase relative path
		for (const [key, value] of all) {
			const marker = isMarker(key), p = stripKey(key), parts = p.split("/").filter(Boolean);
			if (parts.length <= cwdParts.length) continue;
			let inCwd = true;
			for (let i = 0; i < cwdParts.length; i++) if (parts[i].toLowerCase() !== cwdParts[i].toLowerCase()) { inCwd = false; break; }
			if (!inCwd) continue;
			const rel = parts.slice(cwdParts.length);
			if (rel.length === 1 && !marker) files.set(p.toLowerCase(), { key, name: p.split("/").pop(), size: (value && value.byteLength !== undefined) ? value.byteLength : (value && value.length || 0), value });
			else {
				const dirPath = join(cwd, rel[0]), dk = dirPath.toLowerCase();
				if (!folders.has(dk)) folders.set(dk, { path: dirPath, name: rel[0] });
			}
		}
		const dirs = [...folders.values()].sort((a, b) => a.name.toLowerCase().localeCompare(b.name.toLowerCase()));
		const fls = [...files.values()].sort((a, b) => a.name.toLowerCase().localeCompare(b.name.toLowerCase()));
		list.textContent = "";
		for (const d of dirs) {
			const row = document.createElement("div"); row.className = "fsrow";
			const openBtn = document.createElement("button");
			openBtn.type = "button"; openBtn.className = "fslink fsname"; openBtn.textContent = d.name + "/";
			openBtn.onclick = () => { cwd = d.path; render(); };
			const delBtn = document.createElement("button");
			delBtn.type = "button"; delBtn.className = "fsbtn"; delBtn.textContent = "Delete";
			delBtn.onclick = async () => {
				const snapshot = await readAll(); if (!snapshot) return;
				const prefix = (d.path + "/").toLowerCase(), exact = d.path.toLowerCase();
				const keys = snapshot.map(([k]) => k).filter(k => { const s = stripKey(k).toLowerCase(); return s === exact || s.startsWith(prefix); });
				const fileCount = snapshot.filter(([k]) => !isMarker(k) && stripKey(k).toLowerCase().startsWith(prefix)).length;
				if (!confirm("Delete folder '" + d.path + "' and its " + fileCount + " file(s) from persisted storage?")) return;
				try { await writeChanges([], keys); setStatus("Deleted folder " + d.path); await render(); } catch (e) { setStatus(String(e && e.message || e), true); }
			};
			row.appendChild(openBtn); row.appendChild(delBtn); list.appendChild(row);
		}
		for (const f of fls) {
			const row = document.createElement("div"); row.className = "fsrow";
			const label = document.createElement("span"); label.className = "fsname"; label.textContent = f.name;
			const size = document.createElement("span"); size.className = "fssize"; size.textContent = sizeText(f.size);
			const actions = document.createElement("span"); actions.className = "fsactions";
			const dlBtn = document.createElement("button"); dlBtn.type = "button"; dlBtn.className = "fsbtn"; dlBtn.textContent = "Download";
			dlBtn.onclick = () => download(f.name, f.value);
			const delBtn = document.createElement("button"); delBtn.type = "button"; delBtn.className = "fsbtn"; delBtn.textContent = "Delete";
			delBtn.onclick = async () => {
				if (!confirm("Delete persisted file '" + join(cwd, f.name) + "'?")) return;
				try {
					const snapshot = (await readAll()) || [];
					const lk = f.key.toLowerCase();
					await writeChanges([], snapshot.map(([k]) => k).filter(k => !isMarker(k) && k.toLowerCase() === lk));
					setStatus("Deleted " + join(cwd, f.name)); await render();
				} catch (e) { setStatus(String(e && e.message || e), true); }
			};
			actions.appendChild(dlBtn); actions.appendChild(delBtn);
			row.appendChild(label); row.appendChild(size); row.appendChild(actions); list.appendChild(row);
		}
		if (!dirs.length && !fls.length) { const empty = document.createElement("p"); empty.className = "fsmuted"; empty.textContent = "(empty)"; list.appendChild(empty); }
		statusEl.textContent = (all.filter(([k]) => !isMarker(k)).length) + " persisted file(s) total in virtual FS root";
	}

	// ---- whole-filesystem backup / restore (zip archives; no external libraries) ----
	const crcTable = (() => {
		const t = new Uint32Array(256);
		for (let n = 0; n < 256; n++) { let c = n; for (let k = 0; k < 8; k++) c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1); t[n] = c >>> 0; }
		return t;
	})();
	function crc32(u8) { let c = 0xffffffff; for (let i = 0; i < u8.length; i++) c = crcTable[(c ^ u8[i]) & 0xff] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; }

	function makeZip(entries) { // entries: [[name, Uint8Array]] (directory names end with "/"), stored uncompressed
		const enc = new TextEncoder(), chunks = [], central = [], now = new Date();
		const dtime = ((now.getHours() << 11) | (now.getMinutes() << 5) | (now.getSeconds() >> 1)) & 0xffff, ddate = (((now.getFullYear() - 1980) << 9) | ((now.getMonth() + 1) << 5) | now.getDate()) & 0xffff;
		const u16 = v => new Uint8Array([v & 255, (v >>> 8) & 255]), u32 = v => new Uint8Array([v & 255, (v >>> 8) & 255, (v >>> 16) & 255, (v >>> 24) & 255]);
		const len = a => a.reduce((s, c) => s + c.length, 0);
		let offset = 0;
		for (const [name, data] of entries) {
			const nb = enc.encode(name), crc = crc32(data), n = data.length;
			const local = [u32(0x04034b50), u16(20), u16(0x0800), u16(0), u16(dtime), u16(ddate), u32(crc), u32(n), u32(n), u16(nb.length), u16(0), nb, data];
			if (offset + len(local) > 0xffffffff || entries.length >= 0xffff) throw new Error("Archive too large for a standard zip file");
			chunks.push(...local);
			central.push([u32(0x02014b50), u16(20), u16(20), u16(0x0800), u16(0), u16(dtime), u16(ddate), u32(crc), u32(n), u32(n), u16(nb.length), u16(0), u16(0), u16(0), u16(0), u32(name.endsWith("/") ? 0x41ed0010 : 0x81a40000), u32(offset), nb]);
			offset += len(local);
		}
		const cdSize = central.reduce((s, c) => s + len(c), 0);
		for (const c of central) chunks.push(...c);
		chunks.push(u32(0x06054b50), u16(0), u16(0), u16(entries.length), u16(entries.length), u32(cdSize), u32(offset), u16(0));
		return new Blob(chunks, { type: "application/zip" });
	}

	async function readZip(buf) { // returns [[name, Uint8Array]] (supports STORE and DEFLATE)
		const u8 = new Uint8Array(buf), dv = new DataView(buf);
		if (u8.length < 22) throw new Error("Not a zip archive (file too short)");
		let eocd = -1;
		for (let p = u8.length - 22; p >= Math.max(0, u8.length - 22 - 65535); p--) if (dv.getUint32(p, true) === 0x06054b50 && p + 22 + dv.getUint16(p + 20, true) === u8.length) { eocd = p; break; }
		if (eocd < 0) throw new Error("Not a zip archive (end-of-central-directory record not found)");
		const count = dv.getUint16(eocd + 10, true);
		let p = dv.getUint32(eocd + 16, true);
		const entries = [], dec = new TextDecoder();
		for (let i = 0; i < count; i++) {
			if (p + 46 > u8.length || dv.getUint32(p, true) !== 0x02014b50) throw new Error("Corrupt zip central directory");
			const flags = dv.getUint16(p + 8, true), method = dv.getUint16(p + 10, true), crc = dv.getUint32(p + 16, true);
			const csize = dv.getUint32(p + 20, true), usize = dv.getUint32(p + 24, true), nl = dv.getUint16(p + 28, true), el = dv.getUint16(p + 30, true), cl = dv.getUint16(p + 32, true), lho = dv.getUint32(p + 42, true);
			const name = dec.decode(u8.subarray(p + 46, p + 46 + nl));
			p += 46 + nl + el + cl;
			if (flags & 1) throw new Error("Encrypted zip archives are not supported");
			if (lho + 30 > u8.length || dv.getUint32(lho, true) !== 0x04034b50) throw new Error("Corrupt zip local header");
			const start = lho + 30 + dv.getUint16(lho + 26, true) + dv.getUint16(lho + 28, true);
			if (start + csize > u8.length) throw new Error("Truncated zip entry: " + name);
			const raw = u8.subarray(start, start + csize);
			let data;
			if (method === 0) data = new Uint8Array(raw);
			else if (method === 8) data = new Uint8Array(await new Response(new Blob([raw]).stream().pipeThrough(new DecompressionStream("deflate-raw"))).arrayBuffer());
			else throw new Error("Unsupported zip compression method " + method + " (expected store or deflate)");
			if (data.length !== usize || crc32(data) !== crc) throw new Error("Corrupt zip entry (checksum mismatch): " + name);
			entries.push([name, data]);
		}
		return entries;
	}

	function zipPath(name) { // clean relative path (no leading/trailing slash); "" if unsafe
		const out = [];
		for (const part of name.replace(/\\/g, "/").split("/")) {
			if (!part || part === ".") continue;
			if (part === ".." || part.includes(":")) return "";
			out.push(part);
		}
		return out.join("/");
	}

	const archivePanel = document.createElement("div"); archivePanel.id = "fsarchive";
	archivePanel.style.cssText = "margin-top: .8rem; padding: .5rem .8rem; background: #14110e; border: 1px solid #332b24; font-size: .8rem;";
	const archiveRow = document.createElement("div"); archiveRow.style.cssText = "display: flex; flex-wrap: wrap; align-items: center; gap: .4rem;";
	const hint = document.createElement("span"); hint.className = "fsmuted"; hint.textContent = "Archive of the persisted virtual FS:";
	const btnStyle = "background: #241d18; color: #d9cfc0; border-color: #4a3f36;";
	const backupBtn = document.createElement("button"); backupBtn.type = "button"; backupBtn.className = "fsbtn"; backupBtn.textContent = "Backup to zip";
	backupBtn.style.cssText = btnStyle; backupBtn.title = "Download the entire persisted virtual file system as a zip archive";
	const restoreBtn = document.createElement("button"); restoreBtn.type = "button"; restoreBtn.className = "fsbtn"; restoreBtn.textContent = "Restore from zip";
	restoreBtn.style.cssText = btnStyle; restoreBtn.title = "Replace the persisted virtual file system with the contents of a zip archive";
	const restoreInput = document.createElement("input"); restoreInput.type = "file"; restoreInput.accept = ".zip,application/zip"; restoreInput.hidden = true;
	const archiveStatus = document.createElement("div"); archiveStatus.className = "fsmuted"; archiveStatus.setAttribute("role", "status");
	archiveRow.appendChild(hint); archiveRow.appendChild(backupBtn); archiveRow.appendChild(restoreBtn); archiveRow.appendChild(restoreInput);
	archivePanel.appendChild(archiveRow); archivePanel.appendChild(archiveStatus);
	box.after(archivePanel);
	function setArchiveStatus(text, isError) { archiveStatus.textContent = text || ""; archiveStatus.className = isError ? "error" : "fsmuted"; }

	let archiveBusy = false;
	backupBtn.onclick = async () => {
		if (archiveBusy) return;
		archiveBusy = true; backupBtn.disabled = true;
		try {
			const all = await readAll(); if (!all) throw new Error("IndexedDB is not available");
			const entries = []; let fileCount = 0, dirCount = 0;
			for (const [key, value] of all) {
				const p = zipPath(stripKey(key)); if (!p) continue;
				if (isMarker(key)) { entries.push([p + "/", new Uint8Array(0)]); dirCount++; }
				else { entries.push([p, value instanceof Uint8Array ? value : new Uint8Array(value)]); fileCount++; }
			}
			const d = new Date(), pad = n => String(n).padStart(2, "0");
			const name = "sacengine-fs-backup-" + d.getFullYear() + pad(d.getMonth() + 1) + pad(d.getDate()) + "-" + pad(d.getHours()) + pad(d.getMinutes()) + pad(d.getSeconds()) + ".zip";
			const blob = makeZip(entries);
			download(name, blob, blob.type);
			setArchiveStatus("Backed up " + fileCount + " file(s) and " + dirCount + " folder(s) to " + name);
		} catch (e) { setArchiveStatus(String(e && e.message || e), true); }
		finally { archiveBusy = false; backupBtn.disabled = false; }
	};
	restoreBtn.onclick = () => { if (!archiveBusy) restoreInput.click(); };
	restoreInput.onchange = async () => {
		const chosen = restoreInput.files[0]; restoreInput.value = "";
		if (!chosen || archiveBusy) return;
		archiveBusy = true; restoreBtn.disabled = true;
		try {
			const archiveEntries = await readZip(await chosen.arrayBuffer());
			const puts = new Map();
			for (const [rawName, data] of archiveEntries) {
				const isDir = /[\\/]$/.test(rawName), p = zipPath(rawName);
				if (!p || p === "__MACOSX" || p.startsWith("__MACOSX/")) continue;
				if (isDir) { puts.delete(p); puts.set(p + "/", new Uint8Array(0)); }
				else { puts.delete(p + "/"); puts.set(p, data); }
			}
			const old = (await readAll()) || [];
			if (!confirm("Restore the entire virtual file system from '" + chosen.name + "'?\n\n" + puts.size + " archive entries will replace all " + old.length + " currently persisted entries (files and folders).")) return;
			await writeChanges([...puts], old.map(([k]) => k));
			cwd = ""; await render();
			let files = 0; for (const k of puts.keys()) if (!isMarker(k)) files++;
			setArchiveStatus("Restored " + files + " file(s) and " + (puts.size - files) + " folder(s) from " + chosen.name);
		} catch (e) { setArchiveStatus(String(e && e.message || e), true); }
		finally { archiveBusy = false; restoreBtn.disabled = false; }
	};

	function download(name, value, type) {
		const blob = value instanceof Blob ? value : new Blob([value], { type: type || "application/octet-stream" }), url = URL.createObjectURL(blob);
		const a = document.createElement("a"); a.href = url; a.download = name; document.body.appendChild(a); a.click(); a.remove();
		setTimeout(() => URL.revokeObjectURL(url), 10000);
	}

	upBtn.onclick = () => { if (!cwd) return; const i = cwd.lastIndexOf("/"); cwd = i < 0 ? "" : cwd.slice(0, i); render(); };
	newBtn.onclick = async () => {
		const name = newName.value.trim();
		if (!name || name === "." || name === ".." || name.includes("/") || name.includes("\\")) { setStatus("Enter a folder name without slashes.", true); return; }
		try {
			const all = await readAll(); if (!all) throw new Error("IndexedDB is not available");
			const dirPath = join(cwd, name), dp = dirPath.toLowerCase();
			if (all.some(([k]) => !isMarker(k) && stripKey(k).toLowerCase() === dp)) { setStatus("A file with that name already exists there.", true); return; }
			const markerKey = dirPath + "/";
			await writeChanges([[markerKey, new Uint8Array(0)]], []);
			newName.value = ""; setStatus("Created folder " + dirPath); await render();
		} catch (e) { setStatus(String(e && e.message || e), true); }
	};
	newName.onkeydown = e => { if (e.key === "Enter") { e.preventDefault(); newBtn.click(); } };
	uploadBtn.onclick = () => uploadInput.click();
	uploadInput.onchange = async () => {
		const chosen = [...uploadInput.files]; uploadInput.value = "";
		if (!chosen.length) return;
		try {
			const all = await readAll(); if (!all) throw new Error("IndexedDB is not available");
			const puts = [], dels = [];
			for (const f of chosen) {
				const key = join(cwd, f.name), kl = key.toLowerCase();
				if (all.some(([k]) => isMarker(k) && stripKey(k).toLowerCase() === kl)) { setStatus("A folder named '" + f.name + "' exists here; file skipped.", true); continue; }
				const existing = all.find(([k]) => !isMarker(k) && k.toLowerCase() === kl);
				const target = existing ? existing[0] : key;
				if (existing && existing[0] !== target) dels.push(existing[0]);
				puts.push([target, new Uint8Array(await f.arrayBuffer())]);
			}
			await writeChanges(puts, dels); setStatus("Uploaded " + puts.length + " file(s) to " + (cwd || "/")); await render();
		} catch (e) { setStatus(String(e && e.message || e), true); }
	};

	const setup = $("setup"); // main.js hides #setup as soon as loading starts and unhides it when the game quits (or fails)
	function syncVisibility(refresh) {
		const hide = panel.hidden || !!(setup && setup.hidden);
		box.hidden = hide;
		archivePanel.hidden = hide; // the zip backup/restore panel belongs to the browser section
		if (!hide && refresh) render(); // reload from IndexedDB once the game closes, in case it wrote files
	}
	syncVisibility(false);
	render();
	// Hidden while loading (#setup hidden) and running (#panel hidden); shown again once the game closes.
	if (typeof MutationObserver !== "undefined") {
		const observer = new MutationObserver(() => syncVisibility(true));
		observer.observe(panel, { attributes: true, attributeFilter: ["hidden"] });
		if (setup) observer.observe(setup, { attributes: true, attributeFilter: ["hidden"] });
	}
})();
