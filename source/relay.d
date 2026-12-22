// copyright © tg
// distributed under the terms of the agplv3 license
// https://www.gnu.org/licenses/agpl-3.0.txt

// Relay of network games (--relay): the physical host of a game, while its logical host is one of the players.
// The players connect to the relay instead of to each other, so that they only see the address of the relay.
// The first player who connects hosts the game (Network.becomeRelayHost). The relay passes the data of each other player
// to the host and back as it is (packets relayData on the connection to the host), without simulating the game.
// When the host leaves, the relay disconnects the others, and the next player who connects hosts a new game.

import network, options, util;
import std.stdio, std.conv, std.exception, std.algorithm, std.range;
import core.time, core.thread;

// host side: the connection to the relay, which carries the data of the other players (see Listener.makeRelay)
final class RelayLink{
	ConnectionImpl control;
	RelayedConnection[int] peers; // (by the number the relay gave the player)
	Queue!RelayedConnection newPeers; // (see accept)
	bool closed=false;
	this(ConnectionImpl control){
		this.control=control;
		control.detectClose=true;
	}
	bool alive(){ return !closed&&control.alive; }
	// reads what the relay sent (called when the connections of the players are read)
	void pump(){
		while(alive&&control.ready){
			auto p=control.receive();
			switch(p.type){
				case PacketType.relayPeerJoined:
					auto connection=new RelayedConnection(this,p.relayPeer);
					peers[p.relayPeer]=connection;
					newPeers.push(connection);
					break;
				case PacketType.relayPeerLeft:
					if(auto connection=p.relayPeer in peers){
						(*connection).closedByRelay=true;
						peers.remove(p.relayPeer);
					}
					break;
				case PacketType.relayData:
					control.receiveRaw((scope ubyte[] data){
						if(auto connection=p.relayPeer in peers) (*connection).arrived(data);
					});
					break;
				default:
					if(isHeaderType(p.type)) control.receiveRaw((scope ubyte[]){});
					stderr.writeln("unexpected packet from the relay: ",p);
					stderr.flush();
					break;
			}
		}
	}
	// a player who connected to the relay (as from Listener.accept), null if there is none
	Connection accept(){
		pump();
		if(newPeers.empty) return null;
		return newPeers.removeFront();
	}
	void send(int peer,scope ubyte[] data){
		if(alive&&data.length) control.send(Packet.relayData(peer,data.length),data); // (no empty raw data: see ConnectionImpl.receiveData)
	}
	void closePeer(int peer){
		peers.remove(peer);
		if(alive) control.send(Packet.relayClose(peer));
	}
	void close(){
		if(closed) return;
		foreach(connection;peers.byValue) connection.closedByHost=true;
		peers=null;
		if(control.alive) control.send(Packet.disconnect()); // (the relay disconnects the other players)
		control.close();
		closed=true;
	}
}

// host side: a player who is connected to the relay
final class RelayedConnection: ConnectionImpl{
	RelayLink link;
	int peer;
	Array!ubyte incoming; // (from incomingIndex on: not read yet)
	size_t incomingIndex=0;
	bool closedByRelay=false, closedByHost=false;
	this(RelayLink link,int peer){
		this.link=link;
		this.peer=peer;
	}
	void arrived(scope ubyte[] data){
		if(incomingIndex==incoming.length){
			incoming.length=0;
			incomingIndex=0;
		}else if(incomingIndex>=4096&&2*incomingIndex>=incoming.length){
			incoming.data[0..$-incomingIndex]=incoming.data[incomingIndex..$];
			incoming.length=incoming.length-incomingIndex;
			incomingIndex=0;
		}
		incoming~=data;
	}
	override bool checkAlive(){
		if(closedByHost) return false;
		if(incomingIndex<incoming.length) return true; // (what the player sent before leaving is still read)
		return !closedByRelay&&link.alive;
	}
	override protected long tryReceive(scope ubyte[] data){
		link.pump();
		auto amount=min(data.length,incoming.length-incomingIndex);
		data[0..amount]=incoming.data[incomingIndex..incomingIndex+amount];
		incomingIndex+=amount;
		return amount;
	}
	override protected long trySend(scope ubyte[] data){
		if(!closedByRelay&&!closedByHost) link.send(peer,data); // (otherwise discarded)
		return data.length;
	}
	override protected void closeImpl(){
		if(closedByHost) return;
		closedByHost=true;
		if(!closedByRelay) link.closePeer(peer);
	}
}

