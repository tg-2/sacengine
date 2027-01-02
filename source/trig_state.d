// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// runtime trigger interpreter, ported from Sacrifice.exe
// (trigger system RE notes: TRIGGER::Run 0x7c2c0, RunActions 0x7ada0, SetTimer 0x7d540)
module trig_state;

import std.algorithm, std.range;
import std.stdio, std.conv;
import std.path: buildPath;
import dlib.math, dlib.math.portable;
import util, options: GameMode;
import trig, ntts;
import sacobject, sacspell, stats;
import bots.shiny: SideType, isBot, botSideChanged;
import nttData: texts, samps, sampleExists, tipTags, spels, SpellTag;
import maplanguage: SpeechDurations;
import text_, samp, sset: SoundType;
import state, weather;

// a trigger run is deleted when its active flag is cleared (retail: TRIGGER::Error 0x76320 clears
// run+0x4 bit0, which makes the run get deleted instead of rescheduled)
void runError(ref TriggerRun run,string message){
	stderr.writeln("trigger error (trigger ",run.trigger,", side ",run.side,"): ",message);
	run.flags&=~TriggerRunFlags.active;
}

// retail: SetTimer 0x7d540, wake=globalTick+delta
void setTimer(B)(ref TriggerRun run,ref TriggerState!B triggerState,int numFrames){
	run.wakeTick=triggerState.tick+numFrames;
}

TriggerRun* findTriggerRun(B)(ref TriggerState!B triggerState,int id){
	foreach(ref run;triggerState.runs) if(run.id==id) return &run;
	return null;
}

void releaseTriggerRunWait(B)(ref TriggerRun run,ref TriggerState!B triggerState){
	run.flags&=~TriggerRunFlags.frozen;
	run.waitKind=TriggerRunWait.none;
	run.waitId=0;
	run.wakeTick=triggerState.tick;
}

void releaseTriggerSpeechRun(B)(ref TriggerState!B triggerState,ref TriggerSpeech speech){
	if(speech.runId==0) return;
	auto run=findTriggerRun(triggerState,speech.runId);
	if(run!is null&&run.waitId==speech.id) releaseTriggerRunWait(*run,triggerState);
}

void eraseTriggerSpeech(B)(ref TriggerState!B triggerState,size_t index){
	releaseTriggerSpeechRun(triggerState,triggerState.speeches[index]);
	removeTriggerSpeech(triggerState,index);
}

// "Continue" was clicked: the picture of a god still disappears slowly (original: 0x4746e1; skipping removes it at once, 0x473320)
void answerTriggerSpeech(B)(ref TriggerState!B triggerState,size_t index){
	auto speech=&triggerState.speeches[index];
	if(speech.kind!=TriggerSpeechKind.god) return eraseTriggerSpeech(triggerState,index);
	releaseTriggerSpeechRun(triggerState,*speech);
	speech.runId=0;
	speech.closeTick=triggerState.tick;
}

void removeTriggerSpeech(B)(ref TriggerState!B triggerState,size_t index){
	if(triggerState.skipSpeechId==triggerState.speeches[index].id){
		triggerState.skipSpeechId=0;
		triggerState.skipSpeechVotes=0;
	}
	foreach(i;index+1..triggerState.speeches.length)
		triggerState.speeches[i-1]=triggerState.speeches[i];
	triggerState.speeches.length=triggerState.speeches.length-1;
}

void clearTriggerSpeeches(B)(ref TriggerState!B triggerState){
	// Retail clear-text destroys the whole speech list and releases attached runs (0x473340). Samples of creatures are not in this list.
	for(size_t i=0;i<triggerState.speeches.length;){
		if(triggerState.speeches[i].queued) eraseTriggerSpeech(triggerState,i);
		else ++i;
	}
}

void startTriggerSpeech(B)(ref TriggerState!B triggerState,ref TriggerSpeech speech){
	speech.startTick=triggerState.tick;
	if(speech.queued) addTriggerSpeechToHistory(triggerState,speech);
}

void addTriggerSpeechToHistory(B)(ref TriggerState!B triggerState,ref TriggerSpeech speech){
	TriggerHistoryEntry entry;
	entry.side=speech.side;
	entry.text=speech.text;
	entry.sample=speech.sample;
	entry.spoken=true;
	entry.speech=speech;
	entry.tick=triggerState.tick;
	triggerState.speechHistory~=entry;
}

int addTriggerSpeech(B)(ref TriggerRun run,ref TriggerState!B triggerState,TriggerSpeech speech){
	speech.id=++triggerState.nextSpeechId;
	speech.startTick=-1; // queued behind the current retail speech, if any
	if(speech.kind==TriggerSpeechKind.god) speech.intro=godFadeTicks;
	bool startNow=!speech.queued||!triggerState.speeches.any!(other=>other.queued);
	triggerState.speeches~=speech;
	if(speech.runId!=0){
		run.flags|=TriggerRunFlags.frozen;
		run.waitId=speech.id;
		run.wakeTick=int.max;
		if(speech.pauseForInput) run.waitKind=TriggerRunWait.speechInput;
		else if(speech.duration<0) run.waitKind=TriggerRunWait.speechPersistent;
		else run.waitKind=TriggerRunWait.none;
	}
	if(startNow) startTriggerSpeech(triggerState,triggerState.speeches[$-1]);
	return speech.id;
}

int addTriggerAudioEvent(B)(ref TriggerState!B triggerState,int side,char[4] sample,int duration){
	TriggerAudioEvent event;
	event.id=++triggerState.nextAudioEventId;
	event.side=side;
	event.sample=sample;
	event.startTick=triggerState.tick;
	event.duration=max(1,duration);
	triggerState.audioEvents~=event;
	return event.id;
}

void removeTriggerAudioEvent(B)(ref TriggerState!B triggerState,int id){
	foreach(i,ref event;triggerState.audioEvents){
		if(event.id!=id) continue;
		foreach(j;i+1..triggerState.audioEvents.length)
			triggerState.audioEvents[j-1]=triggerState.audioEvents[j];
		triggerState.audioEvents.length=triggerState.audioEvents.length-1;
		return;
	}
}

// How long the film of a speaking god has been playing (it stands still while it appears and disappears), and how long it has been
// visible, in ticks. The next speech of the same god with the same emotion continues the film if it was still visible (original:
// 0x474092, 0x473a20): then it has no intro, and the speeches before it are in the history.
void godPictureTicks(B)(ref TriggerSpeech speech,ref TriggerState!B triggerState,out int playing,out int visible){
	visible=triggerState.tick-speech.startTick;
	playing=max(0,(speech.closeTick>=0?speech.closeTick:triggerState.tick)-speech.startTick-speech.intro);
	if(speech.intro) return;
	auto current=&speech;
	bool found=false;
	foreach_reverse(ref entry;triggerState.speechHistory){
		if(!entry.spoken) continue;
		if(!found){
			found=entry.speech.id==speech.id;
			continue;
		}
		if(current.intro||entry.speech.kind!=TriggerSpeechKind.god||entry.speech.actor!=speech.actor||entry.speech.emotion!=speech.emotion) break;
		auto ticks=current.startTick-entry.speech.startTick;
		visible+=ticks;
		ticks=max(0,ticks-entry.speech.intro);
		playing+=entry.speech.duration>=0?min(ticks,entry.speech.duration):ticks;
		current=&entry.speech;
	}
}

void updateTriggerPresentation(B)(ref TriggerState!B triggerState){
	bool canStart=true;
	for(size_t i=0;i<triggerState.speeches.length;){
		auto speech=&triggerState.speeches[i];
		if(speech.startTick<0){
			if(!canStart&&speech.queued){
				++i;
				continue;
			}
			startTriggerSpeech(triggerState,*speech);
		}
		if(speech.closeTick>=0){
			// retail: the picture of a god fades out, unless the next speech is also one of a god (0x4741ed)
			bool chained=false;
			foreach(ref next;triggerState.speeches[i+1..$]){
				if(!next.queued) continue;
				chained=next.kind==TriggerSpeechKind.god;
				if(chained) next.intro=0;
				break;
			}
			if(chained||triggerState.tick-speech.closeTick>=godFadeTicks){
				removeTriggerSpeech(triggerState,i);
				continue;
			}
			canStart=false;
			++i;
			continue;
		}
		if(speech.duration>=0&&triggerState.tick-speech.startTick>=speech.intro+speech.duration){
			if(speech.kind==TriggerSpeechKind.god){
				releaseTriggerSpeechRun(triggerState,*speech);
				speech.runId=0;
				speech.closeTick=triggerState.tick;
				continue;
			}
			if(speech.tail>0&&speech.runId!=0){
				auto run=findTriggerRun(triggerState,speech.runId);
				if(run!is null&&run.waitId==speech.id) setTimer(*run,triggerState,speech.tail);
				removeTriggerSpeech(triggerState,i);
				continue;
			}
			eraseTriggerSpeech(triggerState,i);
			continue;
		}
		if(speech.queued) canStart=false;
		++i;
	}
	for(size_t i=0;i<triggerState.audioEvents.length;){
		if(triggerState.tick-triggerState.audioEvents[i].startTick>=triggerState.audioEvents[i].duration){
			foreach(j;i+1..triggerState.audioEvents.length)
				triggerState.audioEvents[j-1]=triggerState.audioEvents[j];
			triggerState.audioEvents.length=triggerState.audioEvents.length-1;
			continue;
		}
		++i;
	}
	for(size_t i=0;i<triggerState.shakes.length;){
		if(triggerState.tick-triggerState.shakes[i].startTick>=2*updateFPS){
			foreach(j;i+1..triggerState.shakes.length)
				triggerState.shakes[j-1]=triggerState.shakes[j];
			triggerState.shakes.length=triggerState.shakes.length-1;
			continue;
		}
		++i;
	}
	if(triggerState.fade.step>0.0f){
		auto target=triggerState.fade.color==TrigColor.clear?0.0f:1.0f;
		if(triggerState.fade.amount<target)
			triggerState.fade.amount=min(target,triggerState.fade.amount+triggerState.fade.step);
		else if(triggerState.fade.amount>target)
			triggerState.fade.amount=max(target,triggerState.fade.amount-triggerState.fade.step);
		if(triggerState.fade.amount==target) triggerState.fade.step=0.0f;
	}
}

// whether the player of side may answer a speech or question of ownerSide: its own, or one of a side that no human plays
// (e.g. the side of a tutorial's triggers); humanSides: bit mask of the sides of human players that are not defeated
bool mayAnswerFor(int side,int ownerSide,uint humanSides){
	if(side==ownerSide) return true;
	if(!(0<=side&&side<32&&humanSides&(1u<<side))) return false;
	return !(0<=ownerSide&&ownerSide<32&&humanSides&(1u<<ownerSide));
}

// Campaign: the triggers of a mission are made for one player. If other players have the other wizards of the map (see campaign.d,
// campaignSlots), only the player of the campaign answers questions and skips speeches, and for the triggers the sides of the others
// are still sides of the computer.
uint campaignPlayerMask(B)(ObjectState!B state){ // (0: defeated)
	auto side=state.sides.scenarioSide(0);
	return 0<=side&&side<32&&!state.isDefeated(side)?1u<<side:0;
}
// Scenarios with a lobby are similar (see campaign.scenarioSlots), but there can be more players with own wizards: they also answer and
// skip, those who have a wizard of the map only do if there is nobody else (e.g. a computer player plays the scenario).
uint missionPlayerMask(B)(ObjectState!B state){ // (who may answer and skip)
	if(state.trig.campaign) return campaignPlayerMask(state);
	uint players=0, others=0;
	foreach(side;0..to!int(min(32,state.sid.sides.length))){
		if(state.sid.sides[side].sideType!=SideType.human||state.isDefeated(side)) continue;
		if(playsMapWizard(side,state)) others|=1u<<side;
		else players|=1u<<side;
	}
	return players?players:others;
}
bool playsMapWizard(B)(int side,ObjectState!B state){ // campaign or scenario: side of a human player whose wizard was placed by the map
	if(state.settings.gameMode!=GameMode.scenario||!(0<=side&&side<32)||state.sideType(side)!=SideType.human) return false;
	return side!=state.sides.scenarioSide(0)&&!(state.sid.altarSides&1u<<side); // (altarSides: own wizards, see initGame)
}
// the mission is over for its player: so it is for the others. For those who play a wizard of the map, allies share the result and for
// the others it is the opposite, more players of a scenario share it unless they are enemies
void endMissionForOthers(B)(bool won,ObjectState!B state){
	auto player=state.sides.scenarioSide(0);
	foreach(side;0..to!int(min(32,state.sid.sides.length))){
		if(side==player||state.sid.sides[side].sideType!=SideType.human||state.isDefeated(side)||state.isVictorious(side)) continue;
		auto stance=state.getStance(side,player);
		bool sameResult=playsMapWizard(side,state)?stance==Stance.ally:stance!=Stance.enemy;
		if(sameResult==won) state.victory(side);
		else state.defeat(side);
	}
}
// scenario: all its players were defeated, maybe no trigger ends it
bool missionPlayersDefeated(B)(ObjectState!B state){
	auto player=state.sides.scenarioSide(0);
	if(!state.isFullyDefeated(player)) return false;
	foreach(side;0..to!int(min(32,state.sid.sides.length)))
		if(state.sid.sides[side].sideType==SideType.human&&!playsMapWizard(side,state)&&!state.isFullyDefeated(side)) return false;
	return true;
}

// Trigger responses use the ordinary command/recording/network path. Ids identify the exact wait;
// stale, duplicated, misdirected, and otherwise invalid responses have no effect.
bool applyTriggerResponseImpl(B)(int side,int triggerId,int triggerChoice,ref TriggerState!B triggerState,Triggers!B triggers,uint humanSides=0){
	if(triggerId<0){
		if(triggerChoice!=0||triggerId==int.min) return false;
		auto speechId=-triggerId;
		foreach(i,ref speech;triggerState.speeches){
			if(speech.id!=speechId||speech.startTick<0||speech.closeTick>=0||speech.runId!=0||!speech.pauseForInput||!mayAnswerFor(side,speech.side,humanSides)) continue;
			answerTriggerSpeech(triggerState,i);
			return true;
		}
		return false;
	}
	auto run=findTriggerRun(triggerState,triggerId);
	if(run is null||!mayAnswerFor(side,run.side,humanSides)||!(run.flags&TriggerRunFlags.active)) return false;
	if(run.waitKind==TriggerRunWait.speechInput){
		if(triggerChoice!=0) return false;
		foreach(i,ref speech;triggerState.speeches){
			if(speech.id!=run.waitId||speech.startTick<0||speech.runId!=run.id||!speech.pauseForInput) continue;
			answerTriggerSpeech(triggerState,i);
			return true;
		}
		return false;
	}
	if(run.waitKind!=TriggerRunWait.ask||run.waitId!=run.id||!triggerChoice.among(1,2)) return false;
	foreach(i,ref ask;triggerState.asks){
		if(ask.runId!=run.id||!mayAnswerFor(side,ask.side,humanSides)) continue;
		setVariable(ask.variable,triggerChoice,*run,triggerState,triggers);
		if(ask.audioEventId) removeTriggerAudioEvent(triggerState,ask.audioEventId); // (retail: the answer stops the sample)
		foreach(j;i+1..triggerState.asks.length)
			triggerState.asks[j-1]=triggerState.asks[j];
		triggerState.asks.length=triggerState.asks.length-1;
		releaseTriggerRunWait(*run,triggerState);
		return true;
	}
	return false;
}

bool applyTriggerSkip(B)(int side,int triggerChoice,ObjectState!B state){
	if(triggerChoice!=0||!(0<=side&&side<32)) return false;
	auto requiredVotes=missionPlayerMask(state);
	if(!(requiredVotes&(1u<<side))) return false; // AI sides and observers cannot vote.
	foreach(i,ref speech;state.trig.speeches){
		if(speech.startTick<0||!speech.queued) continue;
		if(state.trig.skipSpeechId!=speech.id){
			state.trig.skipSpeechId=speech.id;
			state.trig.skipSpeechVotes=0;
		}
		state.trig.skipSpeechVotes|=1u<<side;
		if((state.trig.skipSpeechVotes&requiredVotes)==requiredVotes)
			eraseTriggerSpeech(state.trig,i);
		return true;
	}
	state.trig.skipSpeechId=0;
	state.trig.skipSpeechVotes=0;
	return false;
}

bool applyTriggerResponse(B)(Command!B command,ObjectState!B state){
	// int.min is reserved for collective speech-skip attempts, not an ordinary response ID.
	if(command.triggerId==int.min) return applyTriggerSkip(command.side,command.triggerChoice,state);
	auto humanSides=missionPlayerMask(state); // (as for skipping)
	if((state.trig.campaign||playsMapWizard(command.side,state))&&!(0<=command.side&&command.side<32&&humanSides&(1u<<command.side))) return false;
	return applyTriggerResponseImpl(command.side,command.triggerId,command.triggerChoice,state.trig,state.triggers,humanSides);
}

