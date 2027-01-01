// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Pause, speed, seeking and backwards play for replays (--play).
// The simulation can only go forwards, so going back means to continue from a copy of an earlier state:
// - Key frames are copies of the state, every coarse frames over the whole replay (coarse grows with the length of the replay, so
//   there are at most maxCoarse of them), and every fineInterval frames close to the current frame.
// - Backwards play shows a block of fineInterval consecutive states from its end to its start, while the block before it (and the key
//   frames that are needed for the blocks before that) are simulated step by step. So backwards play needs about two to three steps
//   per frame, all the time, instead of many at once. From denseSpeed on, not every frame is shown, and the key frames just
//   before the current frame are used directly.
// - Buffering: while there is time, a copy simulates the frames that were not reached yet and leaves key frames, so that seeking is
//   fast there too. The bar shows which parts are ready.
// Nothing here changes what is simulated: the states are the same as when the replay is played from its start.

module replaycontrol;
import std.algorithm, std.math, std.range: assumeSorted;
import core.time;
import util: Array;
import state, recording_, lagreplay;

static immutable float[] replaySpeeds=[0.25f,0.5f,1.0f,2.0f,4.0f,8.0f];
enum normalReplaySpeed=2; // (index)

final class ReplayControl(B){
	private GameState!B gameState;
	private Recording!B playback;
	immutable int lastFrame; // the recording ends here

	// what the user controls
	private int speedIndex=normalReplaySpeed;
	private bool backwards_=false;
	private bool paused_=false;
	private int seekTarget=-1; // (-1: not seeking)

	this(GameState!B gameState,Recording!B playback){
		this.gameState=gameState;
		this.playback=playback;
		this.lastFrame=cast(int)playback.commands.length; // (the last commands have been applied)
		position=currentFrame;
		simulated(gameState.current); // (the start of the game, if the replay does not start there)
	}

	// --replay-lag: what the player who is watched saw (see lagreplay.d). It takes the place of the state of the replay only between
	// the updates, nothing is simulated or copied from it. (not while playing backwards, where each frame would have to be simulated
	// from an earlier one)
	LagReplay!B lag;
	void enableLag(){ if(!lag) lag=new LagReplay!B(this,gameState,playback.arrivals); }
	private ObjectState!B hidden; // the state of the replay while another one is shown
	private void showLag(){
		if(!lag||seeking||backwards_&&!paused_) return;
		if(auto seen=lag.seenInsteadOf(gameState.current)){
			hidden=gameState.current;
			gameState.states.history[0].state=seen;
		}
	}
	private void hideLag(){
		if(!hidden) return;
		gameState.states.history[0].state=hidden;
		hidden=null;
	}

	@property int currentFrame(){ return gameState.currentFrame; }
	@property bool paused(){ return paused_; }
	@property bool backwards(){ return backwards_; }
	@property bool seeking(){ return seekTarget!=-1; }
	// the frame that will be shown once seeking is done
	@property int targetFrame(){ return seeking?seekTarget:currentFrame; }
	@property float speed(){ return replaySpeeds[speedIndex]; }
	// (negative: backwards)
	@property float velocity(){ return backwards_?-speed:speed; }
	// changes whenever the frames that are shown are not consecutive (see AudioBackend.setReplay)
	int numJumps=0;

	bool held=false; // (the mouse drags the position)

	void setPaused(bool paused){
		if(paused_==paused) return;
		if(!paused){ // (from the end: starts again)
			if(!backwards_&&targetFrame>=lastFrame) seek(0);
			if(backwards_&&targetFrame<=0) backwards_=false;
		}
		paused_=paused;
	}
	void togglePaused(){ setPaused(!paused_); }
	void play(bool backwards){
		if(backwards_!=backwards){
			backwards_=backwards;
			numJumps++;
		}
		paused_=true;
		setPaused(false);
	}
	void changeSpeed(int steps){ speedIndex=max(0,min(speedIndex+steps,cast(int)replaySpeeds.length-1)); }
	void resetSpeed(){ speedIndex=normalReplaySpeed; }
	void seek(int frame){
		frame=max(0,min(frame,lastFrame));
		if(frame==targetFrame) return;
		hideLag();
		numJumps++;
		seekTarget=frame;
		auto i=keyFrameBefore(frame);
		auto best=i!=-1?keyFrames[i]:null;
		if(useStoredStates)
			foreach(stored;playback.core.data)
				if(stored.frame<=frame&&(!best||best.frame<stored.frame)) best=stored;
		if(best&&(frame<currentFrame||currentFrame<best.frame)) show(best);
		seekStart=currentFrame;
	}
	bool useStoredStates=false; // states in the recording, usually the last one (--quick-continue)
	void seekBy(int frames){ seek(targetFrame+frames); }
	void step(int frames){ // (single frames)
		paused_=true;
		seekBy(frames);
	}

