// copyright © tg
// distributed under the terms of the agplv3 license
// https://www.gnu.org/licenses/agpl-3.0.txt

// Relay for players who use ZeroTier in a browser, which cannot send UDP: their ZeroTier packets arrive over a WebSocket and leave as
// UDP, and the other way round. ZeroTier has encrypted them between the players, the relay cannot read them and does not know the network.
// The protocol is the one of ZeroTier's own TCP relay (tcp-proxy.cpp): 17 03 03, length (2 bytes), 4, IPv4 address, port (2 bytes),
// data. The browser first sends a greeting (length 4), it gets one if it has the same UDP port as in the lost connection before.
// Such a relay sends what others ask for, so it only accepts what ZeroTier needs: public addresses, no low ports, a limited rate.

import network, util: Array;
import std.socket, std.algorithm;
import core.time;

enum relayPath="/zerotier"; // (of the WebSocket)

private final class UdpAddress: InternetAddress{ // (can be changed: no new object for each packet)
	this(){ super(InternetAddress.ADDR_ANY,0); }
	void set(uint address,ushort port){ sin.sin_addr.s_addr=address; sin.sin_port=port; } // (in the order of the network)
	uint address(){ return sin.sin_addr.s_addr; }
	ushort rawPort(){ return sin.sin_port; }
}

bool isPublic(scope const(ubyte)[] ip){
	switch(ip[0]){
		case 0, 10, 127: return false;
		case 100: return !(64<=ip[1]&&ip[1]<128);
		case 169: return ip[1]!=254;
		case 172: return !(16<=ip[1]&&ip[1]<32);
		case 192: return ip[1]!=168&&!(ip[1]==0&&ip[2]==0);
		case 198: return ip[1]!=18&&ip[1]!=19;
		default: return ip[0]<224;
	}
}

final class ZerotierRelay{
	enum maxClients=128, maxPerAddress=16, timeout=180.seconds;
	enum maxAway=30.seconds; // (a player who has lost the connection keeps the UDP port for this time, so that the others still reach it)
	private enum minPacket=16, maxPacket=2048, header=5+7, maxUnsent=1<<18; // (bytes)
	private enum maxRate=4_000_000, maxBurst=8_000_000; // (bytes per second, bytes)
	private static struct Client{
		WebSocketServerConnection connection; // (null: lost)
		string address, session; // (session: random number that the browser has chosen, null: none)
		Socket socket;
		MonoTime received, refilled;
		double available=maxBurst;
		ubyte[] input; // (an incomplete packet)
	}
	private Client[] clients;
	private UdpAddress to;
	private Address from;
	private ubyte[1<<16] buffer;
	this(){ to=new UdpAddress(); from=new UdpAddress(); }
	size_t length(){ return clients.length; }

	// false: too many
	bool add(WebSocketServerConnection connection,string address,string query){
		string session=null;
		foreach(part;query.splitter("&")) if(part.startsWith("session=")&&part.length>=8+32&&part.length<=8+64) session=part[8..$];
		if(session.length) foreach(ref client;clients) if(client.session==session){
			if(client.connection) client.connection.close(); // (the end of it was not noticed yet)
			client.connection=connection;
			client.address=address;
			client.received=MonoTime.currTime;
			client.input=null;
			static immutable ubyte[9] greeting=[0x17,3,3,0,4,0,0,0,0];
			ubyte[9] data=greeting;
			connection.sendBytes(data[]);
			return true;
		}
		if(clients.length>=maxClients||address.length&&clients.count!((ref client)=>client.address==address)>=maxPerAddress) return false;
		Client client={connection: connection, address: address, session: session, received: MonoTime.currTime, refilled: MonoTime.currTime};
		try{
			client.socket=new UdpSocket(AddressFamily.INET);
			client.socket.blocking=false;
			client.socket.bind(new InternetAddress(InternetAddress.ADDR_ANY,0));
		}catch(Exception){
			if(client.socket) client.socket.close();
			return false;
		}
		clients~=client;
		return true;
	}
	void step(){
		for(size_t i=0;i<clients.length;){
			bool stays=false;
			try stays=step(clients[i]);
			catch(Exception){}
			if(stays){
				i++;
				continue;
			}
			clients[i].socket.close();
			if(clients[i].connection) clients[i].connection.close();
			clients=clients[0..i]~clients[i+1..$];
		}
	}
	private bool step(ref Client client){
		auto time=MonoTime.currTime;
		client.available=min(double(maxBurst),client.available+maxRate*((time-client.refilled).total!"usecs"/1e6));
		client.refilled=time;
		if(client.connection&&!client.connection.alive){
			if(!client.session.length) return false;
			client.connection.close();
			client.connection=null;
		}
		if(client.connection) foreach(k;0..16){ // (at most this much at once, for the others)
			auto start=client.input.length;
			buffer[0..start]=client.input[];
			auto amount=client.connection.receiveBytes(buffer[start..$]);
			if(amount<=0) break;
			client.received=time;
			auto data=buffer[0..start+cast(size_t)amount];
			while(data.length>=5){
				auto size=data[3]<<8|data[4];
				if(size>7+maxPacket||data[0]!=0x17) return false; // (not this protocol)
				if(data.length<5+size) break;
				forward(client,data[5..5+size]);
				data=data[5+size..$];
			}
			client.input=data.dup;
		}
		foreach(k;0..256){
			auto packet=buffer[header..header+maxPacket];
			auto amount=client.socket.receiveFrom(packet,from);
			if(amount==Socket.ERROR) break; // (nothing there, or an earlier packet has not arrived)
			if(amount<minPacket||!client.connection||client.connection.unsent>maxUnsent) continue; // (lost, as without a relay)
			auto source=cast(UdpAddress)from;
			if(!source) return false;
			auto size=7+amount;
			ubyte[5] start=[0x17,3,3,cast(ubyte)(size>>8),cast(ubyte)size];
			buffer[0..5]=start[];
			buffer[5]=4;
			auto address=source.address;
			auto port=source.rawPort;
			buffer[6..10]=(cast(ubyte*)&address)[0..4];
			buffer[10..12]=(cast(ubyte*)&port)[0..2];
			client.connection.sendBytes(buffer[0..header+amount]);
		}
		return time-client.received<(client.connection?timeout:maxAway);
	}
	private void forward(ref Client client,scope ubyte[] data){
		if(data.length<7+minPacket||data[0]!=4) return; // (the greeting is shorter)
		auto ip=data[1..5];
		if(!isPublic(ip)||(data[5]<<8|data[6])<=1024) return;
		auto packet=data[7..$];
		if(client.available<packet.length) return;
		client.available-=packet.length;
		uint address;
		ushort port;
		(cast(ubyte*)&address)[0..4]=ip[];
		(cast(ubyte*)&port)[0..2]=data[5..7];
		to.set(address,port);
		client.socket.sendTo(packet,to);
	}
}