void initializeTriggers(B)(ref TriggerState!B triggerState,ObjectState!B state){
	triggerState.initialized=true;
	auto triggers=state.triggers;
	foreach(i,perSide;triggers.variablePerSide)
		triggerState.variableValues.length+=perSide?32:1;
	triggerState.variableValues[]=0;
	triggerState.objectiveFlags.length=triggers.objectives.length;
	foreach(i,objective;triggers.objectives)
		triggerState.objectiveFlags[i]=objective.flags;
	triggerState.displayedValues.length=0;
	foreach(ti,ref trigger;triggers.trig.triggers){
		foreach(side;0..32){
			if(!(trigger.sides&(1u<<side))) continue;
			TriggerRun run;
			run.id=++triggerState.nextRunId;
			run.trigger=cast(int)ti;
			run.side=side;
			run.flags=TriggerRunFlags.active;
			if(trigger.flags&TriggerFlags.runOnce) run.flags|=TriggerRunFlags.runOnce;
			run.wakeTick=0;
			triggerState.runs~=run;
		}
	}
}

// retail: TRIGGER::Run 0x7c2c0
void processRun(B)(ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	if(!(run.flags&TriggerRunFlags.active)) return;
	if(!(0<=run.trigger&&run.trigger<state.triggers.trig.triggers.length)){
		run.flags&=~TriggerRunFlags.active;
		return;
	}
	auto trigger=&state.triggers.trig.triggers[run.trigger];
	if(run.flags&TriggerRunFlags.frozen){
		// External waits are released only by their owning speech or ask response.
		if(run.waitKind!=TriggerRunWait.none) return;
		if(run.wakeTick>triggerState.tick) return;
		run.flags&=~TriggerRunFlags.frozen;
		run.waitId=0;
	}
	if(run.wakeTick>triggerState.tick) return;
	if(!(run.flags&TriggerRunFlags.actionsPhase)){
		// condition phase (original: 0x47cc50, stops at the first condition that fails or reports an error)
		bool passed=!!(run.flags&TriggerRunFlags.active);
		foreach(condition;trigger.conditions){
			if(!passed) break;
			passed=checkCondition(condition,run,triggerState,state)&&run.flags&TriggerRunFlags.active;
			// original: "or" (0x47c369) returns after a true first operand without reading the second one, which is then
			// checked as the next condition, so both have to be true
			if(auto orCondition=cast(TrigOrCondition)condition)
				passed=passed&&checkCondition(orCondition.condition2,run,triggerState,state)&&run.flags&TriggerRunFlags.active;
		}
		if(!passed){
			// retail: failed conditions rechecked after 30 ticks; runs with cleared active flag are deleted
			if(run.flags&TriggerRunFlags.active) setTimer(run,triggerState,updateFPS/2);
			return;
		}
		run.flags|=TriggerRunFlags.actionsPhase;
		run.actionIndex=0;
		run.locals[]=0;
		// retail: RunActions is entered on the same tick the conditions pass
		runActions(run,trigger,triggerState,state);
	}else runActions(run,trigger,triggerState,state);
}

// retail: RunActions 0x7ada0
// the action index is advanced before the action runs; an action returning false means
// "continue with the next action on the next tick", not "retry this action"
void runActions(B)(ref TriggerRun run,Trigger* trigger,ref TriggerState!B triggerState,ObjectState!B state){
	while(run.actionIndex<trigger.actions.length&&(run.flags&TriggerRunFlags.active)){
		auto action=trigger.actions[run.actionIndex];
		run.actionIndex+=1;
		if(!runAction(action,run,triggerState,state))
			return;
	}
	if(run.flags&TriggerRunFlags.runOnce||!(run.flags&TriggerRunFlags.active)){
		run.flags&=~TriggerRunFlags.active; // completed runOnce run, or run aborted by an error
	}else if(run.actionIndex>=trigger.actions.length){
		// completed looping run: re-arm conditions for the next tick
		run.flags&=~TriggerRunFlags.actionsPhase;
		setTimer(run,triggerState,0);
	}
}

void deleteInactiveRuns(B)(ref TriggerState!B triggerState){
	// in-place compaction, no allocation
	auto runs=triggerState.runs;
	size_t w=0;
	foreach(r;0..runs.length){
		if(!(runs[r].flags&TriggerRunFlags.active)) continue;
		if(w!=r) runs[w]=runs[r];
		++w;
	}
	triggerState.runs.length=w;
}

void updateTriggers(B)(ref TriggerState!B triggerState,ObjectState!B state){
	if(state.settings.gameMode==GameMode.skirmish) return; // retail: trigger system does not run in skirmish
	if(!triggerState.initialized) initializeTriggers(triggerState,state);
	triggerState.tick+=1;
	updateTriggerPresentation(triggerState);
	// original: 0x4526a5, no triggers once the mission is over (defeated sides are not enough for this, because here they also include
	// those that have lost their altar, whose triggers still have to end the mission)
	auto playerSide=state.sides.scenarioSide(0);
	if(state.isVictorious(playerSide)||0<=playerSide&&playerSide<32&&triggerState.missionLostSides&(1u<<playerSide)){
		// (0x451d10, by the form that is opened; also if the mission did not end by "End mission in victory/defeat". No trigger could
		// end the cinematics or take the answer any more, but the player can go on playing, see SacForm.victory)
		endCinematics(triggerState,state);
		triggerState.asks.length=0;
		if(state.settings.gameMode==GameMode.scenario) endMissionForOthers(state.isVictorious(playerSide),state);
		return;
	}
	if(state.settings.gameMode==GameMode.scenario&&!triggerState.campaign&&missionPlayersDefeated(state)) endMissionForOthers(false,state);
	if(triggerState.gameTimer>0){
		triggerState.gameTimer-=1;
		if(triggerState.gameTimer==0) hideValue(triggerState,TriggerState!B.displayedTimer); // retail: deferred callback hides the timer
	}
	foreach(ref run;triggerState.runs)
		processRun(run,triggerState,state);
	deleteInactiveRuns(triggerState);
	if(triggerState.tick<startFadeTicks) startFade(triggerState);
}

// original (0x452e89): during the first frames of a map the screen is black (whatever the triggers set), then it becomes clear in a second.
// The sounds follow the fade (see AudioBackend.updateDuckGain), so what the triggers set up at the start is neither seen nor heard
enum startFadeTicks=10;
void startFade(B)(ref TriggerState!B triggerState){
	triggerState.fade=TriggerFade(cast(int)TrigColor.clear,1.0f,1.0f/updateFPS);
}

// values on the screen (original: 0x479b8b, 0x479bfb, 0x47a2e0). Variables with one value per side have one entry per side, all are drawn.
void displayValue(B)(ref TriggerState!B triggerState,int value){
	if(!triggerState.displayedValues.canFind(value)) triggerState.displayedValues~=value;
}
void hideValue(B)(ref TriggerState!B triggerState,int value){
	auto i=triggerState.displayedValues.countUntil(value);
	if(i==-1) return;
	foreach(j;i+1..triggerState.displayedValues.length) triggerState.displayedValues[j-1]=triggerState.displayedValues[j];
	triggerState.displayedValues.length=triggerState.displayedValues.length-1;
}

// trigger variables. retail: .TVAR variables, [SIDE] variables hold one value per side.
int getVariable(B)(uint variable,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	auto triggers=state.triggers;
	if(variable>=triggers.variableOffsets.length){
		runError(run,text("invalid variable ",variable));
		return 0;
	}
	return triggerState.variableValues[triggers.variableOffsets[variable]+(triggers.variablePerSide[variable]?run.side:0)];
}

void setVariable(B)(uint variable,int value,ref TriggerRun run,ref TriggerState!B triggerState,Triggers!B triggers){
	if(variable>=triggers.variableOffsets.length){
		runError(run,text("invalid variable ",variable));
		return;
	}
	triggerState.variableValues[triggers.variableOffsets[variable]+(triggers.variablePerSide[variable]?run.side:0)]=value;
}

void setVariable(B)(uint variable,int value,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	setVariable(variable,value,run,triggerState,state.triggers);
}

// retail: quantity evaluation is integer arithmetic, division truncates
int evalQuantity(B)(TrigQuantity quantity,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	if(cast(TrigQuantityTrue)quantity) return 1;
	if(cast(TrigQuantityFalse)quantity) return 0;
	if(auto integer=cast(TrigQuantityInteger)quantity) return integer.value;
	if(auto variable=cast(TrigQuantityVariable)quantity) return getVariable(variable.variable,run,triggerState,state);
	if(auto add=cast(TrigQuantityAdd)quantity)
		return evalQuantity(add.a,run,triggerState,state)+evalQuantity(add.b,run,triggerState,state);
	if(auto sub=cast(TrigQuantitySub)quantity)
		return evalQuantity(sub.a,run,triggerState,state)-evalQuantity(sub.b,run,triggerState,state);
	if(auto mul=cast(TrigQuantityMul)quantity)
		return evalQuantity(mul.a,run,triggerState,state)*evalQuantity(mul.b,run,triggerState,state);
	if(auto div=cast(TrigQuantityDiv)quantity){
		auto b=evalQuantity(div.b,run,triggerState,state);
		if(b==0) return 0;
		return evalQuantity(div.a,run,triggerState,state)/b;
	}
	if(auto stat=cast(TrigQuantityCreatureStat)quantity){
		auto id=resolveNtt(stat.creature,run.side,state,NttKind.movable);
		if(id==0) return 0; // (no error, 0x4775c8)
		return state.movingObjectById!((ref obj,stat,state)=>creatureStat(obj,stat,state),()=>0)(id,stat.stat,state);
	}
	runError(run,text("unsupported quantity ",typeid(quantity)));
	return 0;
}

// maxOr0 is the maximum possible value where applicable (0 otherwise), used by TrigAll
bool checkConstraint(B)(TrigConstraint constraint,int current,int maxOr0,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	if(auto atLeast=cast(TrigAtLeast)constraint)
		return current>=evalQuantity(atLeast.quantity,run,triggerState,state);
	if(auto atMost=cast(TrigAtMost)constraint)
		return current<=evalQuantity(atMost.quantity,run,triggerState,state);
	if(auto exactly=cast(TrigExactly)constraint)
		return current==evalQuantity(exactly.quantity,run,triggerState,state);
	if(cast(TrigAll)constraint) return current==maxOr0;
	if(cast(TrigNone)constraint) return current==0;
	if(cast(TrigTrue)constraint) return current!=0;
	if(cast(TrigFalse)constraint) return current==0;
	runError(run,text("unsupported constraint ",typeid(constraint)));
	return false;
}

// creature stats accessible to triggers (retail: stat codes 219-232)
// retail stores and transfers these stats as integers in raw data units (int16 for codes
// 219-229, int32 for 230-232, see the stat reader at 0x476f70 and setter at 0x4770a0), so
// convert between runtime units and raw units at this boundary; rounding recovers the raw
// integer from the scaled runtime float
int statToRetailUnits(float value,float factor){
	auto scaled=value*factor;
	return cast(int)(scaled+(scaled>=0.0f?0.5f:-0.5f));
}
int creatureStat(B)(ref MovingObject!B obj,TrigCreatureStat stat){
	with(TrigCreatureStat) final switch(stat){
		case speed: return statToRetailUnits(obj.creatureStats.runningSpeed,1e2f);
		case flyingSpeed: return statToRetailUnits(obj.creatureStats.flyingSpeed,1e2f);
		case maxHealth: return statToRetailUnits(obj.creatureStats.maxHealth,1.0f);
		case regeneration: return statToRetailUnits(obj.creatureStats.regeneration,60.0f);
		case drain: return statToRetailUnits(obj.creatureStats.drain,1e3f);
		case rangedAccuracy: return statToRetailUnits(obj.creatureStats.rangedAccuracy,1.0f);
		case resistanceToMelee: return statToRetailUnits(obj.creatureStats.meleeResistance,1e3f);
		case resistanceToDirectSpell: return statToRetailUnits(obj.creatureStats.directSpellResistance,1e3f);
		case resistanceToSplashSpell: return statToRetailUnits(obj.creatureStats.splashSpellResistance,1e3f);
		case resistanceToDirectRanged: return statToRetailUnits(obj.creatureStats.directRangedResistance,1e3f);
		case resistanceToSplashRanged: return statToRetailUnits(obj.creatureStats.splashRangedResistance,1e3f);
		case maxMana: return statToRetailUnits(obj.creatureStats.maxMana,1.0f);
		case kills: return obj.creatureStatistics.foesKilled;
		case gibs: return obj.creatureStatistics.foesGibbed;
	}
}
int creatureStat(B)(ref MovingObject!B obj,TrigCreatureStat stat,ObjectState!B state){
	if(obj.isWizard) if(auto wizard=state.getWizard(obj.id)){ // original: the kills of its creatures also count for a wizard (0x4830b0)
		if(stat==TrigCreatureStat.kills) return wizard.wizardStatistics.foesKilled;
		if(stat==TrigCreatureStat.gibs) return wizard.wizardStatistics.foesGibbed;
	}
	return creatureStat(obj,stat);
}

void setCreatureStat(B)(ref MovingObject!B obj,TrigCreatureStat stat,int value,ObjectState!B state){
	// retail: codes 219-229 store into int16 fields, codes 230-232 into int32 fields
	with(TrigCreatureStat) final switch(stat){
		case speed: obj.creatureStats.runningSpeed=cast(short)value*1e-2f; break;
		case flyingSpeed: obj.creatureStats.flyingSpeed=cast(short)value*1e-2f; break;
		case maxHealth: // (the health keeps its fraction of the maximum health, 0x4771b5)
			auto oldMaxHealth=obj.creatureStats.maxHealth;
			obj.creatureStats.maxHealth=cast(short)value;
			if(oldMaxHealth!=0.0f) obj.creatureStats.health=cast(float)cast(int)(obj.creatureStats.health/oldMaxHealth*cast(short)value);
			break;
		case regeneration: obj.creatureStats.regeneration=cast(short)value/60.0f; break;
		case drain: obj.creatureStats.drain=cast(short)value*1e-3f; break;
		case rangedAccuracy: obj.creatureStats.rangedAccuracy=cast(short)value; break;
		case resistanceToMelee: obj.creatureStats.meleeResistance=cast(short)value*1e-3f; break;
		case resistanceToDirectSpell: obj.creatureStats.directSpellResistance=cast(short)value*1e-3f; break;
		case resistanceToSplashSpell: obj.creatureStats.splashSpellResistance=cast(short)value*1e-3f; break;
		case resistanceToDirectRanged: obj.creatureStats.directRangedResistance=cast(short)value*1e-3f; break;
		case resistanceToSplashRanged: obj.creatureStats.splashRangedResistance=cast(short)value*1e-3f; break;
		case maxMana: obj.creatureStats.maxMana=value; break;
		case kills:
			if(obj.isWizard) if(auto wizard=state.getWizard(obj.id)) wizard.wizardStatistics.foesKilled=value;
			obj.creatureStatistics.foesKilled=value;
			break;
		case gibs:
			if(obj.isWizard) if(auto wizard=state.getWizard(obj.id)) wizard.wizardStatistics.foesGibbed=value;
			obj.creatureStatistics.foesGibbed=value;
			break;
	}
}

// kinds of objects (original: object +4). a mask of them says what a condition or an action looks for
enum NttKind{
	none=0,
	wizard=1,
	creature=4,
	corpse=8,
	structure=16,
	movable=wizard|creature,
	any=wizard|creature|corpse|structure,
}
// original: a creature is a corpse once its death animation has ended (0x45a720) until a sac doctor revives it (0x4498d0),
// a wizard stays a wizard as a spirit
NttKind nttKind(B)(ref MovingObject!B obj){
	if(obj.isWizard) return NttKind.wizard;
	switch(obj.creatureState.mode){
		case CreatureMode.preSpawning: return NttKind.none; // original: created when the spell is released
		case CreatureMode.dead,CreatureMode.dissolving: return NttKind.corpse;
		default: return NttKind.creature;
	}
}
NttKind nttKind(B)(int id,ObjectState!B state){
	if(state.isValidBuilding(id)) return NttKind.structure;
	if(!state.isValidTarget(id,TargetType.creature)) return NttKind.none;
	return state.movingObjectById!((ref obj)=>obj.nttKind,()=>NttKind.none)(id);
}

