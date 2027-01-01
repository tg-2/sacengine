// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import std.stdio, std.algorithm, std.exception;
import std.datetime.stopwatch, std.conv;
import core.time;
import util: Array;
import state, network, recording_, playerview, replaycontrol, lagreplay;
import maplanguage: SpeechDurations, localizedSpeechDurations;
import bots.shiny: SideType,isBot;
import frameprof;

struct GameTimer{
	Duration offset;
	StopWatch sw;
	void reset(){ offset=Duration.zero; sw.reset(); }
	Duration peek(){ return offset+sw.peek(); }
	bool paused=true;
	void pause(){
		if(paused) return;
		sw.stop();
		paused=true;
	}
	void start(){
		if(!paused) return;
		sw.start();
		paused=false;
	}
	void adjust(Duration dur){ offset+=dur; }
	void set(Duration dur){ offset=dur; sw.reset(); }
	int _frame=0;
	@property int frame(){
		_frame=max(_frame,to!int(peek()*updateFPS/1.dur!"seconds"));
		return _frame;
	}
	void setFrame(int frame){
		set(((frame*10_000_000L+updateFPS-1)/updateFPS).dur!"hnsecs");
		assert(offset*updateFPS/1.dur!"seconds"==frame);
		_frame=frame;
	}
}

// a game that needs more time than this for a frame is aborted (see Controller.tooSlow and SacScene.checkFrameTime)
enum maxFrameTime=2.seconds;

// for loops that simulate until the current frame is reached: the timer goes on meanwhile, so if the steps take longer than the
// time they simulate (e.g. far too many creatures on the map), such a loop never ends
struct CatchUpTimer{
	private MonoTime start,last;
	private Duration longestStep;
	private int numSteps=0;
	static CatchUpTimer opCall(){
		CatchUpTimer r;
		r.start=r.last=MonoTime.currTime;
		return r;
	}
	// call after each step, returns whether to give up: more than maxFrameTime has passed and the simulation is slower than the game.
	// the longest step does not count, it can have other reasons (loading an asset, the computer was asleep)
	bool tooSlow(){
		auto now=MonoTime.currTime;
		longestStep=max(longestStep,now-last);
		last=now;
		numSteps++;
		auto elapsed=now-start-longestStep;
		return elapsed>maxFrameTime&&numSteps-1<elapsed*updateFPS/1.seconds;
	}
}

final class Controller(B){
	GameState!B state;
	Network!B network;
	Recording!B recording, playback;
	int controlledSlot;
	int controlledSide;
	int commandId=0;
	int lastCommandFrame=-1; // the frame whose step applies the last command that was added (used by setSelection)
	int lastCheckSynch=-1;
	GameTimer timer;
	ReplayControl!B replay; // (null: this is not a replay)
	int currentFrame(){ return replay?replay.currentFrame:timer.frame; }
	this(int controlledSlot,GameState!B state,Network!B network,Recording!B recording,Recording!B playback)in{
		assert(controlledSlot==-1||0<=controlledSlot&&controlledSlot<state.slots.length);
	}do{
		this.controlledSlot=controlledSlot;
		this.controlledSide=controlledSlot==-1?-1:state.slots[controlledSlot].controlledSide;
		this.state=state;
		this.network=network;
		this.recording=recording;
		this.playback=playback;
		if(playback&&playback.views) views=playback.views;
		else views=new PlayerViews();
		arrivals=new CommandArrivals();
		if(recording){ // (saved with the recording)
			recording.views=views;
			recording.arrivals=arrivals;
		}
		if(playback&&!network) replay=new ReplayControl!B(state,playback);
	}

	void setControlledSlot(int controlledSlot){
		this.controlledSlot=controlledSlot;
		this.controlledSide=controlledSlot==-1?-1:state.slots[controlledSlot].controlledSide;
	}

	int slotFilter(bool allies,bool enemies,bool observers){
		if(controlledSlot==-1) return -1;
		int slots=observers?-1:0;
		if(allies||enemies) foreach(i,ref slot;state.slots.data){
			int side=slot.controlledSide;
			if(side==-1) continue;
			slots&=~(1<<i);
			final switch(state.current.getStance(controlledSide,side)){
				case Stance.ally:
					if(allies) slots|=1<<i;
					break;
				case Stance.neutral,Stance.enemy:
					if(enemies) slots|=1<<i;
					break;
			}
		}
		assert(controlledSlot!=-1);
		slots|=1<<controlledSlot;
		return slots;
	}


