// copyright © tg
// distributed under the terms of the agplv3 license
// https://www.gnu.org/licenses/agpl-3.0.txt

// Discord bot for a dedicated server (see server/server.d): one message for each game, which is edited while the game changes and
// deleted when it is gone. It logs in to the server like a player, with its own key, and reads the list of games.
// Optional: a message with the players who are online, a channel that is connected with a chat room of the server, a private channel
// where moderators see what players report, and commands that link accounts of the server with Discord, so that players who have lost
// their key get them back. For these the bot needs the role "bridge" on the server.

import internet, secure, gateway;
import std.stdio, std.conv, std.exception, std.algorithm, std.array, std.json;
import std.string: strip;
import std.datetime: Clock;
import core.time, core.thread;
static import std.path, std.file;

struct Options{
	string server; // (address or address:port)
	string channel, role; // (Discord ids. role: is mentioned when there is a new game)
	string onlineChannel, chatChannel, reportChannel; // (Discord ids, empty: not used)
	string room; // (of the server, for the chat. Empty: the first one)
	bool linkAccounts=false; // (offer the commands /link and /recover on Discord)
	string nickname="DiscordBot"; // (on the server, for a new account)
	string folder="bot-data"; // (token, key of the bot, which messages exist)
	int pingInterval=30; // (minutes: the role is mentioned at most this often)
	string api="https://discord.com/api/v10";
	string gateway; // (for tests, empty: Discord says it)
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

// a line of the chat: links stay as they are
string escapedLine(string text){
	string result;
	foreach(i,word;text.split(" ")){
		if(i) result~=" ";
		if((word.startsWith("https://")||word.startsWith("http://"))&&!word.any!(c=>"<>()[]`|\\".canFind(c))) result~=word;
		else foreach(dchar c;word){
			if(c<' '||c==127) continue;
			if("\\*_~`|>#[]<@".canFind(c)) result~='\\';
			result~=c;
		}
	}
	return result;
}

final class Discord{
	private Options options;
	private string token;
	private MonoTime next; // (no request before)
	private MonoTime[string] nextOf; // (no request of this kind before: Discord has separate limits for each channel and method)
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
	bool ready(string kind){
		auto time=MonoTime.currTime;
		return !failed&&time>=next&&time>=nextOf.get(kind,time);
	}
	static string kindOf(string method,string path){ // (without the id of the message)
		auto parts=path.split("/");
		return text(method," ",parts[0..min($,isAnswer(path)?2:4)].join("/"));
	}
	// answers to commands: the path contains a secret, and Discord does not accept them if they are too late, which is not a problem of the others
	static bool isAnswer(string path){ return path.startsWith("/interactions/")||path.startsWith("/webhooks/"); }
	void wait(string kind,Duration duration){ nextOf[kind]=max(nextOf.get(kind,MonoTime.init),MonoTime.currTime+duration); }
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
		auto kind=kindOf(method,path);
		http.method=method=="GET"?HTTP.Method.get:method=="POST"?HTTP.Method.post:method=="PATCH"?HTTP.Method.patch:HTTP.Method.del;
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
			wait(5.seconds);
			return answer;
		}
		wait(50.msecs); // (at most 20 requests per second)
		if(remaining<1) wait(kind,seconds(reset));
		if(answer.status==429){
			double retry=5;
			if(answer.data.type==JSONType.object) if(auto value="retry_after" in answer.data)
				retry=value.type==JSONType.float_?value.floating:value.type==JSONType.integer?cast(double)value.integer:5;
			bool global=answer.data.type==JSONType.object&&"global" in answer.data&&answer.data["global"].type==JSONType.true_;
			if(global) wait(seconds(retry));
			else wait(kind,seconds(retry));
		}else if(!answer.ok&&(!answer.gone||method=="POST")){ // (POST: there is no such channel)
			log("Discord refuses ",isAnswer(path)?kind:text(method," ",path),": ",answer.status," ",received[0..min($,300)]);
			if(answer.status==401){
				failed=true;
				log("The token is not valid.");
			}else if(!isAnswer(path)) wait(kind,answer.status==403||answer.status==404?5.minutes:30.seconds);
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
	// a report of a player (see server.d): a message, which is edited when the report is closed and deleted when the server removes it
	struct Report{
		string key; // (number and time: the numbers start again on a new server)
		string id; // (of the message. Empty: not sent, or removed there by someone)
		string shown; // (state that the message shows: open or closed)
		string[] data; // (as it was received, empty: only known from the last time)
		string nonce;
		string number(){ return key.findSplit("-")[0]; }
	}
	Report[] reports;
	bool[string] reportNumbers; // (all that the server has)
	bool reportsReceived=false;
	Gateway gateway;
	string onlineMessage; // (id on Discord)
	string onlineContent; // (what was sent last)
	MonoTime onlineChanged;
	string[] online; // (nickname, game for each player, see internet.d)
	bool bridging=false; // (the server has accepted it)
	MonoTime nextBridge;
	string lastNotice;
	struct FromDiscord{ string id, name, text; MonoTime since; }
	FromDiscord[] fromDiscord; // (not sent to the server yet)
	MonoTime nextFromDiscord;
	string[] toDiscord; // (lines of the chat that were not sent yet)
	string chatContent, chatNonce; // (is sent now, again if the answer was lost)
	enum maxWaiting=100; // (lines)
	this(Options options,Discord discord){
		this.options=options;
		this.discord=discord;
		login=ServerLogin.parse(options.server,false,KeyPair.fromFile(file("player-key")),file("server-keys"));
		load();
		lost=MonoTime.currTime;
		if(options.chatChannel.length||options.linkAccounts){
			gateway=new Gateway(discord.token,options.caFile,"Sacrifice",options.chatChannel.length>0,options.linkAccounts,&findGateway,(string text){ log(text); });
			if(options.chatChannel.length) gateway.onMessage=&fromGateway;
			if(options.linkAccounts) gateway.onInteraction=&fromInteraction;
		}
	}
	string file(string name){ return std.path.buildPath(options.folder,name); }
	void load(){
		if(!std.file.exists(file("messages.json"))) return;
		auto data=parseJSON(std.file.readText(file("messages.json")));
		pinged=data["pinged"].integer;
		foreach(id;data["messages"].array) messages~=Message("",id.str); // (from the last time)
		if(auto id="online" in data) if(auto channel="onlineChannel" in data) if(channel.str==options.onlineChannel) onlineMessage=id.str;
		if(auto channel="reportChannel" in data) if(channel.str==options.reportChannel)
			foreach(value;data["reports"].array) reports~=Report(value["key"].str,value["id"].str,value["shown"].str);
	}
	void save(){
		auto data=JSONValue(["pinged": JSONValue(pinged), "online": JSONValue(onlineMessage), "onlineChannel": JSONValue(options.onlineChannel), "reportChannel": JSONValue(options.reportChannel),
			"reports": JSONValue(reports.filter!(report=>report.shown.length).map!(report=>JSONValue(["key": report.key, "id": report.id, "shown": report.shown])).array),
			"messages": JSONValue(messages.filter!(message=>message.id.length).map!(message=>message.id).array)]);
		std.file.write(file("messages.json.new"),data.toPrettyString);
		std.file.rename(file("messages.json.new"),file("messages.json"));
	}
	static string gameKey(ref ServerGame game){ return text(game.id,"\n",game.name,"\n",game.commit); }
	string channelPath(){ return messagesPath(options.channel); }
	static string messagesPath(string channel){ return text("/channels/",channel,"/messages"); }
	bool ready(string method,string channel){ return discord.ready(Discord.kindOf(method,messagesPath(channel))); }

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
			session.onMessage=&fromServer;
			bridging=false;
			reportsReceived=false;
			online=null;
			nextBridge=time;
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
			if(!bridging&&(options.chatChannel.length||options.onlineChannel.length||options.reportChannel.length||options.linkAccounts)&&time>=nextBridge){
				if(inRoom){
					nextBridge=time+1.minutes; // (until it has the role)
					session.bridge("start",options.chatChannel.length?"1":"",options.reportChannel.length?"1":"",options.linkAccounts?"1":"");
				}else{
					nextBridge=time+5.seconds;
					session.enterRoom(options.room);
				}
			}
		}else if(session.status==InternetSession.Status.closed){
			log("not connected to the server: ",session.error);
			session=null;
			bridging=false;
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
		if(ready("DELETE",options.channel)) foreach(ref message;messages) if(!message.game.length){
			remove(message);
			return; // (one request at a time)
		}
		if(!session||!session.online) return;
		foreach(ref message;messages) foreach(ref game;session.games) if(gameKey(game)==message.game){
			if(message.rejected||time-message.since<announceDelay) continue;
			auto data=embed(game);
			auto content=data.toString();
			if(message.content==content||message.id.length&&time-message.changed<editDelay) continue;
			if(!ready(message.id.length?"PATCH":"POST",options.channel)) continue;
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

	// players who are online: one message, which stays
	void stepOnline(){
		if(!options.onlineChannel.length) return;
		auto time=MonoTime.currTime;
		if(onlineContent.length&&time-onlineChanged<5.seconds||!ready(onlineMessage.length?"PATCH":"POST",options.onlineChannel)) return;
		if(session&&session.online){
			if(!bridging||!onlineReceived) return;
			showOnline(onlineText(),text("Players online: ",online.length/2),0x3ba55d);
		}else if(time-lost>=serverLostDelay) showOnline("The server cannot be reached.","Players online",0x808890);
	}
	bool onlineReceived=false;
	string onlineText(){
		if(!online.length) return "Nobody is online.";
		string result;
		for(size_t i=0;i+2<=online.length;i+=2){
			auto line=text(i?"\n":"",escaped(online[i]),online[i+1].length?text(", in ",escaped(online[i+1])):"");
			if(result.length+line.length>3900) return result~"\n...";
			result~=line;
		}
		return result;
	}
	void showOnline(string content,string title,int color){
		if(content~title==onlineContent) return;
		auto server=session&&session.server.length?session.server:options.server;
		auto data=JSONValue(["embeds": JSONValue([JSONValue(["title": JSONValue(title), "description": JSONValue(content), "color": JSONValue(color),
		                                                     "footer": JSONValue(["text": server])])]),
		                     "allowed_mentions": JSONValue(["parse": JSONValue(string[].init)])]);
		onlineChanged=MonoTime.currTime;
		auto path=messagesPath(options.onlineChannel);
		auto answer=onlineMessage.length?discord.request("PATCH",path~"/"~onlineMessage,data):discord.request("POST",path,data);
		if(answer.ok) onlineContent=content~title;
		if(answer.ok&&!onlineMessage.length&&answer.data.type==JSONType.object&&"id" in answer.data){
			onlineMessage=answer.data["id"].str;
			save();
		}else if(answer.gone&&onlineMessage.length){ // (someone has removed it: a new one)
			onlineMessage=null;
			onlineContent=null;
			save();
		}
	}

	// what players report, for the moderators
	void receivedReport(string[] message){ // (see internet.d)
		auto key=text(message[1],"-",message[3]);
		foreach(ref report;reports) if(report.key==key){
			report.data=message;
			return;
		}
		reports~=Report(key,null,null,message,randomNonce());
	}
	static JSONValue reportEmbed(string[] message){
		auto open=message[2]!="closed";
		auto description=escaped(message[6]);
		if(message[7].length){ // (the last lines are the most important ones)
			string lines;
			foreach_reverse(line;message[7].split("\n")){
				auto next=escapedLine(line);
				if(lines.length+next.length>1800){
					lines="...\n"~lines;
					break;
				}
				lines=next~(lines.length?"\n":"")~lines;
			}
			description~="\n\n"~lines;
		}
		if(!open) description~=text("\n\n**Closed by ",escaped(message[8]),"**",message[9].length?": "~escaped(message[9]):"");
		return JSONValue([
			"title": JSONValue(text("Report ",message[1],": ",escaped(message[5]))),
			"description": JSONValue(description),
			"color": JSONValue(open?0xd04040:0x808890),
			"footer": JSONValue(["text": JSONValue(text("reported by ",message[4],", on the server: /reports ",message[1]))]),
		]);
	}
	void stepReports(){
		if(!options.reportChannel.length||!session||!session.online||!reportsReceived) return;
		auto path=messagesPath(options.reportChannel);
		foreach(i,ref report;reports){
			auto exists=report.data.length&&report.number in reportNumbers; // (all have been received before their numbers)
			if(!exists){
				if(report.id.length){
					if(!ready("DELETE",options.reportChannel)) continue;
					auto answer=discord.request("DELETE",path~"/"~report.id);
					if(!answer.ok&&!answer.gone) return;
				}
				reports=reports.remove(i);
				save();
				return;
			}
			auto state=report.data[2];
			if(report.shown==state||!report.shown.length&&state=="closed"||report.shown.length&&!report.id.length) continue;
			if(!ready(report.id.length?"PATCH":"POST",options.reportChannel)) continue;
			auto data=["embeds": JSONValue([reportEmbed(report.data)]), "allowed_mentions": JSONValue(["parse": JSONValue(string[].init)])];
			if(!report.id.length){
				data["nonce"]=JSONValue(report.nonce);
				data["enforce_nonce"]=JSONValue(true);
			}
			auto answer=report.id.length?discord.request("PATCH",path~"/"~report.id,JSONValue(data)):discord.request("POST",path,JSONValue(data));
			if(answer.ok&&!report.id.length&&answer.data.type==JSONType.object&&"id" in answer.data) report.id=answer.data["id"].str;
			if(answer.gone) report.id=null; // (a moderator has removed it)
			if(answer.ok||answer.rejected||answer.gone&&report.shown.length){
				report.shown=state;
				save();
			}
			return;
		}
	}

	// chat
	bool inRoom(){
		import std.uni: icmp;
		return !options.room.length||!icmp(session.room,options.room);
	}
	void fromServer(string[] message){
		string argument(size_t i){ return i<message.length?message[i]:""; }
		switch(message[0]){
			case "bridge":
				if(argument(1)!="started") break;
				bridging=true;
				onlineReceived=false;
				log("the server has accepted the bridge");
				break;
			case "notice":
				if(argument(1)==lastNotice) break;
				lastNotice=argument(1);
				log("the server says: ",lastNotice);
				break;
			case "online":
				online=message[1..$];
				onlineReceived=true;
				break;
			case "account":
				foreach(ref command;commands) if(command.id==argument(1)&&!command.result.length){
					command.result=argument(2);
					command.text=argument(3);
					command.code=argument(4);
				}
				break;
			case "report":
				if(message.length>=10) receivedReport(message);
				break;
			case "reports":
				reportNumbers=null;
				foreach(number;message[1..$]) reportNumbers[number]=true;
				reportsReceived=true;
				break;
			case "chat","action":
				if(!bridging||!options.chatChannel.length||!argument(1).length||argument(1)==session.nickname) break;
				if(!inRoom) break;
				if(toDiscord.length>=maxWaiting) break;
				auto name=escaped(argument(1)), said=escapedLine(argument(2));
				toDiscord~=message[0]=="chat"?text("**",name,":** ",said):text("**",name,"** ",said);
				break;
			default: break;
		}
	}
	string findGateway(){
		if(options.gateway.length) return options.gateway;
		if(!discord.ready("GET /gateway")) return null;
		auto answer=discord.request("GET","/gateway");
		return answer.ok&&answer.data.type==JSONType.object&&"url" in answer.data?answer.data["url"].str:null;
	}
	void fromGateway(ref JSONValue message){
		static string field(ref JSONValue data,string name){
			if(data.type!=JSONType.object) return null;
			auto value=name in data;
			return value&&value.type==JSONType.string?value.str:null;
		}
		static bool filled(ref JSONValue data,string name){
			auto value=name in data;
			return value&&value.type==JSONType.array&&value.array.length;
		}
		static string nameOf(ref JSONValue user,JSONValue* member){ // (nickname on the Discord server, display name, or name of the account)
			if(member) if(auto nick=field(*member,"nick")) return nick;
			if(auto name=field(user,"global_name")) return name;
			return field(user,"username");
		}
		if(field(message,"channel_id")!=options.chatChannel) return;
		if("webhook_id" in message||!message["type"].integer.among(0,19)) return; // (only messages and replies)
		auto author=message["author"];
		if(auto bot="bot" in author) if(bot.type==JSONType.true_) return;
		auto content=field(message,"content");
		if(auto mentions="mentions" in message) if(mentions.type==JSONType.array) foreach(ref user;mentions.array){
			auto name="@"~nameOf(user,"member" in user);
			content=content.replace("<@"~field(user,"id")~">",name).replace("<@!"~field(user,"id")~">",name);
		}
		import std.regex: ctRegex, replaceAll;
		content=content.replaceAll(ctRegex!`<a?(:\w+:)\d+>`,"$1").replaceAll(ctRegex!`<@&\d+>`,"@role").replaceAll(ctRegex!`<#\d+>`,"#channel");
		if(filled(message,"attachments")) content~=" [file]";
		if(filled(message,"sticker_items")) content~=" [sticker]";
		content=content.strip;
		if(!content.length||fromDiscord.length>=maxWaiting) return;
		fromDiscord~=FromDiscord(field(author,"id"),nameOf(author,"member" in message),content,MonoTime.currTime);
	}
	void stepChat(){
		if(gateway) gateway.step();
		if(!options.chatChannel.length) return;
		auto time=MonoTime.currTime;
		while(fromDiscord.length&&time-fromDiscord[0].since>=30.seconds) fromDiscord=fromDiscord[1..$]; // (the server was gone for too long)
		if(fromDiscord.length&&session&&session.online&&bridging&&time>=nextFromDiscord){
			auto message=fromDiscord[0];
			fromDiscord=fromDiscord[1..$];
			nextFromDiscord=time+250.msecs; // (not faster than the server allows)
			if(inRoom) session.bridge("say",message.id,message.name,message.text);
		}
		if(!ready("POST",options.chatChannel)) return;
		if(!chatContent.length&&toDiscord.length){ // (several lines in one message if they come fast)
			size_t count=0, length=0;
			do length+=toDiscord[count++].length+1; // (a line has at most about 1100 bytes)
			while(count<toDiscord.length&&length+toDiscord[count].length<1900);
			chatContent=toDiscord[0..count].join("\n");
			toDiscord=toDiscord[count..$];
			chatNonce=randomNonce();
		}
		if(!chatContent.length) return;
		enum suppressEmbeds=1<<2; // (no pictures of links)
		auto answer=discord.request("POST",messagesPath(options.chatChannel),JSONValue(["content": JSONValue(chatContent), "nonce": JSONValue(chatNonce),
			"enforce_nonce": JSONValue(true), "flags": JSONValue(suppressEmbeds), "allowed_mentions": JSONValue(["parse": JSONValue(string[].init)])]));
		if(answer.ok||answer.rejected) chatContent=null;
	}

	// commands of Discord, only who uses them sees the answers: /link CODE and /recover CODE, the server decides (see Server.discordAccount)
	struct Command{
		string id, token, application; // (of the interaction)
		string user, name, command, code;
		bool button; // (of an earlier answer, which is replaced)
		MonoTime since;
		bool accepted=false, sent=false; // (Discord wants an answer in 3 seconds: "please wait")
		string result, text; // (of the server, empty: not yet)
	}
	Command[] commands;
	string guild; // (id of the Discord server)
	size_t registered=0;
	static immutable string[2][] commandTexts=[["link","Link your player in Sacrifice with your Discord account, so that you can get it back"],
	                                           ["recover","Get your player in Sacrifice back if you have lost its key"]];
	void fromInteraction(ref JSONValue interaction){
		auto type=interaction["type"].integer;
		if(!type.among(2,3)) return;
		auto data=interaction["data"], user="member" in interaction?interaction["member"]["user"]:interaction["user"];
		auto command=Command(interaction["id"].str,interaction["token"].str,interaction["application_id"].str,user["id"].str,user["username"].str);
		command.button=type==3;
		command.since=MonoTime.currTime;
		if(command.button){
			auto parts=data["custom_id"].str.findSplit(":");
			command.command=parts[0];
			command.code=parts[2];
		}else{
			command.command=data["name"].str;
			if(auto values="options" in data) foreach(value;values.array) if(value["name"].str=="code") command.code=value["value"].str;
		}
		if(!command.command.among("link","recover","confirm","cancel")) return;
		if(commands.length>=maxWaiting||commands.count!(other=>other.user==command.user)>=3) return; // (Discord says that the bot does not answer)
		commands~=command;
	}
	void register(){ // (this replaces the same commands from the last time)
		if(!gateway.application.length||registered==commandTexts.length) return;
		if(!guild.length){
			auto path="/channels/"~options.channel;
			if(!discord.ready(Discord.kindOf("GET",path))) return;
			auto answer=discord.request("GET",path);
			if(answer.ok&&answer.data.type==JSONType.object&&"guild_id" in answer.data) guild=answer.data["guild_id"].str;
			else discord.wait(Discord.kindOf("GET",path),1.minutes);
			return;
		}
		auto path=text("/applications/",gateway.application,"/guilds/",guild,"/commands");
		if(!discord.ready(Discord.kindOf("POST",path))) return;
		auto code=JSONValue(["type": JSONValue(3), "name": JSONValue("code"), "description": JSONValue("The code that you see in the game"), "required": JSONValue(true), "max_length": JSONValue(20)]);
		auto answer=discord.request("POST",path,JSONValue(["type": JSONValue(1), "name": JSONValue(commandTexts[registered][0]), "description": JSONValue(commandTexts[registered][1]), "options": JSONValue([code])]));
		if(answer.ok&&++registered==commandTexts.length) log("the commands /link and /recover are available on Discord");
	}
	void stepCommands(){
		if(!options.linkAccounts) return;
		enum ephemeral=1<<6;
		auto time=MonoTime.currTime;
		foreach(ref command;commands) if(!command.sent){
			command.sent=true;
			if(command.command=="cancel"){
				command.result="done";
				command.text="Nothing was changed.";
			}else if(session&&session.online&&bridging) session.bridge("account",command.id,command.user,command.name,command.command,command.code);
			else{
				command.result="refused";
				command.text="The game server cannot be reached at the moment, try again later.";
			}
		}
		foreach(i,ref command;commands) if(!command.accepted){
			auto path=text("/interactions/",command.id,"/",command.token,"/callback");
			if(!discord.ready(Discord.kindOf("POST",path))) return;
			auto answer=JSONValue(["type": JSONValue(command.button?6:5)]);
			if(!command.button) answer["data"]=JSONValue(["flags": JSONValue(ephemeral)]);
			auto status=discord.request("POST",path,answer);
			if(status.ok) command.accepted=true;
			else if(status.status&&status.status!=429||time-command.since>=10.seconds) commands=commands.remove(i); // (too late)
			return;
		}
		foreach(i,ref command;commands){
			if(!command.result.length&&time-command.since>=10.seconds){
				command.result="refused";
				command.text="The game server has not answered. Look in the game whether it has worked, or try again later.";
			}
			if(!command.result.length) continue;
			auto path=text("/webhooks/",command.application,"/",command.token,"/messages/@original");
			if(!discord.ready(Discord.kindOf("PATCH",path))) return;
			JSONValue[] rows;
			if(command.result=="confirm"){
				static JSONValue button(string label,int style,string id){
					return JSONValue(["type": JSONValue(2), "style": JSONValue(style), "label": JSONValue(label), "custom_id": JSONValue(id)]);
				}
				rows~=JSONValue(["type": JSONValue(1), "components": JSONValue([button("Yes, it was me",4,"confirm:"~command.code), button("Cancel",2,"cancel")])]);
			}
			auto answer=discord.request("PATCH",path,JSONValue(["content": JSONValue(escapedLine(command.text)), "components": JSONValue(rows),
				"allowed_mentions": JSONValue(["parse": JSONValue(string[].init)])]));
			if(answer.status&&answer.status!=429&&answer.status<500||time-command.since>=2.minutes) commands=commands.remove(i);
			return;
		}
		register();
	}
	static string randomNonce(){
		ubyte[12] bytes;
		randomBytes(bytes[]);
		import std.format: format;
		return format("%(%02x%)",bytes[]);
	}
	void step(){
		stepServer();
		stepChat();
		stepCommands();
		stepReports();
		stepMessages();
		stepOnline();
	}
	void close(){
		if(session) session.close();
		if(gateway) gateway.close();
		foreach(ref message;messages) message.game=null;
		if(onlineMessage.length&&!discord.failed) showOnline("The bot is not running.","Players online",0x808890);
		auto until=MonoTime.currTime+10.seconds;
		while(messages.any!(message=>message.id.length>0)&&!discord.failed&&MonoTime.currTime<until){
			if(ready("DELETE",options.channel)) foreach(ref message;messages) if(message.id.length){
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
			"online-channel","id of the Discord channel for a message with the players who are online (none)",&options.onlineChannel,
			"chat-channel","id of the Discord channel that is connected with the chat of the server (none)",&options.chatChannel,
			"report-channel","id of a private Discord channel where moderators see what players report (none)",&options.reportChannel,
			"link-accounts","offer the commands /link and /recover on Discord, so that players who have lost their key get their account back (false)",&options.linkAccounts,
			"room","chat room of the server for this (the first one)",&options.room,
			"role","id of the Discord role that is mentioned when a new game is waiting for players (none)",&options.role,
			"ping-interval","mention the role at most once in this many minutes (30)",&options.pingInterval,
			"nickname","nickname of the bot on the server (DiscordBot)",&options.nickname,
			"data","folder for the token, the key of the bot and the list of its messages (bot-data)",&options.folder,
			"ca-file","file with the certificates for HTTPS, if those of the system are not found",&options.caFile,
			"api","address of the API of Discord (for tests)",&options.api,
			"gateway","address of the gateway of Discord (for tests)",&options.gateway,
		);
		if(result.helpWanted){
			defaultGetoptPrinter("Discord bot for a SacEngine server, see bot/README.md.",result.options);
			return 0;
		}
		static bool isId(string text){ return text.length&&text.all!(c=>'0'<=c&&c<='9'); }
		enforce(options.server.length,"--server=ADDRESS is missing (see --help)");
		enforce(isId(options.channel),"--channel=ID is missing or not a number (see bot/README.md)");
		foreach(id;[options.role,options.onlineChannel,options.chatChannel,options.reportChannel]) enforce(!id.length||isId(id),"--role, --online-channel, --chat-channel and --report-channel need an id, a number");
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
