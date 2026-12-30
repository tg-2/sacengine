// Replaces derelict.util.sharedlib of DerelictUtil in the WebAssembly build: there are no shared libraries, the functions of
// SDL, OpenGL, OpenAL and FreeType that the engine uses are linked in or imported from JavaScript (see web_platform.d).
module derelict.util.sharedlib;
import derelict.util.exception;

alias SharedLibHandle=void*;

extern(C) void* web_symbol(const(char)* name,size_t length);

struct SharedLib{
	void load(string[] names){ _name=names.length?names[0]:""; loaded=true; }
	// null for functions that are not available (calling them traps)
	void* loadSymbol(string symbolName,bool doThrow=true){ return web_symbol(symbolName.ptr,symbolName.length); }
	void unload(){ loaded=false; }
	@property @nogc nothrow{
		string name(){ return _name; }
		bool isLoaded(){ return loaded; }
		void missingSymbolCallback(MissingSymbolCallbackDg callback){ onMissing=callback; }
		void missingSymbolCallback(MissingSymbolCallbackFunc callback){}
		MissingSymbolCallback missingSymbolCallback(){ return onMissing; }
	}
private:
	string _name;
	bool loaded=false;
	MissingSymbolCallbackDg onMissing;
}
