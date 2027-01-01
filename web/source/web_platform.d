// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Platform layer of the WebAssembly build: the part of SDL that is used by dagon and the engine, the main loop, and
// the table of functions for Derelict (OpenGL: web_gl.d, gl.js; OpenAL: al.js; FreeType: linked statically).
module web_platform;
version(WebAssembly):
import core.stdc.stdlib: malloc, free;
import core.stdc.string: memcpy;
import derelict.sdl2.internal.sdl_types;
import derelict.openal.types;
import derelict.freetype.types;
import ldc.attributes: llvmAttr;
import web_gl;

private enum mod="wasm-import-module", nam="wasm-import-name";

// provided by worker.js
private extern(C) @nogc nothrow{
	@llvmAttr(mod,"web") @llvmAttr(nam,"set_window_size") void js_setWindowSize(int width,int height);
	@llvmAttr(mod,"web") @llvmAttr(nam,"create_context") int js_createContext();
	@llvmAttr(mod,"web") @llvmAttr(nam,"set_relative_mouse") void js_setRelativeMouse(int relative);
	@llvmAttr(mod,"web") @llvmAttr(nam,"set_text_input") void js_setTextInput(int active);
	@llvmAttr(mod,"web") @llvmAttr(nam,"main_loop_started") void js_mainLoopStarted();
	@llvmAttr(mod,"web") @llvmAttr(nam,"quit") void js_quit();
}

// ---- window and input (SDL) ----
private __gshared{
	int windowWidth=1280, windowHeight=720;
	bool focused=true, grabbed=false, relativeMouse=false;
	int mouseX=0, mouseY=0;
	enum maxEvents=1024; // (while loading, no events are taken out)
	SDL_Event[maxEvents] events;
	uint firstEvent=0, numEvents=0;
	char* clipboard=null;
	int dummyWindow, dummyContext;
}
private void push(ref SDL_Event event)@nogc nothrow{
	if(numEvents==maxEvents) return;
	events[(firstEvent+numEvents++)%maxEvents]=event;
}

// called by worker.js between frames
extern(C) export{
	void web_window(int width,int height){
		windowWidth=width; windowHeight=height;
		SDL_Event event;
		event.type=SDL_WINDOWEVENT;
		event.window.event=SDL_WINDOWEVENT_SIZE_CHANGED;
		event.window.data1=width; event.window.data2=height;
		push(event);
	}
	void web_focus(int hasFocus){ focused=!!hasFocus; }
	void web_key(int down,int scancode,int repeat){
		SDL_Event event;
		event.type=down?SDL_KEYDOWN:SDL_KEYUP;
		event.key.keysym.scancode=cast(SDL_Scancode)scancode;
		event.key.repeat=!!repeat;
		push(event);
	}
	void web_text(uint character){
		import std.utf: encode;
		SDL_Event event;
		event.type=SDL_TEXTINPUT;
		event.text.text[]=0;
		char[4] utf8;
		auto length=encode(utf8,cast(dchar)character);
		event.text.text[0..length]=utf8[0..length];
		push(event);
	}
	void web_mouse_move(int x,int y,int dx,int dy){
		mouseX=x; mouseY=y;
		SDL_Event event;
		event.type=SDL_MOUSEMOTION;
		event.motion.x=x; event.motion.y=y;
		event.motion.xrel=dx; event.motion.yrel=dy;
		push(event);
	}
	void web_mouse_button(int down,int button,int x,int y){
		SDL_Event event;
		event.type=down?SDL_MOUSEBUTTONDOWN:SDL_MOUSEBUTTONUP;
		event.button.button=cast(ubyte)button;
		event.button.state=!!down;
		event.button.x=x; event.button.y=y;
		push(event);
	}
	void web_wheel(int x,int y){
		SDL_Event event;
		event.type=SDL_MOUSEWHEEL;
		event.wheel.x=x; event.wheel.y=y;
		push(event);
	}
	void web_clipboard(const(char)* text,size_t length){ // (contents of the clipboard, when Ctrl+V is pressed)
		if(clipboard) free(clipboard);
		clipboard=cast(char*)malloc(length+1);
		memcpy(clipboard,text,length);
		clipboard[length]=0;
	}
	void* web_alloc(size_t size){ return malloc(size); }
	void web_free(void* data){ free(data); }
}

