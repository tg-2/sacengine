// copyright © tg
// distributed under the terms of the agplv3 license
// https://www.gnu.org/licenses/agpl-3.0.txt

// Discord bot for a dedicated server (see server/server.d): one message for each game, which is edited while the game changes and
// deleted when it is gone. It logs in to the server like a player, with its own key, and reads the list of games.
// Only the HTTP API of Discord is used, the bot does not read anything there.

import internet, secure;
import std.stdio, std.conv, std.exception, std.algorithm, std.array, std.json;
import std.string: strip;
import std.datetime: Clock;
import core.time, core.thread;
static import std.path, std.file;

struct Options{
	string server; // (address or address:port)
	string channel, role; // (Discord ids. role: is mentioned when there is a new game)
	string nickname="DiscordBot"; // (on the server, for a new account)
	string folder="bot-data"; // (token, key of the bot, which messages exist)
	int pingInterval=30; // (minutes: the role is mentioned at most this often)
	string api="https://discord.com/api/v10";
	string caFile; // (certificates, if libcurl does not find those of the system)
}

void log(T...)(T args){
	auto time=Clock.currTime.toISOExtString;
	writeln(time[0..min($,19)]," ",args);
	stdout.flush();
}

// names come from players: they must not format the message, mention someone or become links
string escaped(string text){
	string result;
	foreach(dchar c;text){
		if(c<' '||c==127) continue;
		if("\\*_~`|>#[]()<@:-".canFind(c)) result~='\\';
		result~=c;
	}
	return result.length?result:"?";
}

final class Discord{
	private Options options;
	private string token;
	private MonoTime next; // (no request before)
	bool failed=false; // (the token is not valid: Discord blocks who keeps trying)
	struct Answer{
		int status; // (0: no answer)
		JSONValue data;
		bool ok(){ return 200<=status&&status<300; }
		bool gone(){ return status==404; }
		bool rejected(){ return status==400||status==413; }
	}
	this(Options options,string token){
		this.options=options;
		this.token=token;
	}
	bool ready(){ return !failed&&MonoTime.currTime>=next; }
	void wait(Duration duration){ next=max(next,MonoTime.currTime+duration); }
	Answer request(string method,string path,JSONValue data=JSONValue(null)){
		import std.net.curl: HTTP;
		Answer answer;
		auto http=HTTP(options.api~path);
		http.operationTimeout=10.seconds;
		http.connectTimeout=5.seconds;
		if(options.caFile.length) http.caInfo=options.caFile;
		http.setUserAgent("DiscordBot (https://github.com/tg-2/sacengine, 1)");
		http.addRequestHeader("Authorization","Bot "~token);
		http.method=method=="POST"?HTTP.Method.post:method=="PATCH"?HTTP.Method.patch:HTTP.Method.del;
		if(data.type!=JSONType.null_) http.setPostData(data.toString(),"application/json");
		char[] received;
		double remaining=1, reset=0;
		static double number(const(char)[] text){
			try return text.strip.to!double;
			catch(ConvException) return 0;
		}
		http.onReceiveHeader=(in char[] key,in char[] value){
			import std.uni: icmp;
			if(!icmp(key,"X-RateLimit-Remaining")) remaining=number(value);
			else if(!icmp(key,"X-RateLimit-Reset-After")) reset=number(value);
		};
		http.onReceive=(ubyte[] part){
			if(received.length+part.length<=1<<20) received~=cast(char[])part;
			return part.length;
		};
		static Duration seconds(double value){ return (cast(long)(clamp(value,0.0,3600.0)*1000)+100).msecs; }
		try{
			http.perform();
			answer.status=http.statusLine.code;
			if(received.length) try answer.data=parseJSON(received);
			catch(JSONException) answer.data=JSONValue(null);
		}catch(Exception e){
			log("no answer from Discord: ",e.msg);
			wait(30.seconds);
			return answer;
		}
		wait(500.msecs);
		if(remaining<1) wait(seconds(reset));
		if(answer.status==429){
			double retry=5;
			if(answer.data.type==JSONType.object) if(auto value="retry_after" in answer.data)
				retry=value.type==JSONType.float_?value.floating:value.type==JSONType.integer?cast(double)value.integer:5;
			wait(seconds(retry));
		}else if(!answer.ok&&(!answer.gone||method=="POST")){ // (POST: there is no such channel)
			log("Discord refuses ",method," ",path,": ",answer.status," ",received[0..min($,300)]);
			if(answer.status==401){
				failed=true;
				log("The token is not valid.");
			}else wait(answer.status==403||answer.status==404?5.minutes:30.seconds);
		}
		return answer;
	}
}

struct Message{
	string game; // (see gameKey: ids start again when the server is restarted. Empty: to be deleted)
	string id; // (on Discord. Empty: not sent, or removed there by someone)
	string content; // (what was sent last)
	MonoTime since, changed;
	string nonce; // (so that Discord does not create the message twice if its answer is lost)
	bool rejected=false; // (removed or refused on Discord: no further attempts)
}