// resolves a trigger ntt reference to a runtime object id (0: there is no such object of the given kinds)
// creature/wizard/structure ids are map-file ids, translated via the association table
// original: 0x478010. the type of the reference does not say what the object is, maps also name buildings with "creature"
int resolveNttId(B)(uint id,int side,int kinds,ObjectState!B state){
	auto cwct=*cast(uint*)"cwct".ptr; // current side's wizard (tag as little-endian dword)
	auto swct=*cast(uint*)"swct".ptr; // local (singleplayer) side's wizard
	if(id==cwct){
		// retail: wizard of the side this trigger run belongs to
		if(0<=side&&side<state.sid.sides.length)
			if(auto wiz=state.getWizardForSide(side)) return wiz.id;
		return 0;
	}
	if(id==swct){
		// retail: wizard of the local player's side (the singleplayer side in scenario maps)
		auto localSide=state.sides.scenarioSide(0);
		if(0<=localSide&&localSide<state.sid.sides.length)
			if(auto wiz=state.getWizardForSide(localSide)) return wiz.id;
		return 0;
	}
	auto objectId=state.triggers.associatedId(cast(int)id);
	return objectId!=0&&nttKind(objectId,state)&kinds?objectId:0;
}

int resolveNtt(B)(TrigNtt ntt,int side,ObjectState!B state,int kinds=NttKind.any){
	int allowed;
	uint id;
	if(auto creature=cast(TrigCreature)ntt){
		id=creature.id;
		allowed=creature.isId2?NttKind.any:NttKind.movable|NttKind.corpse;
	}else if(auto wizard=cast(TrigWizard)ntt){
		id=wizard.id;
		allowed=NttKind.wizard;
	}else if(auto structure=cast(TrigStructure)ntt){
		id=structure.id;
		allowed=NttKind.structure;
	}
	if(!(allowed&kinds)) return 0;
	return resolveNttId(id,side,kinds,state);
}

// original: 0x47b810, the kind of the location says what it can be at
int resolveAtNtt(B)(TrigAtNtt atNtt,int side,ObjectState!B state){
	return resolveNtt(atNtt.ntt,side,state,atNtt.isStructure?NttKind.structure:NttKind.movable|NttKind.corpse);
}

bool objectPosition(B)(int id,out Vector3f position,ObjectState!B state){
	if(state.isValidBuilding(id))
		return state.buildingById!((ref building,pos,state){
			if(!building.componentIds.length) return false;
			*pos=building.position(state);
			return true;
		},()=>false)(id,&position,state);
	return state.movingObjectById!((ref obj,pos){ *pos=obj.position; return true; },()=>false)(id,&position);
}

// World-space condition hitbox (original: +0x254 of the object that has the map id, for buildings this is the base component)
bool objectHitbox(B)(int id,out Vector3f[2] hitbox,ObjectState!B state){
	if(state.isValidBuilding(id)){
		id=buildingTargetId(id,state);
		return id&&state.staticObjectById!((ref component,hitbox){ *hitbox=component.hitbox; return true; },()=>false)(id,&hitbox);
	}
	return state.movingObjectById!((ref obj,hitbox){ *hitbox=obj.hitbox; return true; },()=>false)(id,&hitbox);
}
// orders and spells target the base component of a building, not the building
int buildingTargetId(B)(int id,ObjectState!B state){
	return state.buildingById!((ref building)=>building.componentIds.length?building.componentIds[0]:0,()=>0)(id);
}
OrderTarget nttOrderTarget(B)(int id,Vector3f position,ObjectState!B state){
	if(state.isValidBuilding(id)) return OrderTarget(TargetType.building,buildingTargetId(id,state),position);
	return OrderTarget(TargetType.creature,id,position);
}

// creature type tags (original: 0x477e30, 0x477c40): rctt creature, zwtt wizard, cwtt wizard or creature, lstt controllable
// creature or wizard, lftt creature that can fly, emtt and artt (melee and ranged) are not distinguished from rctt, pctt corpse;
// anything else is an exact creature tag (not of corpses)
bool matchesCreatureType(B)(char[4] ctype,ref MovingObject!B obj){
	auto kind=obj.nttKind;
	switch(ctype){
		case "rctt","emtt","artt": return kind==NttKind.creature;
		case "zwtt": return kind==NttKind.wizard;
		case "cwtt": return !!(kind&NttKind.movable);
		case "lstt": return kind==NttKind.wizard||kind==NttKind.creature&&obj.isTriggerControllable;
		case "lftt": return kind==NttKind.creature&&obj.creatureStats.flyingSpeed>0.0f;
		case "pctt": return kind==NttKind.corpse;
		default: return !!(kind&NttKind.movable)&&obj.sacObject.nttTag==ctype;
	}
}
// original: vtable +0x48 (0x46ad40), behavior flag 0x100, and it is not being revived
bool isTriggerControllable(B)(ref MovingObject!B obj){
	return !(obj.creatureAI.behaviorFlags&0x100)&&!obj.creatureState.mode.among(CreatureMode.reviving,CreatureMode.fastReviving,CreatureMode.convertReviving,CreatureMode.thrashing);
}

// structure type tags: nmtt manalith, fmtt manafount, latt altar; anything else is an exact building tag
// original: a destroyed building has lost the flags of its type (0x4653d8), only its tag is left
bool matchesStructureType(B)(char[4] stype,ref Building!B building){
	switch(stype){
		case "nmtt": return building.isManalith&&!building.isDestroyed&&!(building.flags&AdditionalBuildingFlags.inactive); // (completed manaliths only)
		case "fmtt": return building.isManafount;
		case "latt": return building.isAltar&&!building.isDestroyed;
		default: return building.sacBuilding.tag==stype;
	}
}

// structure tags for the all-of-type actions (creature tags do not match buildings)
bool matchesNttTypeStructure(B)(char[4] nttType,ref Building!B building){
	switch(nttType){
		case "rctt","zwtt","cwtt","lstt","pctt": return false;
		default: return matchesStructureType(nttType,building);
	}
}

// trigger locations. retail: SetupLocation/IsAtLocation (0x7d410 AddLocation, marker kinds 0x04000000/0x08000000)
struct CheckLocation{
	int type=0; // 0: none, 1: at ntt, 2: marker
	int objectId=0;
	float radius=-1.0f;
	const(TriggerMarker)* marker;
}

bool setupLocation(B)(TrigLocation location,int side,out CheckLocation result,ObjectState!B state){
	result=CheckLocation.init;
	if(location is null) return true;
	if(auto atNtt=cast(TrigAtNtt)location){
		auto id=resolveAtNtt(atNtt,side,state);
		if(id==0) return false;
		result.type=1;
		result.objectId=id;
		// retail: 10m radius for creatures, 25m for structures
		result.radius=atNtt.isStructure?25.0f:10.0f;
		return true;
	}
	uint markerId;
	if(auto marker=cast(TrigMarker)location) markerId=marker.id;
	else if(auto markerAtHeight=cast(TrigMarkerAtHeight)location) markerId=markerAtHeight.id; // height does not affect location tests
	else return false;
	auto marker=state.triggers.findMarker(cast(int)markerId);
	if(marker is null) return false;
	result.type=2;
	result.marker=marker;
	return true;
}

bool isAtLocation(B)(int objectId,ref CheckLocation location,ObjectState!B state){
	if(location.type==0) return true;
	if(location.type==1){
		if(location.radius<0.0f) return true;
		Vector3f[2] hitbox,targetHitbox;
		if(!objectHitbox(objectId,hitbox,state)||!objectHitbox(location.objectId,targetHitbox,state)) return false;
		Vector2f[2] hitbox2d=[hitbox[0].xy,hitbox[1].xy];
		Vector2f[2] targetHitbox2d=[targetHitbox[0].xy,targetHitbox[1].xy];
		return boxBoxDistanceSqr(hitbox2d,targetHitbox2d)<location.radius^^2; // retail: 0x4028e0, 2d hitbox distance
	}
	Vector3f position;
	if(!objectPosition(objectId,position,state)) return false;
	auto marker=location.marker;
	if(marker is null) return false;
	if(marker.kind==0x04000000){ // cylinder
		auto delta=position.xy-marker.position.xy;
		return delta.lengthsqr<marker.radius^^2;
	}
	if(marker.kind==0x08000000){ // oriented box
		auto delta=position.xy-marker.position.xy;
		auto angle=-marker.yawDegrees*(pi!float/180.0f);
		auto c=cos(angle),s=sin(angle);
		auto x=c*delta.x-s*delta.y,y=s*delta.x+c*delta.y;
		return abs(x)<=abs(marker.radius)&&abs(y)<=abs(marker.halfLength);
	}
	return false;
}

// position of a location, for teleports, orders and creature creation
bool locationPosition(B)(TrigLocation location,int side,out Vector3f position,ObjectState!B state){
	position=Vector3f(0.0f,0.0f,0.0f);
	if(location is null) return false;
	if(auto atNtt=cast(TrigAtNtt)location){
		auto id=resolveAtNtt(atNtt,side,state);
		if(id==0) return false;
		return objectPosition(id,position,state);
	}
	uint markerId;
	if(auto marker=cast(TrigMarker)location) markerId=marker.id;
	else if(auto markerAtHeight=cast(TrigMarkerAtHeight)location) markerId=markerAtHeight.id;
	else return false;
	auto marker=state.triggers.findMarker(cast(int)markerId);
	if(marker is null) return false;
	position=marker.position;
	return true;
}

// side specs. retail: CheckSideCommandsNtts 0x7b3b0
// enemy: hostile in either direction, excluding self
// friendly: allied in either direction, including self
// neutral: neither hostile nor allied in either direction, excluding self
uint sideSpecSides(B)(TrigSideSpec sideSpec,int side,ObjectState!B state){
	if(cast(TrigCurrentSide)sideSpec) return 0<=side&&side<32?1u<<side:0u;
	if(auto trigSide=cast(TrigSide)sideSpec) return trigSide.side<32?1u<<trigSide.side:0u;
	uint mask=0;
	bool enemy=cast(TrigEnemySides)sideSpec!is null;
	bool friendly=!enemy&&cast(TrigFriendlySides)sideSpec!is null;
	if(!enemy&&!friendly&&!cast(TrigNeutralSides)sideSpec) return 0;
	foreach(other;0..min(cast(int)state.sid.sides.length,32)){
		if(!state.sides.exists(other)) continue; // original: the sides of the map
		if(other==side){
			if(friendly) mask|=1u<<other;
			continue;
		}
		auto isEnemy=state.getStance(side,other)==Stance.enemy||state.getStance(other,side)==Stance.enemy;
		auto isAlly=state.getStance(side,other)==Stance.ally||state.getStance(other,side)==Stance.ally;
		if(enemy&&isEnemy||friendly&&isAlly||!enemy&&!friendly&&!isEnemy&&!isAlly)
			mask|=1u<<other;
	}
	return mask;
}

// per-ntt filters for counting and visibility tests
struct NttFilter{
	int ownerSide=-1; // -1: any side
	CheckLocation location; // type 0: no restriction
	int viewerSide=-1; // -1: no fog-of-war visibility test (retail: sees conditions)
	int viewer=0; // 0: none (original: ntt sees ntts, 0x47cc30)
	Vector3f viewerPosition=Vector3f(0.0f,0.0f,0.0f);
}

// original: 0x44e020, the average of the centers of the collision boxes
bool objectCenter(B)(int id,out Vector3f center,ObjectState!B state){
	if(state.isValidBuilding(id)){
		id=buildingTargetId(id,state);
		return id&&state.staticObjectById!((ref component,center){
			auto sum=Vector3f(0.0f,0.0f,0.0f);
			int num=0;
			foreach(hitbox;component.relativeHitboxes){ sum+=boxCenter(hitbox); num++; }
			*center=component.position;
			if(num) *center+=sum/num;
			return true;
		},()=>false)(id,&center);
	}
	if(!state.isValidTarget(id)) return false;
	center=state.objectReadById!(.center)(id);
	return true;
}

bool setupViewer(B)(ref NttFilter filter,int viewerId,ObjectState!B state){
	filter.viewer=viewerId;
	return objectCenter(viewerId,filter.viewerPosition,state);
}

// original: 0x48ec70, the terrain does not cover the line between the centers of the two objects, at any distance and in any
// direction. creatures that hide (stealth, playing dead) and wizard spirits are not seen
bool isSeenByViewer(B)(int id,const(NttFilter)* filter,ObjectState!B state){
	if(!state.isValidBuilding(id)&&state.movingObjectById!((ref obj)=>obj.isHiddenFromViewer,()=>true)(id)) return false;
	Vector3f position;
	return objectCenter(id,position,state)&&state.terrainLineOfSight(filter.viewerPosition,position);
}
bool isHiddenFromViewer(B)(ref MovingObject!B obj){
	return obj.isHidden||!!obj.creatureState.mode.among(CreatureMode.deadToGhost,CreatureMode.idleGhost,CreatureMode.movingGhost);
}

bool passesFilter(B)(ref MovingObject!B obj,const(NttFilter)* filter,ObjectState!B state){
	if(filter.ownerSide>=0&&obj.side!=filter.ownerSide) return false;
	if(filter.location.type!=0&&!isAtLocation(obj.id,*cast(CheckLocation*)&filter.location,state)) return false;
	if(filter.viewerSide>=0&&!state.isVisibleToSide(filter.viewerSide,obj.id,obj.side)) return false;
	if(filter.viewer&&!isSeenByViewer(obj.id,filter,state)) return false;
	return true;
}
bool passesFilter(B)(ref Building!B building,const(NttFilter)* filter,ObjectState!B state){
	if(filter.ownerSide>=0&&building.side!=filter.ownerSide) return false;
	if(filter.location.type!=0){
		if(!building.componentIds.length) return false;
		if(!isAtLocation(building.id,*cast(CheckLocation*)&filter.location,state)) return false;
	}
	if(filter.viewerSide>=0&&!isBuildingVisibleToSide(filter.viewerSide,building,state)) return false;
	if(filter.viewer&&!isSeenByViewer(building.id,filter,state)) return false;
	return true;
}
bool isBuildingVisibleToSide(B)(int side,ref Building!B building,ObjectState!B state){
	if(side==building.side) return true;
	foreach(id;building.componentIds.data) if(state.isVisibleToSide(side,id,building.side)) return true; // (components are what a side sees)
	return false;
}

// maximum: number of creatures and wizards (original: SIDE +0xb0, 0x472080), whatever the type is
int countCreatureType(B)(char[4] ctype,const(NttFilter)* filter,ObjectState!B state,int* maximum=null){
	int count=0;
	if(maximum) *maximum=0;
	state.obj.eachMoving!((ref obj,ctype,filter,state,count,maximum){
		if(filter.ownerSide>=0&&obj.side!=filter.ownerSide) return;
		if(maximum&&obj.nttKind&NttKind.movable) *maximum+=1;
		if(!matchesCreatureType(ctype,obj)) return;
		if(!passesFilter(obj,filter,state)) return;
		*count+=1;
	})(ctype,filter,state,&count,maximum);
	return count;
}

// maximum: number of buildings (original: SIDE +0xb8)
int countStructureType(B)(char[4] stype,const(NttFilter)* filter,ObjectState!B state,int* maximum=null){
	int count=0;
	if(maximum) *maximum=0;
	state.obj.eachBuilding!((ref building,filter,stype,state,count,maximum){
		if(filter.ownerSide>=0&&building.side!=filter.ownerSide) return;
		if(maximum) *maximum+=1;
		if(!matchesStructureType(stype,building)) return;
		if(!passesFilter(building,filter,state)) return;
		*count+=1;
	})(filter,stype,state,&count,maximum);
	return count;
}

// retail: CheckNtts 0x7b260
// ownerSide<0: any owner. returns false (without error) for unresolvable specific ntts.
bool checkNtts(B)(TrigNtts ntts,int ownerSide,const(NttFilter)* filter,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	if(auto quantity=cast(TrigQuantityCreatureType)ntts){
		int maximum;
		auto count=countCreatureType(quantity.ctype,filter,state,&maximum);
		return checkConstraint(quantity.constraint,count,maximum,run,triggerState,state);
	}
	if(auto quantity=cast(TrigQuantityStructureType)ntts){
		int maximum;
		auto count=countStructureType(quantity.stype,filter,state,&maximum);
		return checkConstraint(quantity.constraint,count,maximum,run,triggerState,state);
	}
	int id;
	if(auto specific=cast(TrigNttsCreature)ntts) id=resolveNtt(specific.creature,run.side,state,NttKind.movable);
	else if(auto specific=cast(TrigNttsStructure)ntts) id=resolveNtt(specific.structure,run.side,state,NttKind.structure);
	if(id==0) return false;
	if(state.isValidBuilding(id))
		return state.buildingById!((ref building,filter,state)=>passesFilter(building,filter,state),()=>false)(id,filter,state);
	return state.movingObjectById!((ref obj,filter,state)=>passesFilter(obj,filter,state),()=>false)(id,filter,state);
}

