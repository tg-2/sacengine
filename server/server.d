// copyright © tg
// distributed under the terms of the agplv3 license
// https://www.gnu.org/licenses/agpl-3.0.txt

// Dedicated server for the Internet mode: accounts, nicknames, roles, chat rooms, list of games and a relay for each game (see
// relay.d). It does not simulate the games, one of the players hosts each of them.
// The connections are encrypted (secure.d), an account is the public key of a player. The messages are explained in internet.d.
// The owner administrates the server in its console or, as a player with the role operator, with the same commands in the chat.

import internet, network, relay, secure, zerotierrelay, util: Array;
import std.stdio, std.conv, std.exception, std.algorithm, std.array, std.json, std.format: format;
import std.string: strip, startsWith, indexOf;
import std.datetime: Clock;
import core.time, core.thread;
static import std.uni, std.ascii, std.path, std.file;

struct Options{
	ushort port=serverPort;
	string name="SacEngine server";
	string folder="server-data"; // (accounts, rooms, bans, key of the server, recordings)
	bool replays=true;
	string[] operators; // (nicknames or keys)
	bool newAccounts=true; // (false: only players who already have an account, others need /account add)
	int maxGames=64, maxPlayers=512;
	string privacy, contact; // (shown to the players: address of the privacy note, who runs the server and how to reach them)
	int reportDays=90; // (closed reports are removed after this time)
	int logDays=30; // (0: the log is not saved)
	ulong zerotierNetwork=0;
	string zerotierIdentity="zerotier-identity-server";
	bool zerotierRelay=false; // (for players in a browser, see zerotierrelay.d)
}

enum operatorRole="operator", moderatorRole="moderator", bridgeRole="bridge"; // (other roles only open private rooms. bridge: the Discord bot)
enum discordSuffix=" (Discord)"; // (after the names of people who write on Discord, nicknames cannot end like this)
enum maxDiscordNameLength=32;
enum defaultRoom="Lobby";

final class Account{
	string key, nickname;
	string[] roles;
	long mutedUntil=0; // (Unix time)
	long created=0, seen=0;
	string discord; // (id of the linked Discord account, empty: none. See Server.discordAccount)
	string informed; // (which privacy note the player was told about, see Server.inform)
	RateLimit reports;
	this(){ reports=RateLimit(3,1.0f/300); }
	bool hasRole(string role){ return roles.canFind(role); }
	bool isOperator(){ return hasRole(operatorRole); }
	bool isModerator(){ return isOperator||hasRole(moderatorRole); }
	bool recoverable(){ return !isModerator&&!hasRole(bridgeRole); } // (with Discord. The others need an operator)
}
struct Line{ // (of the chat)
	long time;
	string key, nickname, text; // (key: of the account, or discordKey)
	bool whisper=false;
}
// the last lines, only in memory: they are saved if somebody reports them
struct History{
	enum maxLines=20, maxAge=3600; // (seconds)
	private Line[] lines;
	void add(Line line){
		lines=lines[$-min($,maxLines-1)..$]~line;
		get();
	}
	Line[] get(){
		while(lines.length&&lines[0].time<now()-maxAge) lines=lines[1..$];
		return lines;
	}
	void remove(string key){ lines=lines.filter!(line=>line.key!=key).array; }
}
final class Room{
	string name, topic;
	History history;
	string[] roles; // (who can see and enter the room, empty: everyone)
	bool openTo(Account account){ return !roles.length||account.isOperator||roles.any!(role=>account.hasRole(role)); }
}
struct Ban{
	string nickname, reason;
	long until; // (Unix time, 0: forever)
}

struct RateLimit{ // (a few at once, then so many per second)
	float burst, perSecond, available;
	MonoTime last;
	this(float burst,float perSecond){
		this.burst=available=burst;
		this.perSecond=perSecond;
		last=MonoTime.currTime;
	}
	bool take(){
		auto time=MonoTime.currTime;
		available=min(burst,available+perSecond*(time-last).total!"msecs"/1000.0f);
		last=time;
		if(available<1.0f) return false;
		available-=1.0f;
		return true;
	}
}

final class Game{
	int id;
	string name, password, commit;
	RelayGame relay;
	Account[int] members; // (by the number of the player on the relay)
	string[string] nicknames; // (by key: a player who returns has the same nickname in the game as before)
	string map="", state="lobby";
	int players=1, slots=0;
	MonoTime created;
	Replay replay; // (null: the game is not recorded)
	Account host(){ return relay.hasHost?members.get(relay.host.id,null):null; }
}
// a recording: the parts that the hosts of the game send are written to a file as they come (see replay.d), the server does not need
// to understand them. Each recording has a folder: replays/YEAR-MONTH/NUMBER/recording.rcp and info.json
final class Replay{
	int number;
	string folder;
	string gameId, name, map, commit, owner; // (owner: key of the host who started the game)
	long started=0;
	int end=0; // (the frames until this one have arrived)
	string[] keys, nicknames; // (of everyone who was in the game)
	string[] erase; // (nicknames that still have to be removed from the recording, see Server.eraseAccount)
	bool eraseFailed=false; // (tried again when the server is started again)
	bool public_=false;
	bool running=false;
	Session host; // (who sends it, see askForReplay)
	MonoTime closing; // (when the game is over: the last part may still be on its way)
	string dataFile(){ return std.path.buildPath(folder,"recording.rcp"); }
	bool openTo(Account account){ return public_||account.isOperator||keys.canFind(account.key); }
	string description(){
		auto minutes=end/(60*60);
		return text(number,": ",dateText(started),", ",name,", ",map,", ",minutes," min, ",nicknames.join(", "),public_?" (public)":"");
	}
	void save(){
		Server.write(std.path.buildPath(folder,"info.json"),["number": JSONValue(number), "gameId": JSONValue(gameId), "name": JSONValue(name), "map": JSONValue(map), "commit": JSONValue(commit),
		                     "owner": JSONValue(owner), "started": JSONValue(started), "end": JSONValue(end), "keys": JSONValue(keys), "nicknames": JSONValue(nicknames),
		                     "public": JSONValue(public_), "erase": JSONValue(erase)]);
	}
	static Replay load(string folder){
		auto data=Server.read(std.path.buildPath(folder,"info.json"));
		auto replay=new Replay();
		replay.folder=folder;
		replay.number=cast(int)data["number"].integer;
		replay.gameId=data["gameId"].str;
		replay.name=data["name"].str;
		replay.map=data["map"].str;
		replay.commit=data["commit"].str;
		replay.owner=data["owner"].str;
		replay.started=data["started"].integer;
		replay.end=cast(int)data["end"].integer;
		replay.keys=data["keys"].array.map!(value=>value.str).array;
		replay.nicknames=data["nicknames"].array.map!(value=>value.str).array;
		replay.public_=data["public"].boolean;
		if(auto erase="erase" in data) replay.erase=erase.array.map!(value=>value.str).array;
		return replay;
	}
}

// a player tells the moderators about another one
final class Report{
	int number;
	long created=0, closed=0; // (closed: 0 while it is open)
	string reporterKey, reporter, reportedKey, reported; // (nicknames at that time)
	string reason;
	string room;
	Line[] lines; // (what was written before, see Server.report)
	string closedBy, result;
	bool told=false; // (the player who has reported it knows the result)
	JSONValue[string] data(){
		return ["number": JSONValue(number), "created": JSONValue(created), "closed": JSONValue(closed), "reporterKey": JSONValue(reporterKey), "reporter": JSONValue(reporter),
		        "reportedKey": JSONValue(reportedKey), "reported": JSONValue(reported), "reason": JSONValue(reason), "room": JSONValue(room),
		        "lines": JSONValue(lines.map!(line=>JSONValue(["time": JSONValue(line.time), "key": JSONValue(line.key), "nickname": JSONValue(line.nickname), "text": JSONValue(line.text), "whisper": JSONValue(line.whisper)])).array),
		        "closedBy": JSONValue(closedBy), "result": JSONValue(result), "told": JSONValue(told)];
	}
	static Report load(string file){
		auto data=Server.read(file);
		auto report=new Report();
		report.number=cast(int)data["number"].integer;
		static foreach(name;["created","closed"]) mixin("report."~name)=data[name].integer;
		static foreach(name;["reporterKey","reporter","reportedKey","reported","reason","room","closedBy","result"]) mixin("report."~name)=data[name].str;
		foreach(line;data["lines"].array) report.lines~=Line(line["time"].integer,line["key"].str,line["nickname"].str,line["text"].str,line["whisper"].boolean);
		report.told=data["told"].boolean;
		return report;
	}
	string[] linesText(){ return lines.map!(line=>text(dateText(line.time)[$-5..$]," ",line.nickname,line.whisper?" (whisper)":"",": ",line.text)).array; }
}

struct DiscordUser{ // (someone who writes on Discord)
	string id, name;
	long mutedUntil=0;
}

struct DiscordCode{ // (a player gets it with /link or /recover, and types it on Discord)
	Account account;
	bool recover;
	MonoTime until;
}

struct Ticket{
	Account account;
	Game game;
	MonoTime until;
}

final class Session{ // a player who is connected
	SecureConnection connection;
	string address; // (only kept while the player is connected, and for bans until the server is restarted)
	WebSocketServerConnection proxied; // (from a tunnel or proxy on this computer, which has not said the address yet)
	WebSocketServerConnection request; // (may ask for the ZeroTier relay)
	Account account; // (null: has not logged in yet)
	Room room;
	string commit;
	MonoTime opened, received;
	RateLimit messages, chat;
	Replay download; // (that the player gets)
	History whispers; // (that the player has received)
	bool bridge=false, bridgesChat=false, bridgesReports=false, bridgesAccounts=false; // (Discord bot, see Server.bridged)
	bool closing=false;
	this(SecureConnection connection,string address){
		this.connection=connection;
		this.address=address;
		opened=received=MonoTime.currTime;
		messages=RateLimit(60,15);
		chat=RateLimit(6,0.8f);
	}
	void send(scope const(char[])[] texts...){ sendMessage(connection,texts); }
	void notice(scope const(char)[] text){ send("notice",text); }
	void bye(string reason){
		if(closing) return;
		if(connection.established) send("bye",reason);
		closing=true;
	}
}