	private double position; // (in frames)
	private MonoTime lastTime;
	private bool running=false;
	private enum maxTimeStep=250.msecs; // (e.g. the window was dragged or the computer was asleep)
	// limits for each rendered frame, so that the program always reacts. If drawing takes longer, the simulation may do so too:
	// otherwise seeking would take far too long with a low frame rate
	private enum minSeekTime=30.msecs, minPrefetchTime=20.msecs, maxTime=150.msecs, playTime=100.msecs;
	private Duration workTime,otherTime; // (the last frame: in update, and the rest)

	// called once for each rendered frame. active: the game menu does not pause the replay
	void update(bool active){
		auto now=MonoTime.currTime;
		auto dt=running?min(now-lastTime,maxTimeStep):Duration.zero;
		otherTime=max(Duration.zero,min(dt-workTime,maxTimeStep));
		scope(exit) workTime=MonoTime.currTime-now;
		hideLag();
		scope(exit) showLag();
		lastTime=now;
		running=active;
		if(!active) return;
		if(seeking){
			while(currentFrame<seekTarget){
				stepForward(true);
				if(MonoTime.currTime-now>min(max(minSeekTime,3*otherTime),maxTime)) return;
			}
			seekTarget=-1;
			position=currentFrame;
			numJumps++;
			return;
		}
		scope(exit) if(!backwards_||paused_) buffer(MonoTime.currTime+(paused_||held?pausedBufferTime:min(max(minBufferTime,otherTime/6),maxBufferTime)));
		if(paused_||held) return;
		auto next=position+velocity*dt.total!"hnsecs"*1e-7*updateFPS;
		if(!backwards_){
			auto target=cast(int)min(next,cast(double)lastFrame);
			while(currentFrame<target){
				stepForward(false);
				if(MonoTime.currTime-now>playTime&&currentFrame<target){ // (too slow: the replay is slower than it should be)
					next=currentFrame;
					break;
				}
			}
			position=next;
			if(currentFrame>=lastFrame){
				position=lastFrame;
				paused_=true;
			}
		}else{
			auto target=cast(int)ceil(max(next,0.0));
			if(target<currentFrame&&!showEarlier(target,now+playTime)){ // (not ready yet, e.g. right after the direction changed)
				position=currentFrame;
				return;
			}
			position=max(next,0.0);
			if(currentFrame<=0) paused_=true;
			else prefetch(MonoTime.currTime+min(max(minPrefetchTime,otherTime),maxTime));
		}
	}

	// ---- simulation ----

	// the state that is simulated at the moment is not the one that is shown (or frames are skipped): its sounds are not played now
	bool silent=false;
	private int steppedFrame; // (that is simulated at the moment)
	private int reportedFrame=0;
	private void stepForward(bool silent){
		this.silent=silent;
		steppedFrame=currentFrame;
		scope(exit) this.silent=false;
		gameState.step();
		if(reportedFrame<currentFrame){
			reportedFrame=currentFrame;
			playback.report(gameState);
		}
		if(lag&&!seeking) lag.reached(gameState.current);
		simulated(gameState.current);
	}
	private void stepState(ObjectState!B state){ // (a copy)
		silent=true;
		steppedFrame=state.frame;
		scope(exit) silent=false;
		auto commands=gameState.commands.data;
		state.update(state.frame<commands.length?commands[state.frame].data:[]);
		simulated(state);
	}
	// for states that are not (or not yet) part of the replay
	private bool noVoices=false;
	void stepCopy(ObjectState!B state,scope Command!B[] commands){
		silent=noVoices=true;
		scope(exit) silent=noVoices=false;
		state.update(commands);
	}
	// makes state a state of the replay that is not after this frame, as close as possible (returns whether there is one)
	bool copyBefore(int frame,ref ObjectState!B state){
		auto i=keyFrameBefore(frame);
		if(state&&state.frame<=frame&&(i==-1||keyFrames[i].frame<=state.frame)) return true;
		if(i==-1) return false;
		if(state) state.copyFrom(keyFrames[i]);
		else state=copyOf(keyFrames[i]);
		return true;
	}
	private void show(ObjectState!B state){
		with(gameState.states){
			committed.copyFrom(state);
			currentFrame=state.frame;
		}
		gameState.current.applyEdgeChanges();
		position=currentFrame;
	}
	// a state of the replay was reached (also by others, see Lobby.loadGame)
	void simulated(ObjectState!B state){ addKeyFrame(state); }

	// copies that are not used at the moment
	private Array!(ObjectState!B) unused;
	ObjectState!B copyOf(ObjectState!B state){
		ObjectState!B copy;
		if(unused.length){
			copy=unused[$-1];
			unused.length=unused.length-1;
		}else copy=new ObjectState!B(state.map,state.sides,state.proximity,state.pathFinder,state.triggers);
		copy.copyFrom(state);
		return copy;
	}

