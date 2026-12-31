// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Messages between a dedicated server (see server/server.d) and the players who are connected to it (Internet mode).
// A message is a list of texts, the first one says what it is about. Unknown messages and additional texts are ignored, so that
// newer servers and players can add some. Games use an additional connection each, see Network.joinServerGame.
//
// player:
//   login, protocol, commit, nickname      (nickname: only for a new account)
//   chat, text                             (to the room where the player is, or a command if it starts with /)
//   whisper, nickname, text
//   room, name                             (go to another room)
//   create, name, password                 (a new game)
//   join, game, password
//   game, map, players, slots, state       (from the host of a game: what the list of games shows. state: lobby, playing)
//   replay, start, game id                 (from the host of a game: it shall be recorded, all players agree)
//   replay, number, first, end, data       (from the host of a recorded game: the frames from first to end, see replay.d. data: base64)
//   part, number, offset                   (the next part of a recording that the player gets)
//   bridge, start, chat, reports, accounts (from the Discord bot, who needs the role "bridge". chat: 1 if it connects the room with Discord,
//                                          reports: 1 if it wants to get them, accounts: 1 if players can link their accounts)
//   bridge, say, id, name, text            (from the Discord bot: what someone writes on Discord, id: who it is)
//   bridge, account, request, id, name, command, code
//                                          (from the Discord bot: someone types a code that a player has got. command: link, recover,
//                                          confirm (after recover). request: is repeated in the answer)
//   play, ticket                           (first message of the connection for a game)
// server, on the connection for a game:
//   nickname, number, nickname             (to the host, before the guest with this number is announced, see relay.d)
// server:
//   welcome, nickname, server, message of the day
//   nickname, nickname                     (the nickname of the player has changed)
//   room, name, topic                      (the player is in this room now)
//   rooms, (name, topic, number of players)...
//   players, (nickname, state)...          (in the room of the player. state: empty, away or the name of the game)
//   games, (game, name, map, host, players, slots, state, password, commit, nicknames)... (password: 1 if there is one,
//                                          nicknames: of everyone in the game, separated by line breaks)
//   chat, nickname, text                   (in the room. nickname: empty for what happens there)
//   notice, text                           (from the server to this player, also shown in a lobby or a game, as whispers)
//   action, nickname, text                 (/me)
//   whisper, nickname, text
//   whispered, nickname, text              (what the player has whispered)
//   play, game, ticket                     (the game can be joined with this ticket)
//   replay, number, end                    (to the host of a recorded game: the frames until end have arrived. Also to every new host)
//   download, number, name, size           (the player gets a recording, see part)
//   part, number, offset, data             (data: base64)
//   bridge, started                        (to the Discord bot)
//   online, (nickname, game)...            (to the Discord bot: all players on the server)
//   report, number, state, time, nickname, reported, reason, messages, closed by, result
//                                          (to the Discord bot: what a player has reported. state: open, closed. time: Unix time)
//   reports, (number)...                   (to the Discord bot: all that exist, the others were removed)
//   account, request, result, text, code   (to the Discord bot: answer to someone on Discord. result: done, refused, confirm (the bot asks for it))
//   refused, reason, text                  (create or join. reason: version, password, gone, full, other)
//   bye, text                              (the server closes the connection)

import network, secure, util;
import translation: translated;
import std.algorithm, std.array, std.exception, std.conv, std.utf: validate;
import core.time;

enum serverProtocol=1;
enum serverPort=9117;
enum maxServerMessage=1<<18; // (bytes)
enum maxServerTexts=1<<14;
enum maxReplayPart=1<<17; // (bytes, before base64)
enum maxReplaySize=1<<26;
enum maxChatLength=512, maxNicknameLength=24, maxGameNameLength=48;