private extern(C) nothrow @nogc{
	int sdl_init(uint){ return 0; }
	void sdl_nothing(){}
	void sdl_free(void* data){ free(data); }
	const(char)* sdl_getError(){ return "not available in the browser"; }
	int sdl_pollEvent(SDL_Event* event){
		if(!numEvents) return 0;
		*event=events[firstEvent];
		firstEvent=(firstEvent+1)%maxEvents;
		numEvents--;
		return 1;
	}
	SDL_Window* sdl_createWindow(const(char)*,int,int,int width,int height,SDL_WindowFlags){
		return cast(SDL_Window*)&dummyWindow; // (the size of the canvas is decided by the page)
	}
	void sdl_destroyWindow(SDL_Window*){}
	int sdl_getCurrentDisplayMode(int,SDL_DisplayMode* mode){
		mode.w=windowWidth; mode.h=windowHeight; mode.refresh_rate=60;
		return 0;
	}
	SDL_WindowFlags sdl_getWindowFlags(SDL_Window*){
		return cast(SDL_WindowFlags)(SDL_WINDOW_SHOWN|SDL_WINDOW_OPENGL|SDL_WINDOW_RESIZABLE|(focused?SDL_WINDOW_INPUT_FOCUS:0));
	}
	void sdl_setWindowSize(SDL_Window*,int width,int height){ js_setWindowSize(width,height); }
	void sdl_getWindowSize(SDL_Window*,int* width,int* height){ *width=windowWidth; *height=windowHeight; }
	void sdl_window(SDL_Window*){}
	void sdl_setWindowGrab(SDL_Window*,SDL_bool grab){ grabbed=!!grab; }
	SDL_bool sdl_getWindowGrab(SDL_Window*){ return grabbed?SDL_TRUE:SDL_FALSE; }
	void sdl_warpMouse(SDL_Window*,int x,int y){ mouseX=x; mouseY=y; } // (browsers cannot move the cursor)
	int sdl_setRelativeMouse(SDL_bool relative){
		if(relativeMouse==!!relative) return 0;
		relativeMouse=!!relative;
		js_setRelativeMouse(relativeMouse);
		return 0;
	}
	uint sdl_getGlobalMouseState(int* x,int* y){ if(x) *x=mouseX; if(y) *y=mouseY; return 0; }
	int sdl_showCursor(int){ return 0; } // (the page hides it, the engine draws its own)
	void sdl_startTextInput(){ js_setTextInput(1); }
	void sdl_stopTextInput(){ js_setTextInput(0); }
	SDL_bool sdl_hasClipboardText(){ return clipboard?SDL_TRUE:SDL_FALSE; }
	char* sdl_getClipboardText(){
		import core.stdc.string: strlen;
		auto length=clipboard?strlen(clipboard):0;
		auto result=cast(char*)malloc(length+1);
		if(length) memcpy(result,clipboard,length);
		result[length]=0;
		return result;
	}
	SDL_bool sdl_isGameController(int){ return SDL_FALSE; }
	SDL_Joystick* sdl_joystickOpen(int){ return null; }
	int sdl_glSetAttribute(SDL_GLattr,int){ return 0; }
	SDL_GLContext sdl_glCreateContext(SDL_Window*){ return js_createContext()?cast(SDL_GLContext)&dummyContext:null; }
	int sdl_glMakeCurrent(SDL_Window*,SDL_GLContext){ return 0; }
	int sdl_glSetSwapInterval(int){ return 0; }
	void sdl_glDeleteContext(SDL_GLContext){}
	void sdl_getVersion(SDL_version* v){ v.major=2; v.minor=0; v.patch=20; }
	SDL_bool sdl_getWindowWMInfo(SDL_Window*,SDL_SysWMinfo*){ return SDL_FALSE; }
	const(char)* gl_getString(uint name){ return name==0x1F02?"4.0 WebGL 2":"WebGL 2"; } // (functions that are not available are null)
	const(char)* gl_getStringi(uint,uint){ return ""; }
}