	// ---- key frames ----

	version(WebAssembly) private enum maxCoarse=64;
	else private enum maxCoarse=256;
	private enum fineInterval=32;
	private int coarse=4*fineInterval;
	private int dense=fineInterval; // (key frames every dense frames just before the current frame, for fast backwards play)
	private Array!(ObjectState!B) keyFrames; // (sorted by frame)

	private ptrdiff_t keyFrameBefore(int frame){ // (the last one that is not after this frame, -1: none)
		size_t l=0,r=keyFrames.length;
		while(l<r){
			auto m=l+(r-l)/2;
			if(keyFrames[m].frame<=frame) l=m+1;
			else r=m;
		}
		return cast(ptrdiff_t)l-1;
	}
	private ObjectState!B keyFrameAt(int frame){
		auto i=keyFrameBefore(frame);
		return i!=-1&&keyFrames[i].frame==frame?keyFrames[i]:null;
	}
	private bool keeps(int frame){
		if(frame%coarse==0) return true;
		auto current=currentFrame;
		if(frame<current-2*coarse-fineInterval||frame>current+2*coarse) return false;
		return frame%fineInterval==0||frame<=current+fineInterval&&frame%dense==0;
	}
	private void addKeyFrame(ObjectState!B state){
		auto frame=state.frame;
		if(frame<0||!keeps(frame)) return;
		auto i=keyFrameBefore(frame);
		if(i!=-1&&keyFrames[i].frame==frame) return;
		keyFrames~=copyOf(state);
		foreach_reverse(k;i+1..keyFrames.length-1) swap(keyFrames[k],keyFrames[k+1]);
		for(;;){
			size_t numCoarse=0,j=0;
			foreach(k;0..keyFrames.length){
				if(!keeps(keyFrames[k].frame)){
					unused~=keyFrames[k];
					continue;
				}
				if(keyFrames[k].frame%coarse==0) numCoarse++;
				keyFrames[j++]=keyFrames[k];
			}
			keyFrames.length=j;
			if(numCoarse<=maxCoarse) break;
			coarse*=2;
		}
	}

	// ---- buffering ----

	private ObjectState!B ahead; // simulates the key frames that are missing, from the current frame on and then from the start
	private enum pausedBufferTime=12.msecs, minBufferTime=4.msecs, maxBufferTime=15.msecs; // (for each rendered frame)
	private bool isBuffered(int i){ return !!keyFrameAt(i*coarse); }
	private int firstMissing(int from,int to){ // (-1: none)
		foreach(i;from..to) if(!isBuffered(i)) return i;
		return -1;
	}
	private void buffer(MonoTime deadline){
		while(MonoTime.currTime<deadline){
			auto first=currentFrame/coarse, last=lastFrame/coarse;
			auto i=firstMissing(first+1,last+1);
			if(i==-1) i=firstMissing(0,first+1);
			if(i==-1) return;
			auto frame=i*coarse;
			auto j=keyFrameBefore(frame);
			if(j==-1) return; // (the replay does not start at frame 0)
			if(!ahead) ahead=copyOf(keyFrames[j]);
			else if(ahead.frame<keyFrames[j].frame||frame<=ahead.frame) ahead.copyFrom(keyFrames[j]);
			while(ahead.frame<frame){
				if(MonoTime.currTime>deadline) return;
				stepState(ahead);
			}
			if(!isBuffered(i)) return; // (the interval has changed)
		}
	}
	// the parts of the replay that can be reached quickly (start and end), returns their number
	int bufferedParts(int[2][] parts){
		int numParts=0;
		foreach(i;0..lastFrame/coarse+1){
			if(!isBuffered(i)) continue;
			auto start=i*coarse, end=min(start+coarse,lastFrame);
			if(numParts&&parts[numParts-1][1]==start) parts[numParts-1][1]=end;
			else if(numParts<parts.length) parts[numParts++]=[start,end];
		}
		return numParts;
	}
	// how much of the way to the target of a seek is done
	private int seekStart;
	float seekProgress(){ return seeking&&seekStart<seekTarget?clamp(float(currentFrame-seekStart)/(seekTarget-seekStart),0.0f,1.0f):1.0f; }

	// ---- backwards ----

	// consecutive states from start, they are simulated one after the other
	private static struct Block{
		int start=-1;
		int length=0;
		ObjectState!B[fineInterval] states;
	}
	private Block shown,previous;
	private ObjectState!B scout; // simulates the key frames that are missing

	private enum denseSpeed=4;
	private bool usesKeyFrames(){ return speed>=denseSpeed; }

