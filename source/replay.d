// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Recordings that are written while the game is running: the host of a game sends them to a dedicated server (see internet.d), which
// only appends the parts to a file. If another player hosts the game, it continues the recording.
// "RCPS", length of commit (uint), commit, then parts: length of data (uint), PartType (uint), data (serialized, compressed).
// A part of commands replaces everything from its first frame on (the new host may have committed less frames than the previous one),
// a part of views as well.

import state, recording_, serialize_, internet, lobby, util, playerview, lagreplay;
import std.exception, std.stdio, std.algorithm, std.conv;
import core.time;

enum PartType: uint{
	start, // map name, crc32 of the map, GameInit
	commands, // first frame, commands of each frame
	views, // first frame, what the players saw (see PlayerViews.write)
	arrivals, // when the commands arrived at each player, the next ones (see CommandArrivals.write; another host sends all again)
	players, // RecordedPlayer of each slot (the last part counts)
	// (others are ignored)
}

private void putUint(ref Array!ubyte data,size_t value){
	auto x=cast(uint)value;
	foreach(i;0..4) data~=cast(ubyte)(x>>8*i);
}
private void putPart(ref Array!ubyte data,PartType type,scope const(ubyte)[] part){
	import std.zlib: compress;
	auto compressed=cast(ubyte[])compress(part);
	putUint(data,compressed.length);
	putUint(data,type);
	data~=compressed;
}

struct ReplaySender(B){
	enum delay=10.seconds, delayBehind=1.seconds;
	enum maxFrames=3600; // (in one part)
	enum maxArrivals=2048; // (in one part, for each player)
	enum viewLatency=60; // (frames) views may arrive later than the commands of the same frames, so they are sent later
	private bool requested=false, active=false;
	private int number, nextFrame;
	private bool needsHeader;
	private MonoTime next;
	private Array!size_t numArrivals; // (by slot: already sent)
	private RecordedPlayer[] sentPlayers;

	// to be called each frame while the player hosts a running game of the server. wanted: the host wants a recording and nobody
	// has declined (only asked at the start of the game). If the game is recorded, the server also asks every new host to continue
	void step(InternetSession session,GameState!B state,PlayerViews views,CommandArrivals arrivals,RecordedPlayer[] players,int hostSince,bool wanted){
		if(!session.online) return;
		if(!requested){
			requested=true;
			if(wanted&&hostSince==0) session.startReplay(gameIdString(state.gameInit.gameId));
		}
		if(session.replayRequested){
			session.replayRequested=false;
			active=true;
			number=session.replayNumber;
			nextFrame=min(session.replayFrame,hostSince==0?session.replayFrame:hostSince);
			needsHeader=session.replayFrame==0;
			numArrivals.length=0;
			next=MonoTime.currTime;
		}
		if(!active||MonoTime.currTime<next) return;
		auto complete=sendPart(session,state,views,arrivals,players);
		next=MonoTime.currTime+(complete?delay:delayBehind);
	}
	// the player leaves the game: what is missing until now
	void finish(InternetSession session,GameState!B state,PlayerViews views,CommandArrivals arrivals,RecordedPlayer[] players){
		if(!active||!session.online||!state||!state.committed) return;
		foreach(_;0..10) if(sendPart(session,state,views,arrivals,players)) break;
		active=false;
	}
	// returns whether nothing is left to send
	private bool sendPart(InternetSession session,GameState!B state,PlayerViews views,CommandArrivals arrivals,RecordedPlayer[] players){
		auto committed=min(state.committedFrame,to!int(state.commands.length)); // (no more commands for the frames before it)
		if(nextFrame>=committed) return true;
		for(auto end=min(nextFrame+maxFrames,committed);;end=nextFrame+(end-nextFrame)/2){
			Array!ubyte data;
			if(needsHeader){
				data~=cast(ubyte[])"RCPS".dup;
				putUint(data,commit.length);
				data~=cast(ubyte[])commit.dup;
			}
			if(nextFrame==0) putPart(data,PartType.start,start(state).data);
			Array!ubyte commands;
			void put(ubyte[] part){ commands~=part; }
			serialize!put(nextFrame);
			int numFrames=end-nextFrame;
			serialize!put(numFrames);
			foreach(frame;nextFrame..end) serialize!put(state.commands[frame]);
			putPart(data,PartType.commands,commands.data);
			if(views&&views.numSlots){
				Array!ubyte viewData;
				void putViews(scope ubyte[] part){ viewData~=part; }
				int firstView=max(0,nextFrame-viewLatency);
				serialize!putViews(firstView);
				views.write(&putViews,firstView,max(0,end-viewLatency));
				putPart(data,PartType.views,viewData.data);
			}
			if(arrivals&&arrivals.numSlots){
				Array!ubyte arrivalData;
				arrivals.write((scope ubyte[] part){ arrivalData~=part; },numArrivals.data,maxArrivals);
				putPart(data,PartType.arrivals,arrivalData.data);
			}
			if(players!=sentPlayers){
				Array!ubyte playerData;
				void putPlayers(ubyte[] part){ playerData~=part; }
				serialize!putPlayers(players);
				putPart(data,PartType.players,playerData.data);
			}
			if(data.length>maxReplayPart&&numFrames>1) continue; // (many commands: fewer frames)
			session.sendReplay(number,nextFrame,end,data.data);
			needsHeader=false;
			if(arrivals&&arrivals.numSlots){
				numArrivals.length=arrivals.numSlots;
				foreach(slot,ref num;numArrivals.data) num=min(num+maxArrivals,arrivals.arrivals(to!int(slot)).length);
			}
			sentPlayers=players.dup;
			nextFrame=end;
			return nextFrame>=committed;
		}
	}
	private static Array!ubyte start(GameState!B state){
		import std.path: baseName;
		import std.string: replace;
		auto map=state.current.map;
		auto mapName=map.path.replace("\\","/");
		if(mapName.startsWith("/")||mapName.canFind(":")) mapName="maps/"~mapName.baseName; // (the folders of this player are not sent)
		auto crc32=map.crc32;
		Array!ubyte result;
		void put(ubyte[] part){ result~=part; }
		serialize!put(mapName);
		serialize!put(crc32);
		serialize!put(state.gameInit);
		return result;
	}
}