// ---- OpenAL (al.js) ----
private enum alFunctions=[
	["alGetError","ALenum","()"],["alGenSources","void","(ALsizei,ALuint*)"],["alDeleteSources","void","(ALsizei,const(ALuint)*)"],
	["alIsSource","ALboolean","(ALuint)"],["alGenBuffers","void","(ALsizei,ALuint*)"],["alDeleteBuffers","void","(ALsizei,const(ALuint)*)"],
	["alIsBuffer","ALboolean","(ALuint)"],["alBufferData","void","(ALuint,ALenum,const(ALvoid)*,ALsizei,ALsizei)"],
	["alSourcef","void","(ALuint,ALenum,ALfloat)"],["alSourcefv","void","(ALuint,ALenum,const(ALfloat)*)"],["alSourcei","void","(ALuint,ALenum,ALint)"],
	["alGetSourcei","void","(ALuint,ALenum,ALint*)"],["alGetSourcef","void","(ALuint,ALenum,ALfloat*)"],
	["alSourcePlay","void","(ALuint)"],["alSourcePause","void","(ALuint)"],["alSourceStop","void","(ALuint)"],
	["alSourceQueueBuffers","void","(ALuint,ALsizei,const(ALuint)*)"],["alSourceUnqueueBuffers","void","(ALuint,ALsizei,ALuint*)"],
	["alListenerf","void","(ALenum,ALfloat)"],["alListenerfv","void","(ALenum,const(ALfloat)*)"],["alDistanceModel","void","(ALenum)"],
];
private string alImports(){
	string result="";
	foreach(f;alFunctions) result~="@llvmAttr(mod,\"al\") @llvmAttr(nam,\""~f[0]~"\") "~f[1]~" web_"~f[0]~f[2]~";\n";
	return result;
}
private string alCases(){
	string result="";
	foreach(f;alFunctions) result~="case \""~f[0]~"\": return cast(void*)&web_"~f[0]~";\n";
	return result;
}
private extern(C) nothrow @nogc{
	mixin(alImports());
	void* alc_open(const(char)*){ return &dummyContext; }
	void* alc_create(void*,const(ALCint)*){ return &dummyContext; }
	ALCboolean alc_true(void*){ return ALC_TRUE; }
	void alc_destroy(void*){}
	ALCboolean alc_extension(void*,const(char)*){ return ALC_FALSE; }
	const(char)* alc_getString(void*,ALCenum){ return "Web Audio\0"; }
	void* alc_getProcAddress(void*,const(char)*){ return null; }
}

// ---- FreeType (libfreetype.a) ----
private extern(C) nothrow @nogc{
	FT_Error FT_Init_FreeType(FT_Library*);
	FT_Error FT_Done_FreeType(FT_Library);
	FT_Error FT_New_Face(FT_Library,const(char)*,FT_Long,FT_Face*);
	FT_Error FT_New_Memory_Face(FT_Library,const(FT_Byte)*,FT_Long,FT_Long,FT_Face*);
	FT_Error FT_Done_Face(FT_Face);
	FT_Error FT_Set_Char_Size(FT_Face,FT_F26Dot6,FT_F26Dot6,FT_UInt,FT_UInt);
	FT_Error FT_Load_Glyph(FT_Face,FT_UInt,FT_Int32);
	FT_UInt FT_Get_Char_Index(FT_Face,FT_ULong);
	FT_Error FT_Get_Glyph(FT_GlyphSlot,FT_Glyph*);
	FT_Error FT_Glyph_To_Bitmap(FT_Glyph*,FT_Render_Mode,FT_Vector*,FT_Bool);
	void FT_Done_Glyph(FT_Glyph);
}

