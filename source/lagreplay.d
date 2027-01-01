// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// In a network game, each player sees a slightly different game: the own commands are applied at once, those of the others only when
// they arrive. They still count from the frame in which they were given, so the game is then simulated again from there (see
// StateHistory), and creatures may jump. This file is about recording when the commands arrived at each player (--share-lag), and
// about replays that show the game as one of the players saw it (--replay-lag). Nothing of this is part of the game state.

module lagreplay;
import state, util, replaycontrol;
import std.algorithm, std.conv, std.exception;

enum arrivalPacketInterval=30; // (frames) arrivals are sent together

// when a command of another player arrived (little endian in the network and in recordings)
align(1) struct CommandArrival{
align(1):
	int frame; // (frame, side and id identify the command)
	int id;
	byte side;
	ushort lag; // (frames) the player who received it first saw its effect in the frame frame+lag

	this(int frame,int side,int id,int currentFrame){
		this.frame=frame;
		this.id=id;
		this.side=to!byte(side);
		setLag(currentFrame);
	}
	void setLag(int currentFrame){ lag=cast(ushort)max(0,min(currentFrame-frame,ushort.max)); }
}
static assert(CommandArrival.sizeof==11);

// the arrivals at all players (by slot), in the order in which they became known. Commands that are missing here arrived in time
// (those of the player) or it is not known when they arrived.
final class CommandArrivals{
	private Array!(Array!CommandArrival) slots;
	enum maxSlots=256, maxArrivals=1<<20; // (for each slot, also limits what other players can send)
	size_t numSlots()const{ return slots.length; }
	const(CommandArrival)[] arrivals(int slot)const{ return 0<=slot&&slot<slots.length?slots.data[slot].data:[]; }
	void add(int slot,CommandArrival arrival)in{
		assert(0<=slot&&slot<maxSlots);
	}do{
		if(slot>=slots.length) slots.length=slot+1;
		if(slots[slot].length<maxArrivals) slots[slot]~=arrival;
	}
	// the arrivals from this index on are shown for the first time in this frame
	void shown(int slot,size_t start,int currentFrame){
		if(slot<slots.length) foreach(i;start..slots[slot].length) slots[slot][i].setLag(currentFrame);
	}
	void truncate(int frame){ // (removes the commands from this frame on)
		foreach(ref arrivals;slots.data){
			size_t length=0;
			foreach(i;0..arrivals.length) if(arrivals[i].frame<frame) arrivals[length++]=arrivals[i];
			arrivals.length=length;
		}
	}
	// format: number of slots, for each slot number of arrivals and arrivals
	// start: for each slot the first one (none: from the beginning), limit: at most so many for each slot
	void write(scope void delegate(scope ubyte[]) sink,scope const(size_t)[] start=[],size_t limit=size_t.max)const{
		void putUint(size_t value){
			auto x=cast(uint)value;
			sink((*cast(ubyte[4]*)&x)[]);
		}
		putUint(slots.length);
		foreach(slot;0..slots.length){
			auto part=slots.data[slot].data;
			part=part[slot<start.length?min(start[slot],$):0..$];
			part=part[0..min(limit,$)];
			putUint(part.length);
			if(part.length) sink((cast(ubyte*)part.ptr)[0..part.length*CommandArrival.sizeof]);
		}
	}
	// adds what was written, data starts after it afterwards
	void read(ref ubyte[] data){
		auto count=parseUint(data);
		enforce(count<=maxSlots,"bad command arrivals");
		if(slots.length<count) slots.length=count;
		foreach(slot;0..cast(int)count){
			auto length=parseUint(data);
			enforce(length<=data.length/CommandArrival.sizeof,"not enough data");
			foreach(ref arrival;cast(CommandArrival[])data[0..length*CommandArrival.sizeof]) add(slot,arrival);
			data=data[length*CommandArrival.sizeof..$];
		}
	}
}