// retail: 0x47bdd0, multi-side specs are checked per side and aggregated with AND (vacuously true for an empty set of sides),
// doesNotCommand negates the result (0x47c405)
bool checkCommands(B)(TrigSideSpec sideSpec,TrigNtts ntts,CheckLocation* location,bool negate,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	auto mask=sideSpecSides(sideSpec,run.side,state);
	foreach(candidate;0..32){
		if(!(mask&(1u<<candidate))) continue;
		NttFilter filter;
		filter.ownerSide=candidate;
		if(location !is null) filter.location=*location;
		if(!checkNtts(ntts,candidate,&filter,run,triggerState,state)) return negate;
	}
	return !negate;
}

// original: 0x47b810, a location that does not exist (e.g. at a building that was removed when it was destroyed) is an error: the
// run ends, also if the condition is negated
bool setupConditionLocation(B)(TrigLocation location,out CheckLocation result,ref TriggerRun run,ObjectState!B state){
	if(setupLocation(location,run.side,result,state)) return true;
	runError(run,text("condition: cannot resolve the location ",location));
	return false;
}

// retail: order comparison compares command type and target (fcomps for positions)
bool ordersMatch(B)(ref Order order,ref Order trigOrder,ObjectState!B state){
	// Retail uses one command for player guard and trigger guard-at-NTT; sacengine splits them.
	if(order.command!=trigOrder.command&&!(order.command==CommandType.guard&&trigOrder.command==CommandType.retreat)) return false;
	if(order.command==CommandType.castSpell&&order.spellTag!=trigOrder.spellTag) return false;
	if(order.target.type!=trigOrder.target.type) return false;
	if(order.target.type==TargetType.terrain){
		auto delta=order.target.position-trigOrder.target.position;
		return delta.lengthsqr<=1e-4f;
	}
	return order.target.id==trigOrder.target.id;
}

bool creatureHasOrders(B)(int id,TrigOrder trigOrderSpec,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	Order trigOrder;
	if(!convertOrder(trigOrderSpec,run.side,trigOrder,run,triggerState,state)) return false;
	// original: 0x47c8c1, only the current order
	return state.movingObjectById!((ref obj,trigOrder,state)=>ordersMatch(obj.creatureAI.order,*trigOrder,state),()=>false)(id,&trigOrder,state);
}

// retail: CheckConditions dispatches over the condition blob
bool checkCondition(B)(TrigCondition condition,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	if(cast(TrigAlways)condition) return true;
	if(auto orCondition=cast(TrigOrCondition)condition)
		return checkCondition(orCondition.condition1,run,triggerState,state)||checkCondition(orCondition.condition2,run,triggerState,state);
	if(auto andCondition=cast(TrigAndCondition)condition)
		return checkCondition(andCondition.condition1,run,triggerState,state)&&checkCondition(andCondition.condition2,run,triggerState,state);
	if(auto notCondition=cast(TrigNotCondition)condition)
		return !checkCondition(notCondition.condition,run,triggerState,state);
	if(auto commands=cast(TrigIfSideSpecCommandsNttsCondition)condition)
		return checkCommands(commands.sideSpec,commands.ntts,null,false,run,triggerState,state);
	if(auto commands=cast(TrigIfSideSpecCommandsNttsAtLocationCondition)condition){
		CheckLocation location;
		if(!setupConditionLocation(commands.location,location,run,state)) return false;
		return checkCommands(commands.sideSpec,commands.ntts,&location,false,run,triggerState,state);
	}
	if(auto commands=cast(TrigIfSideSpecCommandsNttsWithinMetersOfNttCondition)condition){
		CheckLocation location;
		location.objectId=resolveNtt(commands.ntt,run.side,state);
		if(location.objectId==0){
			runError(run,text("condition: cannot resolve the location ",commands.ntt));
			return false;
		}
		location.type=1;
		location.radius=cast(float)evalQuantity(commands.quantity,run,triggerState,state);
		return checkCommands(commands.sideSpec,commands.ntts,&location,false,run,triggerState,state);
	}
	if(auto commands=cast(TrigIfSideSpecDoesNotCommandNttsCondition)condition)
		return checkCommands(commands.sideSpec,commands.ntts,null,true,run,triggerState,state);
	if(auto commands=cast(TrigIfSideSpecDoesNotCommandNttsAtLocationCondition)condition){
		CheckLocation location;
		if(!setupConditionLocation(commands.location,location,run,state)) return false;
		return checkCommands(commands.sideSpec,commands.ntts,&location,true,run,triggerState,state);
	}
	if(auto elapsed=cast(TrigIfElapsedGameTimeIsFramesCondition)condition)
		return checkConstraint(elapsed.constraint,triggerState.tick,0,run,triggerState,state);
	if(auto gameTimer=cast(TrigIfGameTimerIsFramesCondition)condition)
		return checkConstraint(gameTimer.constraint,triggerState.gameTimer,0,run,triggerState,state);
	if(auto sees=cast(TrigIfSideSpecSeesNttsCondition)condition){
		auto mask=sideSpecSides(sees.sideSpec,run.side,state);
		foreach(candidate;0..32){
			if(!(mask&(1u<<candidate))) continue;
			NttFilter filter;
			filter.viewerSide=candidate;
			if(!checkNtts(sees.ntts,-1,&filter,run,triggerState,state)) return false;
		}
		return true;
	}
	if(auto sees=cast(TrigIfNttSeesNttsCondition)condition){
		auto viewerId=resolveNtt(sees.ntt,run.side,state,NttKind.movable|NttKind.structure);
		if(viewerId==0) return false;
		NttFilter filter;
		if(!setupViewer(filter,viewerId,state)) return false;
		return checkNtts(sees.ntts,-1,&filter,run,triggerState,state);
	}
	if(auto attacked=cast(TrigIfSideSpecIsAttackedBySideCondition)condition){
		if(attacked.sideId>=32) return false;
		if(cast(TrigCurrentSide)attacked.sideSpec||cast(TrigSide)attacked.sideSpec){
			auto mask=sideSpecSides(attacked.sideSpec,run.side,state);
			foreach(candidate;0..32) if(mask&(1u<<candidate)) return !!(triggerState.sideAttackedBySides[candidate]&(1u<<attacked.sideId));
			return false;
		}
		// original: 0x47c22e, for enemy, friendly and neutral sides: whether any of them attacked the current side. it does not read
		// the side after them, which then is an invalid condition and ends the run
		runError(run,"condition: 'attacked by' cannot be used for several sides");
		return false;
	}
	if(auto attacked=cast(TrigIfCreatureIsAttackedBySideSpecCondition)condition){
		auto id=resolveNtt(attacked.creature,run.side,state,NttKind.movable);
		if(id==0) return false;
		auto mask=sideSpecSides(attacked.sideSpec,run.side,state);
		// original: 0x47c564, the creature has to belong to the current side
		return state.movingObjectById!((ref obj,mask,side)=>obj.side==side&&obj.creatureAI.attackedBySides&mask,()=>false)(id,mask,run.side);
	}
	if(auto variable=cast(TrigIfVariableCondition)condition)
		return checkConstraint(variable.constraint,getVariable(variable.variable,run,triggerState,state),0,run,triggerState,state);
	if(auto hasResource=cast(TrigIfNttHasResourceCondition)condition){
		int value,maxValue;
		if(!checkResourceOfNtt(hasResource.resource,hasResource.ntt,value,maxValue,run,state)) return false;
		return checkConstraint(hasResource.constraint,value,maxValue,run,triggerState,state);
	}
	if(auto hasStat=cast(TrigIfCreatureHasStatCondition)condition){
		auto id=resolveNtt(hasStat.creature,run.side,state,NttKind.movable);
		if(id==0) return false;
		auto value=state.movingObjectById!((ref obj,stat,state)=>creatureStat(obj,stat,state),()=>0)(id,hasStat.creatureStat,state);
		return checkConstraint(hasStat.constraint,value,value,run,triggerState,state);
	}
	if(auto selected=cast(TrigIfPlayerHasCreaturesSelectedCondition)condition){
		int playerSide=-1;
		foreach(s;0..cast(int)state.sid.sides.length){
			if(state.sid.sides[s].sideType==SideType.human&&!playsMapWizard(s,state)){ playerSide=s; break; }
		}
		if(playerSide<0) return false;
		foreach(creature;selected.creatures){
			auto id=resolveNtt(creature,run.side,state,NttKind.movable);
			if(id==0) return false;
			if(!state.sid.sides[playerSide].selection.has(id)) return false;
		}
		return true;
	}
	if(auto hasOrders=cast(TrigIfCreatureHasOrdersCondition)condition){
		auto id=resolveNtt(hasOrders.creature,run.side,state,NttKind.movable);
		if(id==0) return false;
		return creatureHasOrders(id,hasOrders.order,run,triggerState,state);
	}
	if(auto activeValue=cast(TrigIfStructureActiveValueCondition)condition){
		auto id=resolveNtt(activeValue.structure,run.side,state,NttKind.structure);
		if(id==0) return false;
		auto value=state.buildingById!((ref building)=>building.activeValue,()=>0)(id);
		return checkConstraint(activeValue.constraint,value,0,run,triggerState,state);
	}
	if(cast(TrigIfCurrentSideIsAnAiSide)condition){
		if(!(0<=run.side&&run.side<state.sid.sides.length)) return false;
		return state.sid.sides[run.side].sideType.isBot||playsMapWizard(run.side,state);
	}
	if(cast(TrigIfCurrentSideIsAPlayerSide)condition){
		if(!(0<=run.side&&run.side<state.sid.sides.length)) return false;
		return state.sid.sides[run.side].sideType==SideType.human&&!playsMapWizard(run.side,state);
	}
	if(auto exists=cast(TrigIfNttExistsCondition)condition)
		return resolveNtt(exists.ntt,run.side,state)!=0;
	if(auto exists=cast(TrigIfNttExistsOnTheCurrentSideCondition)condition){
		auto id=resolveNtt(exists.ntt,run.side,state);
		if(id==0) return false;
		if(state.isValidBuilding(id))
			return state.buildingById!((ref building,side)=>building.side==side,()=>false)(id,run.side);
		return state.movingObjectById!((ref obj,side)=>obj.side==side,()=>false)(id,run.side);
	}
	if(auto alive=cast(TrigIfCreatureIsAliveCondition)condition){
		auto id=resolveNtt(alive.creature,run.side,state,NttKind.movable);
		if(id==0) return false;
		return state.movingObjectById!((ref obj)=>obj.isAlive&&obj.health>0.0f,()=>false)(id);
	}
	runError(run,text("unsupported condition ",typeid(condition)));
	return false;
}

// original: health is an integer, only 0 if the object is dead or destroyed
int healthInRetailUnits(float health){ return health>0.0f?max(1,cast(int)health):0; }

// mana/health/souls of an object (retail: resource codes 130-132)
bool resourceOfNtt(B)(TrigResource resource,TrigNtt ntt,int side,out int value,out int maxValue,ObjectState!B state){
	value=maxValue=0;
	auto id=resolveNtt(ntt,side,state);
	if(id==0) return false;
	if(state.isValidBuilding(id)){
		if(resource!=TrigResource.health) return false;
		return state.buildingById!((ref building,value,maxValue,state){
			*value=healthInRetailUnits(building.health);
			*maxValue=building.maxHealth(state);
			return true;
		},()=>false)(id,&value,&maxValue,state);
	}
	final switch(resource) with(TrigResource){
		case mana:
			return state.movingObjectById!((ref obj,value,maxValue){
				*value=cast(int)obj.creatureStats.mana;
				*maxValue=cast(int)obj.creatureStats.maxMana;
				return true;
			},()=>false)(id,&value,&maxValue);
		case health:
			return state.movingObjectById!((ref obj,value,maxValue){
				*value=healthInRetailUnits(obj.creatureStats.health);
				*maxValue=cast(int)obj.creatureStats.maxHealth;
				return true;
			},()=>false)(id,&value,&maxValue);
		case souls:
			return state.movingObjectById!((ref obj,value,state){
				if(obj.isWizard){
					if(auto wiz=state.getWizardForSide(obj.side)) *value=wiz.souls;
				}else *value=obj.creatureStats.souls;
				return true;
			},()=>false)(id,&value,state);
	}
}
// original: 0x47c717, only wizards have souls to check, buildings and corpses have no mana. an object that does not exist is no error
bool checkResourceOfNtt(B)(TrigResource resource,TrigNtt ntt,out int value,out int maxValue,ref TriggerRun run,ObjectState!B state){
	auto id=resolveNtt(ntt,run.side,state);
	if(id==0) return false;
	auto kinds=resource==TrigResource.souls?NttKind.wizard:resource==TrigResource.mana?NttKind.movable:NttKind.any;
	if(!(nttKind(id,state)&kinds)){
		runError(run,text("condition: ",ntt," has no ",resource));
		return false;
	}
	return resourceOfNtt(resource,ntt,run.side,value,maxValue,state);
}

// ntt operand of an action. retail: 0x478010 looks up map ids in the lists of the given side only (0x4722f0), or of all sides (0x452b80, side
// -1); the two wizard tags are not checked. A missing ntt is only a warning (0x478a10): the action does nothing and the run continues.
int resolveActionNtt(B)(TrigNtt ntt,int runSide,int side,int kinds,ObjectState!B state){
	auto id=resolveNtt(ntt,runSide,state,kinds);
	if(id==0||side==-1) return id;
	if(state.isValidBuilding(id)) return state.buildingById!((ref building)=>building.side,()=>-1)(id)==side?id:0;
	uint mapId=0;
	if(auto creature=cast(TrigCreature)ntt) mapId=creature.id;
	else if(auto wizard=cast(TrigWizard)ntt) mapId=wizard.id;
	if(mapId==*cast(uint*)"cwct".ptr||mapId==*cast(uint*)"swct".ptr) return id;
	return state.movingObjectById!((ref obj)=>obj.side,()=>-1)(id)==side?id:0;
}

// locations of actions: a location that cannot be resolved is an error (retail: 0x47b810 reports it through 0x476cf0, which ends the run)
bool actionLocation(B)(TrigLocation location,out CheckLocation result,ref TriggerRun run,ObjectState!B state){
	if(setupLocation(location,run.side,result,state)) return true;
	runError(run,"cannot resolve location");
	return false;
}
bool actionPosition(B)(TrigLocation location,out Vector3f position,ref TriggerRun run,ObjectState!B state){
	if(locationPosition(location,run.side,position,state)) return true;
	runError(run,"cannot resolve location");
	return false;
}

// the actions on all ntts of a type (retail: 0x477e30) visit only the ntts of the side of the run
bool isActionTypeMember(B)(char[4] type,int side,ref MovingObject!B obj,ref CheckLocation location,ObjectState!B state){
	if(obj.side!=side||!matchesCreatureType(type,obj)) return false;
	return location.type==0||isAtLocation(obj.id,location,state);
}
bool isActionTypeMember(B)(char[4] type,int side,ref Building!B building,ref CheckLocation location,ObjectState!B state){
	if(building.side!=side||!building.componentIds.length||!matchesNttTypeStructure(type,building)) return false;
	return location.type==0||isAtLocation(building.id,location,state);
}