long now(){ return Clock.currTime.toUnixTime; }
string dateText(long time){
	import std.datetime: SysTime;
	auto date=SysTime.fromUnixTime(time);
	return format("%04d-%02d-%02d %02d:%02d",date.year,cast(int)date.month,date.day,date.hour,date.minute);
}
string folded(const(char)[] name){ return std.uni.toLower(name).idup; } // (nicknames only differ if this differs)
void log(T...)(T args){
	auto time=Clock.currTime;
	auto line=text(format("%04d-%02d-%02d %02d:%02d:%02d ",time.year,cast(int)time.month,time.day,time.hour,time.minute,time.second),args);
	writeln(line);
	stdout.flush();
	LogFiles.write(line);
}
// the log is also saved, one file for each day
struct LogFiles{
	private __gshared{
		string folder; // (null: it is not saved)
		int days;
		string day;
		File file;
	}
	enum maxSize=1<<26;
	static void start(string folder,int days){
		if(days<=0) return;
		this.folder=folder;
		this.days=days;
	}
	static void write(string line){
		if(!folder.length) return;
		try{
			if(day!=line[0..10]){
				std.file.mkdirRecurse(folder);
				day=line[0..10];
				file=File(std.path.buildPath(folder,day~".txt"),"a");
				removeOld();
			}
			if(file.size>maxSize) return;
			file.writeln(line);
			file.flush();
		}catch(Exception e) stderr.writeln("cannot save the log: ",e.msg);
	}
	static void removeOld(){
		auto oldest=dateText(now()-days*86400L)[0..10];
		foreach(entry;std.file.dirEntries(folder,"????-??-??.txt",std.file.SpanMode.shallow).array)
			if(std.path.baseName(entry.name)[0..10]<oldest) std.file.remove(entry.name);
	}
}
// text of a player, without line breaks and other control characters
string cleaned(const(char)[] text,size_t maxLength){
	auto result=appender!string;
	foreach(dchar c;text){
		if(std.uni.isControl(c)||std.uni.isFormat(c)||c=='\u2028'||c=='\u2029') c=' ';
		if(result.data.length+4>maxLength) break;
		result~=c;
	}
	return result.data.strip;
}
// words separated by spaces, "..." is one word
string[] words(string text){
	string[] result;
	for(;;){
		text=text.strip;
		if(!text.length) return result;
		auto quoted=text[0]=='"';
		if(quoted) text=text[1..$];
		auto end=text.indexOf(quoted?'"':' ');
		if(end==-1) end=text.length;
		result~=text[0..end];
		text=text[min($,end+1)..$];
	}
}

final class Server{
	Options options;
	KeyPair keys;
	Listener listener;
	Account[string] accounts; // (by key)
	Account[string] byNickname; // (by folded nickname)
	Room[] rooms;
	Ban[string] bans; // (by key)
	long[string] bannedAddresses; // (until, not saved)
	string[] bannedNicknames; // (folded, with * and ?)
	string messageOfTheDay;
	Session[] sessions;
	Game[] games;
	int nextGame=1;
	Replay[] replays; // (by number)
	int nextReplay=1;
	Ticket[string] tickets;
	bool changed=false, listsChanged=false; // (server.json has to be saved, the lists have to be sent)
	MonoTime lastSaved, lastSent, lastPing;

	this(Options options){
		this.options=options;
		if(!std.file.exists(options.folder)) std.file.mkdirRecurse(options.folder);
		keys=KeyPair.fromFile(std.path.buildPath(options.folder,"server-key"));
		load();
		if(!rooms.length){
			auto room=new Room();
			room.name=defaultRoom;
			rooms~=room;
			changed=true;
		}
		foreach(who;options.operators){
			auto account=findAccount(who);
			if(!account&&who.length==64) account=addAccount(keyToText(*[keyFromText(who)].ptr),"operator");
			enforce(account,text("there is no account ",who," (nickname or key)"));
			if(!account.isOperator){
				account.roles~=operatorRole;
				changedAccounts[account.key]=true;
			}
		}
		save();
		loadReplays();
		loadDiscordUsers();
		loadReports();
		if(options.zerotierNetwork){
			import zerotier: ZerotierConnector;
			ZerotierConnector zerotier;
			zerotier.identityFolder=options.zerotierIdentity;
			zerotier.netId=options.zerotierNetwork;
			while(!zerotier.step()) Thread.sleep(50.msecs);
		}
		if(options.zerotierRelay) zerotierRelay=new ZerotierRelay();
		listener.make(!!options.zerotierNetwork,options.port);
	}

	// saved data: each file is one record, and only the records that have changed are written
	//   server.json                      rooms, banned nicknames, message of the day
	//   players/KK/KEY/account.json      everything about one player is in a folder (KK: the first two digits of the key)
	//   players/KK/KEY/ban.json          (stays if the account is removed)
	//   discord/ID.json                  people on Discord, only while they are muted here
	//   reports/NUMBER.json              see Report

	string dataFile(){ return std.path.buildPath(options.folder,"server.json"); }
	string playersFolder(){ return std.path.buildPath(options.folder,"players"); }
	string playerFile(string key,string name){ return std.path.buildPath(playersFolder,key[0..2],key,name); }
	bool[string] changedAccounts, changedBans; // (by key)
	string discordFile(string id){ return std.path.buildPath(options.folder,"discord",id~".json"); }
	void saveDiscordUser(DiscordUser user){
		auto file=discordFile(user.id);
		if(user.mutedUntil>now()) write(file,["name": JSONValue(user.name), "mutedUntil": JSONValue(user.mutedUntil)]);
		else if(std.file.exists(file)) std.file.remove(file);
	}
	void loadDiscordUsers(){
		auto folder=std.path.buildPath(options.folder,"discord");
		if(!std.file.exists(folder)) return;
		foreach(file;std.file.dirEntries(folder,"*.json",std.file.SpanMode.shallow)){
			auto value=read(file.name);
			discordUsers~=DiscordUser(std.path.baseName(file.name,".json"),value["name"].str,value["mutedUntil"].integer);
		}
	}
	static void write(string file,JSONValue[string] data){
		std.file.mkdirRecurse(std.path.dirName(file));
		std.file.write(file~".new",JSONValue(data).toPrettyString);
		std.file.rename(file~".new",file); // (the old file stays intact if something goes wrong)
	}
	static JSONValue read(string file){
		try return parseJSON(std.file.readText(file));
		catch(Exception e) throw new Exception(text("cannot read ",file,": ",e.msg));
	}
	static string[] texts(JSONValue values){ return values.array.map!(value=>value.str).array; }
	void load(){
		if(std.file.exists(dataFile)){
			auto data=read(dataFile);
			foreach(value;data["rooms"].array){
				auto room=new Room();
				room.name=value["name"].str;
				room.topic=value["topic"].str;
				room.roles=texts(value["roles"]);
				rooms~=room;
			}
			bannedNicknames=texts(data["bannedNicknames"]);
			messageOfTheDay=data["messageOfTheDay"].str;
		}
		if(!std.file.exists(playersFolder)) return;
		foreach(group;std.file.dirEntries(playersFolder,std.file.SpanMode.shallow)) if(group.isDir)
			foreach(folder;std.file.dirEntries(group.name,std.file.SpanMode.shallow)) if(folder.isDir) loadPlayer(std.path.baseName(folder.name));
	}
	void loadPlayer(string key){
		if(key.length!=64) return;
		auto accountFile=playerFile(key,"account.json"), banFile=playerFile(key,"ban.json");
		if(std.file.exists(accountFile)){
			auto value=read(accountFile);
			auto account=new Account();
			account.key=key;
			account.nickname=value["nickname"].str;
			account.roles=texts(value["roles"]);
			account.mutedUntil=value["mutedUntil"].integer;
			account.created=value["created"].integer;
			account.seen=value["seen"].integer;
			if(auto informed="informed" in value) account.informed=informed.str;
			if(auto discord="discord" in value) account.discord=discord.str;
			accounts[key]=account;
			for(int i=1;folded(account.nickname) in byNickname;i++){ // (the server was stopped while it was saving)
				account.nickname=text("Player",i);
				changedAccounts[key]=true;
			}
			byNickname[folded(account.nickname)]=account;
		}
		if(std.file.exists(banFile)){
			auto value=read(banFile);
			bans[key]=Ban(value["nickname"].str,value["reason"].str,value["until"].integer);
		}
	}
	void save(){
		if(changed){
			JSONValue[] roomValues;
			foreach(room;rooms) roomValues~=JSONValue(["name": JSONValue(room.name), "topic": JSONValue(room.topic), "roles": JSONValue(room.roles)]);
			write(dataFile,["rooms": JSONValue(roomValues), "bannedNicknames": JSONValue(bannedNicknames), "messageOfTheDay": JSONValue(messageOfTheDay)]);
			changed=false;
		}
		static void remove(string file){
			if(std.file.exists(file)) std.file.remove(file);
			auto folder=std.path.dirName(file); // (its name is the key of the player)
			if(std.file.exists(folder)&&std.file.dirEntries(folder,std.file.SpanMode.shallow).empty) std.file.rmdir(folder);
		}
		// (replaced accounts are removed first: no two files with the same nickname)
		foreach(key;changedAccounts.keys) if(key !in accounts){
			remove(playerFile(key,"account.json"));
			changedAccounts.remove(key);
		}
		foreach(key;changedAccounts.keys){
			auto account=accounts[key];
			write(playerFile(key,"account.json"),["nickname": JSONValue(account.nickname), "roles": JSONValue(account.roles), "mutedUntil": JSONValue(account.mutedUntil),
			                                      "created": JSONValue(account.created), "seen": JSONValue(account.seen), "informed": JSONValue(account.informed), "discord": JSONValue(account.discord)]);
			changedAccounts.remove(key);
		}
		foreach(key;changedBans.keys){
			auto file=playerFile(key,"ban.json");
			if(auto ban=key in bans) write(file,["nickname": JSONValue(ban.nickname), "reason": JSONValue(ban.reason), "until": JSONValue(ban.until)]);
			else remove(file);
			changedBans.remove(key);
		}
	}

	// accounts