	int chatMessageLowerBound=0;
	bool resetTimerOnUnpause=true; // TODO: this is a hack
	void setFrame(int frame){
		int oldFrame=currentFrame;
		timer.setFrame(frame);
		if(paused) resetTimerOnUnpause=false; // persist frame update even if paused
		if(oldFrame<=frame+updateFPS) chatMessageLowerBound=frame;
	}
	bool paused=false;
	bool waitingOnNetwork=false;
	bool pauseTimerOnPause=true; // TODO: this is a hack
	bool lateJoining=false; // TODO: this is a hack
	void pause(){
		paused=true;
		if(pauseTimerOnPause){
			timer.pause();
			timer.setFrame(timer.frame);
		}else pauseTimerOnPause=true;
	}
	void unpause(){
		paused=false;
		if(waitingOnNetwork||menuPaused) return;
		if(resetTimerOnUnpause){
			timer.setFrame(state.currentFrame);
		}else resetTimerOnUnpause=true;
		timer.start();
	}

	// the game state is paused on purpose (game menu, paused network game or replay), not only waiting for other players
	@property bool gamePaused(){ return menuPaused||network&&network.paused||replay&&(replay.paused||replay.seeking||replay.held); }

	// the game menu pauses games with a single active (state-controlling) player: without a network the timer stops, in a network game
	// the host pauses all players (observers too) at the same frame, as when a player has dropped
	// TODO: pause when the single active player is not the host
	bool menuPaused=false; // (without a network)
	void updateMenuPause(bool requested){
		if(!hasStarted) requested=false;
		if(network){
			if(!network.isHost||network.me==-1) return;
			auto status=network.players[network.me].status;
			if(requested){
				if(status.among(PlayerStatus.playing,PlayerStatus.playingBadSynch)&&network.players[network.me].isControllingState&&network.numActivePlayers==1)
					network.pause(PlayerStatus.paused);
			}else if(status==PlayerStatus.paused) network.unpause();
			return;
		}
		if(menuPaused==requested) return;
		menuPaused=requested;
		if(paused||waitingOnNetwork) return;
		if(requested){
			timer.pause();
			timer.setFrame(timer.frame);
		}else{
			timer.setFrame(state.currentFrame);
			timer.start();
		}
	}

	bool tooSlow=false; // the simulation cannot keep up with the game, which has to be left (see CatchUpTimer)

	bool hasStarted=false;
	void start(){
		hasStarted=true;
		waitingOnNetwork=true;
		B.clearSidechannelMessages(); // TODO: does not work properly yet
	}

	bool isControllingSide(int side){
		if(side!=controlledSide) return false;
		if(network&&!network.players[network.me].isControllingState)
			return false;
		if(state.current.isDefeated(side))
			return false;
		return true;
	}
	// chat messages that are not part of the game state (observer chat, chat while the game is not running, chat in a replay)
	private NetworkState!B localSidechannel;
	NetworkState!B sidechannel(){
		if(network) return network.networkState;
		if(!localSidechannel) localSidechannel=new NetworkState!B();
		return localSidechannel;
	}
	void addSidechannelChatMessage(ChatMessage!B message){
		if(recording&&message.content.type==ChatMessageType.observer)
			recording.addSidechannelChatMessage(message);
		if(auto sidechannel=this.sidechannel){
			sidechannel.chatMessages.addChatMessage(move(message));
			if(replay){ // (sorted by frame, see Renderer.renderChatMessages)
				auto messages=sidechannel.chatMessages.messages.data;
				foreach_reverse(i;1..messages.length){
					if(messages[i-1].startFrame<=messages[i].startFrame) break;
					swap(messages[i-1],messages[i]);
				}
			}
		}
	}
	private void sendSidechannelChatMessage(Command!B command)in{
		assert(command.type==CommandType.chatMessage&&command.id==0);
	}do{
		if(command.side==-1){
			command.chatMessage.slotFilter=-1;
			command.chatMessage.content.type=ChatMessageType.observer;
		}
		if(network) network.addCommand(-1,command); // (the host checks it and forwards it to the other players)
		addSidechannelChatMessage(move(command.chatMessage));
	}
	private bool playbackChatMessagesAdded=false;
	private void addPlaybackChatMessages(){ // (each is shown from its start frame on, see RenderInfo.replay)
		if(playbackChatMessagesAdded) return;
		playbackChatMessagesAdded=true;
		foreach(ref message;playback.sidechannelChatMessages.data) sidechannel.chatMessages.addChatMessage(message);
	}