// order conversion. retail: ConvertOrder 0x478350 (action 147 returns its result).
// active notify is retail command 3: follow the target (sacengine retreat).
// Unresolvable locations and souls are errors. A missing target of an attack order turns it into retail command 0 (no order).
bool convertOrder(B)(TrigOrder trigOrder,int side,out Order order,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	order=Order.init;
	if(auto attack=cast(TrigOrderAttack)trigOrder){
		auto id=resolveNtt(attack.target,side,state,NttKind.movable|NttKind.structure);
		if(id==0){
			order=Order(CommandType.none,OrderTarget.init);
			return true;
		}
		Vector3f position;
		if(!objectPosition(id,position,state)) return false;
		order=Order(CommandType.attack,nttOrderTarget(id,position,state));
		return true;
	}
	if(auto notify=cast(TrigOrderNotify)trigOrder){
		auto id=resolveNtt(notify.creature,side,state,NttKind.movable);
		if(id==0) return false;
		Vector3f position;
		objectPosition(id,position,state);
		order=Order(CommandType.retreat,OrderTarget(TargetType.creature,id,position));
		return true;
	}
	if(auto castOrder=cast(TrigOrderCast)trigOrder){
		auto spec=castOrder.spellSpec;
		char[4] spellTag;
		OrderTarget target;
		if(auto atNtt=cast(TrigSpellAtNtt)spec){
			spellTag=atNtt.tag;
			auto id=resolveNttId(atNtt.ntt,side,NttKind.any,state);
			if(id!=0&&state.isValidBuilding(id)) id=buildingTargetId(id,state);
			if(id==0) return false;
			target=centerTarget(id,state);
		}else if(auto atSoul=cast(TrigSpellAtSoulOfNtt)spec){
			spellTag=atSoul.tag;
			auto creatureId=resolveNttId(atSoul.ntt,side,NttKind.creature|NttKind.corpse,state);
			if(creatureId==0) return false;
			auto soulId=state.movingObjectById!((ref obj)=>obj.soulId,()=>0)(creatureId);
			if(soulId==0||!state.isValidTarget(soulId,TargetType.soul)){
				runError(run,"cast order: the target has no soul");
				return false;
			}
			auto position=state.soulById!((ref soul)=>soul.center,()=>Vector3f.init)(soulId);
			target=OrderTarget(TargetType.soul,soulId,position);
		}else if(auto atLocation=cast(TrigSpellAtLocation)spec){
			spellTag=atLocation.tag;
			if(auto atNtt=cast(TrigAtNtt)atLocation.location){
				auto id=resolveAtNtt(atNtt,side,state);
				if(id!=0&&state.isValidBuilding(id)) id=buildingTargetId(id,state);
				if(id==0){
					runError(run,"cast order: cannot resolve location");
					return false;
				}
				target=centerTarget(id,state);
			}else{
				Vector3f position;
				if(!actionPosition(atLocation.location,position,run,state)) return false;
				target=OrderTarget(TargetType.terrain,0,position);
			}
		}else if(auto spell=cast(TrigSpell)spec){
			spellTag=spell.tag;
		}else if(auto spell=cast(TrigCreatureSpell)spec){
			spellTag=spell.tag;
		}else return false;
		order=Order(CommandType.castSpell,target);
		order.spellTag=spellTag;
		return true;
	}
	if(auto turn=cast(TrigOrderTurnToFaceLocation)trigOrder){
		Vector3f position;
		if(!actionPosition(turn.location,position,run,state)) return false;
		if(auto atNtt=cast(TrigAtNtt)turn.location){
			auto id=resolveAtNtt(atNtt,side,state);
			if(id==0) return false;
			order=Order(CommandType.turnToFace,nttOrderTarget(id,position,state),float.init);
		}else order=Order(CommandType.turnToFace,OrderTarget(TargetType.terrain,0,position),float.init);
		return true;
	}
	CommandType command;
	TrigLocation location;
	if(auto goTo=cast(TrigOrderGoToLocation)trigOrder){ command=CommandType.move; location=goTo.location; }
	else if(auto attackLocation=cast(TrigOrderAttackLocation)trigOrder){ command=CommandType.attack; location=attackLocation.location; }
	else if(auto guardLocation=cast(TrigOrderGuardLocation)trigOrder){ command=CommandType.retreat; location=guardLocation.location; }
	// formation orders: the formation is not represented per-order in sacengine, otherwise identical
	else if(auto goTo=cast(TrigOrderGoToLocationInFormation)trigOrder){ command=CommandType.move; location=goTo.location; }
	else if(auto attackLocation=cast(TrigOrderAttackLocationInFormation)trigOrder){ command=CommandType.attack; location=attackLocation.location; }
	else if(auto guardLocation=cast(TrigOrderGuardLocationInFormation)trigOrder){ command=CommandType.retreat; location=guardLocation.location; }
	else return false; // passive notify is state-only and handled at issuance
	Vector3f position;
	if(!actionPosition(location,position,run,state)) return false;
	if(auto atNtt=cast(TrigAtNtt)location){
		auto id=resolveAtNtt(atNtt,side,state);
		if(id==0) return false;
		order=Order(command,nttOrderTarget(id,position,state));
		order.follow=command==CommandType.move; // original: 0x4785a1, order 3 for objects, order 2 for markers
	}else{
		if(command==CommandType.retreat) command=CommandType.guardArea;
		order=Order(command,OrderTarget(TargetType.terrain,0,position));
	}
	return true;
}

void setPassiveNotify(B)(ref MovingObject!B obj){
	obj.notificationState.passiveNotify=true;
	// Familiars retain the talking cursor, but do not display the peasant-style red alert.
	obj.notificationState.passiveAlert=!obj.isFamiliar;
}

void clearPassiveNotify(B)(ref MovingObject!B obj){
	obj.notificationState.passiveNotify=false;
	obj.notificationState.passiveAlert=false;
}

// issues a trigger order to a single creature. returns false if the order could not be converted.
bool issueOrder(B)(ref MovingObject!B obj,TrigOrder trigOrder,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	if(cast(TrigOrderPassiveNotify)trigOrder){
		obj.setPassiveNotify();
		return true;
	}
	if(cast(TrigOrderCancelOrders)trigOrder){
		obj.clearPassiveNotify();
		obj.clearOrderQueue(state);
		return true;
	}
	if(cast(TrigOrderDie)trigOrder){
		if(obj.isAlive) obj.kill(state);
		return true;
	}
	Order order;
	if(!convertOrder(trigOrder,run.side,order,run,triggerState,state)) return false;
	if(cast(TrigOrderNotify)trigOrder) obj.setPassiveNotify(); // retail: active and passive notify both set the talk flag (0x478745)
	if(order.command==CommandType.none){
		obj.clearOrderQueue(state);
		return true;
	}
	// The retail internal-order constructor captures this heading at issuance.
	order.targetFacing=obj.facingTowards(order.target.position,state);
	if(order.command==CommandType.castSpell) obj.prequeueTriggerCastOrder(order,state,obj.side);
	else obj.order(order,state,obj.side);
	return true;
}

// issues a trigger order to a single creature. returns false if the order could not be converted.
bool issueOrder(B)(int id,TrigOrder trigOrder,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	return state.movingObjectById!((ref obj,trigOrder,run,triggerState,state){
		return issueOrder(obj,trigOrder,*run,*triggerState,state);
	},()=>false)(id,trigOrder,&run,&triggerState,state);
}

// retail: 0x4695b0 (nothing happens if the side is the same). A rescuable ntt plays its rescue sound and is not rescuable any more.
// The soul of a corpse can be collected by the side of the corpse.
void changeSideOfMovingObject(B)(ref MovingObject!B obj,int side,ObjectState!B state){
	if(!(0<=side&&side<32)||obj.side==side) return;
	if(obj.creatureStats.flags&Flags.rescuable){
		playSoundTypeAt(obj.sacObject,obj.id,SoundType.rescued,state);
		obj.creatureStats.flags&=~Flags.rescuable;
	}
	obj.clearOrderQueue(state);
	obj.unselect(state);
	obj.removeFromGroups(state);
	obj.side=side;
	if(obj.soulId) state.soulById!((ref soul,side){ if(soul.preferredSide!=-1) soul.preferredSide=side; },(){})(obj.soulId,side);
	state.botSideChanged(obj);
}

// retail: charm-style side change (clear orders, unselect, remove from groups)
void changeSideOfObject(B)(int id,int side,ObjectState!B state){
	if(!(0<=side&&side<32)) return;
	if(state.isValidBuilding(id)){
		state.buildingById!((ref building,side){ building.side=side; },(){})(id,side);
		return;
	}
	state.movingObjectById!((ref obj,side,state){
		changeSideOfMovingObject(obj,side,state);
	},(){})(id,side,state);
}

// retail: 0x47b5b0. Mana gains are multiplied by the mana gain factor of the creature, health is given by the healing effect (0x43f610),
// souls only to wizards.
void giveResourceToMovingObject(B)(ref MovingObject!B obj,TrigResource resource,int amount,ObjectState!B state){
	final switch(resource) with(TrigResource){
		case mana:
			obj.giveMana(amount,state);
			obj.creatureStats.mana=max(obj.creatureStats.mana,0.0f);
			// A wizard loses its mana at the end of its death animation (0x4825ab). Different from the original, it keeps what triggers give it
			// during the animation: in EV10 they revive Marduk for the last scene this way, but his longest animation outlasted them, so
			// that only an invisible ghost was there
			if(amount>0&&obj.isWizard&&obj.creatureState.mode==CreatureMode.dying) obj.creatureStats.effects.scriptedGhostMana+=amount;
			break;
		case health:
			if(amount>0) obj.healOverTime(amount,obj.side,state);
			break;
		case souls:
			if(!obj.isWizard) break;
			if(auto wiz=state.getWizard(obj.id)) wiz.souls=max(0,wiz.souls+amount);
			break;
	}
}

// retail: vfunc +0x60 (creatures: 0x45d100, others: 0x46b0c0)
uint nttStateFlag(TrigNttState nttState){
	final switch(nttState) with(TrigNttState){
		case rescuable: return Flags.rescuable;
		case cannotGib: return Flags.cannotGib;
		case cannotDamage: return Flags.cannotDamage;
		case cannotDestroy: return Flags.cannotDestroyKill;
		case notOnMinimap: return Flags.notOnMinimap;
		case damaged,destroyed,walking,collectsRedSouls: return 0u; // (not flags, see setNttStateOnMovingObject)
	}
}

void setNttStateOnMovingObject(B)(ref MovingObject!B obj,TrigNttState nttState,bool on,ObjectState!B state){
	switch(nttState) with(TrigNttState){
		case damaged: // a tenth of the maximum health, or all of it
			obj.creatureStats.health=on?cast(float)cast(int)(obj.creatureStats.maxHealth/10.0f):obj.creatureStats.maxHealth;
			return;
		case destroyed: // kills the creature; turning the state off does nothing
			if(on&&obj.isAlive) obj.kill(state);
			return;
		case walking: obj.creatureStats.effects.walking=on; return;
		case collectsRedSouls: obj.creatureStats.effects.collectsRedSouls=on; return;
		default: break;
	}
	auto flag=nttStateFlag(nttState);
	if(on) obj.creatureStats.flags|=flag;
	else obj.creatureStats.flags&=~flag;
}

// (retail: buildings 0x465ff0)
void setNttStateOnBuilding(B)(ref Building!B building,TrigNttState nttState,bool on,ObjectState!B state){
	if(nttState==TrigNttState.damaged){
		if(on) building.health=cast(float)cast(int)(building.maxHealth(state)/10.0f);
		return;
	}
	if(nttState==TrigNttState.destroyed){ // (turning the state off does nothing)
		if(on) building.destroy(state,true); // (0x465f40, also if it cannot be destroyed by hits)
		return;
	}
	if(!nttState.among(TrigNttState.cannotDamage,TrigNttState.cannotDestroy,TrigNttState.notOnMinimap)) return;
	auto flag=nttStateFlag(nttState);
	if(on) building.flags|=flag;
	else building.flags&=~flag;
}

void setNttStateOnObject(B)(int id,TrigNttState nttState,bool on,ObjectState!B state){
	if(state.isValidBuilding(id)) state.buildingById!((ref building,nttState,on,state){ setNttStateOnBuilding(building,nttState,on,state); },(){})(id,nttState,on,state);
	else state.movingObjectById!((ref obj,nttState,on,state){ setNttStateOnMovingObject(obj,nttState,on,state); },(){})(id,nttState,on,state);
}

// A position is free if there is land and no collision box of a creature, corpse or building contains it (retail: 0x4532f0). Objects that
// were created or moved in the current frame are not in the proximity data yet, therefore the moving objects are checked directly as well.
bool isFreeActionPosition(B)(ref Vector3f position,bool corpses,ObjectState!B state){
	if(!isFreeWizardVoidPosition(position,state)) return false;
	bool occupied=false;
	state.obj.eachMoving!((ref obj,position,corpses,occupied){
		if(*occupied||(obj.position.xy-position.xy).lengthsqr>=1600.0f) return;
		if(!corpses&&obj.nttKind==NttKind.corpse) return;
		auto hitbox=obj.hitbox;
		hitbox[0].z-=1.0f;
		hitbox[1].z+=2.0f;
		if(isInside(position,hitbox)) *occupied=true;
	})(position,corpses,&occupied);
	return !occupied;
}
enum actionPositionTries=32;
enum actionPositionRadius=20.0f;
// position itself, or a random free position within 20 of it (retail: 0x453340; the counter starts at 32 and has to be positive in the end)
bool findFreeActionPosition(B)(ref Vector3f position,bool corpses,ObjectState!B state){
	auto center=position;
	if(isFreeActionPosition(position,corpses,state)) return true;
	foreach(i;1..actionPositionTries){
		auto angle=state.uniform(-pi!float,pi!float);
		auto radius=state.uniform(0.0f,actionPositionRadius);
		position=center+radius*Vector3f(sin(angle),cos(angle),0.0f);
		if(isFreeActionPosition(position,corpses,state)) return true;
	}
	return false;
}
// position for a new creature (retail: 0x478f40): the location, one of the spawn offsets turned by the location (0x458ae0), or a random one
bool findCreationPosition(B)(ref Vector3f position,float facing,ObjectState!B state){
	auto center=position;
	if(isFreeActionPosition(position,true,state)) return true;
	auto rotation=facingQuaternion(facing);
	foreach(offset;chain(only(Vector3f(0.0f,6.0f,0.0f)),spawnOffsets[])){
		position=center+rotate(rotation,offset);
		if(isFreeActionPosition(position,true,state)) return true;
	}
	position=center;
	return findFreeActionPosition(position,false,state);
}

// retail: 0x478de0. The new creature faces north. Without a free position the action is an error, which ends the run.
bool createCreature(B)(char[4] ctype,int side,TrigLocation location,ref TriggerRun run,ObjectState!B state){
	Vector3f position;
	if(!actionPosition(location,position,run,state)) return false;
	auto facing=0.0f;
	if(auto atNtt=cast(TrigAtNtt)location){
		auto id=resolveAtNtt(atNtt,run.side,state);
		if(state.isValidBuilding(id)) facing=state.buildingById!((ref building,state)=>building.facing,()=>0.0f)(id,state);
		else facing=state.movingObjectById!((ref obj)=>obj.creatureState.facing,()=>0.0f)(id);
	}else{
		auto markerId=cast(TrigMarker)location?(cast(TrigMarker)location).id:(cast(TrigMarkerAtHeight)location).id;
		if(auto marker=state.triggers.findMarker(cast(int)markerId)) facing=degtorad(marker.yawDegrees);
	}
	if(!findCreationPosition(position,facing,state)){
		runError(run,text("failed to find creation location for ntt ",ctype));
		return false;
	}
	auto sacObject=SacObject!B.getSAXS!Creature(ctype);
	if(sacObject is null){
		runError(run,text("attempted to create ",ctype," when a creature was expected"));
		return false;
	}
	auto id=state.placeCreature(sacObject,0,0<=side&&side<32?side:neutralSide,position,0.0f);
	return id!=0;
}