	Account findAccount(const(char)[] who){ // nickname or key
		if(auto account=folded(who) in byNickname) return *account;
		if(auto account=folded(who) in accounts) return *account;
		return null;
	}
	Session sessionOf(Account account){
		foreach(session;sessions) if(session.account is account&&!session.closing) return session;
		return null;
	}
	Game gameOf(Account account){
		foreach(game;games) if(game.members.byValue.any!(member=>member is account)) return game;
		return null;
	}
	bool nicknameBanned(string nickname){
		return bannedNicknames.any!(pattern=>std.path.globMatch(folded(nickname),pattern));
	}
	// why nobody can have this nickname, null: it is free
	string nicknameProblem(string nickname,Account account){
		if(!nickname.length) return "a nickname cannot be empty";
		if(nickname.length>maxNicknameLength) return text("a nickname can have at most ",maxNicknameLength," bytes");
		if(cleaned(nickname,size_t.max)!=nickname||nickname.canFind("  ")||nickname.canFind('"')||nickname.startsWith("/")) return "a nickname cannot contain these characters";
		if(nickname.length==64) return "a nickname cannot look like a key";
		if(nicknameBanned(nickname)||folded(nickname).endsWith(folded(discordSuffix).strip)) return "this nickname is not allowed";
		if(auto other=folded(nickname) in byNickname) if(*other !is account) return "this nickname is taken";
		return null;
	}
	Account addAccount(string key,string nickname){
		auto wanted=cleaned(nickname,maxNicknameLength+1).replace("\"","").strip;
		while(wanted.startsWith("/")) wanted=wanted[1..$].strip;
		if(!wanted.length||nicknameBanned(wanted)) wanted="Player";
		auto free=wanted;
		for(int i=2;nicknameProblem(free,null);i++) free=text(cleaned(wanted,maxNicknameLength-4),i);
		auto account=new Account();
		account.key=key;
		account.nickname=free;
		account.created=account.seen=now();
		accounts[key]=account;
		byNickname[folded(free)]=account;
		changedAccounts[key]=true;
		return account;
	}
	void rename(Account account,string nickname){
		auto old=account.nickname;
		byNickname.remove(folded(old));
		account.nickname=nickname;
		byNickname[folded(nickname)]=account;
		changedAccounts[account.key]=listsChanged=true;
		log(old," is now ",nickname);
		if(auto session=sessionOf(account)){
			session.send("nickname",nickname);
			if(session.room) tellRoom(session.room,text(old," is now ",nickname,"."));
		}
	}
	void removeAccount(Account account,string reason){
		disconnect(account,reason);
		accounts.remove(account.key);
		byNickname.remove(folded(account.nickname));
		foreach(code;tickets.keys) if(tickets[code].account is account) tickets.remove(code);
		foreach(code;discordCodes.keys) if(discordCodes[code].account is account) discordCodes.remove(code);
		changedAccounts[account.key]=true;
	}
	// the player has another key now: the new account gets everything of the old one, which is removed
	void moveAccount(Account old,Account replacement){
		auto nickname=old.nickname;
		foreach(role;old.roles) if(!replacement.hasRole(role)) replacement.roles~=role;
		replacement.created=min(old.created,replacement.created);
		replacement.mutedUntil=max(old.mutedUntil,replacement.mutedUntil);
		if(old.discord.length) replacement.discord=old.discord;
		foreach(replay;replays) if(replay.keys.canFind(old.key)){
			foreach(ref key;replay.keys) if(key==old.key) key=replacement.key;
			if(replay.owner==old.key) replay.owner=replacement.key;
			replay.save();
		}
		foreach(report;reports) if(old.key==report.reporterKey||old.key==report.reportedKey){
			if(report.reporterKey==old.key) report.reporterKey=replacement.key;
			if(report.reportedKey==old.key) report.reportedKey=replacement.key;
			Server.write(reportFile(report),report.data);
		}
		removeAccount(old,"Your account has another key now.");
		rename(replacement,nickname);
		leaveClosedRooms();
	}
	void disconnect(Account account,string reason){ // from the server and from games
		if(auto session=sessionOf(account)) session.bye(reason);
		foreach(game;games) foreach(id,member;game.members) if(member is account){
			if(game.relay.hasHost&&game.relay.host.id==id) game.relay.host.connection.close();
			else foreach(ref peer;game.relay.peers.data) if(peer.id==id) peer.connection.close();
		}
	}
	string banReason(string key){ // (null: not banned)
		auto ban=key in bans;
		if(!ban) return null;
		if(ban.until&&ban.until<=now()){
			bans.remove(key);
			changedBans[key]=true;
			return null;
		}
		return text("You are banned from this server",ban.reason.length?text(" (",ban.reason,")"):"",".");
	}

	// rooms

	Room findRoom(string name){
		foreach(room;rooms) if(folded(room.name)==folded(name)) return room;
		return null;
	}
	void tellRoom(Room room,string text,string kind="chat",string nickname=""){
		foreach(session;sessions) if(session.room is room&&!session.closing) session.send(kind,nickname,text);
	}
	void enterRoom(Session session,Room room){
		if(session.room is room) return;
		auto old=session.room;
		session.room=null;
		if(old) tellRoom(old,text(session.account.nickname," has left the room."));
		tellRoom(room,text(session.account.nickname," has entered the room."));
		session.room=room;
		session.send("room",room.name,room.topic);
		if(!session.bridge&&bridged(room)) session.send("chat","",bridgedText);
		listsChanged=true;
	}
	void leaveClosedRooms(){ // (after rooms or roles have changed)
		foreach(session;sessions)
			if(session.room&&(!rooms.canFind!"a is b"(session.room)||!session.room.openTo(session.account))) enterRoom(session,rooms[0]);
		listsChanged=true;
	}

	// games

	bool refused(Session session,string reason,string text){
		session.send("refused",reason,text);
		return false;
	}
	void giveTicket(Session session,Game game){
		Key code;
		randomBytes(code[]);
		auto ticket=keyToText(code);
		tickets[ticket]=Ticket(session.account,game,MonoTime.currTime+30.seconds);
		session.send("play",game.id.to!string,ticket);
	}
	void createGame(Session session,string name,string password){
		name=cleaned(name,maxGameNameLength);
		if(!name.length) name=text(cleaned(session.account.nickname,maxGameNameLength-10),"'s game");
		if(games.length>=options.maxGames){ refused(session,"other","There are too many games on this server."); return; }
		if(games.any!(game=>folded(game.name)==folded(name))){ refused(session,"other","There is already a game with this name."); return; }
		foreach(code;tickets.keys) if(tickets[code].account is session.account) tickets.remove(code); // (and the game that it was for, see step)
		auto game=new Game();
		game.id=nextGame++;
		game.name=name;
		game.password=password;
		game.commit=session.commit;
		game.created=MonoTime.currTime;
		game.relay.name=text("game ",game.id,": ");
		game.relay.onLeft=(int id){
			game.members.remove(id);
			listsChanged=true;
		};
		games~=game;
		log(session.account.nickname," creates game ",game.id,": ",name);
		giveTicket(session,game);
	}
	void joinGame(Session session,string id,string password){
		Game game=null;
		foreach(candidate;games) if(candidate.id.to!string==id) game=candidate;
		if(!game||!game.relay.hasHost){ refused(session,"gone","This game does not exist anymore."); return; }
		if(game.commit!=session.commit){ refused(session,"version","This game has a different version."); return; }
		if(game.password.length&&password!=game.password&&!session.account.isOperator){ refused(session,"password","Wrong password."); return; }
		giveTicket(session,game);
	}
	bool play(Session session,string code){ // the first message was a ticket: from now on the connection belongs to the game
		auto ticket=code in tickets;
		if(!ticket||ticket.account.key!=keyToText(session.connection.remoteKey)||!games.canFind!"a is b"(ticket.game)) return false;
		auto account=ticket.account;
		auto game=ticket.game;
		tickets.remove(code);
		session.connection.rawDataLimit=1<<16; // (the relayed data comes in smaller parts)
		session.connection.remainingDataLimit=1<<28;
		auto nickname=game.nicknames.require(account.key,account.nickname);
		auto id=game.relay.connected(session.connection,nickname);
		game.members[id]=account;
		log(account.nickname," is in game ",game.id);
		listsChanged=true;
		return true;
	}

	// recordings: nothing is removed automatically, the owner of the server can move or remove the files