	private bool showEarlier(int frame,MonoTime deadline){ // returns whether it was possible before the deadline
		if(usesKeyFrames){
			dense=max(cast(int)speed,coarse/64);
			frame-=frame%dense;
			if(!makeKeyFrame(frame,deadline)) return false;
			show(keyFrameAt(frame));
			return true;
		}
		dense=fineInterval;
		auto start=frame-frame%fineInterval;
		if(shown.start!=start){
			if(previous.start==start) swap(shown,previous);
			else shown.start=start, shown.length=0;
		}
		while(shown.length<=frame-start) if(!extend(shown,deadline)) return false;
		show(shown.states[frame-start]);
		return true;
	}
	private bool extend(ref Block block,MonoTime deadline){
		if(MonoTime.currTime>deadline) return false;
		if(!block.length&&!makeKeyFrame(block.start,deadline)) return false;
		auto source=block.length?block.states[block.length-1]:keyFrameAt(block.start);
		if(auto state=block.states[block.length]) state.copyFrom(source);
		else block.states[block.length]=copyOf(source);
		if(block.length) stepState(block.states[block.length]);
		block.length++;
		return true;
	}
	// simulates up to a frame for which there should be a key frame
	private bool makeKeyFrame(int frame,MonoTime deadline){
		if(keyFrameAt(frame)) return true;
		if(!scoutFrom(frame)) return false;
		while(scout.frame<frame){
			if(MonoTime.currTime>deadline) return false;
			stepState(scout);
		}
		if(!keyFrameAt(frame)){ // (in case it is not one of the frames that are kept)
			keyFrames~=copyOf(scout);
			sort!((a,b)=>a.frame<b.frame)(keyFrames.data);
		}
		return true;
	}
	// the scout is at the best frame to reach this frame from
	private bool scoutFrom(int frame){
		auto i=keyFrameBefore(frame);
		if(i==-1) return false;
		auto source=keyFrames[i];
		if(scout&&source.frame<=scout.frame&&scout.frame<=frame) return true;
		if(scout) scout.copyFrom(source);
		else scout=copyOf(source);
		return true;
	}
	// the work for the frames before the current ones, in small parts: it is done when they are needed
	private void prefetch(MonoTime deadline){
		auto current=currentFrame;
		auto block=current-current%fineInterval;
		if(!usesKeyFrames&&block>0){
			auto start=block-fineInterval;
			if(previous.start!=start) previous.start=start, previous.length=0;
			auto needed=min(fineInterval,(block+fineInterval-current)*fineInterval/(fineInterval-4)+1);
			while(previous.length<needed) if(!extend(previous,deadline)) return;
		}
		auto interval=usesKeyFrames?dense:fineInterval;
		auto end=current-current%coarse, start=end-coarse;
		if(start<0) return;
		auto last=end-interval;
		auto needed=start+min(coarse,(end+coarse-current)*coarse/(coarse-fineInterval)+1);
		auto frame=start;
		while(frame<last&&keyFrameAt(frame)&&keyFrameAt(frame+interval)) frame+=interval;
		if(frame>=last&&keyFrameAt(last)) return;
		auto goal=min(needed,last), i=keyFrameBefore(frame);
		if(frame>=goal||i==-1) return;
		if(!scout) scout=copyOf(keyFrames[i]);
		else if(scout.frame<keyFrames[i].frame||frame+interval<scout.frame) scout.copyFrom(keyFrames[i]);
		while(scout.frame<goal){
			if(MonoTime.currTime>deadline) return;
			stepState(scout);
		}
	}

	// ---- voices ----

	// The answers of creatures to commands are not part of the game state (they are queued when a command is applied). They are
	// remembered with the frame, so that they can be heard backwards (see AudioBackend.updateReplayVoice).
	static struct Voice{
		int frame;
		int side;
		char[4] sound;
	}
	private Array!Voice voices_; // (sorted by frame)
	void addVoice(int side,char[4] sound){
		if(noVoices) return;
		auto voice=Voice(steppedFrame,side,sound);
		auto i=voices_.length;
		while(i&&voices_[i-1].frame>voice.frame) i--;
		for(auto j=i;j&&voices_[j-1].frame==voice.frame;j--) if(voices_[j-1]==voice) return;
		voices_~=voice;
		foreach_reverse(k;i..voices_.length-1) swap(voices_[k],voices_[k+1]);
	}
	// (that started in frames from start to end)
	const(Voice)[] voices(int start,int end){
		auto sorted=voices_.data.assumeSorted!((ref a,ref b)=>a.frame<b.frame);
		auto l=sorted.lowerBound(Voice(start)).length, r=voices_.length-sorted.upperBound(Voice(end)).length;
		return voices_.data[l..max(l,r)];
	}
}
