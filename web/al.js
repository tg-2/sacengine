// OpenAL functions of the engine (imported by web_platform.d). This part runs in the worker: it answers queries (which sources are
// playing, how many buffers have been processed) from the clock, and tells the page (audio.js) what to play.
"use strict";
function makeAL(memory, post) {
	const INITIAL = 0x1011, PLAYING = 0x1012, PAUSED = 0x1013, STOPPED = 0x1014;
	const now = () => performance.now() / 1000;
	const buffers = new Map(), sources = new Map();
	let next = 1, error = 0;
	const fail = e => { error = error || e; };
	const u32 = () => new Uint32Array(memory().buffer), f32 = () => new Float32Array(memory().buffer);
	const duration = id => { const b = buffers.get(id); return b ? b.duration : 0; };
	const total = s => s.queue.reduce((t, b) => t + duration(b), 0);
	// seconds of the queue that have been played
	function position(s) {
		if (s.state === PLAYING) {
			let p = s.offset + (now() - s.start) * s.pitch;
			const t = total(s);
			if (p >= t) { if (s.loop && t > 0) p %= t; else { p = t; s.state = STOPPED; s.offset = t; } }
			return p;
		}
		return s.offset;
	}
	const rebase = s => { const p = position(s); s.offset = p; s.start = now(); };
	const with_ = (id, f) => { const s = sources.get(id); if (s) return f(s); fail(0xA001); };
	const AL = {
		alGetError: () => { const e = error; error = 0; return e; },
		alGenSources: (n, p) => { const u = u32(); for (let i = 0; i < n; i++) { const id = next++; sources.set(id, { queue: [], state: INITIAL, offset: 0, start: 0, pitch: 1, loop: false, stream: false }); u[(p >>> 2) + i] = id; } },
		alDeleteSources: (n, p) => { const u = u32(); for (let i = 0; i < n; i++) { const id = u[(p >>> 2) + i]; if (sources.delete(id)) post(["delete", id]); } },
		alIsSource: id => sources.has(id) ? 1 : 0,
		alGenBuffers: (n, p) => { const u = u32(); for (let i = 0; i < n; i++) { const id = next++; buffers.set(id, { duration: 0 }); u[(p >>> 2) + i] = id; } },
		alDeleteBuffers: (n, p) => { const u = u32(); for (let i = 0; i < n; i++) { const id = u[(p >>> 2) + i]; if (buffers.delete(id)) post(["deleteBuffer", id]); } },
		alIsBuffer: id => buffers.has(id) ? 1 : 0,
		alBufferData: (id, format, p, size, rate) => {
			const b = buffers.get(id); if (!b) return fail(0xA001);
			const channels = format === 0x1103 || format === 0x10011 ? 2 : 1, float = format === 0x10010 || format === 0x10011;
			if (!float && format !== 0x1101 && format !== 0x1103) return fail(0xA002);
			const n = Math.floor(size / (float ? 4 : 2) / channels), data = [];
			const src = float ? new Float32Array(memory().buffer, p >>> 0, n * channels) : new Int16Array(memory().buffer, p >>> 0, n * channels);
			for (let c = 0; c < channels; c++) {
				const d = new Float32Array(n), scale = float ? 1 : 1 / 32768;
				for (let i = 0, j = c; i < n; i++, j += channels) d[i] = src[j] * scale;
				data.push(d);
			}
			b.duration = n / rate;
			post(["buffer", id, rate, data], data.map(d => d.buffer));
		},
		alSourcef: (id, k, v) => with_(id, s => {
			if (k === 0x1003) { if (v === s.pitch || !(v > 0)) return; rebase(s); s.pitch = v; }
			if (k === 0x1024) { s.offset = Math.min(Math.max(v, 0), total(s)); s.start = now(); s.seeked = true; if (s.state === PLAYING) post(["play", id, s.queue.slice(), s.offset, s.loop, s.pitch]); return; } // AL_SEC_OFFSET
			if (s["p" + k] === v) return; s["p" + k] = v;
			post(["f", id, k, v]);
		}),
		alSourcefv: (id, k, p) => with_(id, s => {
			if (k !== 0x1004) return; // (AL_POSITION, no Doppler effect)
			const f = f32(), x = f[p >>> 2], y = f[(p >>> 2) + 1], z = f[(p >>> 2) + 2];
			if (s.x === x && s.y === y && s.z === z) return; s.x = x; s.y = y; s.z = z;
			post(["position", id, x, y, z]);
		}),
		alSourcei: (id, k, v) => with_(id, s => {
			if (k === 0x1007) { if (s.loop !== !!v) { rebase(s); s.loop = !!v; post(["loop", id, !!v]); } }
			else if (k === 0x1009) {
				if (s.state === PLAYING || s.state === PAUSED) return fail(0xA004);
				s.queue = v && buffers.has(v) ? [v] : []; s.offset = 0; s.state = INITIAL; s.stream = false;
			}
		}),
		alGetSourcef: (id, k, p) => with_(id, s => { f32()[p >>> 2] = k === 0x1024 ? position(s) : 0; }),
		alGetSourcei: (id, k, p) => {
			const s = sources.get(id); let v = 0;
			if (!s) fail(0xA001);
			else if (k === 0x1010) { position(s); v = s.state; }
			else if (k === 0x1009) v = s.queue[0] || 0;
			else if (k === 0x1015) v = s.queue.length; // AL_BUFFERS_QUEUED
			else if (k === 0x1016 && !s.loop) { // AL_BUFFERS_PROCESSED
				let left = position(s) + 1e-6;
				if (s.state === STOPPED) v = s.queue.length;
				else for (const b of s.queue) { left -= duration(b); if (left < 0) break; v++; }
			}
			u32()[p >>> 2] = v;
		},
		alSourcePlay: id => with_(id, s => {
			position(s);
			if (s.state !== PAUSED && !s.seeked) s.offset = 0; // (AL_SEC_OFFSET can be set before)
			s.seeked = false; s.start = now(); s.state = PLAYING;
			post(["play", id, s.queue.slice(), s.offset, s.loop, s.pitch]);
		}),
		alSourcePause: id => with_(id, s => { if (s.state !== PLAYING) return; rebase(s); if (s.state !== PLAYING) return; s.state = PAUSED; post(["stop", id]); }),
		alSourceStop: id => with_(id, s => { if (s.state === INITIAL) return; s.offset = total(s); s.state = STOPPED; post(["stop", id]); }),
		alSourceQueueBuffers: (id, n, p) => with_(id, s => {
			position(s); s.stream = true; const u = u32(), added = [];
			for (let i = 0; i < n; i++) added.push(u[(p >>> 2) + i]);
			s.queue.push(...added);
			if (s.state === PLAYING) post(["queue", id, added]);
		}),
		alSourceUnqueueBuffers: (id, n, p) => with_(id, s => {
			position(s); const u = u32();
			for (let i = 0; i < n && s.queue.length; i++) { const b = s.queue.shift(); u[(p >>> 2) + i] = b; if (s.state === PLAYING || s.state === PAUSED) s.offset -= duration(b); else s.offset = Math.max(0, s.offset - duration(b)); }
		}),
		alListenerf: (k, v) => { if (k === 0x100A) post(["master", v]); },
		alListenerfv: () => {}, // (the engine keeps the listener at the origin, looking along -z)
		alDistanceModel: () => {}, // (AL_INVERSE_DISTANCE_CLAMPED, see audio.js)
	};
	return AL;
}