	string replayFolder(){ return std.path.buildPath(options.folder,"replays"); }
	void loadReplays(){
		if(!std.file.exists(replayFolder)) return;
		foreach(month;std.file.dirEntries(replayFolder,std.file.SpanMode.shallow)) if(month.isDir)
			foreach(folder;std.file.dirEntries(month.name,std.file.SpanMode.shallow)) if(folder.isDir){
				try replays~=Replay.load(folder.name);
				catch(Exception e) log(e.msg);
			}
		replays.sort!((a,b)=>a.number<b.number);
		if(replays.length) nextReplay=replays[$-1].number+1;
	}
	void startReplay(Session session,string gameId){
		if(!options.replays) return;
		foreach(game;games) if(game.host is session.account&&game.replay&&game.replay.gameId!=cleaned(gameId,64)){ // (the players have restarted the game)
			endReplay(game.replay);
			game.replay=null;
		}
		foreach(game;games) if(game.host is session.account&&!game.replay&&game.state=="playing"){
			auto replay=new Replay();
			replay.number=nextReplay++;
			replay.started=now();
			replay.gameId=cleaned(gameId,64);
			replay.name=game.name;
			replay.map=game.map;
			replay.commit=cleaned(game.commit,64);
			replay.owner=session.account.key;
			replay.folder=std.path.buildPath(replayFolder,dateText(replay.started)[0..7],format("%06d",replay.number));
			std.file.mkdirRecurse(replay.folder);
			std.file.write(replay.dataFile,"");
			replay.running=true;
			game.replay=replay;
			replays~=replay;
			log("game ",game.id," is recorded: ",replay.dataFile);
		}
	}
	// removes an account, and the player from the recordings. Returns whether it is possible now
	bool eraseAccount(Account account){
		if(gameOf(account)||replays.any!(replay=>replay.running&&replay.keys.canFind(account.key))) return false;
		foreach(replay;replays){
			if(!replay.keys.canFind(account.key)) continue;
			foreach(i,ref key;replay.keys) if(key==account.key){ // (twice if the account was moved to a key that was in this game too)
				auto nickname=replay.nicknames[i];
				replay.erase~=nickname;
				replay.erase~=account.key; // (see PartType.players)
				key="";
				replay.nicknames[i]="Deleted player";
				if(folded(replay.name).canFind(folded(nickname))) replay.name="Game";
			}
			if(replay.owner==account.key) replay.owner="";
			replay.save();
		}
		foreach(room;rooms) room.history.remove(account.key);
		foreach(session;sessions) session.whispers.remove(account.key);
		removeAccount(account,"Your account was deleted.");
		return true;
	}
	void stepErase(){ // (one recording at a time)
		foreach(replay;replays) if(replay.erase.length&&!replay.eraseFailed&&!replay.running&&!sessions.any!(session=>session.download is replay)){
			scope(failure) replay.eraseFailed=true;
			if(std.file.exists(replay.dataFile)){
				ubyte[] data;
				auto old=cast(ubyte[])std.file.read(replay.dataFile);
				try data=withoutNicknames(old,replay.erase);
				catch(Exception e) log("the recording ",replay.number," is damaged (",e.msg,"), it is removed because it can contain the name of a deleted player");
				if(data.length){
					std.file.write(replay.dataFile~".new",data);
					std.file.rename(replay.dataFile~".new",replay.dataFile);
				}else std.file.remove(replay.dataFile);
			}
			replay.erase=null;
			replay.save();
			return;
		}
	}
	// the host sends the recording, another player continues it when the host has changed
	void askForReplay(Game game){
		if(!game.replay||!game.replay.running) return;
		auto host=game.host;
		auto session=host?sessionOf(host):null;
		if(!session||session is game.replay.host) return;
		game.replay.host=session;
		session.send("replay",game.replay.number.to!string,game.replay.end.to!string);
	}
	void receivedReplay(Session session,string number,string first,string end,string data){
		foreach(replay;replays) if(replay.running&&replay.host is session&&replay.number.to!string==number){
			import std.base64: Base64;
			auto part=Base64.decode(data);
			int from=first.to!int, to=end.to!int;
			enforce(0<=from&&from<=replay.end&&from<to&&part.length,"bad part of a recording");
			if(std.file.getSize(replay.dataFile)+part.length>maxReplaySize){
				log("the recording ",replay.number," is too large");
				endReplay(replay);
				return;
			}
			std.file.append(replay.dataFile,part);
			replay.end=to;
			replay.save();
		}
	}
	void addReplayPlayers(Game game){
		if(!game.replay) return;
		bool added=false;
		foreach(account;game.members) if(!game.replay.keys.canFind(account.key)){
			game.replay.keys~=account.key;
			game.replay.nicknames~=game.nicknames.get(account.key,account.nickname);
			added=true;
		}
		if(added) game.replay.save();
	}
	void endReplay(Replay replay){
		replay.running=false;
		replay.host=null;
		if(replay.end) return;
		if(std.file.exists(replay.folder)) std.file.rmdirRecurse(replay.folder); // (nothing has arrived)
		replays=replays.filter!(other=>other !is replay).array;
	}
	void stepReplays(){
		foreach(game;games) try{
			askForReplay(game);
			addReplayPlayers(game);
		}catch(Exception e) log("recording of game ",game.id,": ",e.msg);
		foreach(replay;replays.dup) if(replay.running&&!games.any!(game=>game.replay is replay)){
			if(replay.closing==MonoTime.init) replay.closing=MonoTime.currTime+10.seconds;
			else if(MonoTime.currTime>=replay.closing) endReplay(replay);
		}
	}
	// (a game that is still running would show what the other players do)
	Replay findReplay(string number,Account account,scope void delegate(string) output){
		foreach(replay;replays) if(replay.number.to!string==number&&(!account||replay.openTo(account))&&std.file.exists(replay.dataFile)){
			if(!replay.running) return replay;
			output("This game is not over yet.");
			return null;
		}
		output("There is no such recording.");
		return null;
	}
	void sendReplayPart(Session session,string number,string offset){
		auto replay=session.download;
		if(!replay||replay.number.to!string!=number) return;
		auto file=File(replay.dataFile,"rb");
		file.seek(offset.to!uint);
		import std.base64: Base64;
		auto part=file.rawRead(new ubyte[](maxReplayPart));
		if(offset.to!uint+part.length>=file.size) session.download=null;
		if(part.length) session.send("part",number,offset,Base64.encode(part));
	}

	// The Discord bot (bot/bot.d) is a player with the role "bridge". It gets the list of all players, and can connect the room
	// where it is with a channel on Discord: what people write there is shown as if they were in the room

	DiscordUser[] discordUsers; // (who has written something, the last one at the end)
	enum maxDiscordUsers=1000;
	bool bridging(Session session){ return session.bridge&&!session.closing&&session.account&&session.account.hasRole(bridgeRole); }
	bool bridged(Room room){ return sessions.any!(session=>session.room is room&&session.bridgesChat&&bridging(session)); }
	enum bridgedText="This room is connected with Discord: what you write here is also shown there.";
	void bridge(Session session,string[] message){
		string argument(size_t i){ return i<message.length?message[i]:""; }
		if(!session.account.hasRole(bridgeRole)){
			session.notice(text("The role is missing: /role add \"",session.account.nickname,"\" ",bridgeRole));
			return;
		}
		if(argument(1)=="start"){
			bool wasBridged=bridged(session.room);
			session.bridge=true;
			session.bridgesChat=argument(2)=="1";
			session.bridgesReports=argument(3)=="1";
			session.bridgesAccounts=argument(4)=="1";
			session.chat=RateLimit(20,5);
			session.send("bridge","started");
			if(session.bridgesReports){
				foreach(report;reports) sendReport(session,report);
				sendReportNumbers(session);
			}
			if(!wasBridged&&bridged(session.room)) tellRoom(session.room,bridgedText);
			listsChanged=true;
		}else if(argument(1)=="account"&&bridging(session)&&session.bridgesAccounts){
			discordAccount(session,argument(2),argument(3),cleaned(argument(4),maxDiscordNameLength),argument(5),argument(6));
		}else if(argument(1)=="say"&&bridging(session)&&session.bridgesChat&&session.room){
			auto id=argument(2), name=cleaned(argument(3),maxDiscordNameLength).replace("\"","").strip, said=cleaned(argument(4),maxChatLength);
			if(!isDiscordId(id)||!said.length) return;
			auto user=DiscordUser(id,name.length?name:"Someone");
			foreach(known;discordUsers) if(known.id==id) user.mutedUntil=known.mutedUntil;
			discordUsers=discordUsers.filter!(known=>known.id!=id).array~user;
			if(discordUsers.length>maxDiscordUsers){
				auto old=discordUsers.countUntil!(known=>known.mutedUntil<=now());
				if(old!=-1) discordUsers=discordUsers.remove(old);
			}
			if(user.mutedUntil>now()||!session.chat.take()) return;
			session.room.history.add(Line(now(),discordKey(id),user.name~discordSuffix,said));
			foreach(other;sessions) if(other.room is session.room&&!other.closing&&!other.bridge) other.send("chat",user.name~discordSuffix,said);
		}
	}
	static bool isDiscordId(string id){ return id.length&&id.length<=20&&id.all!(c=>'0'<=c&&c<='9'); }
	bool isDiscordName(string who){ return folded(who).endsWith(folded(discordSuffix)); }
	// moderators: /mute "NAME (Discord)" (kicking and banning is possible on Discord)
	void muteDiscordUser(string who,int minutes,scope void delegate(string) done,scope void delegate(string) output){ // (0: not muted anymore)
		foreach_reverse(ref user;discordUsers) if(folded(user.name~discordSuffix)==folded(who)){
			user.mutedUntil=minutes?now()+60L*minutes:0;
			saveDiscordUser(user);
			done(minutes?text(user.name,discordSuffix," is muted for ",minutes," minutes."):text(user.name,discordSuffix," is not muted anymore."));
			return;
		}
		output(text("Nobody with the name ",who," has written something."));
	}

	// accounts can be linked with Discord, so that a player who has lost the key gets the account back: the player types /link (or later
	// /recover, with the new key) here, gets a code and types it on Discord. The bot sends it with the id of who has typed it

	DiscordCode[string] discordCodes;
	RateLimit[string] discordAttempts; // (by id)
	enum discordCodeTime=10.minutes;
	void giveDiscordCode(Session session,bool recover){
		auto account=session.account;
		if(!sessions.any!(other=>other.bridgesAccounts&&bridging(other))){ session.notice("This is not possible at the moment, the server is not connected with Discord."); return; }
		if(!account.recoverable){ session.notice("This is not possible for operators and moderators. If they lose their key, another operator has to help."); return; }
		if(account.discord.length){
			session.notice(recover?"This account is linked with Discord itself, and would be lost. If you want this: first /unlink, then /recover.":"Your account is already linked with Discord (/unlink removes the link).");
			return;
		}
		auto time=MonoTime.currTime;
		foreach(code;discordCodes.keys) if(discordCodes[code].account is account||discordCodes[code].until<=time) discordCodes.remove(code);
		enum letters="ACDEFGHJKMNPQRTWXY3479"; // (without those that look alike in the font of the game, e.g. V and Y)
		ubyte[8] bytes;
		string code;
		do{
			randomBytes(bytes[]);
			code=bytes[].map!(b=>letters[b%$]).array.idup;
		}while(code in discordCodes);
		discordCodes[code]=DiscordCode(account,recover,time+discordCodeTime);
		session.notice("Type this on Discord in the next 10 minutes:");
		session.notice(text(recover?"/recover ":"/link ",code[0..4],"-",code[4..8]));
		session.notice(recover?"Then you get the account that is linked with your Discord account. The one that you have now is lost.":"Do not give this code to anyone: whoever types it on Discord can take your account.");
	}
	void unlinkDiscord(Account account,scope void delegate(string) done,scope void delegate(string) output){
		if(!account.discord.length){ output("There is no link with Discord."); return; }
		account.discord=null;
		changedAccounts[account.key]=true;
		done("The link with Discord was removed.");
	}
	void discordAccount(Session bot,string request,string id,string name,string command,string code){
		void answer(string result,string text){ bot.send("account",request,result,text,code); }
		if(!isDiscordId(id)) return;
		if(discordAttempts.length>1000) foreach(key;discordAttempts.keys) if(MonoTime.currTime-discordAttempts[key].last>=10.minutes) discordAttempts.remove(key);
		auto attempts=id in discordAttempts;
		if(!attempts){
			discordAttempts[id]=RateLimit(6,1.0f/60);
			attempts=id in discordAttempts;
		}
		if(!attempts.take()){ answer("refused","Too many attempts, try again in a few minutes."); return; }
		code=code.filter!(c=>std.ascii.isAlphaNum(c)).map!(c=>cast(char)std.ascii.toUpper(c)).array.idup;
		bool recover=command!="link";
		auto entry=code in discordCodes;
		if(!entry||entry.until<=MonoTime.currTime||entry.recover!=recover){
			answer("refused",text("This code is not valid (anymore). Type ",recover?"/recover":"/link"," in the Internet chat of the game to get a new one."));
			return;
		}
		attempts.available+=1.0f; // (only wrong codes count)
		auto account=entry.account;
		Account linked=null;
		foreach(other;accounts) if(other.discord==id) linked=other;
		if(!account.recoverable||account.discord.length){ answer("refused","This is not possible for this account."); return; }
		if(!recover){
			if(linked){ answer("refused",text("Your Discord account is already linked with the player \"",linked.nickname,"\". Type /unlink there first. If you have lost the key of this player: type /recover in the game.")); return; }
			discordCodes.remove(code);
			account.discord=id;
			changedAccounts[account.key]=true;
			log(account.nickname," is linked with Discord");
			if(auto session=sessionOf(account)) session.notice(text("Your account is linked with the Discord account ",name," now. If this is not yours: /unlink"));
			answer("done",text("Your Discord account is linked with the player \"",account.nickname,"\" now. If you lose your key: connect with a new one, and type /recover in the game."));
			return;
		}
		if(!linked){ answer("refused","No player is linked with your Discord account. Ask an operator of the server for help."); return; }
		if(!linked.recoverable){ answer("refused","This is not possible for operators and moderators. Ask another operator for help."); return; }
		if(banReason(linked.key).length){ answer("refused",text("The player \"",linked.nickname,"\" is banned.")); return; }
		if(command!="confirm"){
			answer("confirm",text("Does \"",account.nickname,"\", who has just typed /recover in the game, get the account \"",linked.nickname,"\"? The old key loses it. Only confirm this if it was you: whoever has given you this code gets your account."));
			return;
		}
		auto old=account.nickname, nickname=linked.nickname;
		moveAccount(linked,account);
		discordCodes.remove(code);
		log(nickname," has the key ",account.key," now (recovered with Discord by ",old,")");
		if(auto session=sessionOf(account)) session.notice(text("You have your account back, ",nickname,"."));
		answer("done",text("The player \"",nickname,"\" has the new key now."));
	}