// What the player who is watched in a replay saw. It only depends on the frame: all commands that had arrived until then have been
// applied, late ones too (see StateHistory). So it is the state of the replay at the first frame with a command that was still
// missing, simulated up to the shown frame without the missing ones. The replay itself is not changed (see ReplayControl.showLag).
final class LagReplay(B){
	enum maxLag=5*updateFPS; // (a player with a longer lag would have been dropped or resynchronized)
	private ReplayControl!B replay;
	private GameState!B gameState;
	private CommandArrivals arrivals;
	private int slot=-1; // the player who is watched, -1: no lag
	private Array!(Array!ushort) lags; // lags[frame][index]: of gameState.commands[frame][index], empty: no lag in this frame
	private Array!ushort maxLags; // (by frame)
	private ObjectState!B base; // a state of the replay, not after the first missing command
	private ObjectState!B seen; // what the player saw in the frame seen.frame, null: not simulated yet
	private Array!(Command!B) arrived;

	this(ReplayControl!B replay,GameState!B gameState,CommandArrivals arrivals){
		this.replay=replay;
		this.gameState=gameState;
		this.arrivals=arrivals?arrivals:new CommandArrivals();
	}
	void watch(int slot){ // (of a player whose lag was not recorded: no lag)
		if(this.slot==slot) return;
		this.slot=slot;
		seen=null;
		lags.length=0;
		maxLags.length=0;
		if(slot==-1||!arrivals.arrivals(slot).length) return;
		static struct Key{ int frame,side,id; }
		ushort[Key] known;
		// (the last one counts: the game can go back to an earlier frame, and then there can be another command with the same id)
		foreach(ref arrival;arrivals.arrivals(slot)) known[Key(arrival.frame,arrival.side,arrival.id)]=min(arrival.lag,cast(ushort)maxLag);
		lags.length=gameState.commands.length;
		maxLags.length=gameState.commands.length;
		foreach(frame,ref commands;gameState.commands.data){
			ushort maxOfFrame=0;
			foreach(ref command;commands.data) maxOfFrame=max(maxOfFrame,known.get(Key(to!int(frame),command.side,command.id),ushort(0)));
			maxLags[frame]=maxOfFrame;
			if(maxOfFrame) foreach(ref command;commands.data) lags[frame]~=known.get(Key(to!int(frame),command.side,command.id),ushort(0));
		}
	}
	// the first frame with a command that is still missing in this frame (none: this frame)
	private int firstMissing(int frame){
		foreach(i;max(0,frame-maxLag)..min(frame,to!int(maxLags.length))) if(i+maxLags[i]>frame) return i;
		return frame;
	}
	// whether a command from before the frame start arrived after it, but not after the frame end
	private bool hasArrived(int start,int end){
		foreach(i;max(0,start-maxLag)..min(start,to!int(maxLags.length)))
			if(i+maxLags[i]>start) foreach(lag;lags[i].data) if(start<i+lag&&i+lag<=end) return true;
		return false;
	}
	private void step(ObjectState!B state,int frame){ // with the commands that have arrived until this frame
		auto current=state.frame;
		auto commands=current<gameState.commands.length?gameState.commands[current].data:[];
		if(current<maxLags.length&&current+maxLags[current]>frame){
			arrived.length=0;
			foreach(i,ref command;commands) if(current+lags[current][i]<=frame) arrived~=command;
			commands=arrived.data;
		}
		replay.stepCopy(state,commands);
	}
	// the replay has reached this state: keeps it if commands will be missing from here on
	void reached(ObjectState!B state){
		auto frame=state.frame;
		if(frame<0||frame>=maxLags.length||!maxLags[frame]||firstMissing(frame)!=frame) return;
		if(base) base.copyFrom(state);
		else base=replay.copyOf(state);
	}
	// the state that the player saw instead of this state of the replay (null: the same one)
	ObjectState!B seenInsteadOf(ObjectState!B state){
		auto frame=state.frame, first=firstMissing(frame);
		if(first==frame) return null;
		auto continues=seen&&seen.frame<=frame&&frame-seen.frame<=maxLag&&!hasArrived(seen.frame,frame);
		if(!continues){
			if(!replay.copyBefore(first,base)) return null; // (the replay does not start at frame 0)
			while(base.frame<first) replay.stepCopy(base,gameState.commands[base.frame].data);
			if(seen) seen.copyFrom(base);
			else seen=replay.copyOf(base);
		}
		while(seen.frame<frame) step(seen,frame);
		return seen;
	}
}
