// copyright © tg
// distributed under the terms of the agplv3 license
// https://www.gnu.org/licenses/agpl-3.0.txt

// The gateway of Discord: a connection that stays open, over which Discord tells the bot about new messages and commands.
// If it is interrupted, the session is resumed, so that Discord sends what was missed.

import websocket;
import std.json, std.conv, std.algorithm, std.random: uniform01;
import core.time;

final class Gateway{
	private string token, caFile, activity;
	private string delegate() findUrl; // (null: not possible now)
	private void delegate(string text) log;
	void delegate(ref JSONValue message) onMessage; // (new message in any channel that the bot can read)
	void delegate(ref JSONValue interaction) onInteraction; // (someone uses a command or a button of the bot)
	string application; // (id of the bot's application, known once it is connected)
	bool failed=false; // (it makes no sense to try again: token or settings are wrong)
	bool online=false;
	private WebSocket socket;
	private MonoTime next, opened;
	private Duration delay=1.seconds;
	private string session, resumeUrl;
	private long sequence=-1;
	private Duration heartbeat;
	private MonoTime nextHeartbeat;
	private bool acknowledged;
	private bool messages, interactions; // (what the bot needs. Interactions do not need a permission)
	private int intents(){ return messages?1<<9|1<<15:0; } // (messages in channels, their content)

	this(string token,string caFile,string activity,bool messages,bool interactions,string delegate() findUrl,void delegate(string text) log){
		this.messages=messages;
		this.interactions=interactions;
		this.token=token;
		this.caFile=caFile;
		this.activity=activity;
		this.findUrl=findUrl;
		this.log=log;
	}
	void step(){
		if(failed) return;
		auto time=MonoTime.currTime;
		try{
			if(!socket){
				if(time<next) return;
				auto url=session.length?resumeUrl:findUrl();
				if(!url.length){
					retry();
					return;
				}
				while(url.endsWith("/")) url=url[0..$-1];
				opened=time;
				heartbeat=Duration.zero;
				socket=new WebSocket(url~"/?v=10&encoding=json",caFile);
			}
			socket.step(&received);
			if(socket&&socket.alive&&heartbeat!=Duration.zero&&MonoTime.currTime>=nextHeartbeat){
				if(acknowledged) beat();
				else socket.close(4000,"no answer");
			}
			if(socket&&socket.alive&&heartbeat==Duration.zero&&time-opened>=30.seconds) socket.close(4000,"no answer");
		}catch(Exception e){
			if(socket) socket.close(4000,e.msg);
			else log("connection to Discord: "~e.msg);
			if(!socket) retry();
		}
		if(socket&&!socket.alive) lost();
	}
	void close(){ // (the session ends)
		if(socket) socket.close(1000,null);
		socket=null;
		online=false;
	}
	private void retry(){
		next=MonoTime.currTime+delay+(cast(long)(1000*uniform01())).msecs;
		delay=min(2*delay,5.minutes);
	}
	private void lost(){
		if(online&&MonoTime.currTime-opened>=1.minutes) delay=1.seconds;
		online=false;
		auto code=socket.closeCode;
		log("connection to Discord: "~socket.error);
		socket=null;
		if(code==4014||code==4013){
			failed=!interactions||!messages;
			messages=false;
			log("Enable \"Message Content Intent\" for the bot (Discord developer portal, page \"Bot\") and start it again. Until then, the chat is not connected.");
		}else if(code==4004||4010<=code&&code<=4012) failed=true;
		else if(code.among(1000,1001,4003,4007,4009)) session=null;
		if(!failed) retry();
	}
	private void send(int opcode,JSONValue data){ socket.send(JSONValue(["op": JSONValue(opcode), "d": data]).toString()); }
	private void beat(){
		acknowledged=false;
		nextHeartbeat=MonoTime.currTime+heartbeat;
		send(1,sequence==-1?JSONValue(null):JSONValue(sequence));
	}
	private void received(string message){
		auto packet=parseJSON(message);
		auto data=JSONValue(null);
		if(auto field="d" in packet) data=*field; // (not every packet has it)
		switch(packet["op"].integer){
			case 0:
				sequence=packet["s"].integer;
				event(packet["t"].str,data);
				break;
			case 1: // (asks for a heartbeat)
				if(heartbeat!=Duration.zero) beat();
				break;
			case 7: socket.close(4000,"Discord asks for a new connection"); break;
			case 9: // the session is not valid
				if(data.type!=JSONType.true_) session=null;
				socket.close(4000,"the session is over");
				break;
			case 10:
				heartbeat=max(1000,data["heartbeat_interval"].integer).msecs;
				nextHeartbeat=MonoTime.currTime+(cast(long)(heartbeat.total!"msecs"*uniform01())).msecs;
				acknowledged=true;
				if(session.length) send(6,JSONValue(["token": JSONValue(token), "session_id": JSONValue(session), "seq": JSONValue(sequence)]));
				else{
					sequence=-1;
					auto presence=JSONValue(["since": JSONValue(null), "activities": JSONValue([JSONValue(["name": JSONValue(activity), "type": JSONValue(0)])]),
					                         "status": JSONValue("online"), "afk": JSONValue(false)]);
					send(2,JSONValue(["token": JSONValue(token), "intents": JSONValue(intents), "presence": presence,
					                  "properties": JSONValue(["os": "linux", "browser": "sacbot", "device": "sacbot"])]));
				}
				break;
			case 11: acknowledged=true; break;
			default: break;
		}
	}
	private void event(string name,ref JSONValue data){
		switch(name){
			case "READY":
				session=data["session_id"].str;
				resumeUrl=data["resume_gateway_url"].str;
				if(auto field="application" in data) application=(*field)["id"].str;
				online=true;
				log("connected to Discord");
				break;
			case "RESUMED":
				online=true;
				log("connected to Discord again");
				break;
			case "MESSAGE_CREATE":
				if(onMessage) onMessage(data);
				break;
			case "INTERACTION_CREATE":
				if(onInteraction) try onInteraction(data);
				catch(Exception e) log("bad command from Discord: "~e.msg); // (the connection is still fine)
				break;
			default: break;
		}
	}
}