// Spells cast by triggers have no caster and belong to the side of the trigger (original: 0x453600).
// id: the object at the location (creature, corpse or building, 0 for a marker), position: of the object or the marker
void castSpellByTrigger(B)(int side,SacSpell!B spell,int id,Vector3f position,ObjectState!B state){
	if(!spell) return;
	auto isCreature=!!(nttKind(id,state)&NttKind.movable);
	// spells hit the base component of a building (0x4581a6: only this component has the map id)
	if(state.isValidBuilding(id)) id=buildingTargetId(id,state);
	if(!state.isValidTarget(id)) id=0;
	auto target=OrderTarget(TargetType.terrain,0,position);
	Vector3f[2] hitbox=[position-Vector3f(2.0f,2.0f,2.0f),position+Vector3f(2.0f,2.0f,2.0f)]; // (0x438ede)
	if(id){
		target=OrderTarget(state.targetTypeFromId(id),id,position);
		hitbox=target.hitbox(state);
	}
	auto center=target.center(state); // (0x44e020)
	void boon(ParticleType type,int numParticles=64){ state.emitParticles!boonParticles(hitbox,numParticles,type); }
	switch(spell.tag){
		case "01R@","02R@","03R@":
			auto landRemoval=LandRemoval!B(-1,-1,position,spell);
			// Initialization falls through to the first active update in retail.
			if(updateLandRemoval(landRemoval,state)) state.addEffect(landRemoval);
			break;
		case "lnb@": // BoonRun 0x440b00
			playSoundAt("hrcs",center,state,4.0f);
			boon(ParticleType.boonPersephone);
			break;
		case "fnb@":
			playSoundAt("malf",center,state,4.0f);
			boon(ParticleType.boonPyro);
			break;
		case "enb@":
			playSoundAt("2tlp",center,state,4.0f);
			boon(ParticleType.boonJames);
			break;
		case "anb@":
			playSoundAt("5zrf",center,state,4.0f);
			boon(ParticleType.boonStratos);
			break;
		case "dnb@":
			playSpellSoundTypeAt(SoundType.wail,center,state,4.0f);
			boon(ParticleType.boonCharnel);
			break;
		case "mfx@":
			playSpellSoundTypeAt(SoundType.wail,center,state,4.0f);
			boon(ParticleType.boonTransform,128);
			break;
		case "tum@": // HealingShowerProc 0x440a60
			boon(ParticleType.boonHealing);
			healAt(0,side,spell,position,state);
			break;
		case "tsd@": // DustCloudProc 0x440e10
			spawnSpellCloud(ParticleType.dustCloud,center,spell.effectRange,spell.duration,state);
			break;
		case "cen@": // PoisonCloudProc 0x440c00
			spawnSpellCloud(ParticleType.poisonCloud,center,max(spell.effectRange,id?0.5f*boxSize(hitbox).length:0.0f),spell.duration,state);
			poisonAt(0,side,spell,center,state);
			break;
		case "goc@": // SteamCloudProc 0x440920
			spawnSpellCloud(ParticleType.steamCloud,center,id?0.5f*boxSize(hitbox).length:0.25f*spell.effectRange,spell.duration,state);
			dealSplashSpellDamageAt(0,spell,spell.damageRange,0,side,center,DamageMod.ignite,state);
			break;
		case "big@": // GibProc 0x440d90, the target remains
			if(id) gibAnimation(center,position,[hitbox[0]-position,hitbox[1]-position],state);
			break;
		case "tsg@": // GhostProc 0x4404f0, until the target is removed
			if(isCreature) state.movingObjectById!((ref obj){ obj.creatureStats.effects.ghost=true; },(){})(id);
			break;
		case "uot@": // TeleportOut 0x442800, the target remains
			if(id) animateTeleport(true,hitbox,state,false);
			break;
		case "nit@": // TeleportIn 0x4428d0
			if(!id) break;
			animateTeleport(false,hitbox,state,false);
			if(isCreature) state.movingObjectById!((ref obj,state){ obj.fadeInCreature(state); },(){})(id,state);
			break;
		case SpellTag.lightning: // LightningSpellRun 0x422cb0, the bolt comes from the sky
			auto start=center+Vector3f(state.uniform(-30.0f,30.0f),state.uniform(-30.0f,30.0f),100.0f);
			target.position=center;
			lightning(0,side,OrderTarget(TargetType.terrain,0,start),target,spell,state,false);
			break;
		case SpellTag.explosion: // PyroExplosionRun 0x426910, a single explosion
			auto casting=ExplosionCasting!B(side,ManaDrain!B(0,0.0f,0),spell,0);
			casting.count=1;
			casting.effects[0].position=position;
			casting.effects[0].scale=1.0f;
			state.addEffect(casting);
			break;
		case SpellTag.runAway,SpellTag.playDead,SpellTag.rockForm,SpellTag.stealth,SpellTag.lifeShield,SpellTag.divineSight,SpellTag.callLightning,
		     SpellTag.protector,SpellTag.quake,SpellTag.haloOfEarthAbility:
			if(isCreature) state.movingObjectById!((ref obj,spell,state){ obj.useAbilityWithoutWizard(spell,state); },(){})(id,spell,state);
			break;
		case SpellTag.guardian,SpellTag.speedup,SpellTag.heal,SpellTag.graspingVines,SpellTag.healingAura:
			if(isCreature) startCastingWithoutWizard(side,spell,target,state);
			break;
		default:
			startCastingWithoutWizard(side,spell,target,state);
			break;
	}
}

// teleports of the actions (retail: 0x47b440, 0x442610): to a free position at the location (none: nothing happens), onto the ground, with the
// effects of the Teleport spell at both ends. The creature stops, loses its orders except for one to guard a creature, and fades in for a second.
void teleportByAction(B)(ref MovingObject!B obj,Vector3f position,ObjectState!B state){
	if(!findFreeActionPosition(position,true,state)) return;
	if(!obj.isWizard&&obj.isGuardian) return;
	animateTeleport(true,obj.hitbox,state);
	.teleport(obj,position,state,false,false);
	obj.position.z=state.getGroundHeight(position);
	obj.creatureState.fallingVelocity=Vector3f(0.0f,0.0f,0.0f);
	obj.stop(state);
	obj.clearOrdersForScriptedTeleport(state);
	animateTeleport(false,obj.hitbox,state);
	fadeInCreature(obj,state);
}

string triggerResourceFilename(char[4] tag){
	char[4] name=tag;
	reverse(cast(ubyte[])name[]);
	return normalizeFilename(name[].idup);
}
// (as shown)
string genericTriggerText(char[4] tag,string mapFolder,string resourceFolder){
	import maplanguage: shownMapFile;
	auto name=triggerResourceFilename(tag)~".TEXT";
	auto filename=shownMapFile(mapFolder,"ENGL.LANG",resourceFolder,name);
	if(fileExists(filename)) return loadText(filename);
	return texts.get(tag,"");
}
// (for the game logic: does not depend on the language of the player)
// counts characters, as the original (the number of UTF-8 bytes would depend on the code page of the local version, see util.CodePage)
int textSpeechDuration(char[4] tag,string mapFolder){
	import referencetexts: referenceTextLength;
	auto filename=buildPath(mapFolder,"ENGL.LANG","TRIG.FLDR",triggerResourceFilename(tag)~".TEXT");
	if(fileExists(filename)) return textSpeechDuration(loadText(filename));
	return textSpeechDuration(max(0,referenceTextLength(tag)));
}
private int textSpeechDuration(string text){
	import std.utf: count;
	return textSpeechDuration(count(text));
}
private int textSpeechDuration(size_t length){
	return 6*cast(int)(length+10);
}
// (for the text in the language of the player, see maplanguage.d)
int shownTextSpeechDuration(char[4] tag,string mapFolder){
	return textSpeechDuration(genericTriggerText(tag,mapFolder,"TRIG.FLDR"));
}
// (as heard: the voice in the language of the player if the map has it, see maplanguage.d)
string shownSpeechSample(char[4] tag,string mapFolder){
	import maplanguage: shownMapSample;
	auto filename=shownMapSample(mapFolder,triggerResourceFilename(tag));
	if(fileExists(filename)) return filename;
	return samps.get(tag,null);
}
// (does not depend on the language of the player, --voice-folder: see getSoundDuration)
int genericSpeechSampleDuration(char[4] tag,string mapFolder){
	auto filename=buildPath(mapFolder,"SAMP.FLDR",triggerResourceFilename(tag)~".SAMP");
	if(!fileExists(filename)){
		import sounddurations: referenceSoundDuration;
		auto duration=referenceSoundDuration(tag);
		if(duration!=-1) return duration;
		filename=samps.get(tag,null);
		if(!filename.length) return 0;
	}
	auto samp=loadSAMP(filename);
	return sampDuration(samp,updateFPS);
}

// the durations in this game at the moment (see TriggerState.speechDurations)
int speechSampleDuration(B)(char[4] tag,ObjectState!B state){
	foreach(ref sample;state.trig.speechDurations.samples) if(sample.tag==tag) return sample.duration;
	return genericSpeechSampleDuration(tag,state.map.mapFolder);
}
int speechTextDuration(B)(char[4] tag,ObjectState!B state){
	foreach(ref text;state.trig.speechDurations.texts) if(text.tag==tag) return text.duration;
	return textSpeechDuration(tag,state.map.mapFolder);
}

// retail: timed generic speech freezes its trigger run for an integer frame duration.
// An unresolved sample is null in retail, so auto timing falls back to the text length.
// Persistent and input-driven speech are released by clear-text or validated trigger responses.
int genericSpeechDuration(B)(TrigSpeechWithTextAction speech,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	if(auto forFrames=cast(TrigForFrames)speech.timing)
		return max(0,evalQuantity(forFrames.quantity,run,triggerState,state));
	int subtract=0;
	if(auto sampleMinus=cast(TrigSampleLengthMinusFrames)speech.timing)
		subtract=evalQuantity(sampleMinus.quantity,run,triggerState,state);
	else if(!cast(TrigAutoTimed)speech.timing) return -1;
	int duration=-1;
	if(auto withSample=cast(TrigWithSample)speech.sampleSpec){
		if(triggerSampleAvailable(withSample.sample,state.map.mapFolder)) duration=speechSampleDuration(withSample.sample,state);
	}
	if(duration<0) duration=speechTextDuration(speech.text,state);
	return max(0,duration-subtract);
}

bool triggerTextAvailable(char[4] tag,string mapFolder){
	auto filename=buildPath(mapFolder,"ENGL.LANG","TRIG.FLDR",triggerResourceFilename(tag)~".TEXT");
	import referencetexts: referenceTextLength;
	return fileExists(filename)||referenceTextLength(tag)!=-1;
}

bool triggerSampleAvailable(char[4] tag,string mapFolder){
	return fileExists(buildPath(mapFolder,"SAMP.FLDR",triggerResourceFilename(tag)~".SAMP"))||sampleExists(tag);
}

int triggerSpeechEmotion(TrigSpeaks speaks){
	if(auto withEmotion=cast(TrigSaysWithEmotion)speaks) return cast(int)withEmotion.emotion;
	if(auto withEmotion=cast(TrigAsksWithEmotion)speaks) return cast(int)withEmotion.emotion;
	if(auto withEmotion=cast(TrigExclaimsWithEmotion)speaks) return cast(int)withEmotion.emotion;
	return 0;
}

TriggerSpeechStyle triggerSpeechStyle(TrigSpeaks speaks){
	// Retail maps say/ask/exclaim inputs 0/1/2 to native styles 1/3/2 (0x4736e0).
	if(cast(TrigSays)speaks||cast(TrigSaysWithEmotion)speaks) return TriggerSpeechStyle.says;
	if(cast(TrigAsks)speaks||cast(TrigAsksWithEmotion)speaks) return TriggerSpeechStyle.asks;
	if(cast(TrigExclaims)speaks||cast(TrigExclaimsWithEmotion)speaks) return TriggerSpeechStyle.exclaims;
	return TriggerSpeechStyle.none;
}

char[4] triggerSampleSpecTag(TrigSampleSpec sampleSpec){
	if(auto withSample=cast(TrigWithSample)sampleSpec) return withSample.sample;
	return (char[4]).init;
}

int automaticSpeechDuration(B)(char[4] text,char[4] sample,ObjectState!B state){
	if(triggerSampleAvailable(sample,state.map.mapFolder)) return speechSampleDuration(sample,state);
	return speechTextDuration(text,state);
}

// The language was changed. The speeches that wait or whose voice has not started yet, and the ones without a voice (their text
// changes at once) take as long as in the new language. A voice that is already heard plays on in the previous one.
void setSpeechDurations(B)(SpeechDurations durations,ObjectState!B state){
	auto previous=state.trig.speechDurations;
	foreach(ref speech;state.trig.speeches){
		if(speech.duration<0||speech.cutSample||speech.closeTick>=0) continue; // (does not depend on the language, or is over)
		bool started=speech.startTick>=0&&state.trig.tick>=speech.startTick+speech.intro;
		if(started&&triggerSampleAvailable(speech.sample,state.map.mapFolder)) continue;
		state.trig.speechDurations=previous;
		auto oldDuration=automaticSpeechDuration(speech.text,speech.sample,state);
		state.trig.speechDurations=durations;
		auto newDuration=automaticSpeechDuration(speech.text,speech.sample,state);
		speech.duration=max(0,speech.duration+newDuration-oldDuration); // (it can be shorter than the voice, see TrigSampleLengthMinusFrames)
		foreach(ref entry;state.trig.speechHistory) if(entry.spoken&&entry.speech.id==speech.id) entry.speech.duration=speech.duration;
	}
	state.trig.speechDurations=durations;
}

void startCreatureSpeech(B)(TrigCreature creature,char[4] text,char[4] sample,bool needsText,TriggerSpeechKind kind,TriggerSpeechStyle style,int emotion,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	auto target=resolveActionNtt(creature,run.side,-1,NttKind.movable,state);
	if(target==0||needsText&&!triggerTextAvailable(text,state.map.mapFolder)||!triggerSampleAvailable(sample,state.map.mapFolder)) return;
	TriggerSpeech speech;
	speech.side=run.side;
	speech.runId=run.id;
	speech.target=target;
	speech.text=text;
	speech.sample=sample;
	speech.kind=kind;
	speech.style=style;
	speech.creature=state.movingObjectById!((ref obj)=>obj.sacObject.tag,()=>(char[4]).init)(target);
	speech.emotion=emotion;
	speech.duration=automaticSpeechDuration(text,sample,state);
	// Retail clears passive talk state when creature speech starts (Sacrifice.exe 0x479ee2).
	state.movingObjectById!((ref target){ target.clearPassiveNotify(); },(){})(target);
	addTriggerSpeech(run,triggerState,speech);
}

bool startAttachedSpeech(B)(TriggerSpeech speech,char[4] text,char[4] sample,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	if(!triggerTextAvailable(text,state.map.mapFolder)||!triggerSampleAvailable(sample,state.map.mapFolder)) return false;
	speech.side=run.side;
	speech.runId=run.id;
	speech.text=text;
	speech.sample=sample;
	speech.duration=automaticSpeechDuration(text,sample,state);
	addTriggerSpeech(run,triggerState,speech);
	return true;
}

bool cameraLocationPosition(B)(TrigLocation location,int side,out Vector3f position,out int target,ObjectState!B state){
	position=Vector3f(0.0f,0.0f,0.0f);
	target=0;
	if(auto atNtt=cast(TrigAtNtt)location){
		target=resolveAtNtt(atNtt,side,state);
		if(target==0||!objectPosition(target,position,state)) return false;
		if(state.isValidBuilding(target)) target=buildingTargetId(target,state);
		return true;
	}
	uint markerId;
	int height=2; // (retail default, 0x47b946)
	if(auto marker=cast(TrigMarker)location) markerId=marker.id;
	else if(auto markerAtHeight=cast(TrigMarkerAtHeight)location){
		markerId=markerAtHeight.id;
		height=markerAtHeight.height;
	}else return false;
	auto marker=state.triggers.findMarker(cast(int)markerId);
	if(marker is null) return false;
	position=marker.position;
	position.z+=height;
	return true;
}

void endCinematics(B)(ref TriggerState!B triggerState,ObjectState!B state){
	if(!triggerState.cinematics) return;
	triggerState.cinematics=false;
	endCinematicOrders(state);
	triggerState.camera.active=false;
	triggerState.camera.originValid=false;
	triggerState.camera.focusValid=false;
	++triggerState.camera.revision;
}

bool canSetTriggerCamera(B)(ref TriggerRun run,ref TriggerState!B triggerState){
	if(triggerState.cinematics) return true;
	runError(run,"set view outside of cinematics");
	return false;
}

void setTriggerCameraOrigin(B)(TrigLocation location,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	if(!canSetTriggerCamera(run,triggerState)) return;
	Vector3f position;
	int target;
	if(!cameraLocationPosition(location,run.side,position,target,state)){
		runError(run,"cannot resolve location");
		return;
	}
	triggerState.camera.active=true;
	triggerState.camera.originValid=true;
	triggerState.camera.originEnd=position;
	triggerState.camera.originTarget=target;
	triggerState.camera.originStartTick=triggerState.tick;
	triggerState.camera.originDuration=max(0,run.locals[7]);
	++triggerState.camera.revision;
}

void setTriggerCameraFocus(B)(TrigLocation location,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	if(!canSetTriggerCamera(run,triggerState)) return;
	Vector3f position;
	int target;
	if(!cameraLocationPosition(location,run.side,position,target,state)){
		runError(run,"cannot resolve location");
		return;
	}
	triggerState.camera.active=true;
	triggerState.camera.focusValid=true;
	triggerState.camera.focusEnd=position;
	triggerState.camera.focusTarget=target;
	triggerState.camera.focusStartTick=triggerState.tick;
	triggerState.camera.focusDuration=max(0,run.locals[7]);
	++triggerState.camera.revision;
}

void startTriggerAsk(B)(char[4] question,TrigSampleSpec sampleSpec,char[4] optionA,char[4] optionB,uint variable,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	if(variable>=state.triggers.variableOffsets.length){
		runError(run,text("ask: invalid variable ",variable));
		return;
	}
	TriggerAsk ask;
	ask.runId=run.id;
	ask.side=run.side;
	ask.variable=variable;
	ask.question=question;
	ask.optionA=optionA;
	ask.optionB=optionB;
	run.flags|=TriggerRunFlags.frozen;
	run.waitKind=TriggerRunWait.ask;
	run.waitId=run.id;
	run.wakeTick=int.max;
	auto sample=triggerSampleSpecTag(sampleSpec);
	if(sample!="\0\0\0\0"&&triggerSampleAvailable(sample,state.map.mapFolder))
		ask.audioEventId=addTriggerAudioEvent(triggerState,run.side,sample,speechSampleDuration(sample,state));
	triggerState.asks~=ask;
}

void showTriggerTip(B)(char[4] text,ref TriggerRun run,ref TriggerState!B triggerState){
	if(!(0<=run.side&&run.side<32)) return;
	triggerState.tips[run.side].active=true;
	triggerState.tips[run.side].text=text;
	triggerState.tips[run.side].startTick=triggerState.tick;
	triggerState.tips[run.side].duration=0; // local dismissal; no deterministic trigger wait
}

