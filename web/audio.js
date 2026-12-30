// Plays the sounds of the engine with Web Audio (on the page, see al.js)
"use strict";
function makeAudio() {
	const context = new AudioContext(), master = context.createGain();
	master.connect(context.destination);
	const buffers = new Map(), sources = new Map();
	function source(id) {
		let s = sources.get(id);
		if (!s) {
			s = { gain: 1, reference: 20, maximum: 200, rolloff: 1, x: 0, y: 0, z: 0, pitch: 1, loop: false, nodes: [], end: 0, volume: context.createGain(), panner: null };
			s.volume.connect(master);
			sources.set(id, s);
		}
		return s;
	}
	function stop(s) { for (const n of s.nodes) { n.onended = null; try { n.stop(); } catch (e) { } n.disconnect(); } s.nodes = []; }
	function update(s) {
		let volume = s.gain;
		if (s.panner) { // AL_INVERSE_DISTANCE_CLAMPED
			const d = Math.min(Math.max(Math.hypot(s.x, s.y, s.z), s.reference), s.maximum);
			volume *= s.reference / (s.reference + s.rolloff * (d - s.reference));
			s.panner.positionX.value = s.x; s.panner.positionY.value = s.y; s.panner.positionZ.value = s.z;
		}
		s.volume.gain.setTargetAtTime(volume, context.currentTime, 0.01);
	}
	function spatial(s, on) { // (only mono sounds have a position)
		if (on === !!s.panner) return;
		s.volume.disconnect();
		if (on) { s.panner = new PannerNode(context, { panningModel: "equalpower", rolloffFactor: 0 }); s.volume.connect(s.panner).connect(master); }
		else { s.panner.disconnect(); s.panner = null; s.volume.connect(master); }
		update(s);
	}
	function start(s, id, offset) {
		const b = buffers.get(id); if (!b) return;
		if (offset >= b.duration && !s.loop) return;
		spatial(s, b.numberOfChannels === 1);
		const n = context.createBufferSource();
		n.buffer = b; n.playbackRate.value = s.pitch; n.loop = s.loop; n.connect(s.volume);
		const at = Math.max(context.currentTime, s.end);
		n.start(at, offset); s.end = at + (b.duration - offset) / s.pitch;
		n.onended = () => { n.disconnect(); s.nodes = s.nodes.filter(m => m !== n); };
		s.nodes.push(n);
	}
	const commands = {
		buffer(id, rate, data) {
			if (!data[0].length) return void buffers.delete(id);
			const b = context.createBuffer(data.length, data[0].length, rate);
			data.forEach((d, c) => b.copyToChannel(d, c)); buffers.set(id, b);
		},
		deleteBuffer(id) { buffers.delete(id); },
		delete(id) { const s = sources.get(id); if (!s) return; stop(s); s.volume.disconnect(); if (s.panner) s.panner.disconnect(); sources.delete(id); },
		play(id, queue, offset, loop, pitch) {
			const s = source(id); stop(s); s.loop = loop; s.pitch = pitch; s.end = 0; let left = offset;
			for (const b of queue) { const d = (buffers.get(b) || { duration: 0 }).duration; if (left >= d) { left -= d; continue; } start(s, b, left); left = 0; }
		},
		queue(id, added) { const s = source(id); for (const b of added) start(s, b, 0); },
		stop(id) { stop(source(id)); },
		loop(id, on) { const s = source(id); s.loop = on; for (const n of s.nodes) n.loop = on; },
		position(id, x, y, z) { const s = source(id); s.x = x; s.y = y; s.z = z; update(s); },
		f(id, k, v) {
			const s = source(id);
			if (k === 0x1003) { s.pitch = v; for (const n of s.nodes) n.playbackRate.value = v; return; }
			if (k === 0x100A) s.gain = v; else if (k === 0x1020) s.reference = v; else if (k === 0x1021) s.rolloff = v; else if (k === 0x1023) s.maximum = v;
			update(s);
		},
		master(v) { master.gain.setTargetAtTime(v, context.currentTime, 0.01); },
	};
	return { run: c => commands[c[0]](...c.slice(1)), context, sources };
}
