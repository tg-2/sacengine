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

	function download(name, value) {
		const blob = new Blob([value], { type: "application/octet-stream" }), url = URL.createObjectURL(blob);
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

	render();
	// The panel is unhidden when the game quits (or fails): reload from IndexedDB in case the engine wrote files.
	if (typeof MutationObserver !== "undefined") new MutationObserver(() => { if (!panel.hidden) render(); }).observe(panel, { attributes: true, attributeFilter: ["hidden"] });
})();
