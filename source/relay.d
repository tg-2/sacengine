// copyright © tg
// distributed under the terms of the agplv3 license
// https://www.gnu.org/licenses/agpl-3.0.txt

// Relay of network games (--relay): the physical host of a game, while its logical host is one of the players.
// The players connect to the relay instead of to each other, so that they only see the address of the relay.
// The first player who connects hosts the game, the others are its guests. The relay passes the data of each guest to the host
// and back as it is, without simulating the game (all packets relay... only exist between the relay and the players).
// When the host is gone, the other players stay connected and the relay makes one of them the host. For this the host tells the
// relay which guest is which player of the game, and how well the player could replace it (Network.updateRelayRanks).
// The relay counts the hosts (epoch): guests send their data for a certain host, so that what was meant for the previous one is
// dropped. If nobody can replace the host, the relay disconnects the guests, and the next player who connects hosts a new game.

import network, options, util;
import internet: sendMessage,readMessage;
import lan: LanGame,newLanId,advertisement;
import std.stdio, std.conv, std.exception, std.algorithm, std.range;
import core.time, core.thread;

// a player's connection to the relay, which carries the connections to the other players of the game:
// those of the host to all guests, or that of a guest to the host
final class RelayLink{
	ConnectionImpl control;
	bool hosting=false;
	int epoch=-1;
	RelayedConnection toHost; // (guest)
	RelayedConnection[int] peers; // (host: by the number the relay gave the guest; also announced to a guest who is about to become host)
	Queue!RelayedConnection newPeers; // (host: who are not players of the game yet, see accept)
	bool closed=false;
	// the relay made this player host or guest: nothing more is read until the network has taken this into account
	// (Network.updateRelay calls becomeHost or becomeGuest), what comes afterwards belongs to the new host
	static struct Change{
		bool hosting;
		int epoch;
		int player; // guest: this player as the relay knows it, host: the previous host (-1: none)
		int hostPlayer; // (guest)
	}
	Change change;
	bool changed=false;
	string[int] nicknames; // (by the number of the guest: the nicknames of their accounts, only sent by a dedicated server)
	int numReceived=0; // (packets of the relay, see Network.reportHostLost)
	// the relay pings regularly: if nothing arrives, the connection to the relay is the problem, not the other players.
	// clock is the time of the relay as of its last ping: everything arrives in order, so it stands still together with the
	// data of the other players, and shows how long they have really been silent (see Network.silence)
	MonoTime received;
	Duration clock;
	private Duration lastPing=Duration.min;
	this(ConnectionImpl control){
		this.control=control;
		control.detectClose=true;
		received=MonoTime.currTime;
	}
	bool alive(){ return !closed&&control.alive; }
	static Change changeOf(ref Packet p)in{
		assert(p.type==PacketType.relayHost||p.type==PacketType.relayGuest);
	}do{
		return Change(p.type==PacketType.relayHost,p.relayPeer,p.relayPlayer,p.relayValue);
	}
	// reads what the relay sent (called when the connections of the players are read)
	void pump(){
		while(!changed&&alive&&control.ready){
			auto p=control.receive();
			numReceived++;
			received=MonoTime.currTime;
			switch(p.type){
				case PacketType.nop: break;
				case PacketType.ping:
					auto time=p.pingId.hnsecs;
					if(lastPing!=Duration.min) clock+=max(Duration.zero,time-lastPing);
					lastPing=time;
					control.send(Packet.ack(p.pingId));
					break;
				case PacketType.relayHost,PacketType.relayGuest:
					change=changeOf(p);
					changed=true;
					break;
				case PacketType.serverMessage:
					control.receiveRaw((scope ubyte[] data){
						auto message=readMessage(data);
						if(message[0]=="nickname"&&message.length>=3) nicknames[message[1].to!int]=message[2];
					});
					break;
				case PacketType.relayPeerJoined:
					auto connection=new RelayedConnection(this,p.relayPeer,p.relayPlayer);
					connection.nickname=nicknames.get(p.relayPeer,null);
					peers[p.relayPeer]=connection;
					if(hosting) newPeers.push(connection);
					break;
				case PacketType.relayPeerLeft:
					if(auto connection=p.relayPeer in peers){
						(*connection).closedByRelay=true;
						peers.remove(p.relayPeer);
					}
					nicknames.remove(p.relayPeer);
					break;
				case PacketType.relayData:
					control.receiveRaw((scope ubyte[] data){
						if(!hosting){
							if(toHost) toHost.arrived(data);
						}else if(auto connection=p.relayPeer in peers) (*connection).arrived(data);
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
	// this player hosts the game from now on: the guests who are players of the game already are in peers (RelayedConnection.player)
	void becomeHost(){
		if(toHost) toHost.closedByHost=true;
		toHost=null;
		hosting=true;
		epoch=change.epoch;
		changed=false;
		foreach(id;peers.byKey.array.sort) if(peers[id].player==-1) newPeers.push(peers[id]);
		if(alive) control.send(Packet.relayHostReady(epoch));
	}
	// another player hosts the game from now on: toHost is the connection to it
	void becomeGuest(){
		if(toHost) toHost.closedByHost=true;
		foreach(connection;peers.byValue) connection.closedByHost=true;
		peers=null;
		newPeers.clear();
		hosting=false;
		epoch=change.epoch;
		changed=false;
		toHost=new RelayedConnection(this,-1,-1);
	}
	// a player who connected to the relay (as from Listener.accept), null if there is none
	Connection accept(){
		pump();
		if(newPeers.empty) return null;
		return newPeers.removeFront();
	}
	enum chunkSize=16384; // (so that the progress of large data such as a map is known, see Connection.receivingProgress)
	void send(int peer,scope ubyte[] data){
		if(!alive) return;
		while(data.length){
			auto chunk=data[0..min(chunkSize,$)];
			control.send(hosting?Packet.relayData(peer,chunk.length):Packet.relayToHost(epoch,chunk.length),chunk);
			data=data[chunk.length..$];
		}
	}
	void closePeer(int peer){
		if(!hosting){ // (the only connection)
			close();
			return;
		}
		peers.remove(peer);
		if(alive) control.send(Packet.relayClose(peer));
	}
	void setRank(RelayedConnection connection,int player,int rank){
		if(connection.player==player&&connection.rank==rank) return;
		connection.player=player;
		connection.rank=rank;
		if(alive) control.send(Packet.relayRank(connection.peer,player,rank));
	}
	void handOver(RelayedConnection connection){
		if(alive) control.send(Packet.relayHandOver(connection.peer));
	}
	void reportHostLost(){
		if(alive) control.send(Packet.relayHostLost(epoch));
	}
	void close(){
		if(closed) return;
		foreach(connection;peers.byValue) connection.closedByHost=true;
		peers=null;
		if(toHost) toHost.closedByHost=true;
		if(control.alive) control.send(Packet.disconnect());
		control.close();
		closed=true;
	}
}

// a player's connection to another player through the relay
final class RelayedConnection: ConnectionImpl{
	RelayLink link;
	int peer; // (number of the guest, -1: the connection to the host)
	string nickname; // (host, dedicated server only: of the account of the guest. The name that the guest sends is not used)
	int player, rank=-1; // (host: as the relay knows them, player -1: not a player of the game yet)
	Array!ubyte incoming; // (from incomingIndex on: not read yet)
	size_t incomingIndex=0;
	bool closedByRelay=false, closedByHost=false;
	this(RelayLink link,int peer,int player){
		this.link=link;
		this.peer=peer;
		this.player=player;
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

// the relay of one game (used by --relay, and for each game of a dedicated server)
struct RelayGame{
	string name; // (for the output)
	static struct Peer{
		int id;
		ConnectionImpl connection;
		string nickname; // (of the account on a dedicated server)
		int player=-1; // (in the game, as the host said; -1: not a player yet)
		int rank=0; // (how well the player could replace the host, 0: not at all)
		MonoTime received; // (last packet)
	}
	bool hasHost=false;
	Peer host; // (the logical host of the game)
	bool hostReady=false; // (the host has started to host: before, it may still send what it sent as guest)
	int epoch=0; // (number of the host)
	Array!Peer peers; // (the guests)
	int nextPeerId=1;
	void delegate(int id) onLeft=null; // (host or guest)
	void delegate(string[] message) onReport=null; // (what the host tells about the game: game, map, players, slots, state, name of the host)

	private void report(T...)(T args){
		writeln(name,args);
		stdout.flush();
	}
	private void left(int id){ if(onLeft) onLeft(id); }
	bool empty(){ return !hasHost&&!peers.length; }
	int connected(ConnectionImpl connection,string nickname=null){ // returns the number of the player
		connection.detectClose=true;
		auto peer=Peer(nextPeerId++,connection,nickname);
		peer.received=MonoTime.currTime;
		if(!hasHost){
			report("player ",peer.id," connected and hosts the game");
			peer.player=0; // (the first player of the game)
			hasHost=true;
			host=peer;
			hostReady=false;
			host.connection.send(Packet.relayHost(++epoch,-1));
		}else{
			peers~=peer;
			announce(peer);
			peer.connection.send(Packet.relayGuest(epoch,-1,host.player));
			report("player ",peer.id," connected (",peers.length," besides the host)");
		}
		return peer.id;
	}
	private void announce(ref Peer peer){ // (to the host)
		if(peer.nickname.length) sendMessage(host.connection,"nickname",peer.id.to!string,peer.nickname);
		host.connection.send(Packet.relayPeerJoined(peer.id,peer.player));
	}
	int peerIndex(int id){
		foreach(i,ref peer;peers.data) if(peer.id==id) return to!int(i);
		return -1;
	}
	void removePeer(int index){
		swap(peers[index],peers[$-1]);
		peers.length=peers.length-1;
	}
	// makes a guest the host, the previous host becomes a guest unless it is gone
	void changeHost(int index,bool gone){
		auto previous=host;
		host=peers[index];
		removePeer(index);
		hostReady=false;
		epoch++;
		if(gone) previous.connection.close();
		else{
			previous.rank=0; // (until the new host says otherwise)
			peers~=previous;
		}
		// (the guests are announced first, so that the new host knows all of them once it takes over)
		foreach(ref peer;peers.data) announce(peer);
		host.connection.send(Packet.relayHost(epoch,previous.player));
		foreach(ref peer;peers.data){
			peer.rank=0;
			peer.connection.send(Packet.relayGuest(epoch,peer.player,host.player));
		}
		report("player ",host.id," hosts the game now (",peers.length," besides the host)");
	}
	void hostLeft(){
		int best=-1;
		foreach(i,ref peer;peers.data){
			if(peer.player==-1||peer.rank<=0||!peer.connection.alive) continue;
			if(best==-1||peer.rank>peers[best].rank||peer.rank==peers[best].rank&&peer.id<peers[best].id) best=to!int(i); // (connected first)
		}
		report("the host (player ",host.id,") left");
		left(host.id);
		if(best!=-1){
			changeHost(best,true);
			return;
		}
		report("nobody can replace it",peers.length?text(", disconnecting ",peers.length," other players"):"");
		foreach(ref peer;peers.data){
			peer.connection.close();
			left(peer.id);
		}
		peers.length=0;
		host.connection.close();
		host=Peer.init;
		hasHost=false;
	}
	void fromHost(Packet p,scope ubyte[] data){
		if(p.type==PacketType.disconnect){
			hostLeft();
			return;
		}
		if(!hostReady){
			if(p.type==PacketType.relayHostReady&&p.relayPeer==epoch) hostReady=true;
			return;
		}
		switch(p.type){
			case PacketType.relayData:
				auto index=peerIndex(p.relayPeer);
				if(index!=-1) peers[index].connection.send(Packet.relayData(p.relayPeer,data.length),data);
				break;
			case PacketType.relayClose:
				auto index=peerIndex(p.relayPeer);
				if(index==-1) break;
				report("player ",p.relayPeer," disconnected by the host");
				peers[index].connection.close();
				left(p.relayPeer);
				removePeer(index);
				break;
			case PacketType.relayRank:
				auto index=peerIndex(p.relayPeer);
				if(index==-1) break;
				peers[index].player=p.relayPlayer;
				peers[index].rank=p.relayValue;
				break;
			case PacketType.serverMessage:
				if(onReport) onReport(readMessage(data));
				break;
			case PacketType.relayHandOver:
				auto index=peerIndex(p.relayPeer);
				if(index==-1||peers[index].player==-1) break;
				report("the host (player ",host.id,") hands over");
				changeHost(index,false);
				break;
			default: break;
		}
	}
	// returns false once the guest has disconnected
	bool fromPeer(ref Peer peer,Packet p,scope ubyte[] data){
		switch(p.type){
			case PacketType.disconnect: return false;
			case PacketType.relayToHost:
				if(p.relayPeer==epoch) host.connection.send(Packet.relayData(peer.id,data.length),data);
				break;
			case PacketType.relayHostLost: // (the relay checks this itself)
				if(p.relayPeer==epoch&&MonoTime.currTime-host.received>=hostLostDelay) hostTimedOut=true;
				peer.connection.send(Packet.nop);
				break;
			default: break; // (e.g. what the player sent before it knew that this is a relay, or while it was the host)
		}
		return true;
	}
	enum hostLostDelay=5.seconds; // (as Network.dropDelay)
	enum pingDelay=1.seconds; // (see RelayLink.clock)
	enum timeout=90.seconds; // (players do not answer while they load a map)
	bool hostTimedOut=false;
	MonoTime pingTime;
	void step(){
		auto time=MonoTime.currTime;
		foreach(k;0..1024){ // (at most this much at once, for the guests)
			if(!hasHost||!host.connection.ready) break;
			auto connection=host.connection;
			auto p=connection.receive();
			host.received=time;
			if(isHeaderType(p.type)) connection.receiveRaw((scope ubyte[] data){ fromHost(p,data); });
			else fromHost(p,[]);
		}
		if(hasHost&&!host.connection.alive) hostLeft();
		for(int i=0;i<peers.length;){
			bool connected=true;
			auto connection=peers[i].connection;
			foreach(k;0..1024){
				if(!connected||!connection.ready) break;
				auto p=connection.receive();
				peers[i].received=time;
				if(isHeaderType(p.type)) connection.receiveRaw((scope ubyte[] data){ connected=fromPeer(peers[i],p,data); });
				else connected=fromPeer(peers[i],p,[]);
			}
			if(connected&&connection.alive&&time-peers[i].received<timeout){
				i++;
				continue;
			}
			report("player ",peers[i].id," disconnected");
			left(peers[i].id);
			host.connection.send(Packet.relayPeerLeft(peers[i].id));
			connection.close();
			removePeer(i);
		}
		if(hasHost&&(hostTimedOut||time-host.received>=timeout)){
			report("the host timed out");
			hostLeft();
		}
		hostTimedOut=false;
		if(time-pingTime>=pingDelay){
			pingTime=time;
			auto id=(time-MonoTime.zero).total!"hnsecs";
			if(hasHost) host.connection.send(Packet.ping(id));
			foreach(ref peer;peers.data) peer.connection.send(Packet.ping(id));
		}
	}
}

// the relay itself (--relay)
struct RelayServer{
	string commit;
	bool advertise=true;
	Listener listener;
	Broadcaster broadcaster;
	RelayGame game;

	LanGame advertised;

	void make(ref Options options){
		advertised.id=newLanId();
		game.onReport=(string[] message){
			if(message[0]!="game"||message.length<6) return;
			static int number(string text){
				try return clamp(text.to!int,0,playerLimit);
				catch(ConvException) return 0;
			}
			advertised.map=message[1];
			advertised.players=number(message[2]);
			advertised.slots=number(message[3]);
			advertised.playing=message[4]=="playing";
			advertised.host=message[5];
		};
		commit=options.commit;
		advertise=options.advertiseGame;
		bool useZerotier=!!options.zerotierNetwork;
		listener.make(useZerotier);
		if(advertise) broadcaster.make(options.zerotierNetwork,useZerotier);
	}
	MonoTime advertiseTime;
	enum advertiseDelay=200.msecs; // (as Network.acceptNewConnections, so that Join finds the relay)
	void step(){
		for(;;){
			auto connection=listener.accept();
			if(!connection) break;
			game.connected(enforce(cast(ConnectionImpl)connection));
		}
		bool hadHost=game.hasHost;
		game.step();
		if(hadHost&&!game.hasHost){
			advertised=LanGame(null,newLanId()); // (a new game)
			writeln("waiting for a new host");
			stdout.flush();
		}
		auto time=MonoTime.currTime;
		if(advertise&&advertiseDelay<=time-advertiseTime){
			auto data=advertisement(commit,advertised);
			broadcaster.send(data.data);
			advertiseTime=time;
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