// the relay itself (--relay)
struct RelayServer{
	string commit;
	bool advertise=true;
	Listener listener;
	Broadcaster broadcaster;
	ConnectionImpl host=null; // (the logical host of the game, see Network.becomeRelayHost)
	static struct Peer{
		int id;
		ConnectionImpl connection;
	}
	Array!Peer peers;
	int nextPeerId=1;

	void make(ref Options options){
		commit=options.commit;
		advertise=options.advertiseGame;
		bool useZerotier=!!options.zerotierNetwork;
		listener.make(useZerotier);
		if(advertise) broadcaster.make(options.zerotierNetwork,useZerotier);
	}
	void connected(ConnectionImpl connection){
		connection.detectClose=true;
		if(!host){
			host=connection;
			host.send(Packet.relayHost());
			writeln("a player connected and hosts the game");
		}else{
			auto id=nextPeerId++;
			peers~=Peer(id,connection);
			host.send(Packet.relayPeerJoined(id));
			writeln("player ",id," connected (",peers.length," besides the host)");
		}
		stdout.flush();
	}
	int peerIndex(int id){
		foreach(i,ref peer;peers.data) if(peer.id==id) return to!int(i);
		return -1;
	}
	void removePeer(int index){
		swap(peers[index],peers[$-1]);
		peers.length=peers.length-1;
	}
	void hostLeft(){
		writeln("the host left, ",peers.length?text("disconnecting ",peers.length," other players, "):"","waiting for a new host");
		stdout.flush();
		foreach(ref peer;peers.data) peer.connection.close();
		peers.length=0;
		host.close();
		host=null;
	}
	// what the host sent: data for the players, or players to disconnect
	void fromHost(Packet p,scope ubyte[] data){
		switch(p.type){
			case PacketType.relayData:
				auto index=peerIndex(p.relayPeer);
				if(index!=-1) peers[index].connection.sendBytes(data);
				break;
			case PacketType.relayClose:
				auto index=peerIndex(p.relayPeer);
				if(index==-1) break;
				writeln("player ",p.relayPeer," disconnected by the host");
				stdout.flush();
				peers[index].connection.close();
				removePeer(index);
				break;
			case PacketType.disconnect:
				hostLeft();
				break;
			default: break; // (e.g. the host's packets from before it knew that it hosts the game)
		}
	}
	ubyte[16384] buffer;
	// passes on what the player sent to the host, returns false once the player has disconnected
	bool fromPeer(ref Peer peer){
		foreach(k;0..16){ // (at most this much at once, for the other players)
			auto amount=peer.connection.receiveBytes(buffer[]);
			if(amount>0) host.send(Packet.relayData(peer.id,amount),buffer[0..amount]);
			if(!peer.connection.alive) return false;
			if(amount<buffer.length) break;
		}
		return true;
	}
	MonoTime advertiseTime;
	enum advertiseDelay=200.msecs, advertisePacketSize=64; // (as Network.acceptNewConnections, so that Join finds the relay)
	void step(){
		for(;;){
			auto connection=listener.accept();
			if(!connection) break;
			connected(enforce(cast(ConnectionImpl)connection));
		}
		if(host){
			while(host&&host.ready){
				auto p=host.receive();
				if(isHeaderType(p.type)) host.receiveRaw((scope ubyte[] data){ fromHost(p,data); });
				else fromHost(p,[]);
			}
			if(host&&!host.alive) hostLeft();
		}
		for(int i=0;i<peers.length;){
			if(host&&fromPeer(peers[i])){
				i++;
				continue;
			}
			writeln("player ",peers[i].id," disconnected");
			stdout.flush();
			if(host) host.send(Packet.relayPeerLeft(peers[i].id));
			peers[i].connection.close();
			removePeer(i);
		}
		if(advertise){
			auto time=MonoTime.currTime;
			if(advertiseDelay<=time-advertiseTime){
				ubyte[advertisePacketSize] advertisement;
				copy(chain("SacEngine ",commit," hosted game"),advertisement[]);
				broadcaster.send(advertisement[]);
				advertiseTime=time;
			}
		}
	}
}

int runRelay(ref Options options){
	writeln("SacEngine relay",options.commit.length?text(", commit ",options.commit):"");
	stdout.flush();
	if(options.zerotierNetwork){
		import zerotier: ZerotierConnector;
		ZerotierConnector zerotier;
		zerotier.identityFolder=options.zerotierIdentity;
		zerotier.netId=options.zerotierNetwork;
		while(!zerotier.step()) Thread.sleep(50.msecs);
	}
	RelayServer relay;
	relay.make(options);
	writeln("waiting for players on port ",listeningPort);
	stdout.flush();
	for(;;){
		relay.step();
		Thread.sleep(1.msecs);
	}
}