void sendMessage(Connection connection,scope const(char[])[] texts...)in{
	assert(texts.length<=maxServerTexts);
}do{
	Array!ubyte data;
	foreach(text;texts){
		auto length=cast(uint)text.length;
		foreach(i;0..4) data~=cast(ubyte)(length>>8*i);
		data~=cast(ubyte[])text;
	}
	enforce(data.length<=maxServerMessage,"message too long");
	connection.send(Packet.serverMessage(data.length),data.data);
}
string[] readMessage(scope ubyte[] data){
	string[] texts;
	enforce(data.length<=maxServerMessage,"message too long");
	while(data.length){
		enforce(data.length>=4&&texts.length<maxServerTexts,"bad message");
		uint length=0;
		foreach(i;0..4) length|=uint(data[i])<<8*i;
		data=data[4..$];
		enforce(length<=data.length,"bad message");
		auto text=(cast(char[])data[0..length]).idup;
		validate(text);
		texts~=text;
		data=data[length..$];
	}
	enforce(texts.length,"empty message");
	return texts;
}

struct ServerGame{ // (an entry of the list of games)
	string id, name, map, host;
	int players, slots;
	bool playing, hasPassword;
	string commit;
	string[] nicknames;
}
struct ServerRoom{ string name, topic; int players; }
struct ServerPlayer{ string nickname, game; }
struct ServerLine{ // (of the chat)
	string text;
	bool personal=false; // (for this player only: also shown while the player is in a lobby or a game)
}

// where a server is and how this player identifies itself to it
struct ServerLogin{
	string host;
	ushort port=serverPort;
	string wsUrl; // (non-empty: connect over this WebSocket URL instead of raw TCP to host:port; native)
	string wsCaFile; // (optional CA certificate file for wss://; empty: system certificates)
	bool useZerotier=false;
	KeyPair keys;
	string serverKeysFile; // (the key of a server is saved at the first connection, afterwards the server must have it)
	string ticket; // (for the connection of a game)
	static ServerLogin parse(string address,bool useZerotier,KeyPair keys,string serverKeysFile){ // address: host, host:port or http(s):// / ws(s):// URL
		import std.string: strip, indexOf;
		ServerLogin login={host: address.strip, useZerotier: useZerotier, keys: keys, serverKeysFile: serverKeysFile};
		string rest=login.host, wsScheme, path;
		auto schemeEnd=rest.indexOf("://");
		if(schemeEnd>0){
			auto scheme=rest[0..schemeEnd];
			rest=rest[schemeEnd+3..$];
			if(scheme=="https"||scheme=="wss"){ wsScheme="wss"; login.port=443; }
			else if(scheme=="http"||scheme=="ws"){ wsScheme="ws"; login.port=80; }
			else throw new Exception("bad server address "~address);
		}
		auto slash=rest.indexOf("/");
		if(slash>=0){ path=rest[slash..$]; rest=rest[0..slash]; } // a URL path belongs to the WebSocket request only
		login.host=rest;
		auto parts=rest.findSplit(":");
		if(parts[1].length){
			login.host=parts[0];
			try login.port=parts[2].to!ushort;
			catch(ConvException) throw new Exception("bad server address "~address);
		}
		if(!login.host.length) throw new Exception("bad server address "~address);
		if(wsScheme.length){ // WebSocket transport; https/http are convenient spellings for wss/ws
			auto defaultPort=wsScheme=="wss"?443:80;
			login.wsUrl=wsScheme~"://"~login.host~(login.port==defaultPort?"":":"~login.port.to!string)~(path.length?path:"/");
		}
		return login;
	}
	bool acceptServer(ref const Key key){
		import std.file: exists, readText, append;
		auto address=text(host,":",port), known=keyToText(key);
		if(exists(serverKeysFile)) foreach(line;readText(serverKeysFile).splitter('\n')){
			auto entry=line.findSplit(" ");
			if(entry[0]==address) return entry[2].startsWith(known);
		}
		append(serverKeysFile,text(address," ",known,"\n"));
		return true;
	}
	SecureConnection secure(Connection connection){
		auto result=new SecureConnection(enforce(cast(ConnectionImpl)connection),keys,false);
		auto login=this;
		result.acceptServer=(ref const Key key)=>login.acceptServer(key);
		return result;
	}
}

