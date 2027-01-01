// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// In a network game, each player sees a slightly different game: the own commands are applied at once, those of the others only when
// they arrive. They still count from the frame in which they were given, so the game is then simulated again from there (see
// StateHistory), and creatures may jump. This file is about recording when the commands arrived at each player, and about replays
// that show the game as one of the players saw it (--replay-lag). Nothing of this is part of the game state.

module lagreplay;
import state, util;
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

// A replay as in a network game: the state that is shown is simulated only with the commands that had arrived at the player who is
// watched, and again when a late one arrives. The committed state has all commands, as in a replay without lag.
final class LagReplay(B){
	// (a player with a longer lag would have been dropped or resynchronized. all states since then have to be kept)
	enum maxLag=5*updateFPS;
	private static struct Pending{
		int arrival; // (frame)
		int frame,index; // commands[frame][index]
	}
	private GameState!B state;
	private Array!(Array!(Command!B)) commands; // (all commands of the recording)
	private int start; // (the commands before this frame were already applied when the replay started)
	private CommandArrivals arrivals;
	private int slot=-1; // the player who is watched, -1: the game without lag
	private Array!Pending pending; // at this player, sorted by arrival
	private size_t next=0; // (the ones before it have arrived)
	private Array!Pending latest; // at the last player, sorted by arrival. Commands can only be committed once they have arrived everywhere, so that another player can be watched
	private Array!int firstMissing; // (firstMissing[i]: first frame with a command among latest[i..$])
	private size_t nextLatest=0;

	// state: at the frame where the replay starts, with all commands of the recording
	this(GameState!B state,CommandArrivals arrivals)in{
		assert(state.committedFrame==state.currentFrame);
	}do{
		this.state=state;
		this.arrivals=arrivals?arrivals:new CommandArrivals();
		start=state.committedFrame;
		commands=state.commands;
		state.removeFuture();
		latest=arrivalsAt(-1);
		foreach(slot;0..to!int(this.arrivals.numSlots)){
			if(!this.arrivals.arrivals(slot).length) continue;
			auto other=arrivalsAt(slot,false);
			foreach(i,ref command;latest.data) command.arrival=max(command.arrival,other[i].arrival);
		}
		sortByArrival(latest);
		firstMissing.length=latest.length+1;
		firstMissing[latest.length]=int.max;
		foreach_reverse(i,ref command;latest.data) firstMissing[i]=min(firstMissing[i+1],command.frame);
		pending=arrivalsAt(-1);
	}
	private static void sortByArrival(ref Array!Pending commands){
		sort!((ref a,ref b)=>a.arrival<b.arrival,SwapStrategy.stable)(commands.data);
	}
	private Array!Pending arrivalsAt(int slot,bool sorted=true){
		static struct Key{ int frame,side,id; }
		int[Key] lags;
		// (the last one counts: the game can go back to an earlier frame, and then there can be another command with the same id)
		foreach(ref arrival;arrivals.arrivals(slot)) lags[Key(arrival.frame,arrival.side,arrival.id)]=min(arrival.lag,maxLag);
		Array!Pending result;
		foreach(frame;start..to!int(commands.length))
			foreach(index,ref command;commands[frame].data)
				result~=Pending(frame+lags.get(Key(frame,command.side,command.id),0),frame,to!int(index));
		if(sorted&&lags.length) sortByArrival(result);
		return result;
	}
	// whether the recording has the arrivals at this player
	bool known(int slot){ return !!arrivals.arrivals(slot).length; }

	// shows the game as this player saw it
	void watch(int slot){
		if(slot!=-1&&!known(slot)) slot=-1;
		if(this.slot==slot) return;
		this.slot=slot;
		auto frame=state.currentFrame;
		state.rollback();
		state.removeFuture();
		pending=arrivalsAt(slot);
		next=0;
		addArrived(frame);
		while(state.currentFrame<frame) state.step();
	}
	// adds the commands that have arrived until this frame, to be called before the steps to this frame
	void addArrived(int frame){
		for(;next<pending.length&&pending[next].arrival<=frame;next++){
			auto command=&pending[next];
			if(command.frame<state.committedFrame) continue; // (already applied, see watch)
			state.addCommand(command.frame,commands[command.frame][command.index]);
		}
	}
	// commits the frames for which no command is missing anymore
	void commit(scope void delegate() afterEach){
		while(nextLatest<latest.length&&latest[nextLatest].arrival<=state.currentFrame) nextLatest++;
		auto frame=min(state.currentFrame,firstMissing[nextLatest]);
		if(frame>state.committedFrame) state.simulateCommittedTo!((){ afterEach(); return false; })(frame);
	}
}