// return values follow retail RunAction (selectors 0x47b0ec, handlers 0x47afc4):
// - true (chain into the next action on the same tick): game timer 95-97, cinematics 109/110,
//   view zoom 121, view speed 141, suppress tipbox 255 (always);
//   setVariable 57, resource of ntt 196, random in range 162, display/hide variable 61/72,
//   objectives 76-78, setNttState 153, next mission 171/172, interface element 198 (on success)
// - orderList 147: order conversion result
// - create actions 56/80: creation result
// - all other actions: false (the run continues with the next action on the next tick)
// Errors (0x476cf0, runError) end the run. Actions on ntts that do not exist (any more) on the side that the action looks at are
// only warnings (0x478a10, shown with the registry value Dev\\ShowWarnings): the action does nothing.
bool runAction(B)(TrigAction action,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	if(auto pause=cast(TrigPauseAction)action){
		setTimer(run,triggerState,cast(int)pause.numFrames);
		return false;
	}
	if(cast(TrigEndMissionInDefeatAction)action){
		if(0<=run.side&&run.side<32&&!state.isVictorious(run.side)) triggerState.missionLostSides|=1u<<run.side;
		state.defeat(run.side);
		if(run.side==state.sides.scenarioSide(0)) endCinematics(triggerState,state); // (0x451d10, by the form that is opened)
		return false;
	}
	if(cast(TrigEndMissionInVictoryAction)action){
		state.victory(run.side);
		if(run.side==state.sides.scenarioSide(0)) endCinematics(triggerState,state);
		return false;
	}
	if(cast(TrigEndMissionAction)action){
		// (retail 0x479409: ends the mission right away, without a result for the side or a victory form)
		if(triggerState.campaign) triggerState.missionEnded=true;
		else state.victory(run.side);
		return false;
	}
	if(auto declare=cast(TrigDeclareStanceToSideAction)action){
		if(declare.side<32&&0<=run.side&&run.side<state.sid.sides.length){
			final switch(declare.stance) with(TrigStance){
				case hostile: state.setStance(run.side,cast(int)declare.side,Stance.enemy); break;
				case friendly: state.setStance(run.side,cast(int)declare.side,Stance.ally); break;
				case neutral: state.setStance(run.side,cast(int)declare.side,Stance.neutral); break;
			}
		}
		return false;
	}
	if(auto changeSide=cast(TrigChangeSideAction)action){
		if(auto id=resolveActionNtt(changeSide.ntt,run.side,run.side,NttKind.any,state))
			changeSideOfObject(id,cast(int)changeSide.side,state);
		return false;
	}
	if(auto changeSide=cast(TrigChangeSideAllOfTypeAction)action){
		CheckLocation location;
		changeSideAllOfType(changeSide.nttType,run.side,location,cast(int)changeSide.side,state);
		return false;
	}
	if(auto changeSide=cast(TrigChangeSideAllOfTypeAtLocationAction)action){
		CheckLocation location;
		if(actionLocation(changeSide.location,location,run,state))
			changeSideAllOfType(changeSide.nttType,run.side,location,cast(int)changeSide.side,state);
		return false;
	}
	if(auto orderAction=cast(TrigOrderAction)action){
		auto id=resolveActionNtt(orderAction.creature,run.side,run.side,NttKind.movable,state);
		if(id!=0) issueOrder(id,orderAction.order,run,triggerState,state);
		else orderConvertible(orderAction.order,run,triggerState,state); // (errors of the order still count)
		return false;
	}
	if(auto orderList=cast(TrigOrderListAction)action){
		auto convertible=orderConvertible(orderList.order,run,triggerState,state);
		foreach(creature;orderList.creatures){
			auto id=resolveActionNtt(creature,run.side,run.side,NttKind.movable,state);
			if(convertible&&id!=0) issueOrder(id,orderList.order,run,triggerState,state);
		}
		return convertible;
	}
	if(auto orderAll=cast(TrigOrderAllOfTypeAction)action){
		CheckLocation location;
		orderAllOfType(orderAll.ctype,location,orderAll.order,run,triggerState,state);
		return false;
	}
	if(auto orderAll=cast(TrigOrderAllOfTypeAtLocationAction)action){
		CheckLocation location;
		if(actionLocation(orderAll.location,location,run,state))
			orderAllOfType(orderAll.ctype,location,orderAll.order,run,triggerState,state);
		return false;
	}
	if(auto display=cast(TrigDisplayVariableAction)action){
		if(display.variable>=state.triggers.variableOffsets.length){
			runError(run,text("display variable: invalid variable ",display.variable));
			return true;
		}
		displayValue(triggerState,state.triggers.variableOffsets[display.variable]+(state.triggers.variablePerSide[display.variable]?run.side:0));
		return true;
	}
	if(cast(TrigDisplayTextAction)action) return false; // Retail resolves the resource and discards it; it does not create a visible display.
	if(auto hide=cast(TrigHideVariableAction)action){
		if(hide.variable>=state.triggers.variableOffsets.length){
			runError(run,text("hide variable: invalid variable ",hide.variable));
			return true;
		}
		hideValue(triggerState,state.triggers.variableOffsets[hide.variable]+(state.triggers.variablePerSide[hide.variable]?run.side:0));
		return true;
	}
	if(cast(TrigClearTextAction)action){ clearTriggerSpeeches(triggerState); return false; }
	if(auto sample=cast(TrigPlaySampleAction)action){
		// retail: the run waits for the end of the sample (0x47a369, callback 0x47b420)
		if(!triggerSampleAvailable(sample.sample,state.map.mapFolder)){
			runError(run,text("missing sample ",sample.sample));
			return false;
		}
		auto duration=speechSampleDuration(sample.sample,state);
		addTriggerAudioEvent(triggerState,run.side,sample.sample,duration);
		setTimer(run,triggerState,duration);
		return false;
	}
	if(auto create=cast(TrigCreateCreatureTypeAtLocationAction)action){
		return createCreature(create.ctype,run.side,create.location,run,state);
	}
	if(auto create=cast(TrigCreateCreatureTypeOnSideAtLocationAction)action){
		return createCreature(create.ctype,cast(int)create.side,create.location,run,state);
	}
	if(auto create=cast(TrigCreateMultipleCreatureTypeOnSideAtLocationAction)action){
		foreach(i;0..create.amount)
			if(!createCreature(create.ctype,cast(int)create.side,create.location,run,state)) break;
		return false;
	}
	if(auto setVar=cast(TrigSetVariableAction)action){
		auto value=evalQuantity(setVar.quantity,run,triggerState,state);
		setVariable(setVar.variable,value,run,triggerState,state);
		return true;
	}
	if(auto setVar=cast(TrigSetVariableToNumberOfNttsAction)action){
		setVariable(setVar.variable,countQuantifiedNtts(setVar.quantifiedNtts,run.side,run,triggerState,state),run,triggerState,state);
		return false;
	}
	if(auto setVar=cast(TrigSetVariableToResourceOfNttAction)action){
		int value,maxValue;
		if(!resourceOfNtt(setVar.resource,setVar.ntt,run.side,value,maxValue,state)){
			return true;
		}
		setVariable(setVar.variable,value,run,triggerState,state);
		return true;
	}
	if(auto setVar=cast(TrigSetVariableToResourceOfNttsAction)action){
		setVariable(setVar.variable,resourceOfQuantifiedNtts(setVar.resource,setVar.quantifiedNtts,run.side,run,triggerState,state),run,triggerState,state);
		return false;
	}
	if(auto setVar=cast(TrigSetVariableToRandomNumberInRangeAction)action){
		auto low=evalQuantity(setVar.low,run,triggerState,state);
		auto high=evalQuantity(setVar.high,run,triggerState,state);
		auto range=high-low+1; // (retail: low+rand()/32767*range)
		setVariable(setVar.variable,range>0?low+state.uniform(range):range<0?low-state.uniform(1-range):low,run,triggerState,state);
		return true;
	}
	if(auto speechAction=cast(TrigSpeechWithTextAction)action){
		TriggerSpeech speech;
		speech.side=run.side;
		speech.text=speechAction.text;
		speech.sample=triggerSampleSpecTag(speechAction.sampleSpec);
		speech.style=triggerSpeechStyle(speechAction.speaks);
		speech.emotion=triggerSpeechEmotion(speechAction.speaks);
		speech.duration=genericSpeechDuration(speechAction,run,triggerState,state);
		if(cast(TrigSampleLengthMinusFrames)speechAction.timing){
			// the text disappears before the end of the sample, the run waits for the end (retail: 0x4742a1)
			if(triggerSampleAvailable(speech.sample,state.map.mapFolder)) speech.tail=max(0,speechSampleDuration(speech.sample,state)-speech.duration);
		}
		speech.pauseForInput=cast(TrigPauseForInput)speechAction.timing!is null;
		speech.cutSample=cast(TrigForFrames)speechAction.timing!is null;
		speech.quoted=cast(TrigNarrates)speechAction.speaks!is null;
		if(auto actor=cast(TrigActorCreature)speechAction.actor){
			speech.kind=TriggerSpeechKind.creature;
			speech.target=resolveActionNtt(actor.creature,run.side,-1,NttKind.movable,state);
			if(speech.target==0){
				// retail: without the creature the speech is deleted at once, which only leaves it in the speech history (0x479e5e)
				addTriggerSpeechToHistory(triggerState,speech);
				return false;
			}
			speech.runId=run.id;
			speech.creature=state.movingObjectById!((ref obj)=>obj.sacObject.tag,()=>(char[4]).init)(speech.target);
			state.movingObjectById!((ref target){ target.clearPassiveNotify(); },(){})(speech.target);
		}else if(auto actor=cast(TrigActorNameText)speechAction.actor){
			speech.kind=TriggerSpeechKind.named;
			speech.runId=run.id;
			speech.speakerName=actor.text;
		}else if(cast(TrigActorNamePlayerWizard)speechAction.actor){
			speech.kind=TriggerSpeechKind.named;
			speech.runId=run.id;
			speech.actor=1; // the renderer resolves the name of the local wizard; the wizard does not talk (retail: only its name is used, 0x473660)
		}else if(auto actor=cast(TrigActorGod)speechAction.actor){
			speech.kind=TriggerSpeechKind.god;
			speech.actor=cast(int)actor.god;
			speech.runId=run.id;
		}else{
			runError(run,text("speech: unsupported actor ",typeid(speechAction.actor)));
			return false;
		}
		addTriggerSpeech(run,triggerState,speech);
		return false;
	}
	if(auto speech=cast(TrigSpeechCreatureSpeaksSampleAction)action){
		char[4] noText=0;
		startCreatureSpeech(speech.creature,noText,speech.sample,false,TriggerSpeechKind.sampleOnly,triggerSpeechStyle(speech.speaks),triggerSpeechEmotion(speech.speaks),run,triggerState,state);
		return false;
	}
	// Retail creature speech stops same-tick action chaining, including when it freezes the run (0x479f3e-0x479f52).
	if(auto speech=cast(TrigSpeechCreatureSaysTextWithSampleAction)action){
		startCreatureSpeech(speech.creature,speech.text,speech.sample,true,TriggerSpeechKind.creature,TriggerSpeechStyle.says,0,run,triggerState,state);
		return false;
	}
	if(auto speech=cast(TrigSpeechCreatureAsksTextWithSampleAction)action){
		startCreatureSpeech(speech.creature,speech.text,speech.sample,true,TriggerSpeechKind.creature,TriggerSpeechStyle.asks,0,run,triggerState,state);
		return false;
	}
	if(auto speech=cast(TrigSpeechCreatureExclaimsTextWithSampleAction)action){
		startCreatureSpeech(speech.creature,speech.text,speech.sample,true,TriggerSpeechKind.creature,TriggerSpeechStyle.exclaims,0,run,triggerState,state);
		return false;
	}
	if(auto speechAction=cast(TrigSpeechGodSaysTextWithSampleAction)action){
		TriggerSpeech speech;
		speech.kind=TriggerSpeechKind.god;
		speech.actor=cast(int)speechAction.god;
		startAttachedSpeech(speech,speechAction.text,speechAction.sample,run,triggerState,state);
		return false;
	}
	if(auto speechAction=cast(TrigSpeechNarratorNarratesTextWithSampleAction)action){
		TriggerSpeech speech;
		speech.kind=TriggerSpeechKind.narrator;
		speech.actor=cast(int)speechAction.narrator;
		startAttachedSpeech(speech,speechAction.text,speechAction.sample,run,triggerState,state);
		return false;
	}
	if(auto objective=cast(TrigSetObjectiveCompleteAction)action){
		if(objective.missionObjective>=triggerState.objectiveFlags.length){
			runError(run,text("set objective complete: invalid objective ",objective.missionObjective));
			return true;
		}
		triggerState.objectiveFlags[objective.missionObjective]|=2;
		return true;
	}
	if(auto objective=cast(TrigEnableObjectiveAction)action){
		if(objective.missionObjective>=triggerState.objectiveFlags.length){
			runError(run,text("enable objective: invalid objective ",objective.missionObjective));
			return true;
		}
		triggerState.objectiveFlags[objective.missionObjective]|=1;
		return true;
	}
	if(auto objective=cast(TrigDisableObjectiveAction)action){
		if(objective.missionObjective>=triggerState.objectiveFlags.length){
			runError(run,text("disable objective: invalid objective ",objective.missionObjective));
			return true;
		}
		triggerState.objectiveFlags[objective.missionObjective]&=~1;
		return true;
	}
	if(auto teleport=cast(TrigTeleportAllOfTypeAtLocationToLocationAction)action){
		Vector3f target;
		CheckLocation location;
		if(actionLocation(teleport.location1,location,run,state)&&actionPosition(teleport.location2,target,run,state))
			teleportAllOfType(teleport.ctype,location,target,run,state);
		return false;
	}
	if(auto teleport=cast(TrigTeleportAllOfTypeAtLocationAwayAction)action){
		CheckLocation location;
		if(actionLocation(teleport.location,location,run,state))
			teleportAllOfTypeAway(teleport.ctype,location,run,state);
		return false;
	}
	if(auto teleport=cast(TrigTeleportCreatureToLocationAction)action){
		auto id=resolveActionNtt(teleport.creature,run.side,run.side,NttKind.movable,state);
		Vector3f target;
		if(actionPosition(teleport.location,target,run,state)&&id!=0)
			state.movingObjectById!((ref obj,target,state){ teleportByAction(obj,target,state); },(){})(id,target,state);
		return false;
	}
	if(auto teleport=cast(TrigTeleportCreatureAwayAction)action){
		if(auto id=resolveActionNtt(teleport.creature,run.side,run.side,NttKind.movable,state))
			teleportAway(id,state);
		return false;
	}
	if(auto timer=cast(TrigSetGameTimerAction)action){
		triggerState.gameTimer=evalQuantity(timer.quantity,run,triggerState,state);
		return true;
	}
	if(cast(TrigDisplayGameTimerAction)action){ displayValue(triggerState,TriggerState!B.displayedTimer); return true; }
	if(cast(TrigHideGameTimerAction)action){ hideValue(triggerState,TriggerState!B.displayedTimer); return true; }
	if(auto setAi=cast(TrigSetAiSetting)action){
		// Retail Set AI paused/unpaused calls AI::SetFlag with mask 8, the aggression is a percentage (0x47a425).
		if(state.sid.sides[run.side].sideType==SideType.warlordBot){
			auto warlord=&state.sid.sides[run.side].warlordAI;
			if(cast(TrigAiPaused)setAi.aiSetting) warlord.paused=true;
			else if(cast(TrigAiUnpaused)setAi.aiSetting) warlord.paused=false;
			else if(auto aggression=cast(TrigAiAggressionToQuantity)setAi.aiSetting)
				warlord.aggression=0.01f*max(0,min(evalQuantity(aggression.quantity,run,triggerState,state),100));
			return false;
		}
		if(playsMapWizard(run.side,state)) return false; // (a player instead of the ai: the other actions still follow)
		auto ai=state.sid.sides[run.side].shinyAI;
		if(!ai){
			runError(run,"AI trigger on non-ai side");
			return false;
		}
		if(cast(TrigAiPaused)setAi.aiSetting) ai.config|=8;
		else if(cast(TrigAiUnpaused)setAi.aiSetting) ai.config&=~8u;
		else if(auto aggression=cast(TrigAiAggressionToQuantity)setAi.aiSetting)
			ai.aggression=0.01f*max(0,min(evalQuantity(aggression.quantity,run,triggerState,state),100));
		return false;
	}
	if(auto beacon=cast(TrigTurnBeaconAtLocationAction)action){
		if(auto atNtt=cast(TrigAtNtt)beacon.location){
			auto target=resolveAtNtt(atNtt,run.side,state);
			if(target) setTriggerBeacon(run.side,target,beacon.beaconSetting==TrigSwitch.on,state);
			else runError(run,"cannot resolve location");
		}else runError(run,"invalid beacon target, markers are not implemented");
		return false;
	}
	if(cast(TrigCinematicsStartAction)action){
		if(triggerState.cinematics) return true;
		triggerState.cinematics=true;
		clearTriggerSpeeches(triggerState);
		startCinematicOrders(state);
		triggerState.camera.active=true;
		++triggerState.camera.revision;
		return true;
	}
	if(cast(TrigCinematicsEndAction)action){
		endCinematics(triggerState,state);
		return true;
	}
	// retail: the view can only be set during cinematics, anything else is an error (0x47a53e, 0x47a599, 0x47a5f4)
	if(auto view=cast(TrigSetViewFocusToLocationAction)action){
		setTriggerCameraFocus(view.location,run,triggerState,state);
		return false;
	}
	if(auto view=cast(TrigSetViewOriginFromLocationAction)action){
		setTriggerCameraOrigin(view.location,run,triggerState,state);
		return false;
	}
	if(auto view=cast(TrigSetViewOriginFromLocationFocusToLocationAction)action){
		setTriggerCameraOrigin(view.location1,run,triggerState,state);
		if(run.flags&TriggerRunFlags.active) setTriggerCameraFocus(view.location2,run,triggerState,state);
		return false;
	}
	if(auto view=cast(TrigSetViewZoomAction)action){
		final switch(view.zoomLevel) with(TrigZoomLevel){
			case closest: triggerState.camera.zoom=0.0f; break;
			case close: triggerState.camera.zoom=0.25f; break;
			case medium: triggerState.camera.zoom=0.5f; break;
			case far: triggerState.camera.zoom=0.75f; break;
			case farthest: triggerState.camera.zoom=1.0f; break;
		}
		++triggerState.camera.zoomRevision;
		return true;
	}
	if(auto view=cast(TrigSetViewSpeedAction)action){
		run.locals[7]=evalQuantity(view.quantity,run,triggerState,state);
		return true;
	}
	if(auto give=cast(TrigGiveCreatureResourceAction)action){
		auto id=resolveActionNtt(give.creature,run.side,-1,NttKind.movable,state); // (of any side)
		auto amount=evalQuantity(give.quantity,run,triggerState,state);
		if(id!=0) state.movingObjectById!((ref obj,resource,amount,state){ giveResourceToMovingObject(obj,resource,amount,state); },(){})(id,give.resource,amount,state);
		return false;
	}
	if(auto give=cast(TrigGiveAllOfTypeAtLocationResourceAction)action){
		CheckLocation location;
		if(actionLocation(give.location,location,run,state))
			giveResourceAllOfType(give.ctype,run.side,location,give.resource,evalQuantity(give.quantity,run,triggerState,state),state);
		return false;
	}
	if(auto give=cast(TrigGiveWizardSpellAction)action){
		if(auto id=resolveActionNtt(give.wizard,run.side,run.side,NttKind.wizard,state))
			if(auto wiz=state.getWizard(id))
				wiz.spellbook.grantSpell(0,SacSpell!B.get(give.spell));
		return false;
	}
	if(auto castAction=cast(TrigCastSpellAtLocationAction)action){
		Vector3f position;
		if(!actionPosition(castAction.location,position,run,state)) return false;
		auto id=0;
		if(auto atNtt=cast(TrigAtNtt)castAction.location) id=resolveAtNtt(atNtt,run.side,state);
		if(castAction.spell in spels) castSpellByTrigger(run.side,SacSpell!B.get(castAction.spell),id,position,state);
		return false;
	}
	if(auto setState=cast(TrigSetNttStateAction)action){
		if(auto id=resolveActionNtt(setState.ntt,run.side,run.side,NttKind.movable|NttKind.structure,state))
			setNttStateOnObject(id,setState.state,setState.switch_==TrigSwitch.on,state);
		return true;
	}
	if(auto setState=cast(TrigSetAllOfTypeStateAction)action){
		CheckLocation location;
		setStateAllOfType(setState.nttType,run.side,location,setState.state,setState.switch_==TrigSwitch.on,state);
		return false;
	}
	if(auto setState=cast(TrigSetAllOfTypeAtLocationStateAction)action){
		CheckLocation location;
		if(actionLocation(setState.location,location,run,state))
			setStateAllOfType(setState.nttType,run.side,location,setState.state,setState.switch_==TrigSwitch.on,state);
		return false;
	}
	if(auto setStat=cast(TrigSetCreatureStatAction)action){
		auto id=resolveActionNtt(setStat.creature,run.side,run.side,NttKind.movable,state);
		auto value=evalQuantity(setStat.quantity,run,triggerState,state);
		if(id!=0) state.movingObjectById!((ref obj,stat,value,state){ .setCreatureStat(obj,stat,value,state); },(){})(id,setStat.creatureStat,value,state);
		return false;
	}
	// (retail 0x47a99d to 0x47aa04)
	if(auto setWeather=cast(TrigSetWeatherAction)action){
		auto type=cast(WeatherType)(setWeather.weather-TrigWeather.min);
		state.weather.set(type,setWeather.switch_==TrigSwitch.on?1.0f:0.0f,5.0f,0.0f,true);
		return false;
	}
	// (retail 0x47aa15, 0x47aa40; the last one counts, only used in campaigns, see campaign.d)
	if(auto next=cast(TrigSetNextMissionFilenameAction)action){
		triggerState.nextMission=-1;
		triggerState.nextMissionFilename=next.filename;
		return true;
	}
	if(auto next=cast(TrigSetNextMissionIdAction)action){
		import cmp: CampaignChoice;
		CampaignChoice choice(){
			final switch(next.missionId) with(TrigMissionId){
				case etherealRealm: return CampaignChoice.default_;
				case persephone: return CampaignChoice.life;
				case pyro: return CampaignChoice.fire;
				case james: return CampaignChoice.earth;
				case stratos: return CampaignChoice.air;
				case charnel: return CampaignChoice.death;
			}
		}
		triggerState.nextMission=choice();
		triggerState.nextMissionFilename=0;
		return true;
	}
	if(auto fade=cast(TrigFadeToColorOverFramesAction)action){
		auto frames=evalQuantity(fade.quantity,run,triggerState,state);
		auto target=fade.color==TrigColor.clear?0.0f:1.0f;
		triggerState.fade.color=cast(int)fade.color;
		if(frames<=0){
			triggerState.fade.amount=target;
			triggerState.fade.step=0.0f;
		}else triggerState.fade.step=1.0f/frames;
		return false;
	}
	if(auto shake=cast(TrigScreenShakeAtLocationAction)action){
		Vector3f position;
		if(actionPosition(shake.location,position,run,state)){
			TriggerShake event;
			event.id=++triggerState.nextShakeId;
			event.side=run.side;
			event.position=position;
			event.startTick=triggerState.tick;
			triggerState.shakes~=event;
		}
		return false;
	}
	if(auto interfaceAction=cast(TrigTurnInterfaceElement)action){
		uint bit;
		final switch(interfaceAction.interfaceElement) with(TrigInterfaceElement){
			case selectionList: bit=TriggerInterfaceBit.selectionList; break;
			case spellList: bit=TriggerInterfaceBit.spellList; break;
			case minimap: bit=TriggerInterfaceBit.minimap; break;
			case statusBar: bit=TriggerInterfaceBit.statusBar; break;
			case soulCounter: bit=TriggerInterfaceBit.soulCounter; break;
		}
		if(interfaceAction.switch_==TrigSwitch.on) triggerState.hiddenInterfaceElements&=~bit;
		else triggerState.hiddenInterfaceElements|=bit;
		return true;
	}
	if(auto setActive=cast(TrigSetStructureActiveLevelAction)action){
		auto id=resolveActionNtt(setActive.structure,run.side,run.side,NttKind.structure,state);
		auto value=evalQuantity(setActive.quantity,run,triggerState,state);
		if(id!=0) state.buildingById!((ref building,value){ building.activeValue=value; },(){})(id,value);
		return false;
	}
	if(auto ask=cast(TrigAskTextAction)action){
		startTriggerAsk(ask.question,null,ask.option_a,ask.option_b,ask.variable,run,triggerState,state);
		return false;
	}
	if(auto ask=cast(TrigAskTextWithSampleAction)action){
		startTriggerAsk(ask.question,ask.sampleSpec,ask.option_a,ask.option_b,ask.variable,run,triggerState,state);
		return false;
	}
	if(cast(TrigShowRandomTipAction)action){
		if(tipTags.length) showTriggerTip(tipTags[state.uniform(cast(int)tipTags.length)],run,triggerState);
		return false;
	}
	if(auto tip=cast(TrigShowTipTextAction)action){ showTriggerTip(tip.text,run,triggerState); return false; }
	if(cast(TrigSuppressTipboxAction)action){
		foreach(ref tip;triggerState.tips) tip.active=false; // retail: closes the tip form if it is open (0x47aef1)
		return true;
	}
	if(auto history=cast(TrigAddTextWithSampleToSpeechHistoryAction)action){
		TriggerHistoryEntry entry;
		entry.side=run.side;
		entry.text=history.text;
		entry.sample=triggerSampleSpecTag(history.sampleSpec);
		entry.tick=triggerState.tick;
		triggerState.speechHistory~=entry;
		return false;
	}
	if(auto history=cast(TrigAddIntroSampleToSpeechHistoryAction)action){
		TriggerHistoryEntry entry;
		entry.side=run.side;
		entry.sample=history.sample;
		entry.intro=true;
		entry.tick=triggerState.tick;
		triggerState.speechHistory~=entry;
		return false;
	}
	// retail does not know the music actions 263-265 (its action table ends at 261, 0x4793b6): they are errors like all unknown actions
	runError(run,text("unsupported action ",typeid(action)));
	return false;
}