// a player's connection to a dedicated server (not to one of its games, see Network.joinGame), which stays open during games
final class InternetSession{
	enum Status{ connecting, loggingIn, online, closed }
	Status status=Status.connecting;
	string error; // (why it is closed)
	ServerLogin login;
	string commit;
	string nickname, server;
	string room, topic;
	ServerRoom[] rooms;
	ServerPlayer[] players; // (in the room)
	ServerGame[] games;
	string ticket; // (a game that can be joined now, see Network.joinGame)
	string refusedReason, refusedText; // (creating or joining a game was refused)
	void delegate(string[] message) onMessage=null; // (all messages of the server, before they are handled here)
	ServerLine[] chat; // (lines that were not shown yet)
	private Joiner joiner;
	private SecureConnection connection;
	private MonoTime deadline;
	private string[] reported; // (as host of a game)
	bool replayRequested=false; // (as host of a game that the server records: it has the frames until replayFrame, see ReplaySender)
	int replayNumber, replayFrame;
	string replayFolder;
	private struct Download{ int number=-1; string filename; size_t size; ubyte[] data; bool wanted; MonoTime next; }
	private Download download;
	enum timeout=10.seconds;
	this(ServerLogin login,string commit,string nickname,string replayFolder="replays"){
		this.replayFolder=replayFolder;
		this.login=login;
		this.commit=commit;
		this.nickname=nickname;
		deadline=MonoTime.currTime+timeout;
	}
	bool online(){ return status==Status.online; }
	void step(){
		if(status==Status.closed) return;
		try{
			if(status==Status.connecting){
				if(auto base=joiner.tryJoinServer(login.host,login.port,login.useZerotier,login.wsUrl,login.wsCaFile)){
					connection=login.secure(base);
					connection.waitOnClose=false;
					connection.rawDataLimit=maxServerMessage;
					sendMessage(connection,"login",serverProtocol.to!string,commit,nickname);
					status=Status.loggingIn;
				}
			}
			while(connection&&status!=Status.closed&&connection.ready){
				auto packet=connection.receive();
				if(isHeaderType(packet.type)) connection.receiveRaw((scope ubyte[] data){ if(packet.type==PacketType.serverMessage) received(readMessage(data)); });
				else if(packet.type==PacketType.ping) connection.send(Packet.ack(packet.pingId));
			}
			if(online&&download.wanted&&MonoTime.currTime>=download.next){ // (not faster than the server allows)
				download.wanted=false;
				download.next=MonoTime.currTime+100.msecs;
				send("part",download.number.to!string,download.data.length.to!string);
			}
			if(status!=Status.closed&&connection&&!connection.alive)
				close(connection.error.length?translated("Connection failed: %s",connection.error):translated(status==Status.online?"The connection to the server was lost.":"The server does not answer."));
			if(!online&&status!=Status.closed&&MonoTime.currTime>=deadline) close(translated("The server does not answer."));
		}catch(Exception e) close(e.msg);
	}
	void close(string reason=null){
		if(status==Status.closed) return;
		joiner.abort();
		if(connection&&connection.alive){
			connection.send(Packet.disconnect());
			connection.close();
		}
		error=reason;
		status=Status.closed;
	}
	private void send(scope const(char[])[] texts...){ if(online&&connection.alive) sendMessage(connection,texts); }
	void bridge(scope const(char[])[] texts...){ send(["bridge"]~texts); }
	void say(string text){ send("chat",text); }
	void whisper(string nickname,string text){ send("whisper",nickname,text); }
	void enterRoom(string name){ send("room",name); }
	void createGame(string name,string password){ refusedReason=null; send("create",name,password); }
	void joinGame(string id,string password){ refusedReason=null; send("join",id,password); }
	void reportGame(string map,int players,int slots,bool playing){ // (as host of a game)
		auto message=["game",map,players.to!string,slots.to!string,playing?"playing":"lobby"];
		if(message==reported) return;
		reported=message;
		send(message);
	}
	void leftGame(){ reported=null; }
	void startReplay(string gameId){ send("replay","start",gameId); }
	void sendReplay(int number,int first,int end,scope const(ubyte)[] data){
		import std.base64: Base64;
		send("replay",number.to!string,first.to!string,end.to!string,Base64.encode(data));
	}
	private void startDownload(int number,string name,int size){
		enforce(number>=0&&0<size&&size<=maxReplaySize,"bad recording");
		if(download.number!=-1){
			chat~=ServerLine(translated("Wait until the other recording has arrived."),true);
			return;
		}
		import std.ascii: isAlphaNum;
		import std.path: buildPath;
		auto file=text(login.host,"-",number,"-",name).map!(c=>c<128&&isAlphaNum(cast(char)c)||"-. ()".canFind(c)?cast(char)c:'_').array.idup; // (names from the server)
		download=Download(number,buildPath(replayFolder,file[0..min($,120)]~".rcp"),size,null,true,MonoTime.currTime);
	}
	private void downloaded(int number,int offset,string part){
		if(number!=download.number||offset!=download.data.length) return;
		import std.base64: Base64;
		auto data=Base64.decode(part);
		enforce(data.length&&data.length<=download.size-download.data.length,"bad recording");
		download.data~=data;
		download.wanted=download.data.length<download.size;
		if(download.wanted) return;
		scope(exit) download=Download.init;
		import std.file: exists, mkdirRecurse, write;
		try{
			if(!exists(replayFolder)) mkdirRecurse(replayFolder);
			write(download.filename,download.data);
			chat~=ServerLine(translated("The recording was saved to '%s'.",download.filename),true);
		}catch(Exception e) chat~=ServerLine(translated("The recording cannot be saved: %s",e.msg),true);
	}
	string takeTicket(){
		auto result=ticket;
		ticket=null;
		return result;
	}
	private void received(string[] message){
		if(onMessage) onMessage(message);
		string argument(size_t i){ return i<message.length?message[i]:""; }
		static int number(string text){
			try return text.to!int;
			catch(ConvException) return 0;
		}
		void show(T...)(T parts){ chat~=ServerLine(text(parts)); }
		void showPersonal(T...)(T parts){ chat~=ServerLine(text(parts),true); }
		switch(message[0]){
			case "welcome":
				nickname=argument(1);
				server=argument(2);
				status=Status.online;
				if(argument(3).length) show(argument(3));
				break;
			case "nickname": nickname=argument(1); break;
			case "room":
				if(room!=argument(1)&&room.length) show(translated("Room: %s",argument(1)));
				room=argument(1);
				if(topic!=argument(2)&&argument(2).length) show(argument(2));
				topic=argument(2);
				break;
			case "rooms":
				rooms=null;
				for(size_t i=1;i+3<=message.length;i+=3) rooms~=ServerRoom(message[i],message[i+1],number(message[i+2]));
				break;
			case "players":
				players=null;
				for(size_t i=1;i+2<=message.length;i+=2) players~=ServerPlayer(message[i],message[i+1]);
				break;
			case "games":
				games=null;
				for(size_t i=1;i+10<=message.length;i+=10)
					games~=ServerGame(message[i],message[i+1],message[i+2],message[i+3],number(message[i+4]),number(message[i+5]),message[i+6]=="playing",message[i+7]=="1",message[i+8],message[i+9].split("\n"));
				break;
			case "chat": show(argument(1),argument(1).length?": ":"",argument(2)); break;
			case "notice": showPersonal(argument(1)); break;
			case "action": show("* ",argument(1)," ",argument(2)); break;
			case "whisper": showPersonal("*",argument(1),"* ",argument(2)); break; // (formats of the original's internet chat)
			case "whispered": showPersonal(translated("*to %s* %s",argument(1),argument(2))); break;
			case "play": ticket=argument(2); break;
			case "refused":
				refusedReason=argument(1);
				refusedText=argument(2);
				break;
			case "replay":
				replayNumber=number(argument(1));
				replayFrame=max(0,number(argument(2)));
				replayRequested=true;
				break;
			case "download": startDownload(number(argument(1)),argument(2),number(argument(3))); break;
			case "part": downloaded(number(argument(1)),number(argument(2)),argument(3)); break;
			case "bye": close(argument(1)); break;
			default: break;
		}
	}
}
