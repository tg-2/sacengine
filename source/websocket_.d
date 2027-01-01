// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// The part of std.socket that is used by network.d, for WebAssembly. Browsers can only open WebSocket connections:
// connecting works (to a WebSocket server or proxy that passes the bytes on), listening and UDP do not (only with ZeroTier, zerotier.d).
module websocket_;
version(WebAssembly):
import core.time: Duration;
import std.conv: text;

enum AddressFamily{ INET }
enum SocketType{ STREAM, DGRAM }
enum SocketShutdown{ RECEIVE, SEND, BOTH }
enum SocketOptionLevel{ SOCKET }
enum SocketOption{ REUSEADDR, BROADCAST, KEEPALIVE, ERROR }

class SocketException: Exception{ this(string msg){ super(msg); } }

class Address{
	string host; ushort port;
	this(string host,ushort port){ this.host=host; this.port=port; }
	string toAddrString(){ return host; }
	override string toString(){ return text(host,":",port); }
}
class InternetAddress: Address{
	this(string host,ushort port){ super(host,port); }
	this(ushort port){ super("0.0.0.0",port); }
}

version(WASI) private{
	import ldc.attributes: llvmAttr;
	extern(C) nothrow @nogc:
	enum mod="wasm-import-module", nam="wasm-import-name";
	@llvmAttr(mod,"web") @llvmAttr(nam,"ws_connect") int ws_connect(const(char)* host,size_t length,int port); // -1: failed
	@llvmAttr(mod,"web") @llvmAttr(nam,"ws_state") int ws_state(int id); // 0: connecting, 1: open, 2: closed or failed
	@llvmAttr(mod,"web") @llvmAttr(nam,"ws_receive") int ws_receive(int id,ubyte* data,size_t length); // number of bytes, 0: closed, -1: nothing there yet
	@llvmAttr(mod,"web") @llvmAttr(nam,"ws_send") int ws_send(int id,const(ubyte)* data,size_t length); // number of bytes, -1: would block, -2: closed
	@llvmAttr(mod,"web") @llvmAttr(nam,"ws_close") void ws_close(int id);
}

private bool blocked=false;
bool wouldHaveBlocked(){ return blocked; }
string lastSocketError(){ return "WebSocket connection lost"; }

class Socket{
	enum ERROR=-1;
	private int id=-1;
	private SocketType type;
	bool blocking=true;
	this(AddressFamily,SocketType type){ this.type=type; }
	@property bool isAlive(){ return id!=-1&&ws_state(id)!=2; }
	void connect(Address to){
		if(type!=SocketType.STREAM) throw new SocketException("UDP is not available in the browser");
		id=ws_connect(to.host.ptr,to.host.length,to.port);
		if(id==-1) throw new SocketException(text("cannot connect to ",to));
	}
	void bind(Address){ throw new SocketException("cannot listen in the browser"); }
	void listen(int){ throw new SocketException("cannot listen in the browser"); }
	Socket accept(){ throw new SocketException("cannot listen in the browser"); }
	ptrdiff_t receive(scope void[] data){
		blocked=false;
		if(id==-1) return ERROR;
		auto result=ws_receive(id,cast(ubyte*)data.ptr,data.length);
		if(result==-1) blocked=true;
		return result;
	}
	ptrdiff_t send(scope const(void)[] data){
		blocked=false;
		if(id==-1) return ERROR;
		auto result=ws_send(id,cast(const(ubyte)*)data.ptr,data.length);
		if(result>=0) return result;
		blocked=result==-1;
		return ERROR;
	}
	ptrdiff_t receiveFrom(scope void[] data,ref Address from){ blocked=true; return ERROR; }
	ptrdiff_t sendTo(scope const(void)[] data,Address to){ blocked=true; return ERROR; }
	void setOption(SocketOptionLevel,SocketOption,int){}
	void getOption(SocketOptionLevel,SocketOption option,out int value){ value=option==SocketOption.ERROR&&!isAlive?-1:0; }
	void setKeepAlive(int time,int interval){}
	void shutdown(SocketShutdown){}
	void close(){
		if(id!=-1) ws_close(id);
		id=-1;
	}
	static int select(SocketSet read,SocketSet write,SocketSet error,Duration){
		int result=0;
		void filter(SocketSet set,scope bool delegate(Socket) ready){
			if(!set) return;
			Socket[] sockets;
			foreach(socket;set.sockets) if(ready(socket)) sockets~=socket;
			set.sockets=sockets;
			result+=cast(int)sockets.length;
		}
		filter(read,socket=>false); // (only used by listeners)
		filter(write,socket=>socket.id!=-1&&ws_state(socket.id)==1);
		filter(error,socket=>!socket.isAlive);
		return result;
	}
}
class SocketSet{
	private Socket[] sockets;
	this(size_t=1){}
	void reset(){ sockets=[]; }
	void add(Socket socket){ sockets~=socket; }
	int isSet(Socket socket){
		foreach(other;sockets) if(other is socket) return 1;
		return 0;
	}
}