	// what the players see (see playerview.d): not part of the game state
	PlayerViews views;
	private Array!ViewDelay viewDelays; // (by slot)
	private int nextViewFrame=0;
	private Array!ViewSample unsentViews;
	// whether a sample of the view of this player is due
	bool viewDue(){
		if(controlledSlot==-1||playback||!hasStarted||paused||menuPaused) return false;
		if(network?!network.playing||!network.players[network.me].isControllingState:!recording) return false;
		auto frame=currentFrame;
		return frame>=nextViewFrame||frame<nextViewFrame-viewSampleInterval; // (the game can go back to an earlier frame)
	}
	void addView(ref PlayerView view)in{
		assert(viewDue());
	}do{
		auto frame=currentFrame;
		nextViewFrame=frame+viewSampleInterval;
		auto sample=ViewSample(frame,view);
		if(views.add(controlledSlot,sample)&&network) unsentViews~=sample;
		if(!unsentViews.length||0<=frame-unsentViews[0].frame&&frame-unsentViews[0].frame<viewPacketInterval-viewSampleInterval) return;
		Array!ubyte data;
		data.length=int.sizeof+unsentViews.length*ViewSample.sizeof;
		data.data[0..int.sizeof]=(*cast(ubyte[int.sizeof]*)&controlledSlot)[];
		data.data[int.sizeof..$]=cast(ubyte[])unsentViews.data;
		network.broadcast(Packet.playerView(data.length),data.data);
		unsentViews.length=0;
	}
	// expectedSlot: the slot of the sender (-1: from the host, who has checked it). returns whether the data is valid
	bool receiveViews(scope ubyte[] data,int expectedSlot){
		enum maxSamples=64;
		if(data.length<=int.sizeof||(data.length-int.sizeof)%ViewSample.sizeof) return false;
		int slot=*cast(int*)data.ptr;
		auto samples=cast(ViewSample[])data[int.sizeof..$];
		if(slot<0||slot>=state.slots.length||expectedSlot!=-1&&slot!=expectedSlot||samples.length>maxSamples) return false;
		if(slot==controlledSlot&&network.players[network.me].isControllingState) return true; // (own views)
		auto frame=currentFrame;
		foreach(ref sample;samples){
			if(sample.frame<0||sample.frame>frame+60*updateFPS) return false;
			views.add(slot,sample);
		}
		if(viewDelays.length<=slot) viewDelays.length=slot+1;
		viewDelays[slot].received(frame,samples[$-1].frame);
		return true;
	}
	// when the commands of the others arrived at each player (see lagreplay.d): not part of the game state
	CommandArrivals arrivals;
	bool shareLag=false; // (--share-lag)
	private size_t numSentArrivals=0, numShownArrivals=0;
	private int nextArrivalsFrame=0;
	void setArrivals(CommandArrivals arrivals){ // (the game is continued from a recording)
		this.arrivals=arrivals;
		numSentArrivals=numShownArrivals=arrivals.arrivals(controlledSlot).length;
		if(recording) recording.arrivals=arrivals;
	}
	private bool recordsArrivals(){ return shareLag&&network&&controlledSlot!=-1&&network.players[network.me].isControllingState; }
	private void addArrival(int frame,ref Command!B command){
		if(recordsArrivals) arrivals.add(controlledSlot,CommandArrival(frame,command.side,command.id,currentFrame));
	}
	private enum maxArrivalsInPacket=256;
	private void shareArrivals(){ // (after the current frame was simulated)
		if(!recordsArrivals) return;
		arrivals.shown(controlledSlot,numShownArrivals,state.currentFrame); // (the timer may have reached the next frame since they arrived)
		numShownArrivals=arrivals.arrivals(controlledSlot).length;
		auto frame=currentFrame;
		if(nextArrivalsFrame-arrivalPacketInterval<=frame&&frame<nextArrivalsFrame) return; // (the game can go back to an earlier frame)
		nextArrivalsFrame=frame+arrivalPacketInterval;
		auto unsent=arrivals.arrivals(controlledSlot)[numSentArrivals..numShownArrivals];
		unsent=unsent[0..min(maxArrivalsInPacket,$)];
		if(!unsent.length) return;
		numSentArrivals+=unsent.length;
		Array!ubyte data;
		data.length=int.sizeof+unsent.length*CommandArrival.sizeof;
		data.data[0..int.sizeof]=(*cast(ubyte[int.sizeof]*)&controlledSlot)[];
		data.data[int.sizeof..$]=cast(const(ubyte)[])unsent;
		network.broadcast(Packet.commandArrivals(data.length),data.data);
	}
	// (as receiveViews)
	bool receiveArrivals(scope ubyte[] data,int expectedSlot){
		if(data.length<=int.sizeof||(data.length-int.sizeof)%CommandArrival.sizeof) return false;
		int slot=*cast(int*)data.ptr;
		auto received=cast(CommandArrival[])data[int.sizeof..$];
		if(slot<0||slot>=state.slots.length||expectedSlot!=-1&&slot!=expectedSlot||received.length>maxArrivalsInPacket) return false;
		if(slot==controlledSlot&&network.players[network.me].isControllingState) return true; // (own arrivals)
		foreach(ref arrival;received) arrivals.add(slot,arrival);
		return true;
	}