	// reports: players tell the moderators about someone

	Report[] reports; // (by number)
	int nextReport=1;
	MonoTime reportsChecked;
	enum maxOpenReports=500, maxOpenReportsOfPlayer=10;
	static string discordKey(string id){ return "discord:"~id; }
	string reportFile(Report report){ return std.path.buildPath(options.folder,"reports",format("%06d.json",report.number)); }
	void loadReports(){
		auto folder=std.path.buildPath(options.folder,"reports");
		if(!std.file.exists(folder)) return;
		foreach(file;std.file.dirEntries(folder,"*.json",std.file.SpanMode.shallow)){
			try reports~=Report.load(file.name);
			catch(Exception e) log("cannot read ",file.name,": ",e.msg);
			try nextReport=max(nextReport,std.path.baseName(file.name,".json").to!int+1); // (also if it cannot be read)
			catch(ConvException){}
		}
		reports.sort!((a,b)=>a.number<b.number);
	}
	// moderators do not see reports about themselves and other moderators
	bool aboutModerator(Report report){
		auto account=report.reportedKey in accounts;
		return account&&account.isModerator;
	}
	bool openTo(Report report,Account account){ return !account||account.isOperator||account.isModerator&&!aboutModerator(report); }
	void report(Session session,string line){
		auto account=session.account;
		auto parts=splitNickname(line);
		auto who=parts[0], reason=cleaned(parts[1],maxChatLength);
		if(!who.length||!reason.length){ session.notice("Usage: /report PLAYER REASON (only the moderators can read it)"); return; }
		auto report=new Report();
		if(auto other=findAccount(who)){
			if(other is account){ session.notice("You cannot report yourself."); return; }
			report.reportedKey=other.key;
			report.reported=other.nickname;
		}else{
			foreach_reverse(ref user;discordUsers) if(folded(user.name~discordSuffix)==folded(who)){
				report.reportedKey=discordKey(user.id);
				report.reported=user.name~discordSuffix;
				break;
			}
			if(!report.reported.length){ session.notice(text("There is no player ",who,".")); return; }
		}
		if(reports.count!(other=>!other.closed)>=maxOpenReports||reports.count!(other=>!other.closed&&other.reporterKey==account.key)>=maxOpenReportsOfPlayer||!account.reports.take()){
			session.notice(text("There are too many reports at the moment, try again later",options.contact.length?" or contact "~options.contact:"","."));
			return;
		}
		report.number=nextReport++;
		report.created=now();
		report.reporterKey=account.key;
		report.reporter=account.nickname;
		report.reason=reason;
		// (only if the reported player has written something: otherwise it is not about the chat)
		if(session.room&&session.room.history.get().any!(line=>line.key==report.reportedKey)){
			report.room=session.room.name;
			report.lines=session.room.history.get().dup;
		}
		report.lines~=session.whispers.get().filter!(line=>line.key==report.reportedKey).array;
		report.lines.sort!((a,b)=>a.time<b.time,SwapStrategy.stable);
		Server.write(reportFile(report),report.data);
		reports~=report;
		log("report ",report.number," about ",report.reported);
		session.notice(text("Thank you, the moderators will look at it (report ",report.number,").",
			report.lines.length?" The last messages were saved with it.":""));
		foreach(other;sessions) if(other.account&&!other.closing&&!other.bridge&&other.account.isModerator&&openTo(report,other.account))
			other.notice(text(description(report)," (/reports ",report.number,")"));
		tellBridges(report);
	}
	static string description(Report report){ return text("Report ",report.number,": ",report.reporter," reports ",report.reported,": ",report.reason); }
	void show(Report report,scope void delegate(string) output){
		output(text(description(report)," (",dateText(report.created),")"));
		if(auto account=report.reportedKey in accounts) if(account.nickname!=report.reported) output(text(report.reported," is ",account.nickname," now."));
		if(report.lines.length) output(report.room.length?text("Room ",report.room,":"):"Whispers:");
		foreach(line;report.linesText) output(line);
		output(report.closed?text("Closed by ",report.closedBy,report.result.length?": "~report.result:"","."):text("Open, /closereport ",report.number," [RESULT] when it is done."));
	}
	void close(Report report,string by,string result){
		report.closed=now();
		report.closedBy=by;
		report.result=result;
		if(auto account=report.reporterKey in accounts) if(auto session=sessionOf(*account)) tellResults(session);
		Server.write(reportFile(report),report.data);
		tellBridges(report);
	}
	void tellResults(Session session){ // (to who has reported something: now, or at the next login)
		foreach(report;reports) if(report.closed&&!report.told&&report.reporterKey==session.account.key){
			report.told=true;
			Server.write(reportFile(report),report.data);
			session.notice(text("Your report about ",report.reported," was closed",report.result.length?": "~report.result:"","."));
		}
	}
	void sendReport(Session session,Report report){
		bool hidden=aboutModerator(report);
		session.send("report",report.number.to!string,report.closed?"closed":"open",report.created.to!string,report.reporter,report.reported,
		             hidden?text("This is about a moderator, only operators can read it: /reports ",report.number):report.reason,
		             hidden?"":report.linesText.join("\n"),report.closedBy,hidden?"":report.result);
	}
	void sendReportNumbers(Session session){ session.send(["reports"]~reports.map!(report=>report.number.to!string).array); }
	void tellBridges(Report report){ // (null: some were removed)
		foreach(session;sessions) if(bridging(session)&&session.bridgesReports){
			if(report) sendReport(session,report);
			sendReportNumbers(session);
		}
	}
	void stepReports(){
		if(reportsChecked!=MonoTime.init&&MonoTime.currTime-reportsChecked<10.minutes) return;
		reportsChecked=MonoTime.currTime;
		bool old(Report report){ return report.closed&&report.closed<now()-options.reportDays*86400L; }
		if(!reports.any!old) return;
		foreach(report;reports.filter!old) if(std.file.exists(reportFile(report))) std.file.remove(reportFile(report));
		reports=reports.filter!(report=>!old(report)).array;
		tellBridges(null);
	}

	// what the server saves about the players (see PRIVACY.md)

	void inform(Session session){ // (once, and again if the note has another address)
		auto note=options.privacy.length?options.privacy:"/privacy";
		if(session.account.informed==note) return;
		session.account.informed=note;
		changedAccounts[session.account.key]=true;
		session.notice(options.privacy.length?text("What this server saves about you: ",options.privacy," (short version: /privacy)"):"/privacy shows what this server saves about you.");
	}
	void privacy(scope void delegate(string) output){
		output("Saved: your key, nickname and roles, the time of your first and last visit, mutes, bans, reports, and recordings of games if nobody declines.");
		output(text("Not saved: your address and the chat. If somebody reports a player, the last messages are saved with the report, until ",options.reportDays," days after it was closed."));
		output("If you use /link: also the id of your Discord account, until you use /unlink. Only the operators can see it.");
		output("The operators can delete your account.");
		if(options.contact.length) output("Contact: "~options.contact);
		if(options.privacy.length) output("More: "~options.privacy);
	}

	// messages of the players