final class Bot{
	enum announceDelay=15.seconds; // (until the host has chosen a map, and for games that are closed immediately)
	enum editDelay=3.seconds;
	enum serverLostDelay=1.minutes; // (then the messages are removed, until the server is back)
	Options options;
	Discord discord;
	ServerLogin login;
	InternetSession session;
	MonoTime reconnect, connected, lost;
	Duration reconnectDelay=5.seconds;
	Message[] messages;
	long pinged=0; // (unix time)
	this(Options options,Discord discord){
		this.options=options;
		this.discord=discord;
		login=ServerLogin.parse(options.server,false,KeyPair.fromFile(file("player-key")),file("server-keys"));
		load();
		lost=MonoTime.currTime;
	}
	string file(string name){ return std.path.buildPath(options.folder,name); }
	void load(){
		if(!std.file.exists(file("messages.json"))) return;
		auto data=parseJSON(std.file.readText(file("messages.json")));
		pinged=data["pinged"].integer;
		foreach(id;data["messages"].array) messages~=Message("",id.str); // (from the last time)
	}
	void save(){
		auto data=JSONValue(["pinged": JSONValue(pinged), "messages": JSONValue(messages.filter!(message=>message.id.length).map!(message=>message.id).array)]);
		std.file.write(file("messages.json.new"),data.toPrettyString);
		std.file.rename(file("messages.json.new"),file("messages.json"));
	}
	static string gameKey(ref ServerGame game){ return text(game.id,"\n",game.name,"\n",game.commit); }
	string channelPath(){ return text("/channels/",options.channel,"/messages"); }

	JSONValue embed(ref ServerGame game){
		static JSONValue field(string name,string value,bool inline){
			return JSONValue(["name": JSONValue(name), "value": JSONValue(value), "inline": JSONValue(inline)]);
		}
		string players;
		foreach(i,nickname;game.nicknames){
			auto next=(i?", ":"")~escaped(nickname);
			if(players.length+next.length>1000){ // (limit of Discord: 1024)
				players~=", ...";
				break;
			}
			players~=next;
		}
		auto numbers=game.slots>0?text("Players (",game.players,"/",game.slots,")"):"Players";
		return JSONValue([
			"title": JSONValue(escaped(game.name)~(game.hasPassword?" (password)":"")),
			"description": JSONValue(game.playing?"The game is running, it can still be joined.":"Waiting for players"),
			"color": JSONValue(game.playing?0x808890:0x3ba55d),
			"fields": JSONValue([
				field("Host",escaped(game.host),true),
				field("Map",game.map.length?escaped(game.map):"not chosen yet",true),
				field(numbers,players.length?players:"-",false),
			]),
			"footer": JSONValue(["text": JSONValue(text(session.server.length?session.server:options.server,", version ",game.commit[0..min($,7)]))]),
		]);
	}
	// whether players can be asked to join this game
	static bool isOpen(ref ServerGame game){ return !game.playing&&!game.hasPassword&&(game.slots<=0||game.players<game.slots); }