	// what the player in this slot sees at the moment, for observers. returns whether it is known
	bool getView(int slot,out InterpolatedView view){
		if(playback) return views.get(slot,state.currentFrame,view);
		auto delay=0<=slot&&slot<viewDelays.length?viewDelays[slot].delay:0.0f;
		return views.get(slot,currentFrame-delay,view);
	}

	void addCommand(Command!B command)in{
		assert(command.id==0);
	}do{
		if(playback){ // a replay cannot be changed, chat is only shown locally
			if(command.type==CommandType.chatMessage){
				command.side=-1;
				sendSidechannelChatMessage(move(command));
			}
			return;
		}
		if(command.type==CommandType.chatMessage&&(command.side==-1||network&&!network.playing)){
			// observer chat does not become part of the game state
			sendSidechannelChatMessage(move(command));
			return;
		}
		if(network&&!network.playing) return;
		if(!isControllingSide(command.side)){
			if(network||!command.type.among(CommandType.triggerResponse,CommandType.setSpeechDurations)) return;
		}
		command.id=++commandId;
		auto frame=max(state.committedFrame,currentFrame); // TODO: why max needed?
		if(network) frame=max(frame,network.players[network.me].committedFrame);
		lastCommandFrame=frame;
		state.addCommand(frame,command);
		if(network) network.addCommand(frame,command);
		if(recording) recording.addCommand(frame,command);
		if(network && command.type==CommandType.surrender)
			updateNetworkOnSurrender(command.side);
	}
	// Games without a network: speeches take as long as in the language that is shown and heard. The language was changed (or the
	// game is continued in another one than before): the new durations are part of the game, so they are set by a command, which is
	// also in recordings (see trig_state.setSpeechDurations).
	private bool speechDurationsRequested=false;
	private SpeechDurations requestedSpeechDurations; // (the last ones, the command may not have been applied yet)
	void updateSpeechDurations(){
		if(network||playback||!hasStarted) return; // (network games and replays: the durations of the game, whatever the language is)
		auto durations=localizedSpeechDurations(state.current.map.mapFolder);
		if(durations==(speechDurationsRequested?requestedSpeechDurations:state.current.trig.speechDurations)) return;
		speechDurationsRequested=true;
		requestedSpeechDurations=durations;
		addCommand(Command!B(controlledSide,durations));
	}
	void addCommand(Command!B command,CommandQueueing queueing){
		command.queueing=queueing;
		addCommand(command);
	}
	void addExternalCommand(int frame,Command!B command)in{
		import std.conv: text;
		assert(state.committedFrame<=frame,text(state.committedFrame," ",frame," ",command));
	}do{
		state.addCommand(frame,command);
		addArrival(frame,command);
		if(recording) recording.addExternalCommand(frame,command);
		if(network && command.type==CommandType.surrender)
			updateNetworkOnSurrender(command.side);
	}
	// returns the frame whose step applies the selection, or -1 if there was no command
	int setSelection(int side,int wizard,CreatureGroup selection,TargetLocation loc){
		lastCommandFrame=-1;
		if(!isControllingSide(side)) return -1;
		addCommand(Command!B(CommandType.clearSelection,side,wizard,0,Target.init,float.init));
		foreach_reverse(id;selection.creatureIds){
			if(id==0) continue;
			addCommand(Command!B(CommandType.automaticToggleSelection,side,wizard,id,Target.init,float.init));
		}
		return lastCommandFrame;
	}
	void replaceState(scope ubyte[] serialized)in{
		assert(network&&!network.isHost);
	}do{
		import serialize_;
		if(network.logDesynch_&&!lateJoining) state.committed.serialized(&network.logDesynch);
		// --no-stutter-on-desynch: the game goes on, so the host may not have received the latest commands of this player yet when it
		// sent the state. it will still get them, therefore they are kept here too (commands of others that are missing arrive later)
		bool keepCommands=network.players[network.me].status==PlayerStatus.playingBadSynch;
		Array!(Array!(Command!B)) oldCommands;
		if(keepCommands) swap(oldCommands,state.commands);
		state.replaceState(serialized);
		//writeln("replacing state: ",state.committedFrame," ",state.currentFrame," ",currentFrame);
		//scope(exit) writeln("finished replacing state: ",state.committedFrame," ",state.currentFrame," ",currentFrame);
		//writeln("SLEEPING AFTER STATE REPLACEMENT"); imported!"core.thread".Thread.sleep(10.seconds);
		state.rollback();
		foreach(frame;state.committedFrame..to!int(oldCommands.length)){
			foreach(ref command;oldCommands[frame].data){
				if(command.side!=controlledSide||command.id==0) continue;
				if(frame<state.commands.length&&state.commands[frame].data.canFind!((ref a,ref b)=>a.side==b.side&&a.id==b.id)(command)) continue;
				state.addCommand(frame,command);
			}
		}
		if(recording) recording.replaceState(state.committed,state.commands);
		if(currentFrame<state.committedFrame)
			timer.setFrame(state.committedFrame);
		auto catchUp=CatchUpTimer();
		while(state.currentFrame<currentFrame){
			updateCommitted(0);
			state.step();
			B.processEvents();
			if(catchUp.tooSlow()){
				tooSlow=true;
				return;
			}
		}
		if(lateJoining&&controlledSlot!=-1){
			B.focusCamera(state.slots[controlledSlot].wizard);
			lateJoining=false;
		}
	}
	void logDesynch(int side,scope ubyte[] serialized){
		if(recording) try{ recording.logDesynch(side,serialized,state.current); }catch(Exception e){ stderr.writeln("bad desynch log: ",e.msg); }
	}
	int hostSince=0; // (frame)
	// this player took over from the previous host of a network game: hashes are checked from its committed state on
	void continueSynchAsHost()in{
		assert(network&&network.isHost);
	}do{
		if(!hasStarted) return; // (see Lobby.start)
		hostSince=state.committedFrame;
		network.continueSynchAt(state.committedFrame);
		network.addSynch(state.committedFrame,state.committed.hash);
	}
	void updateCommittedTo(int frame){
		network.tryCommit(currentFrame);
		auto committedFrame=network.committedFrame;
		if(committedFrame<=state.committedFrame) return;
		if(!network.isHost&&(network.desynched||network.lateJoining)) return; // avoid simulating entire game after rejoin
		import std.conv: text;
		//enforce(state.committedFrame<=committedFrame,text(state.committedFrame," ",committedFrame," ",network.players.map!((ref p)=>p.committedFrame)," ",network.activePlayerIds," ",network.players.map!((ref p)=>p.status)));
		if(frame==-1) frame=committedFrame;
		auto target=min(frame,committedFrame);
		if(target<=state.committedFrame) return;
		state.simulateCommittedTo!((){
			if(recording) recording.stepCommitted(state.committed);
			if(network.isHost){
				frameprof.markLogic("commit");
				network.addSynch(state.committedFrame,state.committed.hash);
				frameprof.markLogic("synch");
			}
			network.tryCommit(currentFrame);
			return false;
		})(target);
		enforce(state.committedFrame==target,
		        text(network.activePlayerIds," ",network.players.data.map!((ref p)=>p.committedFrame)," ",
		             committedFrame," ",state.committedFrame));
		if(network.isHost) network.checkPendingSynchs(this); // (hashes of the frames that were just committed)
	}
	void updateCommitted(int limit=-1)in{
		assert(!!network);
	}do{
		auto cheaperCommitted=limit==-1?-1:state.committedFrame+limit;
		updateCommittedTo(cheaperCommitted);
	}
	void updateNetworkGameState()in{
		assert(!!network);
	}do{
		foreach(ref p;network.players.data){
			if(p.slot==-1) continue;
			p.lost|=state.committed.isDefeated(state.slots[p.slot].controlledSide);
			p.won|=state.committed.isVictorious(state.slots[p.slot].controlledSide);
			p.lost|=!state.committed.isValidTarget(state.slots[p.slot].wizard,TargetType.creature);
		}
	}
	void updateNetworkOnSurrender(int side){
		foreach(ref p;network.players.data) if(p.slot!=-1&&state.slots[p.slot].controlledSide==side) p.lost=true;
	}