	void login(Session session,string[] message){
		enforce(message.length>=4,"bad login");
		if(message[1]!=text(serverProtocol)){
			session.bye("This server needs another version of SacEngine.");
			return;
		}
		auto key=keyToText(session.connection.remoteKey);
		if(auto reason=banReason(key)){ session.bye(reason); return; }
		auto account=accounts.get(key,null);
		if(!account){
			if(!options.newAccounts){
				session.bye(text("This server does not accept new accounts. Your key is ",key));
				return;
			}
			account=addAccount(key,message[3]);
			log("new account: ",account.nickname," (",key,")");
		}
		if(auto other=sessionOf(account)) other.bye("You have connected from another place.");
		else log(account.nickname," is online");
		session.account=account;
		session.commit=message[2];
		account.seen=now();
		changedAccounts[key]=true;
		session.send("welcome",account.nickname,options.name,messageOfTheDay);
		enterRoom(session,rooms[0]);
		inform(session);
		tellResults(session);
		if(account.isModerator) if(auto number=reports.count!(report=>!report.closed&&openTo(report,account)))
			session.notice(text(number==1?"There is 1 open report":text("There are ",number," open reports"),", see /reports"));
	}
	bool mayChat(Session session){
		if(session.account.mutedUntil>now()){
			session.notice("You are muted.");
			return false;
		}
		if(!session.chat.take()){
			session.notice("You are writing too fast.");
			return false;
		}
		return true;
	}
	void whisper(Session session,string nickname,string text){
		if(!mayChat(session)) return;
		auto account=findAccount(nickname);
		auto other=account?sessionOf(account):null;
		if(!other){
			session.notice(.text(nickname," is not online."));
			return;
		}
		text=cleaned(text,maxChatLength);
		if(!text.length) return;
		other.send("whisper",session.account.nickname,text);
		other.whispers.add(Line(now(),session.account.key,session.account.nickname,text,true));
		session.send("whispered",account.nickname,text);
	}
	// "NICKNAME TEXT", without quotes the longest nickname that fits
	string[2] splitNickname(string line){
		line=line.strip;
		if(line.startsWith("\"")){
			auto parts=line[1..$].findSplit("\"");
			return [parts[0],parts[2].strip];
		}
		string[2] result;
		foreach(i,char c;line){
			if(i>maxDiscordNameLength+discordSuffix.length) break;
			if(c!=' ') continue;
			auto name=line[0..i];
			if(!result[0].length||folded(name) in byNickname||isDiscordName(name)) result=[name,line[i+1..$].strip];
		}
		return result;
	}
	void whisper(Session session,string line){
		auto parts=splitNickname(line);
		if(!parts[0].length||!parts[1].length) session.notice("Usage: /w PLAYER TEXT");
		else whisper(session,parts[0],parts[1]);
	}
	void chat(Session session,string text){
		if(text.startsWith("/")){
			auto output(string line){ session.notice(line); }
			command(text[1..$],session,&output);
			return;
		}
		text=cleaned(text,maxChatLength);
		if(!text.length||!mayChat(session)) return;
		session.room.history.add(Line(now(),session.account.key,session.account.nickname,text));
		tellRoom(session.room,text,"chat",session.account.nickname);
	}
	void received(Session session,string[] message){
		if(!session.account){
			enforce(message[0]=="login","not logged in");
			login(session,message);
			return;
		}
		string argument(size_t i){ return i<message.length?message[i]:""; }
		switch(message[0]){
			case "chat": chat(session,argument(1)); break;
			case "whisper": whisper(session,argument(1),argument(2)); break;
			case "bridge": bridge(session,message); break;
			case "room":
				auto room=findRoom(argument(1));
				if(room&&room.openTo(session.account)) enterRoom(session,room);
				else session.notice("There is no such room.");
				break;
			case "create": createGame(session,argument(1),argument(2)); break;
			case "join": joinGame(session,argument(1),argument(2)); break;
			case "replay":
				if(argument(1)=="start") startReplay(session,argument(2));
				else receivedReplay(session,argument(1),argument(2),argument(3),argument(4));
				break;
			case "part": sendReplayPart(session,argument(1),argument(2)); break;
			case "game":
				foreach(game;games) if(game.host is session.account){
					static int number(string text){
						try return clamp(text.to!int,0,playerLimit);
						catch(ConvException) return 0;
					}
					game.map=cleaned(argument(1),256);
					game.players=number(argument(2));
					game.slots=number(argument(3));
					game.state=argument(4)=="playing"?"playing":"lobby";
					listsChanged=true;
				}
				break;
			default: break;
		}
	}

	// commands: of a player in the chat, or in the console (session: null)

