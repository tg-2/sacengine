// OpenGL functions of the engine (imported by web_gl.d) on top of WebGL 2
"use strict";
function makeGL(memory, alloc, dealloc, debug) {
	let gl = null, indexed = null;
	let buf = null, U8, I32, U32, F32;
	const heap = () => { if (buf !== memory().buffer) { buf = memory().buffer; U8 = new Uint8Array(buf); I32 = new Int32Array(buf); U32 = new Uint32Array(buf); F32 = new Float32Array(buf); } };
	const dec = new TextDecoder(), enc = new TextEncoder();
	const cstr = p => { heap(); p >>>= 0; let e = p; while (U8[e]) e++; return dec.decode(U8.slice(p, e)); };
	const objects = [null], free = [];
	const add = o => { const id = free.length ? free.pop() : objects.length; objects[id] = o; o.id = id; return id; };
	const get = id => id ? objects[id] || null : null;
	const drop = id => { objects[id] = null; free.push(id); };
	const gen = make => (n, p) => { heap(); for (let i = 0; i < n; i++) U32[(p >>> 2) + i] = add(make()); };
	const del = remove => (n, p) => { heap(); for (let i = 0; i < n; i++) { const id = U32[(p >>> 2) + i], o = get(id); if (o) { remove(o); drop(id); } } };
	const locations = new Array(64).fill(null); // (-1, no such uniform, stays invalid when an index is added)
	const T2 = 0x0DE1, T1 = 0x0DE0;
	const target = t => t === T1 ? T2 : t; // (no 1D textures: they are 2D textures of height 1, see translate)
	const BLEND = 0x0BE2, blend = new Array(8).fill(false); // (which draw buffers have blending enabled cannot be queried)
	let unit = 0; const bound = []; // texture unit -> target -> id
	const binding = t => bound[unit] && bound[unit][t] || 0;
	let packTarget = null; // glMapBuffer
	// WebGL does not draw at all if the fragment shader has no output for an enabled draw buffer (OpenGL: undefined values, the engine
	// does not care), so such buffers are disabled for the draw call
	let program = 0, drawFramebuffer = 0; const drawBuffers = []; // framebuffer -> values given to glDrawBuffers
	function outputs(text) { let r = 0, any = false; for (const m of text.matchAll(/layout\s*\(\s*location\s*=\s*(\d+)\s*\)\s*out\b/g)) { r |= 1 << m[1]; any = true; } return any ? r : 1; }
	function draw(f) {
		const buffers = drawFramebuffer && drawBuffers[drawFramebuffer], o = program && objects[program].outputs;
		let missing = false;
		if (buffers && o !== undefined) for (let i = 0; i < buffers.length; i++) if (buffers[i] && !(o >> i & 1)) { missing = true; break; }
		if (!missing) return f();
		gl.drawBuffers(buffers.map((b, i) => o >> i & 1 ? b : 0)); f(); gl.drawBuffers(buffers);
	}
	const problems = [];
	function report(text) { if (problems.length < 100) { problems.push(text); console.error(text); } }

	// desktop GLSL 3.30 -> GLSL ES 3.00
	const header = "#version 300 es\nprecision highp float;precision highp int;precision highp sampler2D;precision highp sampler2DArray;precision highp sampler2DShadow;" +
		"precision highp sampler2DArrayShadow;precision highp usampler2D;precision highp isampler2D;precision highp samplerCube;precision highp sampler3D;\n#define WEBGL 1\n";
	const translate = source => source.replace(/^\s*#version[^\n]*\n/, header).replace(/^\s*#extension[^\n]*$/gm, "");

	function pixels(type, p) { // [view, index of the first element]
		heap(); p >>>= 0;
		switch (type) {
			case 0x1406: return [F32, p >>> 2];
			case 0x1405: return [U32, p >>> 2];
			case 0x1401: return [U8, p];
			default: throw new Error("texture type " + type.toString(16));
		}
	}
	function formats(internal, format, type, p) {
		if (internal === 0x81A6 && type === 0x1406) type = 0x1405; // DEPTH_COMPONENT24: UNSIGNED_INT
		if (internal === 0x881B && !p) { internal = 0x881A; format = 0x1908; } // RGB16F cannot be rendered to: RGBA16F
		return [internal, format, type];
	}
	const param = p => {
		const v = gl.getParameter(p);
		return v === null || v === undefined ? 0 : typeof v === "object" && !ArrayBuffer.isView(v) ? v.id | 0 : v;
	};

	const G = {
		glActiveTexture: t => { unit = t - 0x84C0; gl.activeTexture(t); },
		glAttachShader: (p, s) => { const o = get(s); if (o.type === 0x8B30) get(p).outputs = outputs(o.text); gl.attachShader(get(p), o); },
		glBeginTransformFeedback: m => gl.beginTransformFeedback(m),
		glEndTransformFeedback: () => gl.endTransformFeedback(),
		glBindBuffer: (t, b) => gl.bindBuffer(t, get(b)),
		glBindBufferBase: (t, i, b) => gl.bindBufferBase(t, i, get(b)),
		glBindFramebuffer: (t, f) => { if (t !== 0x8CA8) drawFramebuffer = get(f) ? f : 0; gl.bindFramebuffer(t, get(f)); },
		glBindTexture: (t, x) => { t = target(t); (bound[unit] ||= {})[t] = get(x) ? x : 0; gl.bindTexture(t, get(x)); },
		glBindVertexArray: v => gl.bindVertexArray(get(v)),
		glBlendEquation: m => gl.blendEquation(m),
		glBlendEquationSeparate: (a, b) => gl.blendEquationSeparate(a, b),
		glBlendFunc: (a, b) => gl.blendFunc(a, b),
		glBlendFuncSeparate: (a, b, c, d) => gl.blendFuncSeparate(a, b, c, d),
		glBlendFunci: (i, a, b) => indexed ? indexed.blendFunciOES(i, a, b) : i === 0 && gl.blendFunc(a, b),
		glBlendFuncSeparatei: (i, a, b, c, d) => indexed ? indexed.blendFuncSeparateiOES(i, a, b, c, d) : i === 0 && gl.blendFuncSeparate(a, b, c, d),
		glEnablei: (t, i) => { blend[i] = true; indexed ? indexed.enableiOES(t, i) : i === 0 && gl.enable(t); },
		glDisablei: (t, i) => { blend[i] = false; indexed ? indexed.disableiOES(t, i) : i === 0 && gl.disable(t); },
		glColorMaski: (i, r, g, b, a) => indexed ? indexed.colorMaskiOES(i, !!r, !!g, !!b, !!a) : i === 0 && gl.colorMask(!!r, !!g, !!b, !!a),
		glIsEnabledi: (t, i) => blend[i] ? 1 : 0, // (only used with GL_BLEND)
		glBlitFramebuffer: (...a) => gl.blitFramebuffer(...a),
		glBufferData: (t, size, p, usage) => { heap(); if (p) gl.bufferData(t, U8, usage, p >>> 0, size); else gl.bufferData(t, size, usage); },
		glBufferSubData: (t, offset, size, p) => { heap(); if (size) gl.bufferSubData(t, offset, U8, p >>> 0, size); },
		glCheckFramebufferStatus: t => gl.checkFramebufferStatus(t),
		glClear: m => gl.clear(m),
		glClearBufferfv: (b, i, p) => { heap(); gl.clearBufferfv(b, i, F32, p >>> 2); },
		glClearColor: (r, g, b, a) => gl.clearColor(r, g, b, a),
		glClearDepth: d => gl.clearDepth(d),
		glColorMask: (r, g, b, a) => gl.colorMask(!!r, !!g, !!b, !!a),
		glCompileShader: s => gl.compileShader(get(s)),
		glCreateProgram: () => add(gl.createProgram()),
		glCreateShader: t => { const o = gl.createShader(t); o.type = t; return add(o); },
		glCullFace: m => gl.cullFace(m),
		glDeleteBuffers: del(o => gl.deleteBuffer(o)),
		glDeleteFramebuffers: del(o => { drawBuffers[o.id] = undefined; if (drawFramebuffer === o.id) drawFramebuffer = 0; gl.deleteFramebuffer(o); }),
		glDeleteTextures: del(o => { for (const b of bound) if (b) for (const t in b) if (b[t] === o.id) b[t] = 0; gl.deleteTexture(o); }),
		glDeleteVertexArrays: del(o => gl.deleteVertexArray(o)),
		glDeleteProgram: p => { if (get(p)) { gl.deleteProgram(get(p)); drop(p); } },
		glDeleteShader: s => { if (get(s)) { gl.deleteShader(get(s)); drop(s); } },
		glDepthFunc: f => gl.depthFunc(f),
		glDepthMask: m => gl.depthMask(!!m),
		glEnable: c => { if (c === BLEND) blend.fill(true); gl.enable(c); },
		glDisable: c => { if (c === BLEND) blend.fill(false); gl.disable(c); },
		glEnableVertexAttribArray: i => gl.enableVertexAttribArray(i),
		glDisableVertexAttribArray: i => gl.disableVertexAttribArray(i),
		glDrawArrays: (m, f, n) => draw(() => gl.drawArrays(m, f, n)),
		glDrawArraysInstanced: (m, f, n, k) => draw(() => gl.drawArraysInstanced(m, f, n, k)),
		glDrawElements: (m, n, t, o) => draw(() => gl.drawElements(m, n, t, o)),
		glDrawElementsInstanced: (m, n, t, o, k) => draw(() => gl.drawElementsInstanced(m, n, t, o, k)),
		glDrawBuffer: b => { drawBuffers[drawFramebuffer] = [b]; gl.drawBuffers([b]); },
		glDrawBuffers: (n, p) => { heap(); const b = drawBuffers[drawFramebuffer] = Array.from(U32.subarray(p >>> 2, (p >>> 2) + n)); gl.drawBuffers(b); },
		glFramebufferTexture2D: (t, a, x, o, l) => gl.framebufferTexture2D(t, a, x, get(o), l),
		glFramebufferTextureLayer: (t, a, o, l, k) => gl.framebufferTextureLayer(t, a, get(o), l, k),
		glGenBuffers: gen(() => gl.createBuffer()),
		glGenFramebuffers: gen(() => gl.createFramebuffer()),
		glGenTextures: gen(() => gl.createTexture()),
		glGenVertexArrays: gen(() => gl.createVertexArray()),
		glGenerateMipmap: t => { gl.generateMipmap(target(t)); },
		glGetBooleani_v: (t, i, p) => { heap(); const v = indexed ? gl.getIndexedParameter(t, i) : gl.getParameter(t); (Array.isArray(v) ? v : [v]).forEach((x, k) => U8[(p >>> 0) + k] = x ? 1 : 0); },
		glGetBooleanv: (t, p) => { heap(); const v = gl.getParameter(t); (Array.isArray(v) ? v : [v]).forEach((x, k) => U8[(p >>> 0) + k] = x ? 1 : 0); },
		glGetError: () => 0, // (a round trip to the GPU process; with debug, errors are reported by check)
		glGetFloatv: (t, p) => { const v = param(t); heap(); if (typeof v === "number") F32[p >>> 2] = v; else F32.set(v, p >>> 2); },
		glGetIntegeri_v: (t, i, p) => { heap(); I32[p >>> 2] = indexed ? gl.getIndexedParameter(t, i) : gl.getParameter(t); },
		glGetIntegerv: (t, p) => {
			heap();
			if (t === 0x9048 || t === 0x9049 || t === 0x821D) { I32[p >>> 2] = 0; return; } // (NVX_gpu_memory_info, GL_NUM_EXTENSIONS)
			if (t === 0x8069) { I32[p >>> 2] = binding(T2); return; } // GL_TEXTURE_BINDING_2D
			if (t === 0x84E0) { I32[p >>> 2] = 0x84C0 + unit; return; } // GL_ACTIVE_TEXTURE
			const v = param(t); if (typeof v === "object") I32.set(v, p >>> 2); else I32[p >>> 2] = v;
		},
		glGetProgramInfoLog: (o, n, l, p) => log(gl.getProgramInfoLog(get(o)), n, l, p),
		glGetShaderInfoLog: (o, n, l, p) => log(gl.getShaderInfoLog(get(o)), n, l, p),
		glGetProgramiv: (o, k, p) => { heap(); I32[p >>> 2] = k === 0x8B84 ? enc.encode(gl.getProgramInfoLog(get(o)) || "").length + 1 : +gl.getProgramParameter(get(o), k); if (k === 0x8B82 && !I32[p >>> 2]) report("link error: " + gl.getProgramInfoLog(get(o))); },
		glGetShaderiv: (o, k, p) => {
			heap(); const s = get(o);
			I32[p >>> 2] = k === 0x8B84 ? enc.encode(gl.getShaderInfoLog(s) || "").length + 1 : +gl.getShaderParameter(s, k);
			if (k === 0x8B81 && !I32[p >>> 2]) {
				const info = gl.getShaderInfoLog(s) || "", lines = s.text.split("\n");
				report("shader error: " + info.replace(/\0/g, "") + "\n" + [...new Set([...info.matchAll(/ERROR: 0:(\d+)/g)].map(m => +m[1]))].map(n => n + ": " + (lines[n - 1] || "").trim()).join("\n"));
			}
		},
		glGetTexImage: (t, level, format, type, p) => { // (one texel: average luminance)
			const read = gl.getParameter(gl.READ_FRAMEBUFFER_BINDING), f = gl.createFramebuffer(), out = new Float32Array(4);
			gl.bindFramebuffer(gl.READ_FRAMEBUFFER, f);
			gl.framebufferTexture2D(gl.READ_FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, gl.getParameter(gl.TEXTURE_BINDING_2D), level);
			gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.FLOAT, out);
			gl.bindFramebuffer(gl.READ_FRAMEBUFFER, read); gl.deleteFramebuffer(f);
			heap(); F32[p >>> 2] = out[0];
		},
		glGetTexParameteriv: (t, k, p) => { heap(); I32[p >>> 2] = gl.getTexParameter(target(t), k); },
		glGetUniformLocation: (o, name) => {
			const program = get(o); if (!program) return -1;
			if (!program.locations) { // (the elements of an array have consecutive locations: the engine adds the index)
				program.locations = new Map();
				for (let i = 0, n = gl.getProgramParameter(program, gl.ACTIVE_UNIFORMS); i < n; i++) {
					const u = gl.getActiveUniform(program, i), base = u.name.replace(/\[0\]$/, ""), array = base !== u.name;
					for (let k = 0; k < u.size; k++) {
						const element = array ? base + "[" + k + "]" : base, id = locations.push(gl.getUniformLocation(program, element)) - 1;
						program.locations.set(element, id); if (array && !k) program.locations.set(base, id);
					}
				}
			}
			return program.locations.get(cstr(name)) ?? -1;
		},
		glIsEnabled: c => (c === BLEND ? blend[0] : gl.isEnabled(c)) ? 1 : 0,
		glIsTexture: x => { const o = get(x); return o instanceof WebGLTexture ? 1 : 0; },
		glLinkProgram: p => gl.linkProgram(get(p)),
		glMapBuffer: (t, access) => { // (for reading)
			const size = gl.getBufferParameter(t, gl.BUFFER_SIZE), p = alloc(size); heap();
			gl.getBufferSubData(t, 0, U8, p >>> 0, size); packTarget = p; return p;
		},
		glUnmapBuffer: t => { if (packTarget) dealloc(packTarget); packTarget = null; return 1; },
		glPixelStorei: (k, v) => gl.pixelStorei(k, v),
		glPolygonMode: () => {}, // (no wireframe)
		glPolygonOffset: (f, u) => gl.polygonOffset(f, u),
		glReadBuffer: b => gl.readBuffer(b),
		glReadPixels: (x, y, w, h, format, type, p) => {
			if (gl.getParameter(gl.PIXEL_PACK_BUFFER_BINDING)) gl.readPixels(x, y, w, h, format, type, p);
			else { const [v, o] = pixels(type, p); gl.readPixels(x, y, w, h, format, type, v, o); }
		},
		glScissor: (x, y, w, h) => gl.scissor(x, y, w, h),
		glShaderSource: (s, n, strings, lengths) => {
			heap(); let text = "";
			for (let i = 0; i < n; i++) {
				const p = U32[(strings >>> 2) + i], l = lengths ? I32[(lengths >>> 2) + i] : -1;
				text += l >= 0 ? dec.decode(U8.slice(p, p + l)) : cstr(p);
			}
			const o = get(s); o.text = translate(text.replace(/\0+$/, "")); gl.shaderSource(o, o.text);
		},
		glTexImage1D: (t, l, i, w, b, f, y, p) => G.glTexImage2D(T2, l, i, w, 1, b, f, y, p),
		glTexSubImage1D: (t, l, x, w, f, y, p) => G.glTexSubImage2D(T2, l, x, 0, w, 1, f, y, p),
		glTexImage2D: (t, l, i, w, h, b, f, y, p) => {
			[i, f, y] = formats(i, f, y, p);
			if (p) { const [v, o] = pixels(y, p); gl.texImage2D(t, l, i, w, h, b, f, y, v, o); } else gl.texImage2D(t, l, i, w, h, b, f, y, null);
		},
		glTexImage3D: (t, l, i, w, h, d, b, f, y, p) => {
			[i, f, y] = formats(i, f, y, p);
			if (p) { const [v, o] = pixels(y, p); gl.texImage3D(t, l, i, w, h, d, b, f, y, v, o); } else gl.texImage3D(t, l, i, w, h, d, b, f, y, null);
		},
		glTexSubImage2D: (t, l, x, y, w, h, f, type, p) => { const [v, o] = pixels(type, p); gl.texSubImage2D(t, l, x, y, w, h, f, type, v, o); },
		glTexSubImage3D: (t, l, x, y, z, w, h, d, f, type, p) => { const [v, o] = pixels(type, p); gl.texSubImage3D(t, l, x, y, z, w, h, d, f, type, v, o); },
		glTexParameterf: (t, k, v) => { if (binding(target(t))) gl.texParameterf(target(t), k, v); },
		glTexParameterfv: () => {}, // (GL_TEXTURE_BORDER_COLOR: the shaders check the range, there is no GL_CLAMP_TO_BORDER)
		glTexParameteri: (t, k, v) => { if (binding(target(t))) gl.texParameteri(target(t), k, v === 0x812D ? gl.CLAMP_TO_EDGE : v); },
		glTransformFeedbackVaryings: (o, n, p, mode) => { heap(); const names = []; for (let i = 0; i < n; i++) names.push(cstr(U32[(p >>> 2) + i])); gl.transformFeedbackVaryings(get(o), names, mode); },
		glUniform1f: (l, x) => l > 0 && gl.uniform1f(locations[l], x),
		glUniform1i: (l, x) => l > 0 && gl.uniform1i(locations[l], x),
		glUniform2f: (l, x, y) => l > 0 && gl.uniform2f(locations[l], x, y),
		glUniform3f: (l, x, y, z) => l > 0 && gl.uniform3f(locations[l], x, y, z),
		glUniform4f: (l, x, y, z, w) => l > 0 && gl.uniform4f(locations[l], x, y, z, w),
		glUniformMatrix3fv: (l, n, t, p) => { heap(); l > 0 && gl.uniformMatrix3fv(locations[l], !!t, F32, p >>> 2, 9 * n); },
		glUniformMatrix4fv: (l, n, t, p) => { heap(); l > 0 && gl.uniformMatrix4fv(locations[l], !!t, F32, p >>> 2, 16 * n); },
		glUseProgram: p => { program = get(p) ? p : 0; gl.useProgram(get(p)); },
		glVertexAttribDivisor: (i, d) => gl.vertexAttribDivisor(i, d),
		glVertexAttribIPointer: (i, n, t, s, o) => gl.vertexAttribIPointer(i, n, t, s, o),
		glVertexAttribPointer: (i, n, t, z, s, o) => gl.vertexAttribPointer(i, n, t, !!z, s, o),
		glViewport: (x, y, w, h) => gl.viewport(x, y, w, h),
	};
	for (const [n, f] of [[1, "uniform1fv"], [2, "uniform2fv"], [3, "uniform3fv"], [4, "uniform4fv"]])
		G["glU" + f.slice(1)] = (l, count, p) => { heap(); if (l > 0) gl[f](locations[l], F32, p >>> 2, n * count); };
	function log(text, n, l, p) {
		heap(); const b = enc.encode(text || "").subarray(0, Math.max(0, n - 1));
		U8.set(b, p >>> 0); U8[(p >>> 0) + b.length] = 0; if (l) I32[l >>> 2] = b.length;
	}
	const names = {};
	function check(what, a) {
		const e = gl.getError(); if (!e) return;
		const key = what + program + e;
		if (names[key]) return; names[key] = 1;
		report("GL error " + e.toString(16) + " in " + what + "(" + a.map(x => x > 9 ? "0x" + x.toString(16) : x) + "), program " + program + "\n" + (new Error().stack || "").split("\n").slice(2, 12).map(s => s.trim().replace(/\(?wasm:.*$/, "").slice(0, 160)).join("\n"));
	}
	if (debug) for (const n of Object.keys(G)) if (!/^gl(Get|Is)/.test(n)) { const f = G[n]; G[n] = (...a) => { const r = f(...a); check(n, a); return r; }; }
	return {
		imports: G, problems,
		create(canvas) {
			gl = canvas.getContext("webgl2", { alpha: false, depth: true, stencil: true, antialias: false, preserveDrawingBuffer: false, powerPreference: "high-performance" });
			if (!gl) return false;
			for (const e of ["EXT_color_buffer_float", "OES_texture_float_linear", "EXT_float_blend"]) if (!gl.getExtension(e)) { console.warn(e + " is not available"); if (e === "EXT_color_buffer_float") return false; }
			indexed = gl.getExtension("OES_draw_buffers_indexed");
			if (!indexed) console.warn("OES_draw_buffers_indexed is not available");
			return true;
		},
		get context() { return gl; },
	};
}