	RecordedPlayer[] players; // (by slot: who plays, for recordings)
	private int nextPlayersFrame=0;
	private void updatePlayers(){
		auto frame=state.currentFrame;
		if(frame<nextPlayersFrame&&nextPlayersFrame-frame<=updateFPS) return;
		nextPlayersFrame=frame+updateFPS;
		if(players.length<state.slots.length) players.length=state.slots.length;
		if(network) foreach(ref player;network.players.data){
			if(player.slot<0||player.slot>=players.length||!player.wantsToControlState) continue;
			auto recorded=RecordedPlayer(player.settings.name,player.settings.publicKey);
			if(players[player.slot]!=recorded) players[player.slot]=recorded;
		}
		if(recording&&recording.players!=players) recording.players=players.dup;
	}
	// --bot-on-drop: a bot plays for players who have dropped, until they have rejoined and received the state of the game.
	// It is a part of the game state, therefore the host tells everybody with a command in which frame it starts and ends
	private void updateBotsOnDrop()in{
		assert(network&&network.isHost&&network.playing);
	}do{
		auto bot=network.hostSettings.botOnDrop;
		if(!bot.isBot||network.pauseOnDrop) return;
		foreach(ref player;network.players.data){
			if(!player.allowedToControlState||player.slot>=state.slots.length) continue;
			auto side=state.slots[player.slot].controlledSide;
			if(!(0<=side&&side<state.committed.sid.sides.length)) continue;
			bool dropped=!isConnectedStatus(player.status);
			if(!dropped&&!player.status.among(PlayerStatus.playing,PlayerStatus.playingBadSynch)) continue; // (rejoining)
			if(dropped&&player.won) continue;
			auto type=dropped?bot:SideType.human;
			if(nextSideType(side).isBot==type.isBot) continue;
			auto command=Command!B(side,type);
			command.id=int.max; // (after the commands of the player in this frame)
			auto frame=max(state.committedFrame,currentFrame,network.players[network.me].committedFrame);
			state.addCommand(frame,command);
			network.addCommand(frame,command);
			if(recording) recording.addCommand(frame,command);
			if(dropped) network.sidechannelChatMessage(ChatMessageType.network,player.settings.name,"is replaced by a bot until they rejoin.",this);
		}
	}
	// who controls this side once all commands known so far are applied
	private SideType nextSideType(int side){
		auto type=state.committed.sid.sides[side].sideType;
		foreach(frame;state.committedFrame..to!int(state.commands.length))
			foreach(ref command;state.commands[frame].data)
				if(command.type==CommandType.setSideType&&command.side==side) type=command.sideType;
		return type;
	}