bool orderConvertible(B)(TrigOrder trigOrder,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	// (retail: ConvertOrder returns 0)
	if(cast(TrigOrderPassiveNotify)trigOrder||cast(TrigOrderCancelOrders)trigOrder||cast(TrigOrderDie)trigOrder) return true;
	Order order;
	return convertOrder(trigOrder,run.side,order,run,triggerState,state);
}

// actions on all ntts of a type on the side of the run, see isActionTypeMember
void orderAllOfType(B)(char[4] ctype,ref CheckLocation location,TrigOrder trigOrder,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	if(!orderConvertible(trigOrder,run,triggerState,state)) return;
	Array!int targets; // (the order may kill the creatures)
	state.obj.eachMoving!((ref obj,ctype,location,targets,run,state){
		if(isActionTypeMember(ctype,run.side,obj,*location,state)&&obj.nttKind!=NttKind.corpse) (*targets)~=obj.id;
	})(ctype,&location,&targets,&run,state);
	foreach(id;targets.data) issueOrder(id,trigOrder,run,triggerState,state);
}

void giveResourceAllOfType(B)(char[4] ctype,int side,ref CheckLocation location,TrigResource resource,int amount,ObjectState!B state){
	state.obj.eachMoving!((ref obj,ctype,side,location,resource,amount,state){
		if(isActionTypeMember(ctype,side,obj,*location,state)&&obj.nttKind!=NttKind.corpse) giveResourceToMovingObject(obj,resource,amount,state);
	})(ctype,side,&location,resource,amount,state);
}

void teleportAllOfType(B)(char[4] ctype,ref CheckLocation location,Vector3f target,ref TriggerRun run,ObjectState!B state){
	Array!int targets; // (teleported creatures look for a free position among the others)
	state.obj.eachMoving!((ref obj,ctype,location,targets,run,state){
		if(isActionTypeMember(ctype,run.side,obj,*location,state)&&obj.nttKind!=NttKind.corpse) (*targets)~=obj.id;
	})(ctype,&location,&targets,&run,state);
	foreach(id;targets.data) state.movingObjectById!((ref obj,target,state){ teleportByAction(obj,target,state); },(){})(id,target,state);
}

// retail: 0x47b46c, the effects of the Teleport spell, and the ntt is removed (without a soul). It only gets a flag (0x44d7a0) and disappears
// when the objects are updated (0x45397f), which is before the triggers run again: other triggers still find it in the same tick.
void teleportAway(B)(int id,ObjectState!B state){
	if(state.movingObjectById!((ref obj,state){
		animateTeleport(true,obj.hitbox,state);
		return true;
	},()=>false)(id,state))
		state.removeLater(id);
}

void teleportAllOfTypeAway(B)(char[4] ctype,ref CheckLocation location,ref TriggerRun run,ObjectState!B state){
	Array!int targets;
	state.obj.eachMoving!((ref obj,ctype,location,targets,run,state){
		if(isActionTypeMember(ctype,run.side,obj,*location,state)&&obj.nttKind!=NttKind.corpse) (*targets)~=obj.id;
	})(ctype,&location,&targets,&run,state);
	foreach(target;targets.data) teleportAway(target,state);
}

void changeSideAllOfType(B)(char[4] nttType,int oldSide,ref CheckLocation location,int side,ObjectState!B state){
	state.obj.eachMoving!((ref obj,nttType,oldSide,location,side,state){
		if(isActionTypeMember(nttType,oldSide,obj,*location,state)) changeSideOfMovingObject(obj,side,state);
	})(nttType,oldSide,&location,side,state);
	state.obj.eachBuilding!((ref building,nttType,oldSide,location,side,state){
		if(isActionTypeMember(nttType,oldSide,building,*location,state)) building.side=side;
	})(nttType,oldSide,&location,side,state);
}

void setStateAllOfType(B)(char[4] nttType,int side,ref CheckLocation location,TrigNttState nttState,bool on,ObjectState!B state){
	state.obj.eachMoving!((ref obj,nttType,side,location,nttState,on,state){
		if(isActionTypeMember(nttType,side,obj,*location,state)) setNttStateOnMovingObject(obj,nttState,on,state);
	})(nttType,side,&location,nttState,on,state);
	state.obj.eachBuilding!((ref building,nttType,side,location,nttState,on,state){
		if(isActionTypeMember(nttType,side,building,*location,state)) setNttStateOnBuilding(building,nttState,on,state);
	})(nttType,side,&location,nttState,on,state);
}

// number of ntts of a quantified spec on the given side (retail: CountNtts on the run side)
int countQuantifiedNtts(B)(TrigQuantifiedNtts quantifiedNtts,int side,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	NttFilter filter;
	filter.ownerSide=side;
	if(auto creatures=cast(TrigCreatureTypeNtts)quantifiedNtts)
		return countCreatureType(creatures.ctype,&filter,state);
	if(auto structures=cast(TrigStructureTypeNtts)quantifiedNtts)
		return countStructureType(structures.stype,&filter,state);
	if(auto creatures=cast(TrigCreatureTypeAtLocationNtts)quantifiedNtts){
		if(!setupLocation(creatures.location,side,filter.location,state)) return 0;
		return countCreatureType(creatures.ctype,&filter,state);
	}
	if(auto structures=cast(TrigStructureTypeAtLocationNtts)quantifiedNtts){
		if(!setupLocation(structures.location,side,filter.location,state)) return 0;
		return countStructureType(structures.stype,&filter,state);
	}
	runError(run,text("unsupported quantified ntts ",typeid(quantifiedNtts)));
	return 0;
}

int resourceOfQuantifiedNtts(B)(TrigResource resource,TrigQuantifiedNtts quantifiedNtts,int side,ref TriggerRun run,ref TriggerState!B triggerState,ObjectState!B state){
	NttFilter filter;
	filter.ownerSide=side;
	char[4] ctype;
	bool creatures=true;
	if(auto q=cast(TrigCreatureTypeNtts)quantifiedNtts) ctype=q.ctype;
	else if(auto q=cast(TrigCreatureTypeAtLocationNtts)quantifiedNtts){
		if(!setupLocation(q.location,side,filter.location,state)) return 0;
		ctype=q.ctype;
	}else if(cast(TrigStructureTypeNtts)quantifiedNtts||cast(TrigStructureTypeAtLocationNtts)quantifiedNtts){
		creatures=false; // structures hold no mana/health/souls resource in sacengine
	}else{
		runError(run,text("unsupported quantified ntts ",typeid(quantifiedNtts)));
		return 0;
	}
	if(!creatures) return 0;
	int sum=0;
	state.obj.eachMoving!((ref obj,ctype,filter,resource,state,sum){
		if(!obj.isAlive) return;
		if(!matchesCreatureType(ctype,obj)) return;
		if(!passesFilter(obj,filter,state)) return;
		final switch(resource) with(TrigResource){
			case mana: *sum+=cast(int)obj.creatureStats.mana; break;
			case health: *sum+=cast(int)obj.creatureStats.health; break;
			case souls:
				if(obj.isWizard){
					if(auto wiz=state.getWizardForSide(obj.side)) *sum+=wiz.souls;
				}else *sum+=obj.creatureStats.souls;
				break;
		}
	})(ctype,&filter,resource,state,&sum);
	return sum;
}