extern(C) void* web_symbol(const(char)* name,size_t length){
	auto symbol=name[0..length];
	if(auto gl=glSymbol(symbol)) return gl;
	switch(symbol){
		case "glGetString": return &gl_getString;
		case "glGetStringi": return &gl_getStringi;
		case "SDL_Init","SDL_InitSubSystem": return &sdl_init;
		case "SDL_SetMainReady","SDL_Quit","SDL_PumpEvents": return &sdl_nothing;
		case "SDL_free": return &sdl_free;
		case "SDL_GetError": return &sdl_getError;
		case "SDL_PollEvent": return &sdl_pollEvent;
		case "SDL_CreateWindow": return &sdl_createWindow;
		case "SDL_DestroyWindow": return &sdl_destroyWindow;
		case "SDL_GetCurrentDisplayMode": return &sdl_getCurrentDisplayMode;
		case "SDL_GetWindowFlags": return &sdl_getWindowFlags;
		case "SDL_SetWindowSize": return &sdl_setWindowSize;
		case "SDL_GetWindowSize": return &sdl_getWindowSize;
		case "SDL_RaiseWindow","SDL_GL_SwapWindow": return &sdl_window; // (the browser shows the frame when web_frame returns)
		case "SDL_SetWindowGrab": return &sdl_setWindowGrab;
		case "SDL_GetWindowGrab": return &sdl_getWindowGrab;
		case "SDL_WarpMouseInWindow": return &sdl_warpMouse;
		case "SDL_SetRelativeMouseMode": return &sdl_setRelativeMouse;
		case "SDL_GetGlobalMouseState": return &sdl_getGlobalMouseState;
		case "SDL_ShowCursor": return &sdl_showCursor;
		case "SDL_StartTextInput": return &sdl_startTextInput;
		case "SDL_StopTextInput": return &sdl_stopTextInput;
		case "SDL_HasClipboardText": return &sdl_hasClipboardText;
		case "SDL_GetClipboardText": return &sdl_getClipboardText;
		case "SDL_IsGameController": return &sdl_isGameController;
		case "SDL_JoystickOpen": return &sdl_joystickOpen;
		case "SDL_GL_SetAttribute": return &sdl_glSetAttribute;
		case "SDL_GL_CreateContext": return &sdl_glCreateContext;
		case "SDL_GL_MakeCurrent": return &sdl_glMakeCurrent;
		case "SDL_GL_SetSwapInterval": return &sdl_glSetSwapInterval;
		case "SDL_GL_DeleteContext": return &sdl_glDeleteContext;
		case "SDL_GetVersion": return &sdl_getVersion;
		case "SDL_GetWindowWMInfo": return &sdl_getWindowWMInfo;
		mixin(alCases());
		case "alcOpenDevice": return &alc_open;
		case "alcCreateContext": return &alc_create;
		case "alcMakeContextCurrent","alcCloseDevice": return &alc_true;
		case "alcDestroyContext": return &alc_destroy;
		case "alcIsExtensionPresent": return &alc_extension;
		case "alcGetString": return &alc_getString;
		case "alcGetProcAddress": return &alc_getProcAddress;
		static foreach(f;["FT_Init_FreeType","FT_Done_FreeType","FT_New_Face","FT_New_Memory_Face","FT_Done_Face","FT_Set_Char_Size",
		                  "FT_Load_Glyph","FT_Get_Char_Index","FT_Get_Glyph","FT_Glyph_To_Bitmap","FT_Done_Glyph"])
			case f: return mixin("&",f);
		default: return null;
	}
}