	bool updateNetwork(){
		if(network){
			network.update(this);
			if(tooSlow) return true; // (see replaceState)
			if(network.restartPending) return true; // (see Lobby.restart)
			if(network.isHost){ // handle new connections
				network.synchronizeMap(null);
				if(network.hasGameInitData){
					auto hash=network.hostSettings.mapHash;
					foreach(i,ref player;network.players.data){
						if(player.status==PlayerStatus.pendingGameInit && player.settings.mapHash==hash){
							with(network){
								auto message=players[i].allowedToControlState?"has rejoined the game.":"is now observing.";
								sidechannelChatMessage(ChatMessageType.network,players[i].settings.name,message,this);
							}
							network.updateSetting!"pauseOnDrop"(cast(int)i,network.pauseOnDrop);
							network.updateSetting!"botOnDrop"(cast(int)i,network.hostSettings.botOnDrop);
							network.initGame(cast(int)i,network.gameInitData.data);
							network.updateStatus(cast(int)i,PlayerStatus.lateJoining);
						}
					}
				}
			}
			if(network.hostDropped) return true;
			if(network.lateJoining){
				if(!network.paused&&!network.desynched){
					// stutter-free late join
					network.updateStatus(PlayerStatus.pendingLoad);
				}else network.updateStatus(PlayerStatus.desynched);
			}
			if(network.lateJoining||network.players[network.me].status.among(PlayerStatus.pendingLoad,PlayerStatus.waitingOnData)){
				timer.start();
				pauseTimerOnPause=false;
				return true;
			}
			if(network.isHost){
				bool playing=network.playing;
				bool anyoneLateJoining=false;
				foreach(i,ref player;network.players.data){
					void ping(){ network.ping(cast(int)i); }
					if(playing&&player.status==PlayerStatus.readyToStart){
						if(player.ping!=-1.seconds){
							network.updateStatus(cast(int)i,PlayerStatus.loading);
							auto frame=to!int(currentFrame+player.ping/(1.seconds/updateFPS));
							network.setFrame(cast(int)i,frame);
							network.requestStatusUpdate(cast(int)i,PlayerStatus.playing);
						}else ping();
					}
					if(player.status==PlayerStatus.pendingLoad){
						if(player.ping!=-1.seconds){
							anyoneLateJoining=true;
						}else ping();
					}
				}
				if(anyoneLateJoining){
					updateCommittedTo(network.committedFrame);
					with(state){
						import serialize_;
						committed.serialized((scope ubyte[] stateData){
							commands.serialized((scope ubyte[] commandData){
								foreach(i,ref player;network.players.data){
									if(player.status!=PlayerStatus.pendingLoad) continue;
									if(player.ping==-1.seconds) continue;
									auto frame=currentFrame;
									if(playing) frame=to!int(frame+player.ping/(1.seconds/updateFPS));
									network.updateStatus(cast(int)i,PlayerStatus.waitingOnData);
									network.resetCommitted(cast(int)i,frame);
									network.setFrame(cast(int)i,frame);
									//writeln("sending state to late-joining player ",i,": ",state.committedFrame," ",state.currentFrame," ",currentFrame);
									network.sendState(cast(int)i,stateData,commandData,PlayerStatus.playing);
								}
							});
						});
					}
				}
			}
			int rollbackToResynchCommittedFrame(){
				auto newFrame=max(state.committedFrame,network.resynchCommittedFrame);
				if(network.isHost){
					//writeln("resetting committed on rollback: ",newFrame);
					network.resetCommitted(network.me,newFrame);
				}
				if(state.currentFrame!=newFrame){
					state.rollback();
					state.simulateTo(newFrame);
				}
				return newFrame;
			}
			int resetToResynchCommittedFrame(){
				if(network.isHost&&network.resynchCommittedFrame<state.committedFrame){
					stderr.writeln("warning: skipping frames on resynch: ",network.resynchCommittedFrame," to ",state.committedFrame);
					network.resetCommitted(state.committedFrame);
				}
				auto newFrame=network.resynchCommittedFrame;
				if(network.isHost){
					//writeln("resetting committed on reset: ",newFrame);
					network.resetCommitted(network.me,newFrame);
				}
				if(state.committedFrame<=newFrame){
					state.simulateCommittedTo!((){
						if(recording) recording.stepCommitted(state.committed);
						if(network.isHost) network.addSynch(state.committedFrame,state.committed.hash);
						return false;
					})(newFrame);
				}
				if(!network.isHost&&state.committedFrame!=newFrame&&!isDesynchedStatus(network.players[network.me].status)){
					stderr.writeln("warning: rolling back over network: ",newFrame," from ",state.committedFrame);
					network.updateStatus(PlayerStatus.desynched);
				}
				state.rollback();
				//writeln("removing future at frame: ",state.committedFrame," ",state.currentFrame);
				state.removeFuture();
				timer.setFrame(newFrame);
				return newFrame;
			}
			//writeln(network.players.map!((ref p)=>p.status)," ",network.pendingResynch," ",network.resynchCommittedFrame," ",network.players.map!((ref p)=>p.committedFrame)," ",state.committedFrame," ",network.committedFrame);
			network.updateResynching();
			if(network.desynched){
				updateCommitted(0); // TODO: needed?
				if(network.pendingResynch){
					if(network.isHost){
						resetToResynchCommittedFrame();
						network.updateStatus(PlayerStatus.readyToResynch);
					}else if(!isDesynchedStatus(network.players[network.me].status)){
						// attempt resynch without assistance from host
						auto newFrame=resetToResynchCommittedFrame();
						if(state.committedFrame==newFrame){
							//writeln("successfully resynched without host assistance:",state.committedFrame," ",newFrame);
							network.updateStatus(PlayerStatus.stateResynched);
						}else{
							//writeln("need host assistance to resynch: ",state.committedFrame," ",newFrame);
							network.updateStatus(PlayerStatus.readyToResynch);
						}
					}else network.updateStatus(PlayerStatus.readyToResynch);
				}
				if(network.isHost && network.readyToResynch){
					network.acceptingNewConnections=false;
					auto newFrame=state.committedFrame;
					//writeln("SENDING STATE AT FRAME: ",newFrame," ",state.committed.frame," ",network.players.map!((ref p)=>p.committedFrame));
					import std.conv: text;
					enforce(state.currentFrame==newFrame,text(state.currentFrame," ",newFrame));
					network.setFrameAll(newFrame);
					network.resetCommitted(-1,newFrame);
					enforce(state.currentFrame==network.resynchCommittedFrame,text(state.currentFrame," ",network.resynchCommittedFrame," ",network.players.data.map!((ref p)=>p.status),network.players.data.map!((ref p)=>p.committedFrame)));
					import serialize_;
					state.committed.serialized((scope ubyte[] stateData){
						state.commands.serialized((scope ubyte[] commandData){
							static bool filter(int i,Network!B network){
								if(!network.players[i].initialized) return false;
								return network.players[i].status==PlayerStatus.readyToResynch;
							}
							network.sendStateAll!filter(stateData,commandData,PlayerStatus.stateResynched,network);
						});
					});
					network.updateStatus(PlayerStatus.stateResynched);
				}
				if(network.stateResynched && network.players[network.me].status==PlayerStatus.stateResynched){
					//writeln("STATE IS ACTUALLY AT FRAME: ",currentFrame);
					network.tryCommit(state.currentFrame);
					network.updateStatus(PlayerStatus.resynched);
				}
				if(network.isHost && network.resynched){
					enforce(state.currentReady);
					import std.conv: text;
					enforce(state.committed.frame==state.current.frame,text(state.committedFrame," ",state.currentFrame," ",currentFrame));
					if(state.committed.hash!=state.current.hash){
						stderr.writeln("warning: local desynch (",state.committed.hash,"!=",state.current.hash,")");
						state.current.copyFrom(state.committed);
					}
					if(network.readyToLoad())
						network.load();
				}
				return true; // ignore passed time in next frame
			}
			if(network.isHost&&(network.pauseOnDrop||network.pauseOnDropOnce)){
				if(network.anyoneDropped){
					network.pause(PlayerStatus.pausedOnDrop);
					network.acceptingNewConnections=true;
				}else if(network.players[network.me].status==PlayerStatus.pausedOnDrop){
					network.unpause();
					network.pauseOnDropOnce=false;
				}
			}
			if(network.paused){
				updateNetworkGameState();
				if(state.committedFrame>0){
					auto newFrame=rollbackToResynchCommittedFrame();
					timer.setFrame(newFrame);
				}
				return true;
			}
			if(!network.playing){ // start game
				updateNetworkGameState();
				network.updateStatus(PlayerStatus.readyToStart);
				if(network.isHost&&network.readyToStart()){
					network.start(this); // (does not block, measures pings and schedules the start)
				}
				network.updateStart(this);
				return true; // ignore passed time in next frame
			}
			network.acceptingNewConnections=true;
			if(network.isHost){
				updateBotsOnDrop();
				network.checkHandOver();
			}
			updateCommitted(0);
		}else assert(state.committedFrame==state.current.frame);
		return false;
	}