	void command(string line,Session session,scope void delegate(string) output){
		auto arguments=words(line);
		if(!arguments.length) return;
		auto name=folded(arguments[0]);
		arguments=arguments[1..$];
		auto account=session?session.account:null;
		bool isOperator=!account||account.isOperator, isModerator=!account||account.isModerator;
		string rest(size_t i){ return arguments.length>i?arguments[i..$].join(" "):""; }
		bool needs(size_t number,string usage){
			if(arguments.length>=number) return false;
			output(text("Usage: /",usage));
			return true;
		}
		Account target(string who){
			auto result=findAccount(who);
			if(!result) output(isDiscordName(who)?"This is only possible on Discord.":text("There is no player ",who,"."));
			return result;
		}
		bool protected_(Account other){ // (moderators cannot act against each other)
			if(isOperator||!other.isModerator) return false;
			output("Only operators can do this.");
			return true;
		}
		void done(string what){
			output(what);
			if(account) log(account.nickname,": /",line);
		}
		switch(name){
			case "help":
				output("/nick NAME, /me TEXT, /w PLAYER TEXT, /rooms, /join ROOM, /key, /report PLAYER REASON, /privacy");
				output("If you lose your key: /link connects your account with Discord, /recover gets it back with a new key, /unlink");
				output("Recordings: /replays [PLAYER], /replay NUMBER (get it), /publish NUMBER, /unpublish NUMBER (whether everyone can get it)");
				if(isModerator) output("People on Discord: /mute \"NAME (Discord)\" [MINUTES], /unmute \"NAME (Discord)\"");
				if(isModerator) output("Moderators: /kick PLAYER [REASON], /mute PLAYER [MINUTES] [REASON], /unmute PLAYER, /ban PLAYER [REASON], /tempban PLAYER HOURS [REASON], /unban PLAYER, /bans, /reports [NUMBER], /closereport NUMBER [RESULT] (the player who has reported it sees the result)");
				if(isOperator){
					output("Operators: /rename PLAYER NAME, /bannick PATTERN, /unbannick PATTERN, /role add|remove PLAYER ROLE, /roles, /announce TEXT, /motd TEXT");
					output("/room add NAME [TOPIC], /room remove NAME, /room topic NAME TEXT, /room roles NAME [ROLE...] (nobody else can see the room)");
					output("/account PLAYER, /account add KEY NAME, /account remove PLAYER, /account erase PLAYER (also from the recordings), /account recover PLAYER NEWPLAYER (gives everything of this account to another one), /account unlink PLAYER (from Discord), /closegame NUMBER, /games");
				}
				output("Names with spaces need quotes: \"like this\".");
				return;
			case "privacy": privacy(output); return;
			case "link","recover":
				if(session) giveDiscordCode(session,name=="recover");
				return;
			case "unlink":
				if(account) unlinkDiscord(account,&done,output);
				return;
			case "replays":
				auto matching=replays.filter!(replay=>(!account||replay.openTo(account))&&std.file.exists(replay.dataFile)&&
					(!arguments.length||replay.nicknames.any!(nickname=>folded(nickname)==folded(rest(0))))).array;
				foreach(replay;matching[$-min($,10)..$]) output(replay.description~(replay.running?" (not over yet)":""));
				if(!matching.length) output("There are no recordings.");
				else if(matching.length>10) output(text(matching.length-10," older ones are not shown."));
				return;
			case "publish","unpublish":
				if(needs(1,name~" NUMBER")) return;
				if(auto replay=findReplay(arguments[0],account,output)){
					if(!isOperator&&replay.owner!=account.key){ output("Only the host of the game can do this."); return; }
					replay.public_=name=="publish";
					replay.save();
					done(replay.public_?"Everyone can get this recording now.":"Only the players of the game can get this recording now.");
				}
				return;
			case "nick","me","w","whisper","msg","report","join","key","replay":
				if(!session){
					output("Only for players.");
					return;
				}
				switch(name){
					case "nick":
						auto wanted=cleaned(rest(0),size_t.max);
						if(auto problem=nicknameProblem(wanted,account)) output(text("Not possible: ",problem,"."));
						else if(session.chat.take()) rename(account,wanted);
						break;
					case "me":
						auto text=cleaned(rest(0),maxChatLength);
						if(text.length&&mayChat(session)){
							session.room.history.add(Line(now(),account.key,account.nickname,"/me "~text));
							tellRoom(session.room,text,"action",account.nickname);
						}
						break;
					case "w","whisper","msg": whisper(session,line.strip.findSplit(" ")[2]); break;
					case "report": report(session,line.strip.findSplit(" ")[2]); break;
					case "join":
						auto room=findRoom(rest(0));
						if(room&&room.openTo(account)) enterRoom(session,room);
						else output("There is no such room.");
						break;
					case "key": output(text("Your key is ",account.key)); break;
					case "replay":
						if(needs(1,"replay NUMBER")) return;
						if(auto replay=findReplay(arguments[0],account,output)){
							session.download=replay;
							session.send("download",replay.number.to!string,text(dateText(replay.started)[0..10],"-",replay.map),std.file.getSize(replay.dataFile).to!string);
						}
						break;
					default: assert(0);
				}
				return;
			case "rooms":
				foreach(room;rooms) if(!account||room.openTo(account))
					output(text(room.name," (",numPlayers(room),")",room.roles.length?text(" [",room.roles.join(", "),"]"):"",room.topic.length?text(": ",room.topic):""));
				return;
			default: break;
		}
		if(isModerator) switch(name){
			case "kick":
				if(needs(1,"kick PLAYER [REASON]")) return;
				if(auto other=target(arguments[0])) if(!protected_(other)){
					disconnect(other,text("You were kicked",rest(1).length?text(" (",rest(1),")"):"","."));
					done(text(other.nickname," was kicked."));
				}
				return;
			case "mute","unmute":
				if(needs(1,name~" PLAYER")) return;
				int minutes=10; // (/mute PLAYER [MINUTES] [REASON])
				if(arguments.length>1) try minutes=clamp(arguments[1].to!int,1,60*24*365); catch(ConvException){}
				if(isDiscordName(arguments[0])){
					muteDiscordUser(arguments[0],name=="mute"?minutes:0,&done,output);
					return;
				}
				if(auto other=target(arguments[0])) if(!protected_(other)){
					other.mutedUntil=name=="mute"?now()+60L*minutes:0;
					changedAccounts[other.key]=true;
					if(auto online=sessionOf(other)) online.notice(name=="mute"?text("You are muted for ",minutes," minutes",rest(2).length?text(" (",rest(2),")"):"","."):"You are not muted anymore.");
					done(name=="mute"?text(other.nickname," is muted for ",minutes," minutes."):text(other.nickname," is not muted anymore."));
				}
				return;
			case "ban","tempban":
				bool temporary=name=="tempban";
				if(needs(temporary?2:1,temporary?"tempban PLAYER HOURS [REASON]":"ban PLAYER [REASON]")) return;
				long until=0;
				if(temporary) try until=now()+3600L*clamp(arguments[1].to!int,1,24*365); catch(ConvException){
					output("Usage: /tempban PLAYER HOURS [REASON]");
					return;
				}
				if(auto other=target(arguments[0])) if(!protected_(other)&&other !is account){
					bans[other.key]=Ban(other.nickname,rest(temporary?2:1),until);
					if(auto online=sessionOf(other)) if(online.address.length) bannedAddresses[online.address]=now()+3600L*24; // (new keys are free)
					disconnect(other,banReason(other.key));
					changedBans[other.key]=true;
					done(text(other.nickname," is banned."));
				}
				return;
			case "unban":
				if(needs(1,"unban PLAYER")) return;
				foreach(key;bans.keys) if(key==folded(arguments[0])||folded(bans[key].nickname)==folded(arguments[0])){
					bans.remove(key);
					bannedAddresses=null;
					changedBans[key]=true;
					done(text(arguments[0]," is not banned anymore."));
					return;
				}
				output(text(arguments[0]," is not banned."));
				return;
			case "bans":
				foreach(key;bans.keys) if(banReason(key).length)
					output(text(bans[key].nickname,bans[key].until?text(" (",(bans[key].until-now()+3599)/3600," hours)"):"",bans[key].reason.length?text(": ",bans[key].reason):""));
				if(!bans.length) output("Nobody is banned.");
				return;
			case "reports","closereport":
				auto visible=reports.filter!(report=>openTo(report,account)).array;
				if(arguments.length){
					auto found=visible.find!(report=>report.number.to!string==arguments[0]);
					if(found.empty) output("There is no such report.");
					else if(name=="reports") show(found.front,output);
					else if(found.front.closed) output("This report is already closed.");
					else{
						close(found.front,account?account.nickname:"the owner of the server",cleaned(rest(1),maxChatLength));
						done("Closed.");
					}
					return;
				}
				if(name=="closereport"){ needs(1,"closereport NUMBER [RESULT]"); return; }
				auto open=visible.filter!(report=>!report.closed).array;
				foreach(report;open[0..min($,20)]) output(description(report));
				output(!open.length?"There are no open reports.":open.length>20?text(open.length-20," newer ones are not shown."):"/reports NUMBER shows more about one of them.");
				return;
			default: break;
		}
		if(isOperator) switch(name){
			case "rename":
				if(needs(2,"rename PLAYER NAME")) return;
				if(auto other=target(arguments[0])){
					if(auto problem=nicknameProblem(rest(1),other)) output(text("Not possible: ",problem,"."));
					else{
						rename(other,rest(1));
						done("Renamed.");
					}
				}
				return;
			case "bannick","unbannick":
				if(!arguments.length){
					output(bannedNicknames.length?bannedNicknames.join(", "):"No nicknames are banned.");
					return;
				}
				auto pattern=folded(rest(0));
				bannedNicknames=bannedNicknames.filter!(other=>other!=pattern).array;
				if(name=="bannick"){
					bannedNicknames~=pattern;
					foreach(other;accounts.values) if(!other.isModerator&&std.path.globMatch(folded(other.nickname),pattern)){
						string free;
						int i=1;
						do free=text("Player",i++); while(nicknameProblem(free,null));
						rename(other,free);
					}
				}
				changed=true;
				done(name=="bannick"?"Nobody can have such a nickname now.":"Such nicknames are allowed again.");
				return;
			case "role":
				if(needs(3,"role add|remove PLAYER ROLE")) return;
				if(auto other=target(arguments[1])){
					auto role=folded(cleaned(rest(2),32));
					if(!role.length) return;
					bool had=other.hasRole(role);
					if(arguments[0]=="add"){ if(!had) other.roles~=role; }
					else if(arguments[0]=="remove") other.roles=other.roles.filter!(r=>r!=role).array;
					else{ needs(size_t.max,"role add|remove PLAYER ROLE"); return; }
					changedAccounts[other.key]=true;
					leaveClosedRooms();
					done(text(other.nickname,": ",other.roles.length?other.roles.join(", "):"no roles"));
				}
				return;
			case "roles":
				foreach(other;accounts.byValue.array.sort!((a,b)=>a.nickname<b.nickname)) if(other.roles.length) output(text(other.nickname,": ",other.roles.join(", ")));
				return;
			case "announce":
				if(needs(1,"announce TEXT")) return;
				auto announcement=cleaned(rest(0),maxChatLength);
				foreach(other;sessions) if(other.account&&!other.closing) other.notice(announcement);
				if(!session) done("Sent.");
				return;
			case "motd":
				messageOfTheDay=cleaned(rest(0),maxChatLength);
				changed=true;
				done("Changed.");
				return;
			case "room":
				if(needs(2,"room add|remove|topic|roles NAME ...")) return;
				auto room=findRoom(arguments[1]);
				if(arguments[0]=="add"){
					auto roomName=cleaned(arguments[1],maxNicknameLength);
					if(room||!roomName.length){ output("There is already a room with this name."); return; }
					room=new Room();
					room.name=roomName;
					room.topic=cleaned(rest(2),maxChatLength);
					rooms~=room;
				}else if(!room){
					output("There is no such room.");
					return;
				}else if(arguments[0]=="remove"){
					if(room is rooms[0]){ output("Everyone starts in this room, it cannot be removed."); return; }
					rooms=rooms.filter!(other=>other !is room).array;
				}else if(arguments[0]=="topic"){
					room.topic=cleaned(rest(2),maxChatLength);
					foreach(other;sessions) if(other.room is room&&!other.closing) other.send("room",room.name,room.topic);
				}else if(arguments[0]=="roles"){
					if(room is rooms[0]){ output("Everyone starts in this room, it cannot be private."); return; }
					room.roles=arguments[2..$].map!(role=>folded(role)).array;
				}else{
					needs(size_t.max,"room add|remove|topic|roles NAME ...");
					return;
				}
				changed=true;
				leaveClosedRooms();
				done("Changed.");
				return;
			case "account":
				if(needs(1,"account [add|remove|erase|recover|unlink] PLAYER ...")) return;
				switch(arguments[0]){
					case "add":
						if(needs(3,"account add KEY NAME")) return;
						Key key;
						try key=keyFromText(arguments[1]);
						catch(Exception e){ output(e.msg); return; }
						if(keyToText(key) in accounts) output("This key already has an account.");
						else done(text("The nickname is ",addAccount(keyToText(key),rest(2)).nickname,"."));
						return;
					case "remove":
						if(needs(2,"account remove PLAYER")) return;
						if(auto other=target(arguments[1])) if(other !is account){
							removeAccount(other,"Your account was removed.");
							done(text("The account ",other.nickname," was removed."));
						}
						return;
					case "erase":
						if(needs(2,"account erase PLAYER")) return;
						if(auto other=target(arguments[1])) if(other !is account){
							if(eraseAccount(other)) done(text("The account ",other.nickname," was deleted, also from the recordings."));
							else output(text(other.nickname," is in a game or in a recording that is not over yet, try again later."));
						}
						return;
					case "recover":
						if(needs(3,"account recover PLAYER NEWPLAYER")) return;
						auto old=target(arguments[1]), replacement=target(arguments[2]);
						if(!old||!replacement||old is replacement) return;
						moveAccount(old,replacement);
						done(text(replacement.nickname," has the key ",replacement.key," now."));
						return;
					case "unlink":
						if(needs(2,"account unlink PLAYER")) return;
						if(auto other=target(rest(1))) unlinkDiscord(other,&done,output);
						return;
					default:
						if(auto other=target(rest(0))){
							auto game=gameOf(other);
							output(text(other.nickname,": ",sessionOf(other)?"online":"offline",game?text(", in ",game.name):"",other.roles.length?text(", ",other.roles.join(", ")):"",other.discord.length?text(", Discord id ",other.discord):"",", key ",other.key));
						}
						return;
				}
			case "games":
				foreach(game;games) output(text(game.id,": ",game.name,", ",game.state,", ",game.map,", ",game.members.byValue.map!(member=>member.nickname).join(", ")));
				if(!games.length) output("There are no games.");
				return;
			case "closegame":
				foreach(game;games) if(rest(0)==text(game.id)){
					closeGame(game);
					done("Closed.");
					return;
				}
				output("There is no such game.");
				return;
			default: break;
		}
		output("Unknown command, see /help.");
	}

	// lists

	size_t numPlayers(Room room){ return sessions.count!(session=>session.room is room&&!session.closing); }
	void sendLists(){
		listsChanged=false;
		string[] gameList=["games"];
		foreach(game;games) if(game.relay.hasHost){
			auto host=game.host;
			gameList~=[game.id.to!string,game.name,game.map,host?host.nickname:"",game.players.to!string,game.slots.to!string,game.state,game.password.length?"1":"",game.commit,
			            game.members.byValue.map!(member=>member.nickname).join("\n")];
		}
		string[][] playerLists;
		foreach(room;rooms){
			string[] list=["players"];
			foreach(session;sessions) if(session.room is room&&!session.closing){
				auto game=gameOf(session.account);
				list~=[session.account.nickname,game?game.name:""];
			}
			playerLists~=list;
		}
		foreach(session;sessions) if(session.account&&!session.closing){
			string[] roomList=["rooms"];
			foreach(room;rooms) if(room.openTo(session.account)) roomList~=[room.name,room.topic,numPlayers(room).to!string];
			session.send(roomList);
			foreach(i,room;rooms) if(session.room is room) session.send(playerLists[i]);
			session.send(gameList);
			if(bridging(session)){
				string[] online=["online"];
				foreach(other;sessions) if(other.account&&!other.closing&&!other.bridge){
					auto game=gameOf(other.account);
					online~=[other.account.nickname,game?game.name:""];
				}
				session.send(online);
			}
		}
	}

	// connections