// reads what is there, the end may be missing (e.g. if the server was stopped)
Recording!B loadStreamedRecording(B)(ubyte[] data,string filename){
	static bool takeUint(ref ubyte[] data,out uint result){
		if(data.length<4) return false;
		foreach(i;0..4) result|=uint(data[i])<<8*i;
		data=data[4..$];
		return true;
	}
	enforce(data.startsWith("RCPS"),"not a recording");
	data=data[4..$];
	uint length;
	enforce(takeUint(data,length)&&length<=data.length,"not a recording");
	warnAboutCommit(cast(string)data[0..length],filename);
	data=data[length..$];
	auto recording=new Recording!B;
	Array!(Array!(Command!B)) commands;
	while(data.length){
		uint type;
		if(!takeUint(data,length)||!takeUint(data,type)||length>data.length){
			stderr.writeln("warning: the end of the recording '",filename,"' is missing");
			break;
		}
		import std.zlib: uncompress;
		auto part=data[0..length];
		data=data[length..$];
		if(type>PartType.max) continue;
		auto content=cast(ubyte[])uncompress(part);
		final switch(cast(PartType)type){
			case PartType.start:
				if(recording.map) break; // (sent again by another host)
				uint crc32;
				deserialize(recording.mapName,ObjectState!B.init,content);
				deserialize(crc32,ObjectState!B.init,content);
				deserialize(recording.gameInit,ObjectState!B.init,content);
				loadRecordingMap(recording,crc32);
				break;
			case PartType.commands:
				int first,numFrames;
				deserialize(first,ObjectState!B.init,content);
				deserialize(numFrames,ObjectState!B.init,content);
				enforce(0<=first&&first<=commands.length&&numFrames>=0,"a part of the recording is missing");
				commands.length=first;
				foreach(i;0..numFrames){
					Array!(Command!B) frameCommands;
					deserialize(frameCommands,ObjectState!B.init,content);
					commands~=move(frameCommands);
				}
				break;
			case PartType.views:
				int first;
				deserialize(first,ObjectState!B.init,content);
				if(!recording.views) recording.views=new PlayerViews();
				recording.views.truncate(first);
				recording.views.read(content);
				break;
			case PartType.arrivals:
				if(!recording.arrivals) recording.arrivals=new CommandArrivals();
				recording.arrivals.read(content);
				break;
			case PartType.players: deserialize(recording.players,ObjectState!B.init,content); break;
		}
	}
	enforce(!!recording.map,"the recording is empty");
	commands~=Array!(Command!B)();
	recording.finalize(commands);
	return recording;
}