	bool run()in{
		assert(hasStarted);
	}do{
		if(tooSlow) return true;
		bool oldPlayAudio=playAudio;
		//playAudio=state.firstUpdatedFrame<=state.currentFrame;
		playAudio=false;
		scope(exit) playAudio=oldPlayAudio;
		bool waiting=updateNetwork();
		frameprof.markLogic("network");
		if(!waiting) waiting=state.applyCommands!(()=>updateNetwork()); // (resimulates states made outdated by late commands)
		frameprof.markLogic("lateCommands");
		if(waiting){
			if(!waitingOnNetwork){
				pause();
				waitingOnNetwork=true;
			}
			return true;
		}
		if(waitingOnNetwork){
			waitingOnNetwork=false;
			unpause();
		}
		if(!playback) updatePlayers();
		playAudio=oldPlayAudio;
		if(replay){
			addPlaybackChatMessages();
			replay.update(!menuPaused);
			frameprof.markLogic("steps");
			return false;
		}
		int numSteps=0;
		auto fpSw=frameprof.timer();
		auto catchUp=CatchUpTimer();
		while(state.currentFrame<currentFrame){
			state.step();
			if(playback){
				playback.report(state);
			}
			if(recording){
				recording.step();
				if(!network) recording.stepCommitted(state.current);
			}
			numSteps+=1;
			if(catchUp.tooSlow()){
				tooSlow=true;
				return true;
			}
		}
		frameprof.reportCatchUp(state.currentFrame,numSteps,fpSw.peek);
		frameprof.markLogic("steps"); // (in a network game each step also copies the whole state, see StateHistory.stepAt)
		if(network){
			shareArrivals();
			playAudio=false;
			updateCommitted(1+2*numSteps);
			frameprof.markLogic("commit");
			updateNetworkGameState();
			if(!network.isHost&&lastCheckSynch<state.committedFrame){
				network.checkSynch(state.committed.frame,state.committed.hash);
				lastCheckSynch=state.committedFrame;
			}
			frameprof.markLogic("synch");
		}
		return false;
	}
}
