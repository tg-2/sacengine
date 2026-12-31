// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module wsclient;
version(WebAssembly){}else{
import util: Array;
import core.stdc.string: memcpy;

// Array!ubyte uses malloc/realloc/free (no GC); helpers below avoid allocating GC slices.
private void appendBytes(ref Array!ubyte dst,const(ubyte)[] src){
	if(!src.length) return;
	auto old=dst.length;
	dst.length=old+src.length;
	memcpy(&dst[old],src.ptr,src.length);
}
private void compactBuf(ref Array!ubyte buffer,ref size_t index){
	if(!index) return;
	if(index==buffer.length){ buffer.length=0; index=0; return; }
	if(index>=65536&&2*index>=buffer.length){
		foreach(i;index..buffer.length) buffer[i-index]=buffer[i];
		buffer.length=buffer.length-index;
		index=0;
	}
}

// WebSocket client (RFC 6455, without extensions). libcurl makes the encrypted connection (CURLOPT_CONNECT_ONLY), as std.net.curl
// does not offer this, its functions are loaded here. Text and binary messages are supported (see step and stepBytes).

import secure: randomBytes;
import std.exception, std.conv, std.string, std.algorithm;
import core.time;

private struct Curl{
	import core.stdc.config: c_long;
	extern(C) nothrow{
		void* function() easy_init;
		int function(void* curl,int option,...) easy_setopt;
		int function(void* curl) easy_perform;
		int function(void* curl,void* buffer,size_t length,size_t* result) easy_recv;
		int function(void* curl,const(void)* buffer,size_t length,size_t* result) easy_send;
		void function(void* curl) easy_cleanup;
		const(char)* function(int code) easy_strerror;
	}
	enum ok=0, again=81;
	enum connectOnly=141, httpVersion=84, connectTimeoutMs=156, noSignal=99, url=10002, caInfo=10065;
	__gshared Curl instance;
	__gshared bool loaded=false;
	static ref Curl get(){
		if(loaded) return instance;
		version(Windows){
			import core.sys.windows.winbase: LoadLibraryA, GetProcAddress;
			static immutable names=["libcurl.dll","curl.dll"];
			alias open=LoadLibraryA, symbol=GetProcAddress;
		}else{
			import core.sys.posix.dlfcn: dlopen, dlsym, RTLD_LAZY;
			version(OSX) static immutable names=["libcurl.4.dylib"];
			else static immutable names=["libcurl.so.4","libcurl.so","libcurl-gnutls.so.4"];
			static void* open(const(char)* name){ return dlopen(name,RTLD_LAZY); }
			alias symbol=dlsym;
		}
		void* handle=null;
		foreach(name;names) if(!handle) handle=cast(void*)open(name.toStringz);
		enforce(handle,"libcurl was not found");
		static foreach(i,name;__traits(allMembers,Curl)[0..7]){{
			auto function_=cast(void*)symbol(cast(typeof(open("".ptr)))handle,"curl_"~name);
			enforce(function_,"libcurl has no function curl_"~name);
			__traits(getMember,instance,name)=cast(typeof(__traits(getMember,instance,name)))function_;
		}}
		loaded=true;
		return instance;
	}
}

final class WebSocket{
	enum maxMessage=1<<24; // (bytes)
	enum timeout=10.seconds; // (for each: connection, handshake)
	string error; // (why it is closed)
	int closeCode=0; // (of the server, 0: none)
	private void* curl;
	private Array!ubyte incoming, outgoing, fragments;
	private size_t incomingIndex, outgoingIndex;
	private ubyte[1<<14] chunk; // (taken from outgoing, being sent, see flush)
	private size_t chunkIndex, chunkLength;
	private bool open=true, established=false;
	private string expected; // (Sec-WebSocket-Accept)
	private MonoTime deadline;

	this(string url,string caFile=null,string subprotocol=null,Duration connectTimeout=10.seconds){ // wss://host[:port]/path?query (TCP connect blocks up to connectTimeout), or ws://
		auto encrypted=url.startsWith("wss://");
		enforce(encrypted||url.startsWith("ws://"),"bad address "~url);
		auto rest=url[encrypted?6:5..$];
		auto slash=rest.indexOf("/"), query=rest.indexOf("?");
		ptrdiff_t sep=-1;
		if(slash>=0&&query>=0) sep=min(slash,query);
		else sep=max(slash,query);
		auto host=sep>=0?rest[0..sep]:rest;
		string path=sep>=0?rest[sep..$]:"/";
		if(path.length&&path[0]=='?') path="/"~path;
		enforce(host.length&&host.all!(c=>c>' '&&c<127),"bad address "~url);
		auto api=&Curl.get();
		curl=api.easy_init();
		enforce(curl,"libcurl does not work");
		alias c_long=Curl.c_long;
		api.easy_setopt(curl,Curl.url,((encrypted?"https://":"http://")~host~"/").toStringz);
		api.easy_setopt(curl,Curl.connectOnly,c_long(1));
		api.easy_setopt(curl,Curl.httpVersion,c_long(2)); // (HTTP/1.1)
		api.easy_setopt(curl,Curl.connectTimeoutMs,to!c_long(connectTimeout.total!"msecs"));
		api.easy_setopt(curl,Curl.noSignal,c_long(1));
		if(caFile.length) api.easy_setopt(curl,Curl.caInfo,caFile.toStringz);
		auto result=api.easy_perform(curl);
		if(result!=Curl.ok){
			close(api.easy_strerror(result).fromStringz.idup);
			return;
		}
		import std.base64: Base64;
		import std.digest.sha: sha1Of;
		ubyte[16] random;
		randomBytes(random[]);
		string key=Base64.encode(random[]);
		expected=Base64.encode(sha1Of(key~"258EAFA5-E914-47DA-95CA-C5AB0DC85B11")[]);
		string request=text("GET ",path," HTTP/1.1\r\nHost: ",host,"\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: ",key,
			"\r\nSec-WebSocket-Version: 13\r\nUser-Agent: DiscordBot (https://github.com/tg-2/sacengine, 1)\r\n");
		if(subprotocol.length) request~="Sec-WebSocket-Protocol: "~subprotocol~"\r\n";
		appendBytes(outgoing,cast(const(ubyte)[])(request~"\r\n"));
		deadline=MonoTime.currTime+connectTimeout;
	}
	~this(){ if(curl&&Curl.loaded) Curl.instance.easy_cleanup(curl); }
	bool alive(){ return open; }
	void close(string reason=null){
		if(!open) return;
		open=false;
		error=reason;
		if(curl) Curl.get().easy_cleanup(curl);
		curl=null;
		// release manual buffers right away (GC may be disabled while playing)
		incoming=Array!ubyte.init; outgoing=Array!ubyte.init; fragments=Array!ubyte.init;
		incomingIndex=0; outgoingIndex=0; chunkIndex=0; chunkLength=0;
	}
	void close(int code,string reason){ // (tells the server)
		if(!open) return;
		if(established) frame(8,[cast(ubyte)(code>>8),cast(ubyte)code]);
		flush();
		close(reason);
	}
	bool handshakeDone(){ return established&&open; }
	size_t pendingSendBytes(){ return outgoing.length-outgoingIndex+chunkLength-chunkIndex; }
	void send(string message){ frame(1,cast(const(ubyte)[])message); }
	void sendBinary(const(ubyte)[] data){ frame(2,data); }
	private void frame(ubyte opcode,const(ubyte)[] data){
		outgoing~=cast(ubyte)(0x80|opcode);
		if(data.length<126) outgoing~=cast(ubyte)(0x80|data.length);
		else if(data.length<1<<16){ outgoing~=cast(ubyte)(0x80|126); outgoing~=cast(ubyte)(data.length>>8); outgoing~=cast(ubyte)data.length; }
		else{
			outgoing~=cast(ubyte)(0x80|127);
			foreach_reverse(i;0..8) outgoing~=cast(ubyte)(ulong(data.length)>>8*i);
		}
		ubyte[4] mask;
		randomBytes(mask[]);
		outgoing~=mask[];
		auto start=outgoing.length;
		appendBytes(outgoing,data);
		foreach(i;0..data.length) outgoing[start+i]^=mask[i&3];
	}
	private void flush(){
		compactBuf(outgoing,outgoingIndex);
		while(open){
			// with TLS, a write that was not possible yet has to be repeated with the same data at the same address (otherwise
			// OpenSSL fails with "bad write retry"), but outgoing grows and moves meanwhile
			if(chunkIndex==chunkLength){
				chunkIndex=0;
				chunkLength=min(chunk.length,outgoing.length-outgoingIndex);
				if(!chunkLength) return;
				chunk[0..chunkLength]=outgoing.data[outgoingIndex..outgoingIndex+chunkLength];
				outgoingIndex+=chunkLength;
				compactBuf(outgoing,outgoingIndex);
			}
			size_t sent=0;
			auto result=Curl.get().easy_send(curl,&chunk[chunkIndex],chunkLength-chunkIndex,&sent);
			if(result==Curl.again) return;
			if(result!=Curl.ok){
				close("connection lost");
				return;
			}
			chunkIndex+=sent;
		}
	}
	// calls the delegate for each message that has arrived
	void step(scope void delegate(string message) received){
		run((const(ubyte)[] message){ received(cast(string)message.idup); });
	}
	void stepBytes(scope void delegate(const(ubyte)[] message) received){ run(received); }
	private void run(void delegate(const(ubyte)[] message) received){
		flush();
		ubyte[1<<14] buffer=void; // stack buffer, no GC
		foreach(i;0..1024){ // (at most this much at once)
			if(!open) return;
			size_t length=0;
			auto result=Curl.get().easy_recv(curl,buffer.ptr,buffer.length,&length);
			if(result==Curl.again) break;
			if(result!=Curl.ok||!length){
				process(received); // (what has arrived before)
				close("connection lost");
				return;
			}
			incoming~=buffer[0..length];
		}
		process(received);
		if(open&&!established&&MonoTime.currTime>=deadline) close("no answer");
		flush();
	}
	private void process(void delegate(const(ubyte)[] message) received){
		compactBuf(incoming,incomingIndex);
		if(!established){
			auto parts=(cast(const(char)[])incoming.data).findSplit("\r\n\r\n");
			if(!parts[1].length){
				if(incoming.length>1<<16) close("bad answer");
				return;
			}
			auto lines=parts[0].split("\r\n");
			auto status=lines[0].split(" ");
			if(status.length<2||status[1]!="101"){
				close("refused: "~lines[0][0..min($,100)].idup);
				return;
			}
			bool accepted=false;
			foreach(line;lines[1..$]){
				auto header=line.findSplit(":");
				import std.uni: icmp;
				if(!icmp(header[0].strip,"Sec-WebSocket-Accept")) accepted=header[2].strip==expected;
			}
			if(!accepted){
				close("bad answer");
				return;
			}
			incomingIndex+=parts[0].length+parts[1].length; // leave what arrived after the HTTP head for frame decoding
			compactBuf(incoming,incomingIndex);
			established=true;
		}
		while(open&&incoming.length-incomingIndex>=2){
			auto rem=incoming.data[incomingIndex..$];
			bool last=!!(rem[0]&0x80);
			auto opcode=rem[0]&15;
			if(rem[0]&0x70||rem[1]&0x80){ // (no extensions, the server does not mask)
				close(1002,"bad frame");
				return;
			}
			size_t header=2;
			ulong length=rem[1];
			if(length>=126){
				auto bytes=length==126?2:8;
				header+=bytes;
				if(rem.length<header) break;
				length=0;
				foreach(b;rem[2..header]) length=length<<8|b;
			}
			if(length>maxMessage||fragments.length+length>maxMessage){
				close(1009,"message too long");
				return;
			}
			if(rem.length<header+length) break;
			auto data=rem[header..header+cast(size_t)length];
			incomingIndex+=header+cast(size_t)length; // advance before callback (callback never touches incoming)
			switch(opcode){
				case 0,1,2:
					if(fragments.empty&&last){ received(data); break; } // zero-copy slice for single-frame messages
					fragments~=data;
					if(!last) break;
					received(fragments.data); // synchronous callback: buffer stays alive until it returns
					fragments.clear(); // keeps capacity for reuse without reallocating
					break;
				case 8:
					if(data.length>=2) closeCode=data[0]<<8|data[1];
					auto reason=text("closed by the server",closeCode?text(" (",closeCode,data.length>2?" "~(cast(const(char)[])data[2..$]).idup:"",")"):"");
					frame(8,data[0..min($,2)]);
					flush();
					close(reason);
					return;
				case 9: frame(10,data); break; // ping
				default: break;
			}
		}
		compactBuf(incoming,incomingIndex);
	}
}
}