// ---- ZeroTier (zerotier.js instead of the shared library libzt, zerotier.d) ----
private enum zerotierFunctions=[
	["zts_web_relay","void","(const(char)*)"],["zts_init_from_storage","int","(const(char)*)"],["zts_node_start","int","()"],["zts_node_stop","int","()"],
	["zts_node_is_online","int","()"],["zts_node_get_id","ulong","()"],["zts_net_join","int","(ulong)"],["zts_net_leave","int","(ulong)"],
	["zts_net_transport_is_ready","int","(ulong)"],["zts_net_get_broadcast","int","(ulong)"],["zts_net_get_mtu","int","(ulong)"],
	["zts_addr_is_assigned","int","(ulong,uint)"],["zts_addr_get","int","(ulong,uint,void*)"],["zts_addr_get_str","int","(ulong,uint,char*,uint)"],
	["zts_util_ipstr_to_saddr","int","(const(char)*,ushort,void*,uint*)"],["zts_bsd_socket","int","(int,int,int)"],["zts_set_blocking","int","(int,int)"],
	["zts_bsd_connect","int","(int,const(void)*,uint)"],["zts_bsd_bind","int","(int,const(void)*,uint)"],["zts_bsd_listen","int","(int,int)"],
	["zts_bsd_accept","int","(int,void*,uint*)"],["zts_bsd_read","int","(int,void*,size_t)"],["zts_bsd_write","int","(int,const(void)*,size_t)"],
	["zts_bsd_sendto","int","(int,const(void)*,size_t,int,const(void)*,uint)"],["zts_bsd_recvfrom","int","(int,void*,size_t,int,void*,uint*)"],
	["zts_bsd_getsockopt","int","(int,int,int,void*,uint*)"],["zts_bsd_setsockopt","int","(int,int,int,const(void)*,uint)"],["zts_bsd_poll","int","(void*,uint,int)"],
	["zts_bsd_shutdown","int","(int,int)"],["zts_bsd_close","int","(int)"],["zts_get_last_socket_error","int","(int)"],
];
private string zerotierImports(){
	string result="";
	foreach(f;zerotierFunctions) result~="@llvmAttr(mod,\"zt\") @llvmAttr(nam,\""~f[0]~"\") "~f[1]~" web_"~f[0]~f[2]~";\n";
	return result;
}
private string zerotierCases(){
	string result="";
	foreach(f;zerotierFunctions) result~="case \""~f[0]~"\": return cast(void*)&web_"~f[0]~";\n";
	return result;
}
private extern(C) nothrow @nogc{ mixin(zerotierImports()); }
extern(C) nothrow @nogc{
	void* dlopen(const(char)*,int){ return &dummyContext; } // (libzt is the only one)
	void* dlsym(void*,const(char)* name){
		import core.stdc.string: strlen;
		switch(name[0..strlen(name)]){
			mixin(zerotierCases());
			default: return null;
		}
	}
	int dlclose(void*){ return 0; }
	char* dlerror(){ return cast(char*)"not available in the browser"; }
}

// ---- main loop ----
// The browser calls web_frame for every frame, so main must not go on after the main loop has started, but what is on its stack is
// still in use. A trap stops it without unwinding (unlike an exception, it runs no scope(exit)); worker.js expects it.
private __gshared bool delegate() frameCallback;
__gshared void delegate() onQuit; // called when the main loop is left (instead of what comes after it in main)

private alias FrameCallback=bool delegate();
extern(C) void web_run_main_loop(FrameCallback frame){
	import ldc.intrinsics: llvm_trap;
	frameCallback=frame;
	js_mainLoopStarted();
	llvm_trap();
}
extern(C) export int web_frame(){ // 0: the game has ended
	if(!frameCallback) return 0;
	try{
		if(frameCallback()) return 1;
		if(onQuit) onQuit();
	}catch(Throwable e){
		import std.stdio: stderr;
		try{ stderr.writeln(e.toString()); stderr.flush(); }catch(Exception){}
	}
	frameCallback=null;
	js_quit();
	return 0;
}