	void stepServer(){
		auto time=MonoTime.currTime;
		if(!session){
			if(time<reconnect) return;
			session=new InternetSession(login,"bot",options.nickname);
		}
		bool wasOnline=session.online;
		session.step();
		session.chat=null;
		if(session.online){
			if(!wasOnline){
				connected=time;
				log("connected to ",session.server," as ",session.nickname);
			}
			reconnectDelay=5.seconds;
			lost=time;
		}else if(session.status==InternetSession.Status.closed){
			log("not connected to the server: ",session.error);
			session=null;
			reconnect=time+reconnectDelay;
			reconnectDelay=min(2*reconnectDelay,5.minutes);
		}
	}
	void stepMessages(){
		auto time=MonoTime.currTime;
		if(session&&session.online&&time-connected>=2.seconds){ // (the list of games has arrived)
			foreach(ref message;messages) if(message.game.length&&!session.games.any!((ref game)=>gameKey(game)==message.game)) message.game=null;
			foreach(ref game;session.games) if(!messages.any!((ref message)=>message.game==gameKey(game)))
				messages~=Message(gameKey(game),null,null,time,time,randomNonce());
		}else if(time-lost>=serverLostDelay) foreach(ref message;messages) message.game=null;
		messages=messages.filter!(message=>message.game.length||message.id.length).array;
		if(!discord.ready) return;
		foreach(ref message;messages) if(!message.game.length){
			remove(message);
			return; // (one request at a time)
		}
		if(!session||!session.online) return;
		foreach(ref message;messages) foreach(ref game;session.games) if(gameKey(game)==message.game){
			if(message.rejected||time-message.since<announceDelay) continue;
			auto data=embed(game);
			auto content=data.toString();
			if(message.content==content||message.id.length&&time-message.changed<editDelay) continue;
			send(message,game,data,content);
			return;
		}
	}
	void send(ref Message message,ref ServerGame game,JSONValue embed,string content){
		auto now=Clock.currTime.toUnixTime;
		JSONValue[string] data=["embeds": JSONValue([embed])];
		JSONValue[string] mentions;
		if(message.id.length){
			mentions["parse"]=JSONValue(string[].init);
			data["allowed_mentions"]=JSONValue(mentions);
			auto answer=discord.request("PATCH",channelPath~"/"~message.id,JSONValue(data));
			if(answer.gone){ // (a moderator has removed it)
				message.id=null;
				message.rejected=true;
				save();
			}
			if(answer.ok||answer.rejected) message.content=content;
			message.changed=MonoTime.currTime;
			return;
		}
		auto ping=options.role.length&&isOpen(game)&&now-pinged>=options.pingInterval*60L;
		if(ping){
			mentions["roles"]=JSONValue([options.role]);
			data["content"]=JSONValue(text("<@&",options.role,"> A new game is waiting for players!"));
		}else mentions["parse"]=JSONValue(string[].init);
		data["allowed_mentions"]=JSONValue(mentions);
		data["nonce"]=JSONValue(message.nonce);
		data["enforce_nonce"]=JSONValue(true);
		auto answer=discord.request("POST",channelPath,JSONValue(data));
		if(answer.ok&&answer.data.type==JSONType.object&&"id" in answer.data){
			message.id=answer.data["id"].str;
			message.content=content;
			message.changed=MonoTime.currTime;
			if(ping) pinged=now;
			save();
			log("announced ",game.name,ping?" (with the role)":"");
		}else if(answer.rejected) message.rejected=true;
	}
	void remove(ref Message message){
		auto answer=discord.request("DELETE",channelPath~"/"~message.id);
		if(!answer.ok&&!answer.gone) return;
		message.id=null;
		save();
	}
	static string randomNonce(){
		ubyte[12] bytes;
		randomBytes(bytes[]);
		import std.format: format;
		return format("%(%02x%)",bytes[]);
	}
	void step(){
		stepServer();
		stepMessages();
	}
	void close(){
		if(session) session.close();
		foreach(ref message;messages) message.game=null;
		auto until=MonoTime.currTime+10.seconds;
		while(messages.any!(message=>message.id.length>0)&&!discord.failed&&MonoTime.currTime<until){
			if(discord.ready) foreach(ref message;messages) if(message.id.length){
				remove(message);
				break;
			}
			Thread.sleep(20.msecs);
		}
	}
}

__gshared bool stopped=false;
extern(C) void stop(int signal)nothrow @nogc @system{ stopped=true; }

int main(string[] args){
	import std.getopt: getopt, defaultGetoptPrinter;
	Options options;
	try{
		auto result=getopt(args,
			"server","address of the dedicated server, or address:port",&options.server,
			"channel","id of the Discord channel for the messages",&options.channel,
			"role","id of the Discord role that is mentioned when a new game is waiting for players (none)",&options.role,
			"ping-interval","mention the role at most once in this many minutes (30)",&options.pingInterval,
			"nickname","nickname of the bot on the server (DiscordBot)",&options.nickname,
			"data","folder for the token, the key of the bot and the list of its messages (bot-data)",&options.folder,
			"ca-file","file with the certificates for HTTPS, if those of the system are not found",&options.caFile,
			"api","address of the API of Discord (for tests)",&options.api,
		);
		if(result.helpWanted){
			defaultGetoptPrinter("Discord bot for a SacEngine server, see bot/README.md.",result.options);
			return 0;
		}
		static bool isId(string text){ return text.length&&text.all!(c=>'0'<=c&&c<='9'); }
		enforce(options.server.length,"--server=ADDRESS is missing (see --help)");
		enforce(isId(options.channel),"--channel=ID is missing or not a number (see bot/README.md)");
		enforce(!options.role.length||isId(options.role),"--role must be the id of the role, a number");
		std.file.mkdirRecurse(options.folder);
		auto tokenFile=std.path.buildPath(options.folder,"token");
		enforce(std.file.exists(tokenFile),text("Save the token of the bot in the file ",tokenFile," (see bot/README.md)"));
		auto token=std.file.readText(tokenFile).strip;
		enforce(token.length&&token.all!(c=>' '<c&&c<127),text("There is no valid token in ",tokenFile));
		auto bot=new Bot(options,new Discord(options,token));
		import core.stdc.signal: signal, SIGINT, SIGTERM;
		signal(SIGINT,&stop);
		signal(SIGTERM,&stop);
		log("announcing the games of ",options.server);
		while(!stopped&&!bot.discord.failed){
			bot.step();
			Thread.sleep(20.msecs);
		}
		log("stopping");
		bot.close();
		return bot.discord.failed?1:0;
	}catch(Exception e){
		stderr.writeln("error: ",e.msg);
		return 1;
	}
}