	enum loginTimeout=10.seconds, timeout=180.seconds, pingDelay=10.seconds; // (players do not answer while they load a map)
	enum maxWaiting=64, maxPerAddress=64;
	bool refused(string address){ // (once too many connections have it, or after a ban)
		return address.length&&(sessions.count!(session=>session.address==address)>=maxPerAddress||bannedAddresses.get(address,0)>now());
	}
	void accept(){
		for(;;){
			auto connection=cast(ConnectionImpl)listener.accept();
			if(!connection) return;
			connection.waitOnClose=false;
			string address="";
			if(auto tcp=cast(TCPConnection)connection){
				try address=tcp.tcpSocket.remoteAddress.toAddrString;
				catch(Exception){}
			}
			WebSocketServerConnection proxied=null;
			if(isLocalAddress(address)){ // (a tunnel or proxy on this computer: all of its players have this address, see stepSession)
				address="";
				proxied=cast(WebSocketServerConnection)connection;
			}
			if(sessions.length>=options.maxPlayers||sessions.count!(session=>!session.account)>=maxWaiting||refused(address)){
				connection.close();
				continue;
			}
			auto secure=new SecureConnection(connection,keys,true);
			secure.waitOnClose=false;
			secure.rawDataLimit=maxServerMessage;
			secure.remainingDataLimit=1<<22;
			sessions~=new Session(secure,address);
			sessions[$-1].proxied=proxied;
			if(zerotierRelay) sessions[$-1].request=cast(WebSocketServerConnection)connection;
		}
	}
	// returns false once the connection is not one of a player who is logged in or about to do so
	bool stepSession(Session session){
		auto time=MonoTime.currTime;
		auto connection=session.connection;
		if(session.proxied){
			session.proxied.alive; // (reads the request of the player, who can only log in after the answer)
			if(session.proxied.upgraded){
				auto address=session.proxied.forwardedAddress;
				session.proxied=null;
				if(refused(address)){
					connection.close();
					return false;
				}
				session.address=address;
			}
		}
		if(session.request){ // (before anything is read)
			session.request.alive;
			if(session.request.upgraded){
				auto request=session.request;
				session.request=null;
				auto path=request.path.findSplit("?");
				if(path[0]==relayPath){
					if(!zerotierRelay.add(request,session.address,path[2])) connection.close();
					return false; // (the connection stays open)
				}
			}
		}
		for(int i=0;i<64&&!session.closing&&connection.ready;i++){
			auto packet=connection.receive();
			session.received=time;
			string[] message;
			if(isHeaderType(packet.type)) connection.receiveRaw((scope ubyte[] data){ if(packet.type==PacketType.serverMessage) message=readMessage(data); });
			else if(packet.type==PacketType.ping) connection.send(Packet.ack(packet.pingId));
			else if(packet.type==PacketType.disconnect){
				connection.close();
				return false;
			}
			if(!message.length) continue;
			if(!session.account&&message[0]=="play"){
				if(play(session,message.length>1?message[1]:"")) return false; // (the connection stays open)
				session.bye("This game cannot be joined anymore.");
				break;
			}
			if(!session.messages.take()){
				session.bye("Too many messages.");
				break;
			}
			received(session,message);
		}
		if(session.closing||!connection.alive||time-session.received>=timeout||!session.account&&time-session.opened>=loginTimeout){
			connection.close();
			return false;
		}
		return true;
	}
	void stepSessions(){
		for(size_t i=0;i<sessions.length;){
			auto session=sessions[i];
			bool stays=false;
			try stays=stepSession(session);
			catch(Exception e){
				log(session.account?session.account.nickname:"a new connection",": ",e.msg);
				session.connection.close();
			}
			if(stays){
				i++;
				continue;
			}
			sessions=sessions[0..i]~sessions[i+1..$];
			if(session.account){
				if(!sessionOf(session.account)) log(session.account.nickname," is offline");
				session.account.seen=now();
				if(session.account.key in accounts) changedAccounts[session.account.key]=true;
				listsChanged=true;
				if(session.room) tellRoom(session.room,text(session.account.nickname," has left the room."));
			}
		}
	}
	void closeGame(Game game){
		if(game.relay.hasHost) game.relay.host.connection.close();
		foreach(ref peer;game.relay.peers.data) peer.connection.close();
		game.members=null;
		games=games.filter!(other=>other !is game).array;
		foreach(code;tickets.keys) if(tickets[code].game is game) tickets.remove(code);
		listsChanged=true;
		log("game ",game.id," is over");
	}
	void stepGames(){
		foreach(game;games.dup){
			try{
				game.relay.step();
				if(!game.relay.hasHost&&!tickets.byValue.any!((ref ticket)=>ticket.game is game)) closeGame(game); // (nobody hosts it or will do so)
			}catch(Exception e){
				log("game ",game.id,": ",e.msg);
				closeGame(game);
			}
		}
	}
	ZerotierRelay zerotierRelay; // (null: disabled)
	void step(){
		accept();
		stepSessions();
		if(zerotierRelay) zerotierRelay.step();
		stepGames();
		stepReplays();
		try{
			stepErase();
			stepReports();
		}catch(Exception e) log(e.msg);
		auto time=MonoTime.currTime;
		foreach(code;tickets.keys) if(tickets[code].until<=time) tickets.remove(code);
		if(time-lastPing>=pingDelay){
			lastPing=time;
			foreach(session;sessions) if(session.account&&!session.closing) session.connection.send(Packet.ping((time-MonoTime.zero).total!"hnsecs"));
		}
		if(listsChanged&&time-lastSent>=250.msecs){
			lastSent=time;
			sendLists();
		}
		if((changed||changedAccounts.length||changedBans.length)&&time-lastSaved>=1.seconds){
			lastSaved=time;
			try save();
			catch(Exception e) log("cannot save: ",e.msg);
		}
	}
}

// a recording (see replay.d) without these nicknames. The server does not know what else is in it, but a text is saved as its length
// (8 bytes) and its bytes in every version of the game
ubyte[] withoutNicknames(ubyte[] data,string[] nicknames){
	import std.zlib: UnCompress, compress;
	import std.bitmanip: nativeToLittleEndian, littleEndianToNative;
	uint number(size_t at){
		enforce(at+4<=data.length,"it ends too early");
		return littleEndianToNative!uint(data[at..at+4][0..4]);
	}
	enforce(data.startsWith("RCPS"),"not a recording");
	enforce(number(4)<=data.length-8,"it ends too early");
	size_t position=8+number(4), total=0;
	enum maxTotal=1<<27; // (compressed data can become very large)
	auto result=appender!(ubyte[]);
	result~=data[0..position];
	while(position+8<=data.length&&number(position)<=data.length-position-8){ // (an incomplete part at the end cannot be used)
		auto part=data[position+8..position+8+number(position)];
		auto content=appender!(ubyte[]);
		auto uncompressor=new UnCompress();
		void put(const(void)[] piece){
			total+=piece.length;
			enforce(total<=maxTotal,"too large");
			content~=cast(const(ubyte)[])piece;
		}
		for(size_t i=0;i<part.length;i+=4096) put(uncompressor.uncompress(part[i..min($,i+4096)]));
		put(uncompressor.flush());
		bool found=false;
		foreach(nickname;nicknames) if(nickname.length){
			auto pattern=nativeToLittleEndian(ulong(nickname.length))[]~cast(const(ubyte)[])nickname;
			for(auto rest=content.data.find(pattern);rest.length;rest=rest.find(pattern)){
				rest[8..pattern.length]='*';
				rest=rest[pattern.length..$];
				found=true;
			}
		}
		if(found){
			auto compressed=cast(ubyte[])compress(content.data);
			result~=nativeToLittleEndian(cast(uint)compressed.length)[];
			result~=data[position+4..position+8];
			result~=compressed;
		}else result~=data[position..position+8+part.length];
		position+=8+part.length;
	}
	return result.data;
}

// commands that the owner types
final class Console: Thread{
	private string[] lines;
	this(){
		super(&read);
		isDaemon=true;
	}
	private void read(){
		foreach(line;stdin.byLineCopy) synchronized(this) lines~=line;
	}
	string[] take(){
		synchronized(this){
			auto result=lines;
			lines=null;
			return result;
		}
	}
}

int main(string[] args){
	import std.getopt;
	Options options;
	try{
		string zerotierNetwork;
		auto help=getopt(args,config.bundling,
			"port","port to listen on (9117)",&options.port,
			"name","name of the server",&options.name,
			"data","folder for the accounts, rooms, bans, recordings and the key of the server (server-data)",&options.folder,
			"replays","whether games can be recorded (true)",&options.replays,
			"operator","player who becomes operator (nickname or key, can be repeated)",&options.operators,
			"new-accounts","whether new players can connect (true)",&options.newAccounts,
			"privacy","address of the privacy note for the players (see server/PRIVACY.md)",&options.privacy,
			"contact","who runs the server and how to reach them, for the players",&options.contact,
			"report-days","closed reports are removed after this many days (90)",&options.reportDays,
			"log-days","the log is saved in the data folder for this many days (30, 0: not saved)",&options.logDays,
			"max-games","(64)",&options.maxGames,
			"max-players","(512)",&options.maxPlayers,
			"zerotier-network","also listen in this ZeroTier network",&zerotierNetwork,
			"zerotier-identity","folder for the ZeroTier identity (zerotier-identity-server)",&options.zerotierIdentity,
			"zerotier-relay","pass on the ZeroTier packets of players in a browser",&options.zerotierRelay);
		if(help.helpWanted){
			defaultGetoptPrinter("SacEngine server. Commands can be typed while it runs, see /help.",help.options);
			return 0;
		}
		if(zerotierNetwork.length) options.zerotierNetwork=zerotierNetwork.to!ulong(16);
	}catch(Exception e){
		stderr.writeln(e.msg);
		return 1;
	}
	LogFiles.start(std.path.buildPath(options.folder,"log"),options.logDays);
	Server server;
	try server=new Server(options);
	catch(Exception e){
		stderr.writeln(e.msg);
		return 1;
	}
	log(options.name,", waiting for players on port ",options.port);
	log("key of the server: ",keyToText(server.keys.publicKey));
	auto console=new Console();
	console.start();
	for(;;){
		foreach(line;console.take()){
			line=line.strip;
			if(line.startsWith("/")) line=line[1..$];
			if(line=="quit"||line=="exit"){
				server.save();
				return 0;
			}
			try server.command(line,null,(string text){ writeln(text); stdout.flush(); });
			catch(Exception e) writeln(e.msg);
		}
		server.step();
		Thread.sleep(1.msecs);
	}
}
