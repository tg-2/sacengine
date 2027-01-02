import translation: translated;
import options:GameMode,Options,Settings,randomGod;
import sids, sacmap, state, controller, network, recording_;
import ntts:God,NTTs,parseNTTs;
import levl: Levl;
import bots.shiny:SideType,isBot;
import util;
import loading: loadingPhase, loadingStep, loadingYield, loadingStatus;
import std.string, std.range, std.algorithm, std.stdio;
import std.exception, std.conv;

// teams of a game, as in "--2v2" and "/2v2" (name without the "--" or "/"): the number of players of each team ("2v2", "1v3", "2v2v2", also
// "4": one team), "ffa" (no teams, any number of players) or "5ffa" (no teams, 5 players); sizes is not changed if the name is not a team setup
bool parseTeamSizes(const(char)[] name,ref int[] sizes){
	import std.uni: icmp;
	static int number(const(char)[] digits){ // (-1: not a number of players)
		if(!digits.length||digits.length>2||!digits.all!(c=>'0'<=c&&c<='9')) return -1;
		return to!int(digits);
	}
	int[] result;
	if(name.length>=3&&icmp(name[$-3..$],"ffa")==0){
		auto numPlayers=name.length==3?1:number(name[0..$-3]);
		if(numPlayers<1||numPlayers>maxMapSlots) return false;
		result=1.repeat(numPlayers).array;
	}else{
		foreach(part;name.splitter!(c=>c=='v'||c=='V')){
			auto size=number(part);
			if(size<0) return false;
			result~=size;
		}
		auto numPlayers=sum(result);
		if(numPlayers<1||numPlayers>maxMapSlots) return false;
	}
	sizes=result;
	return true;
}
// everyone plays alone, without teams ("?" in the lobby); 1v1 is shown with two teams
bool isFfa(scope const(int)[] sizes){ return sizes.length&&sizes.length!=2&&sizes.all!(size=>size==1); }
// number of players that the teams are for (0: not given, any number)
int numTeamPlayers(scope const(int)[] sizes){ return sizes.length==1&&isFfa(sizes)?0:sum(sizes); }
void putTeamSizes(alias put)(scope const(int)[] sizes){ // (inverse of parseTeamSizes)
	import std.format: sformat;
	char[12] buffer;
	if(isFfa(sizes)){
		if(sizes.length>1) put(sformat(buffer[],"%d",sizes.length));
		put("FFA");
	}else foreach(i,size;sizes) put(sformat(buffer[],i?"v%d":"%d",size));
}

// lobby: the game setup that the players see and change before the game starts (shown by the lobby screen)
// the state is owned by the host of a network game, or by the only player of a local game: the host applies the actions
// of the players and replicates the state to the other players
enum LobbySlotType{
	open,
	human,
	computer,
	closed, // (by the host: nobody can take it)
}
// (the lobby uses util.Array, not memory of the garbage collector)
void assign(T)(ref Array!T array,const(T)[] values){
	array.length=values.length;
	array.data[]=values[];
}
struct LobbySlot{
	LobbySlotType type;
	int player=-1; // human: player id (as in the network, 0 in a local game)
	Array!char name;
	God god=randomGod; // (God.none: the player's own spellbook)
	int team=-1;
	bool observer=false; // human: watches the game
	bool ready=false; // human: ready for the game to start
	bool notReady=false; // human: the player switched to "not ready"
	bool customSpellbook=false; // human: has an own spellbook (after the last god in the order of nextGod)
	int download=-1; // human: percentage of the map that has arrived while the player gets it from the host (-1: not getting it)
	float damageFactor=1.0f; // computer
	SideType botType=SideType.shinyBot; // computer: which ai
	bool playing()const{ return type==LobbySlotType.computer||type==LobbySlotType.human&&!observer; }
}
enum LobbyActionType{
	nextGod,
	nextTeam,
	toggleReady,
	takeSlot, // move to an open slot, or swap slots with a computer player (host: also with another player)
	nextSlotType, // host: open, computer player (Shiny, then Warlord), closed (slots of the game), or open, closed (the last slot, for observers)
	boot, // the host removes a player from the game
	chat,
	emote, // chat commands :, /me, /em: "name text"
	start,
	whisper, // chat commands /whisper, /msg: chat message to the player in the slot only
	setSettings, // host: the settings of the game (game settings form, chat commands /souls, /level, /randomgods)
	shuffle, // host: shuffles the players and computer players among the slots of the game (chat command /shuffle)
	setMap, // host: changes the map (chat command /map name)
	propose, // other players: a setting command for the host to accept (/accept)
	setTeams, // host: the teams of the game (chat commands /2v2, /ffa etc.)
	openSlots, // host: all closed slots of the game become open (chat command /open)
	closeSlots, // host: all open slots of the game become closed (chat command /close)
	setComputers, // host: number of computer players, in the open slots of the game (chat command /bots)
	swapSlots, // host: two slots change places (chat command /swap)
	observe, // a player observes the game, or plays again (chat command /observe; host: also another player)
}
struct LobbyAction{
	LobbyActionType type;
	int slot=-1;
	Array!char text; // chat
	LobbySettings settings; // setSettings
	int otherSlot=-1; // swapSlots
	Array!int teamSizes; // setTeams (see parseTeamSizes)
	int numComputers=-1; // setComputers (-1: one for each open slot)
	int botType=-1; // setComputers: SideType of all computer players (-1: they keep theirs, new ones are the original's)
	int sequence=0; // (other players: number of the action, the host confirms the last one it performed)
}
// settings of the game that the lobby shows (chosen by the host, the game initialization uses them)
struct LobbySettings{
	GameMode gameMode=GameMode.skirmish;
	int gameModeParam;
	int level=-1, minLevel=-1, maxLevel=-1, souls=-1; // (-1: up to each player)
	float xpRate=-1.0f;
	bool friendlyFire=true;
	bool collectAlliedSouls=false;
	bool alwaysGib=false;
	bool shuffleAltars=false, shuffleSides=false, shuffleSlots=false;
	bool mapCreatures=true;
	bool mapSouls=true;
	bool alliedVision=true;
	bool revealBlueSouls=true;
	bool randomGods=false;
	bool observers=true; // (players may observe the game)
	bool observerChat=true; // (observers may chat in the game)
	bool saveReplay=false; // (games on a dedicated server: it saves a recording, unless a player declines, see LobbyData.replayDeclined)
	bool anySlot=false; // (continued game: everyone may take the slot of any player of the recording)
	bool customSpellbooks=true; // (players may bring their own spellbook, otherwise they get a random god)
	float botDamageFactor=1.0f; // (computer players)
	float friendlyDamageFactor=0.5f; // (damage dealt to allies)
	float gibChance=0.0f; // (killed creatures may be gibbed at random)
	// ranges of the original's game settings form (levels, souls, experience rate in steps of 1/32), the commands allow more souls and experience
	enum maxLevelSetting=9, maxSoulsSetting=24, maxSouls=999, maxXpRateSetting=4.0f, maxXpRate=100.0f, maxGameModeParam=9999;
	this(ref Options options,bool network){
		gameMode=options.gameMode;
		gameModeParam=options.gameModeParam;
		if(!network||options.synchronizeLevel) level=options.level;
		if(!network||options.synchronizeLevelBounds) minLevel=options.minLevel, maxLevel=options.maxLevel;
		if(!network||options.synchronizeSouls) souls=options.souls;
		if(!network||options.synchronizeXpRate) xpRate=options.xpRate;
		friendlyFire=options.friendlyFire;
		collectAlliedSouls=options.collectAlliedSouls;
		alwaysGib=options.alwaysGib;
		shuffleAltars=options.shuffleAltars;
		shuffleSides=options.shuffleSides;
		shuffleSlots=options.shuffleSlots;
		mapCreatures=options.mapCreatures;
		mapSouls=options.mapSouls;
		alliedVision=options.alliedVision;
		revealBlueSouls=options.revealBlueSouls;
		randomGods=options.randomGods;
		botDamageFactor=options.botDamageFactor;
		friendlyDamageFactor=options.friendlyDamageFactor;
		gibChance=options.gibChance;
		observerChat=options.observerChat;
		saveReplay=options.saveReplay;
		anySlot=options.anySlot;
	}
	// settings that the host may choose (others stay as they are), with values in range
	LobbySettings changedTo(ref const LobbySettings settings)const{
		import std.math: isNaN;
		LobbySettings result=this;
		if(gameMode!=GameMode.scenario&&settings.gameMode!=GameMode.scenario&&GameMode.min<=settings.gameMode&&settings.gameMode<=GameMode.max)
			result.gameMode=settings.gameMode;
		result.gameModeParam=clamp(settings.gameModeParam,0,maxGameModeParam);
		static int optional(int value,int low,int high){ return value==-1?-1:clamp(value,low,high); }
		result.minLevel=optional(settings.minLevel,1,maxLevelSetting);
		result.maxLevel=optional(settings.maxLevel,1,maxLevelSetting);
		if(result.minLevel!=-1&&result.maxLevel!=-1&&result.maxLevel<result.minLevel) result.maxLevel=result.minLevel;
		result.level=optional(settings.level,result.minLevel==-1?1:result.minLevel,result.maxLevel==-1?maxLevelSetting:result.maxLevel);
		result.souls=optional(settings.souls,0,maxSouls);
		result.xpRate=isNaN(settings.xpRate)||settings.xpRate<0.0f?-1.0f:min(settings.xpRate,maxXpRate);
		result.friendlyFire=settings.friendlyFire;
		result.collectAlliedSouls=settings.collectAlliedSouls;
		result.alwaysGib=settings.alwaysGib;
		result.mapCreatures=settings.mapCreatures;
		result.mapSouls=settings.mapSouls;
		result.alliedVision=settings.alliedVision;
		result.revealBlueSouls=settings.revealBlueSouls;
		result.randomGods=settings.randomGods;
		result.shuffleSides=settings.shuffleSides; // (random altar: the sides are shuffled when the game starts)
		result.observers=settings.observers;
		result.observerChat=settings.observerChat;
		result.saveReplay=settings.saveReplay;
		result.anySlot=settings.anySlot;
		result.customSpellbooks=settings.customSpellbooks;
		if(!isNaN(settings.botDamageFactor)) result.botDamageFactor=clamp(settings.botDamageFactor,0.5f,2.0f); // (as the original)
		if(!isNaN(settings.friendlyDamageFactor)) result.friendlyDamageFactor=clamp(settings.friendlyDamageFactor,0.0f,1.0f); // (as the original)
		if(!isNaN(settings.gibChance)) result.gibChance=clamp(settings.gibChance,0.0f,4.0f); // (as the original)
		return result;
	}
	// as GameInit.disableMultiplayerSettings (campaign), so that the lobby shows what the game will use
	void disableMultiplayerSettings(){
		level=minLevel=maxLevel=souls=-1;
		xpRate=-1.0f;
		alliedVision=collectAlliedSouls=revealBlueSouls=alwaysGib=randomGods=false;
		shuffleAltars=shuffleSides=shuffleSlots=false;
		gibChance=1.0f;
		mapCreatures=mapSouls=true;
		customSpellbooks=false;
	}
	// the settings that are not part of the state of the game: the host can also change them if the game is continued
	void changeLobby(ref const LobbySettings settings){
		observers=settings.observers;
		observerChat=settings.observerChat;
		saveReplay=settings.saveReplay;
		anySlot=settings.anySlot;
	}
	bool sameGame(ref const LobbySettings settings)const{ // (only those are different)
		LobbySettings result=this;
		result.changeLobby(settings);
		return result==settings;
	}
	// the settings of a game that is continued from a recording, so that the lobby shows them
	void continueGame(B)(ref GameInit!B gameInit){
		level=minLevel=maxLevel=souls=-1; // (every wizard has its own)
		xpRate=-1.0f;
		static foreach(setting;["gameMode","gameModeParam","friendlyFire","collectAlliedSouls","alwaysGib","mapCreatures","mapSouls",
		                        "alliedVision","revealBlueSouls","botDamageFactor","friendlyDamageFactor","gibChance"])
			mixin(setting~"=gameInit."~setting~";");
		shuffleAltars=shuffleSides=shuffleSlots=randomGods=false;
		customSpellbooks=false;
	}
	void persist(ref Options options){
		options.gameMode=gameMode;
		options.gameModeParam=gameModeParam;
		if(options.synchronizeLevel) options.level=level;
		if(options.synchronizeLevelBounds) options.minLevel=minLevel, options.maxLevel=maxLevel;
		if(options.synchronizeSouls) options.souls=souls;
		if(options.synchronizeXpRate&&xpRate>=0.0f) options.xpRate=xpRate; // (xpRate==-1: up to each player, not a rate of -1)
		options.friendlyFire=friendlyFire;
		options.collectAlliedSouls=collectAlliedSouls;
		options.alwaysGib=alwaysGib;
		options.shuffleAltars=shuffleAltars;
		options.shuffleSides=shuffleSides;
		options.shuffleSlots=shuffleSlots;
		options.mapCreatures=mapCreatures;
		options.mapSouls=mapSouls;
		options.alliedVision=alliedVision;
		options.revealBlueSouls=revealBlueSouls;
		options.randomGods=randomGods;
		options.botDamageFactor=botDamageFactor;
		options.friendlyDamageFactor=friendlyDamageFactor;
		options.gibChance=gibChance;
		options.observerChat=observerChat;
		options.saveReplay=saveReplay;
	}
}
struct LobbyData{
	Array!LobbySlot slots;
	int gameSlots=0; // slots of the game, players who are in a slot after them when the game starts observe it
	int maxSlots=0; // (slots are added after those of the game up to this number, so that there is an open slot for whoever joins)
	Array!char map;
	LobbySettings settings;
	Array!bool altars; // (by slot of the game) whether the side of the slot has an altar on the map: only those get a wizard
	// chosen by the host for all slots (--gods, --NvN): the players cannot change theirs until the host changes one in the lobby
	Array!God gods; // (God.none: up to the player)
	Array!int teams;
	Array!int teamSizes; // (of the teams that the host has chosen, see parseTeamSizes; empty: up to the players)
	Array!char replayDeclined; // (names of the players who do not want their games to be saved by a server: --no-server-replays)
	Array!int sequences; // (by player: the last action of the player that the host performed, see LobbyAction.sequence)
	bool campaignWarlords=false; // (lobby of a campaign mission: CampaignRules.warlords)
	GameId campaignGame; // (the same: GameInit.gameId of the mission)
	// lobby of a campaign mission: side of the map for each slot of the game (otherwise empty). The first slot is the player of the
	// campaign, who is the host and stays there, the others are the other wizards of the map (see campaign.campaignSlots): each belongs
	// to a computer player until another player takes it. If the player of the campaign is gone, another player hosts the lobby and the
	// slot is kept, the mission can only start once the player of the campaign is back (see Lobby.returnToCampaign)
	Array!int campaignSides;
	// lobby of a scenario that was opened from the scenario screen: side of the map for each slot of the game (otherwise empty), see
	// campaign.scenarioSlots. Anyone can have any slot, but the first one has to be taken. The slots in mapWizards (bit mask) get a wizard
	// of the map, as in a campaign: a computer player has it until another player takes it
	Array!int scenarioSides;
	uint mapWizards=0;
	// lobby of a game that is continued from a recording: the frame where it continues (otherwise -1). Each slot of the game is a wizard of
	// the recording, whoever has the slot plays it from now on. Open slots wait for the player who had the wizard (shown in the slot),
	// nobody plays wizards in closed slots, and the slots of wizards who are out of the game are locked
	int continuedFrame=-1;
	// by slot of the game (only if it is continued): the name of its player in the recording, and the player in the lobby who is the same
	// one (-1: not here, unidentified: the recording does not say who it was). Players only take their own slot, unless the host moves
	// them or allows more (LobbySettings.anySlot)
	Array!(Array!char) originalNames;
	Array!int originalPlayers;
	enum unidentified=-2;
	enum chatMessageLimit=512;

	bool campaign()const{ return campaignSides.length!=0; }
	bool continued()const{ return continuedFrame!=-1; }
	bool mayTake(int player,size_t slot)const{ // (continued game)
		if(slot>=min(gameSlots,slots.length,originalPlayers.length)||locked(slot)) return false;
		return settings.anySlot||originalPlayers[slot].among(player,unidentified);
	}
	bool scenario()const{ return scenarioSides.length!=0; }
	bool mapWizard(size_t slot)const{ // (whoever has the slot plays a wizard that the map places)
		if(slot>=min(gameSlots,slots.length)) return false;
		return campaign?slot!=0:scenario&&slot<32&&mapWizards>>slot&1;
	}
	int mapSide(size_t slot)const{ return campaign?campaignSides[slot]:scenarioSides[slot]; } // (campaign or scenario)
	bool mapComputer(size_t slot)const{ return mapWizard(slot)&&slots[slot].type==LobbySlotType.computer; } // (players can take it)

	int slotOf(int player)const{
		foreach(i,ref slot;slots.data)
			if(slot.type==LobbySlotType.human&&slot.player==player) return to!int(i);
		return -1;
	}
	bool godFixed(size_t slot)const{ return slot<gods.length&&gods[slot]!=God.none; }
	bool teamFixed(size_t slot)const{ return slot<teams.length; }
	// what always holds: gods and teams fixed by the host, and after the slots of the game come the occupied slots
	// for observers, followed by one open slot (unless there are maxSlots slots already, or the host does not allow observers),
	// which the host can close; without observers the players in the slots of the game play, without custom spellbooks
	// players who bring their own get a random god
	void applyRules(){
		if(!settings.observers){ // (observers take open slots of the game while there are some)
			foreach(i;gameSlots..slots.length){
				if(slots[i].type!=LobbySlotType.human) continue;
				foreach(j;0..min(gameSlots,slots.length)){
					if(slots[j].type!=LobbySlotType.open&&!mapComputer(j)||locked(j)||continued&&!mayTake(slots[i].player,j)) continue;
					swap(slots[i],slots[j]);
					break;
				}
			}
		}
		foreach(i,ref slot;slots.data){
			if(slot.type==LobbySlotType.computer&&(locked(i)||(campaign||scenario||continued)&&i>=gameSlots)) slot=LobbySlot.init;
			if(slot.type.among(LobbySlotType.open,LobbySlotType.closed)) continue;
			if(!settings.observers&&i<gameSlots) slot.observer=false;
			if(!settings.customSpellbooks&&slot.god==God.none) slot.god=randomGod;
			if(godFixed(i)) slot.god=gods[i];
			if(teamFixed(i)) slot.team=teams[i];
		}
		size_t numSlots=gameSlots;
		bool closed=false; // (the last slot)
		foreach(i;gameSlots..slots.length){
			if(slots[i].type==LobbySlotType.closed) closed=true;
			if(slots[i].type.among(LobbySlotType.open,LobbySlotType.closed)) continue;
			if(i!=numSlots) swap(slots[numSlots],slots[i]);
			numSlots++;
		}
		if(numSlots<(settings.observers?maxSlots:gameSlots)){
			numSlots++;
			if(slots.length<numSlots) slots.length=numSlots;
			slots[numSlots-1]=LobbySlot(closed?LobbySlotType.closed:LobbySlotType.open);
		}
		if(slots.length!=numSlots) slots.length=numSlots;
	}
	// teams chosen by the host (parseTeamSizes): the slots that have an altar get them in order, they stay with the slots until the host
	// changes one in the lobby
	void setTeamSizes(scope const(int)[] sizes){
		teamSizes.assign(sizes);
		updateTeams();
	}
	void updateTeams(){
		teams.length=0;
		if(teamSizes.length){
			teams.length=gameSlots;
			teams.data[]=-1;
			int team=0, numInTeam=0;
			if(!isFfa(teamSizes.data)) foreach(i;0..gameSlots){
				if(locked(i)) continue;
				while(team<teamSizes.length&&numInTeam==teamSizes[team]) team++, numInTeam=0;
				if(team==teamSizes.length) break;
				teams[i]=team;
				numInTeam++;
			}
		}
		applyRules();
	}
	// slots of the game without an altar have a lock instead of their number: they can be open or closed, but get no computer player
	bool locked(size_t slot)const{ return slot<gameSlots&&slot<altars.length&&!altars[slot]; }
	// another number of slots of the game (another map or other teams, altars is already set): the order of the players stays the same,
	// players in slots that are no longer slots of the game get slots for observers, computer players there are removed, and new slots
	// of the game get the first players in slots for observers who did not choose to observe
	void setGameSlots(int numSlots,int maxSlots){
		int oldSlots=min(gameSlots,to!int(slots.length));
		Array!LobbySlot newSlots;
		newSlots.length=numSlots;
		foreach(i;0..min(numSlots,oldSlots)) swap(newSlots[i],slots[i]);
		gameSlots=numSlots;
		int next=oldSlots;
		foreach(i;min(numSlots,oldSlots)..slots.length){
			if(slots[i].type!=LobbySlotType.human) continue;
			while(next<numSlots&&locked(next)) next++;
			if(next<numSlots&&!slots[i].observer) swap(newSlots[next++],slots[i]);
			else newSlots~=move(slots[i]);
		}
		if(slots.length>oldSlots&&slots[slots.length-1].type==LobbySlotType.closed) newSlots~=LobbySlot(LobbySlotType.closed); // (no more observers)
		slots=move(newSlots);
		this.maxSlots=maxSlots;
		applyRules();
	}
	// fewer slots of the game with a team command (altars is already set): they are filled in the order of the lobby by all players who did
	// not choose to observe, and by the computer players if there is room for them, the other players get slots for observers
	void fillGameSlots(int numSlots,int maxSlots){
		Array!LobbySlot newSlots;
		newSlots.length=numSlots;
		int oldSlots=min(gameSlots,to!int(slots.length));
		gameSlots=numSlots;
		int numComputers=0; // (that stay)
		foreach(i;0..numSlots) if(!locked(i)) numComputers++;
		foreach(ref slot;slots.data) if(slot.type==LobbySlotType.human&&!slot.observer) numComputers--;
		int next=0;
		foreach(ref slot;slots.data){
			bool human=slot.type==LobbySlotType.human;
			if(!human&&(slot.type!=LobbySlotType.computer||numComputers--<=0)) continue;
			while(next<numSlots&&locked(next)) next++;
			if(next<numSlots&&!(human&&slot.observer)) swap(newSlots[next++],slot);
			else if(human) newSlots~=move(slot);
		}
		if(slots.length>oldSlots&&slots[slots.length-1].type==LobbySlotType.closed) newSlots~=LobbySlot(LobbySlotType.closed); // (no more observers)
		slots=move(newSlots);
		this.maxSlots=maxSlots;
		applyRules();
	}
	void fixScenarioSettings(){ // (what the scenario needs)
		settings.shuffleAltars=settings.shuffleSides=settings.shuffleSlots=false;
		settings.mapCreatures=settings.mapSouls=true;
		if(gameSlots!=1) return;
		auto level=settings.level, minLevel=settings.minLevel, maxLevel=settings.maxLevel, souls=settings.souls;
		settings.disableMultiplayerSettings(); // (the others only observe a game for one player, see gameInit)
		settings.level=level, settings.minLevel=minLevel, settings.maxLevel=maxLevel, settings.souls=souls;
	}
	bool hasOpenSlot()const{
		foreach(i,ref slot;slots.data) if(slot.type==LobbySlotType.open||mapComputer(i)) return true;
		return false;
	}
	// puts a player into the preferred slot if it is open, otherwise players get the first open slot and observers the last one (-1: none)
	int addPlayer(int player,int preferredSlot,bool observer){
		auto slot=preferredSlot;
		bool available(size_t i){ return slots[i].type==LobbySlotType.open||!observer&&mapComputer(i); }
		if(slot<0||slot>=slots.length||!available(slot)){
			slot=-1;
			foreach(i,ref candidate;slots.data){
				if(!available(i)) continue;
				slot=to!int(i);
				if(!observer) break;
			}
		}
		if(slot==-1) return -1;
		slots[slot]=LobbySlot(LobbySlotType.human,player);
		slots[slot].observer=observer;
		return slot;
	}
	void removePlayer(int player){
		auto slot=slotOf(player);
		if(slot!=-1) slots[slot]=LobbySlot.init;
	}
	// what a player may do (host: this player is the host)
	bool allowed(int player,bool host,ref const LobbyAction action)const{
		if(action.type<LobbyActionType.min||action.type>LobbyActionType.max) return false;
		auto own=slotOf(player);
		if(campaign){ // (the mission gives the teams, gods and settings)
			switch(action.type) with(LobbyActionType){
				case nextGod,nextTeam,setSettings,shuffle,setTeams,openSlots,closeSlots,setComputers,setMap: return false;
				case nextSlotType: return host&&(mapComputer(action.slot)||action.slot>=gameSlots&&action.slot+1==slots.length&&slots[action.slot].type.among(LobbySlotType.open,LobbySlotType.closed));
				case takeSlot:
					if(own<=0||action.slot<0||action.slot>=slots.length||action.slot==own) return false;
					return slots[action.slot].type==LobbySlotType.open||mapComputer(action.slot);
				case swapSlots: if(action.slot<=0||action.otherSlot<=0) return false; break;
				case observe: if(action.slot==0) return false; break;
				default: break;
			}
		}
		if(scenario){ // (the scenario gives the map, the teams, the god of its player and those of the wizards of the map)
			switch(action.type) with(LobbyActionType){
				case nextTeam,setTeams,shuffle,setMap: return false;
				case nextGod: if(mapWizard(action.slot)||godFixed(action.slot)) return false; break;
				case nextSlotType: if(mapWizard(action.slot)) return host&&mapComputer(action.slot); break;
				case takeSlot: if(mapComputer(action.slot)) return own!=-1; break; // (also for observers)
				default: break;
			}
		}
		if(continued){ // (the recording gives the map, teams, gods and settings)
			switch(action.type) with(LobbyActionType){
				case setSettings: if(!settings.sameGame(action.settings)) return false; break;
				case nextGod,nextTeam,setTeams,setMap: return false;
				case nextSlotType: if(locked(action.slot)) return false; break;
				case takeSlot: // (also observers take the wizard of a computer player)
					if(own==-1||action.slot<0||action.slot>=slots.length||action.slot==own||locked(action.slot)) return false;
					if(host) return true;
					if(action.slot>=gameSlots) return slots[action.slot].type==LobbySlotType.open;
					return slots[action.slot].type.among(LobbySlotType.open,LobbySlotType.computer)&&mayTake(player,action.slot);
				case swapSlots: if(locked(action.slot)||locked(action.otherSlot)) return false; break;
				default: break;
			}
		}
		final switch(action.type) with(LobbyActionType){
			case nextGod,nextTeam,toggleReady,takeSlot,nextSlotType,boot:
				if(action.slot<0||action.slot>=slots.length) return false;
				auto type=slots[action.slot].type;
				if(action.type==boot) return host&&type==LobbySlotType.human&&action.slot!=own;
				if(action.type==toggleReady) return action.slot==own;
				bool computer=host&&type==LobbySlotType.computer;
				if(action.type==nextGod) return action.slot==own||computer; // (fixed god: observe or not)
				if(action.type==nextTeam) return action.slot==own&&(host||!teamFixed(own))||computer;
				if(action.type==nextSlotType) return host&&type!=LobbySlotType.human&&(action.slot<gameSlots||action.slot+1==slots.length);
				if(type==LobbySlotType.closed&&!host) return false; // (takeSlot)
				if(type==LobbySlotType.computer&&(own>=gameSlots||locked(own))) return false; // (computer players do not observe)
				return own!=-1&&action.slot!=own&&(host||type!=LobbySlotType.human);
			case chat,emote: return action.text.length&&action.text.length<=chatMessageLimit;
			case start: return host;
			case setSettings,shuffle,setTeams,openSlots,closeSlots,setComputers: return host;
			case swapSlots:
				if(!host||action.slot==action.otherSlot) return false;
				foreach(slot;only(action.slot,action.otherSlot)) if(slot<0||slot>=slots.length) return false;
				bool possible(int from,int to){ return slots[from].type!=LobbySlotType.computer||to<gameSlots&&!locked(to); } // (as takeSlot)
				return possible(action.slot,action.otherSlot)&&possible(action.otherSlot,action.slot);
			case observe:
				if(action.slot<0||action.slot>=slots.length||slots[action.slot].type!=LobbySlotType.human) return false;
				return (host||action.slot==own)&&(settings.observers||slots[action.slot].observer);
			case setMap: return host&&action.text.length&&action.text.length<=chatMessageLimit;
			case propose: return !host&&action.text.length&&action.text.length<=chatMessageLimit;
			case whisper:
				if(action.slot<0||action.slot>=slots.length) return false;
				if(slots[action.slot].type!=LobbySlotType.human||slots[action.slot].player==player) return false;
				return action.text.length&&action.text.length<=chatMessageLimit;
		}
	}
	void apply(int player,bool host,ref const LobbyAction action)in{
		assert(allowed(player,host,action));
	}do{
		switch(action.type) with(LobbyActionType){
			case nextGod: // gods in order, own spellbook (if any), then random; human players observe after the last one
				if(host&&!scenario) gods.length=0;
				auto slot=&slots[action.slot];
				bool human=slot.type==LobbySlotType.human;
				bool custom=human&&slot.customSpellbook&&settings.customSpellbooks&&!godFixed(action.slot);
				if(custom&&!slot.observer&&slot.god==God.max) slot.god=God.none;
				else if(human&&slot.observer){
					slot.observer=false;
					slot.god=randomGod;
				}else if(human&&(godFixed(action.slot)||slot.god==God.max||custom&&slot.god==God.none)){
					if(settings.observers) slot.observer=true;
					else slot.god=randomGod; // (after the last god, a fixed god stays)
				}
				else slot.god=slot.god==God.max?randomGod:slot.god==randomGod||slot.god==God.none?God.persephone:cast(God)(slot.god+1);
				break;
			case nextTeam: // teams in order, then none
				if(host) teams.length=0, teamSizes.length=0;
				auto slot=&slots[action.slot];
				slot.team=slot.team<0?0:slot.team>=2?-1:slot.team+1;
				break;
			case toggleReady:
				auto slot=&slots[action.slot];
				slot.notReady=!slot.notReady;
				if(slot.notReady) slot.ready=false;
				break;
			case takeSlot:
				auto own=slotOf(player);
				if(scenario&&mapComputer(action.slot)) slots[action.slot]=LobbySlot.init; // (the computer player only has the wizard of the map)
				swap(slots[own],slots[action.slot]);
				if(continued){ // (the wizards stay in their slots)
					swap(slots[own].god,slots[action.slot].god);
					swap(slots[own].team,slots[action.slot].team);
					if(action.slot<gameSlots) slots[action.slot].observer=false;
				}
				break;
			case swapSlots:
				auto a=&slots[action.slot], b=&slots[action.otherSlot];
				swap(*a,*b);
				if(a.type==LobbySlotType.human&&b.type==LobbySlotType.human&&(action.slot<gameSlots)!=(action.otherSlot<gameSlots))
					swap(a.observer,b.observer); // (an observer replaces a player)
				if(scenario) foreach(slot;only(action.slot,action.otherSlot)) // (a computer player no longer has the wizard of the map)
					if(slots[slot].type==LobbySlotType.computer&&!mapWizard(slot)&&mapWizard(action.slot^action.otherSlot^slot)){
						slots[slot].name.length=0;
						slots[slot].god=God.none;
					}
				break;
			case observe:
				auto slot=action.slot;
				slots[slot].observer=!slots[slot].observer;
				if(slots[slot].observer){ // (frees its slot of the game if possible)
					if(slot<gameSlots&&slots.length>gameSlots&&slots[slots.length-1].type==LobbySlotType.open) swap(slots[slot],slots[slots.length-1]);
				}else if(slot>=gameSlots||locked(slot)){
					foreach(i;0..min(gameSlots,slots.length)){
						if(slots[i].type!=LobbySlotType.open&&!mapComputer(i)||locked(i)) continue;
						if(continued&&!mayTake(slots[slot].player,i)) continue;
						swap(slots[slot],slots[i]);
						break;
					}
				}
				break;
			case nextSlotType:
				auto slot=&slots[action.slot];
				with(LobbySlotType) final switch(slot.type){
					case open: *slot=LobbySlot(action.slot<gameSlots&&!locked(action.slot)?computer:closed); break;
					case computer:
						if(slot.botType==SideType.shinyBot) slot.botType=SideType.warlordBot; // (keeps its name, god and team)
						else if(mapWizard(action.slot)) slot.botType=SideType.shinyBot; // (players can always take it)
						else *slot=LobbySlot(closed);
						break;
					case closed: *slot=LobbySlot(open); break;
					case human: break;
				}
				break;
			case setSettings:
				if(continued) settings.changeLobby(action.settings); // (see allowed)
				else settings=settings.changedTo(action.settings);
				if(scenario) fixScenarioSettings();
				break;
			case shuffle: // (slots of the game that are not closed and have an altar, the teams stay with the slots: they are usually given by the map)
				import std.random: uniform;
				Array!int shuffled;
				foreach(i;0..min(gameSlots,slots.length))
					if(slots[i].type!=LobbySlotType.closed&&!locked(i)) shuffled~=to!int(i);
				foreach_reverse(k;1..shuffled.length){
					auto a=shuffled[k], b=shuffled[uniform!"[]"(0,k)];
					if(a==b) continue;
					swap(slots[a],slots[b]);
					swap(slots[a].team,slots[b].team);
				}
				break;
			case setTeams: setTeamSizes(action.teamSizes.data); break;
			case openSlots,closeSlots:
				auto from=action.type==openSlots?LobbySlotType.closed:LobbySlotType.open, to=action.type==openSlots?LobbySlotType.open:LobbySlotType.closed;
				foreach(ref slot;slots.data[0..min(gameSlots,$)]) if(slot.type==from) slot.type=to;
				break;
			case setComputers: // (added to the open slots in order, removed from the last slots)
				int left=action.numComputers;
				foreach(i,ref slot;slots.data[0..min(gameSlots,$)]) if(slot.type==LobbySlotType.computer&&left!=-1&&!mapWizard(i)){
					if(left) left--;
					else slot=LobbySlot.init;
				}
				foreach(i;0..min(gameSlots,slots.length)){
					if(!left) break;
					if(slots[i].type!=LobbySlotType.open||locked(i)) continue;
					slots[i]=LobbySlot(LobbySlotType.computer);
					if(left!=-1) left--;
				}
				if(action.botType!=-1)
					foreach(ref slot;slots.data) if(slot.type==LobbySlotType.computer) slot.botType=cast(SideType)action.botType;
				break;
			default: break; // (not about the state)
		}
		applyRules();
	}
}
// the lobby as shown to a player
struct LobbyView{
	const(LobbyData)* data;
	int me=-1; // (player id)
	bool isHost=false;
	bool canStart=false;
	string mapFilename; // local file of the map, if any (for its preview)
	bool allowed(ref const LobbyAction action)const{ return data&&data.allowed(me,isHost,action); }
}

// god of a spellbook, as shown in the lobby
God lobbyGod(ref Settings settings){
	if(settings.randomGod) return randomGod;
	foreach(god;God.persephone..God.max+1)
		if(settings.spellbook==defaultSpells[god]) return cast(God)god;
	return God.none;
}

// god whose spells the spellbook has (God.none: of several gods)
God spellbookGod(B)(ref Spellbook!B spellbook){
	foreach(god;God.persephone..God.max+1)
		if(spellbook.spells.data.all!((ref info)=>defaultSpells[god].canFind!((ref spec)=>spec.tag==info.spell.tag))) return cast(God)god;
	return God.none;
}

// sides that have an altar on the map (bit mask, sides that are out of range count as side 31)
uint altarSides(ref NTTs ntts){
	import nttData: bldgs, altarBaseTags;
	uint result=0;
	foreach(ref structure;ntts.structures){
		auto side=structure.side;
		if(side<0||side>=32) side=31;
		auto bldg=structure.tag in bldgs; // (as SacBuilding.isAltar)
		if(bldg&&bldg.header.numComponents>=1&&altarBaseTags.canFind(bldg.components[0].tag)) result|=1u<<side;
	}
	return result;
}
// the sides and entities of a map, without loading it
void readMapSides(string map,out Side[] sides,out NTTs entities,Levl* levl=null){
	ubyte[] sidsData, nttsData, levlData;
	if(isScpFilename(map)){
		import wadmanager: WadManager;
		static void handle(ubyte[] data,string name,ubyte[]* sidsData,ubyte[]* nttsData,ubyte[]* levlData){
			if(name.endsWith(".SIDS")&&!*sidsData) *sidsData=data;
			if(name.endsWith(".NTTS")&&!*nttsData) *nttsData=data;
			if(name.endsWith(".LEVL")&&!*levlData) *levlData=data;
		}
		auto wads=new WadManager; // (only used to read the index, the map's files are not registered)
		wads.indexWAD!(handle,0,false)(map,"`_altars",&sidsData,&nttsData,&levlData);
	}else if(map.endsWith(".HMAP")){
		auto base=map[0..$-".HMAP".length];
		sidsData=readFile(base~".SIDS");
		nttsData=readFile(base~".NTTS");
		if(levl) levlData=readFile(base~".LEVL");
	}
	enforce(sidsData.length&&nttsData.length,"no sides or entities");
	entities=parseNTTs(nttsData);
	sides=parseSids(sidsData);
	if(!levl) return;
	import levl: parseLevl;
	enforce(levlData.length,"no level data");
	*levl=parseLevl(levlData);
}
// whether the slots of the game get an altar on the map, as in the game initialization before shuffling
// (all slots in scenarios, or if the map cannot be read)
void findAltars(B)(ref Array!bool altars,int numSlots,ref Options options){
	altars.length=numSlots;
	altars.data[]=true;
	if(options.gameMode==GameMode.scenario||!options.map.length) return;
	if(!isScpFilename(options.map)&&!options.map.endsWith(".HMAP")) return;
	try{
		Side[] mapSides;
		NTTs entities;
		readMapSides(options.map,mapSides,entities);
		auto sides=new Sides!B(mapSides);
		auto withAltar=altarSides(entities);
		foreach(i;0..numSlots){
			auto side=sides.multiplayerSide(i<options.sides.length?options.sides[i]:i);
			altars[i]=0<=side&&side<32&&!!(withAltar&1u<<side);
		}
	}catch(Exception e){
		stderr.writeln("warning: failed to find the altars of the map (",e.msg,")");
		altars.data[]=true;
	}
}

enum maxMapSlots=32; // (sides)
// game slots implied by a map's altars: the last slot with an altar plus one (slots between altars stay, locked); -1 if unknown
int gameSlotsFromAltars(const(bool)[] altars){
	int numSlots=0;
	foreach(i,a;altars) if(a) numSlots=to!int(i)+1;
	return numSlots>0&&numSlots<maxMapSlots?numSlots:-1;
}
// local file of the host's map by content hash: the current local map, the host's path with local separators, or
// maps/<file name>. Returns the path of the best candidate (matching hash first) and its hash in localHash (0: none found).
string findLocalMap(string currentMap,string hostMap,int hostHash,out int localHash){
	localHash=0;
	import std.file: exists;
	import std.path: baseName, buildPath;
	version(Windows){ auto localHostMap=hostMap; }else{ auto localHostMap=hostMap.replace("\\","/"); }
	string[] candidates;
	foreach(candidate;[currentMap,localHostMap,buildPath("maps",baseName(localHostMap))])
		if(candidate.length&&!candidates.canFind(candidate)) candidates~=candidate;
	string best;
	bool haveHash=false;
	foreach(candidate;candidates){
		if(!exists(candidate)) continue;
		auto hash=mapFileHash(candidate);
		if(!haveHash){ best=candidate; localHash=hash; haveHash=true; }
		if(hash==hostHash){ localHash=hash; return candidate; }
	}
	return best;
}

// maps that the host can choose in the lobby: those of --map-list, else those directly in the folder maps (as the original), by name
// scenarios of the original (Maps/Scenario/*.scp, the folder found in maps/ ignoring case), for the scenario screen of the main menu
string[] scenarioMaps(){
	import std.file: dirEntries, SpanMode, exists, isDir;
	import std.path: baseName;
	import std.uni: toLower;
	string[] maps;
	try{
		if(exists("maps")&&isDir("maps")){
			foreach(folder;dirEntries("maps",SpanMode.shallow)){
				if(!folder.isDir||folder.name.baseName.toLower!="scenario") continue;
				foreach(entry;dirEntries(folder.name,SpanMode.shallow))
					if(entry.isFile&&isScpFilename(entry.name)) maps~=entry.name;
			}
		}
	}catch(Exception e){}
	maps.sort!((a,b)=>a.baseName.toLower<b.baseName.toLower);
	return maps;
}
// what the scenario screen shows about a map (Sacrifice.exe 0x4a5300): the number of players and the tileset (valid: the map could be read)
struct MapInfo{
	bool valid=false;
	int maxPlayers=0; // (sides with a multiplayer assignment)
	char[4] tileset="\0\0\0\0"; // (as the original prints it, e.g. "ethr")
	string author, description; // (ENGL.LANG/AUTH.TEXT and DESC.TEXT of the map, if any)
}
MapInfo readMapInfo(string map){
	MapInfo result;
	if(!isScpFilename(map)) return result;
	try{
		import wadmanager: WadManager;
		import levl: parseLevl;
		ubyte[] sidsData, levlData, authData, descData;
		static void handle(ubyte[] data,string name,ubyte[]* sidsData,ubyte[]* levlData,ubyte[]* authData,ubyte[]* descData){
			if(name.endsWith(".SIDS")&&!*sidsData) *sidsData=data;
			if(name.endsWith(".LEVL")&&!*levlData) *levlData=data;
			import std.path: baseName, dirName;
			if(name.dirName.baseName=="ENGL.LANG"){
				if(name.baseName=="AUTH.TEXT"&&!*authData) *authData=data;
				if(name.baseName=="DESC.TEXT"&&!*descData) *descData=data;
			}
		}
		{ // (any file can be in the folder: the index is only read from a file that looks like a WAD)
			import std.file: getSize;
			auto header=File(map,"rb").rawRead(new ubyte[](12));
			enforce(header.length==12&&header[0..4]==cast(const(ubyte)[])"WAD>","not a WAD file");
			enforce(parseLE(header[4..8])<getSize(map),"bad index offset");
		}
		auto wads=new WadManager; // (only used to read the index, the map's files are not registered)
		wads.indexWAD!(handle,0,false)(map,"`_mapinfo",&sidsData,&levlData,&authData,&descData);
		enforce(sidsData.length&&levlData.length,"no sides or level data");
		foreach(ref side;parseSids(sidsData))
			result.maxPlayers=max(result.maxPlayers,cast(int)(side.assignment&PlayerAssignment.multiplayerMask));
		auto levl=parseLevl(levlData);
		foreach(i;0..4) result.tileset[i]=levl.retroTileset[3-i]; // (stored reversed)
		import text_: parseText;
		if(authData.length) result.author=parseText(authData).strip;
		if(descData.length) result.description=parseText(descData).strip;
		result.valid=true;
		import maplanguage: localizedMap;
		import nttData: shownTextFolder;
		if(auto localized=localizedMap(map,shownTextFolder)) if(localized!=map){
			auto info=readMapInfo(localized);
			if(info.author.length) result.author=info.author;
			if(info.description.length) result.description=info.description;
		}
	}catch(Exception e){
		stderr.writeln("warning: failed to read the map ",map," (",e.msg,")");
	}
	return result;
}
string[] lobbyMaps(ref Options options){
	if(options.mapList.length) return options.mapList;
	import std.file: dirEntries, SpanMode, exists, isDir;
	import std.path: baseName;
	string[] maps;
	try{
		if(exists("maps")&&isDir("maps"))
			foreach(entry;dirEntries("maps","*.{scp,SCP}",SpanMode.shallow)) maps~=entry.name;
	}catch(Exception e){}
	maps.sort!((a,b)=>a.baseName<b.baseName);
	return maps;
}
// number of players of a map from its name, "(n) name" (-1: not given)
int mapPlayers(const(char)[] name){
	if(!name.startsWith("(")) return -1;
	auto close=name.indexOf(')');
	if(close<2) return -1;
	foreach(c;name[1..close]) if(c<'0'||c>'9') return -1;
	try return to!int(name[1..close]);
	catch(Exception e) return -1;
}
const(char)[] mapNameWithoutPlayers(const(char)[] name){ return mapPlayers(name)==-1?name:name[name.indexOf(')')+1..$].stripLeft; }
// number of players that a map should have: from the teams (/1v1, --1v1 etc.), else the players that do not observe, else the slots of the game
int wantedMapPlayers(ref const LobbyData data){
	int numPlayers=numTeamPlayers(data.teamSizes.data);
	if(!numPlayers) foreach(i;0..min(data.gameSlots,data.slots.length)) if(data.slots[i].playing) numPlayers++;
	if(!numPlayers) numPlayers=data.gameSlots;
	return numPlayers;
}

// unique id of a new game: UUID version 7 (milliseconds since 1970 in the first 48 bits, then random bits)
GameId newGameId(){
	import std.datetime: Clock, SysTime, UTC;
	import std.random: Mt19937_64, unpredictableSeed;
	ulong milliseconds=(Clock.currTime(UTC())-SysTime.fromUnixTime(0,UTC())).total!"msecs";
	auto rng=Mt19937_64(unpredictableSeed!ulong);
	ulong[2] random;
	foreach(ref r;random){ r=rng.front; rng.popFront(); }
	GameId id;
	foreach(i;0..6) id[i]=cast(ubyte)(milliseconds>>(8*(5-i)));
	foreach(i;6..16) id[i]=cast(ubyte)(random[i/8]>>(8*(i%8)));
	id[6]=0x70|(id[6]&0x0f); // version 7
	id[8]=0x80|(id[8]&0x3f); // variant
	return id;
}
string gameIdString(ref const GameId id){
	import std.uuid: UUID;
	return UUID(id).toString();
}

// game initialization from the lobby, playerSettings gives the settings of a human player
// a slot only gets a wizard if the map has an altar for its side
GameInit!B gameInit(B)(SacMap!B map,Sides!B sides_,ref const LobbyData lobby,scope Settings delegate(int player) playerSettings,ref Options options){
	GameInit!B gameInit;
	gameInit.gameId=lobby.campaign?lobby.campaignGame:newGameId();
	auto numSlots=lobby.gameSlots;
	auto slots=lobby.slots.data[0..numSlots];
	gameInit.slots=new GameInit!B.Slot[](numSlots);
	bool scenario=lobby.settings.gameMode==GameMode.scenario; // (not in the options of a player who took over from the host)
	auto sides=lobby.scenario?lobby.scenarioSides.data.dup:scenario?
		iota(numSlots).map!(i=>sides_.scenarioSide(i)).array:
		iota(numSlots).map!(i=>sides_.multiplayerSide(i)).array;
	auto teams=(-1).repeat(numSlots).array;
	if(!scenario){
		foreach(i,ref slot;slots)
			teams[i]=slot.playing?slot.team:lobby.teamFixed(i)?lobby.teams[i]:-1;
	}
	if(options.shuffleAltars&&!lobby.scenario){
		import std.random: randomShuffle;
		randomShuffle(sides);
	}
	if(options.shuffleTeams){
		import std.random: randomShuffle;
		randomShuffle(teams);
	}
	if(lobby.settings.shuffleSides){ // (random altar, also --shuffle-sides)
		import std.random: randomShuffle;
		randomShuffle(zip(sides,teams));
	}
	if(!lobby.scenario) foreach(i,side;options.sides)
		if(i<sides.length) sides[i]=scenario?sides_.scenarioSide(side):sides_.multiplayerSide(side);
	auto altarSides=.altarSides(map.ntts);
	void placeWizard(int slot,ref Settings settings,God god,bool computer,SideType botType=SideType.shinyBot){
		import std.random: uniform;
		auto side=sides[slot];
		if(!scenario&&!(0<=side&&side<32&&altarSides&1<<side))
			return; // (state.placeWizard silently skips wizards whose side has no altar)
		char[4] tag=settings.wizard[0..4];
		if(options.randomWizards){
			import nttData:wizards;
			tag=cast(char[4])wizards[uniform!"[)"(0,$)];
		}
		auto name=settings.name;
		with(lobby.settings){ // (chosen by the host, unless they are up to each player)
			if(level!=-1) settings.level=level;
			if(souls!=-1) settings.souls=souls;
			if(minLevel!=-1) settings.minLevel=minLevel;
			if(maxLevel!=-1) settings.maxLevel=maxLevel;
			if(xpRate>=0.0f) settings.xpRate=xpRate;
		}
		auto level=settings.level;
		auto souls=settings.souls;
		float experience=0.0f;
		auto minLevel=settings.minLevel;
		auto maxLevel=settings.maxLevel;
		auto xpRate=settings.xpRate;
		auto spells=settings.spellbook;
		if(!computer){
			if(god==randomGod||lobby.settings.randomGods) spells=defaultSpells[uniform!"[]"(1,5)];
			else if(god!=God.none) spells=defaultSpells[god];
			else if(settings.customSpellbook.length) spells=settings.customSpellbook;
			if(options.randomSpellbooks) spells=randomSpells();
			god=God.none;
		}
		if(lobby.godFixed(slot)) god=lobby.gods[slot];
		if(god!=God.none) spells=defaultSpells[god==randomGod?cast(God)uniform!"[]"(1,5):god];
		auto spellbook=getSpellbook!B(spells);
		import nttData:WizardTag;
		assert(gameInit.slots[slot]==GameInit!B.Slot(-1));
		int wizardIndex=cast(int)gameInit.wizards.length;
		gameInit.slots[slot]=GameInit!B.Slot(wizardIndex);
		gameInit.slots[slot].sideType=computer?botType:SideType.human;
		gameInit.wizards~=GameInit!B.Wizard(to!WizardTag(tag),name,side,level,souls,experience,minLevel,maxLevel,xpRate,spellbook);
	}
	foreach(i,ref slot;slots){
		if(lobby.mapWizard(i)){ // (a wizard of the map: a player who observes leaves it to the computer)
			auto human=slot.type==LobbySlotType.human&&!slot.observer;
			gameInit.slots[i].mapSide=lobby.mapSide(i);
			gameInit.slots[i].sideType=human?SideType.human:slot.botType;
			if(human) gameInit.slots[i].mapName=playerSettings(slot.player).name;
			continue;
		}
		if(!slot.playing) continue;
		if(slot.type==LobbySlotType.human){
			auto settings=playerSettings(slot.player);
			placeWizard(to!int(i),settings,slot.god,false);
		}else{
			import std.random: uniform;
			import nttData: wizards, randomWizardName;
			auto botSettings=options.settings;
			botSettings.name=slot.name.length?slot.name.data.idup:randomWizardName(); // (once, when the game starts)
			botSettings.wizard=cast(char[4])wizards[uniform!"[)"(0,$)];
			placeWizard(to!int(i),botSettings,slot.god==God.none?randomGod:slot.god,true,slot.botType);
		}
	}
	auto damageFactors=1.0f.repeat(numSlots).array;
	foreach(i,f;options.damageFactors)
		if(i<numSlots) damageFactors[i]=f;
	foreach(i,ref slot;slots)
		if(slot.type==LobbySlotType.computer) damageFactors[i]*=slot.damageFactor;
	if(options.shuffleSlots&&!lobby.scenario){
		import std.random: randomShuffle;
		randomShuffle(zip(gameInit.slots,teams,damageFactors));
	}
	gameInit.damageFactors=damageFactors;
	if(!scenario){
		foreach(i;0..numSlots){
			foreach(j;i+1..numSlots){
				int wi=gameInit.slots[i].wizardIndex, wj=gameInit.slots[j].wizardIndex;
				if(wi==-1||wj==-1) continue;
				int s=gameInit.wizards[wi].side, t=gameInit.wizards[wj].side;
				if(s==-1||t==-1) continue;
				assert(s!=t);
				int x=teams[i], y=teams[j];
				auto stance=x!=-1&&y!=-1&&x==y?Stance.ally:Stance.enemy;
				gameInit.stanceSettings~=GameInit!B.StanceSetting(s,t,stance);
				gameInit.stanceSettings~=GameInit!B.StanceSetting(t,s,stance);
			}
		}
		if(options.mirrorMatch){
			int[int] teamLoc;
			int[][] teamIndex;
			foreach(slot;0..numSlots) if(teams[slot]!=-1){
				if(teams[slot]!in teamLoc){
					teamLoc[teams[slot]]=cast(int)teamIndex.length;
					teamIndex~=[[]];
				}
				teamIndex[teamLoc[teams[slot]]]~=slot;
			}
			foreach(slot;0..numSlots) if(teams[slot]<0) teamIndex~=[slot];
			teamIndex.sort!("a.length > b.length",SwapStrategy.stable);
			foreach(t;teamIndex[1..$]){
				foreach(i;0..t.length){
					void copyWizard(T)(ref T a,ref T b){
						if(options.randomWizards) a.tag=b.tag;
						a.spellbook=b.spellbook;
					}
					auto w1=gameInit.slots[t[i]].wizardIndex, w2=gameInit.slots[teamIndex[0][i]].wizardIndex;
					if(w1!=-1&&w2!=-1) copyWizard(gameInit.wizards[w1],gameInit.wizards[w2]);
				}
			}
		}
	}
	// (settings that the lobby has are chosen by the host there)
	gameInit.gameMode=lobby.settings.gameMode;
	gameInit.gameModeParam=lobby.settings.gameModeParam;
	gameInit.replicateCreatures=options.replicateCreatures;
	gameInit.protectManafounts=options.protectManafounts;
	gameInit.terrainSineWave=options.terrainSineWave;
	gameInit.mapWizards=options.mapWizards;
	gameInit.mapCreatures=lobby.settings.mapCreatures;
	gameInit.mapSouls=lobby.settings.mapSouls;
	gameInit.fogOfWar=options.fogOfWar;
	gameInit.fogOfWar3d=options.fogOfWar3d;
	gameInit.alliedVision=lobby.settings.alliedVision;
	gameInit.alliedBeamVision=options.alliedBeamVision;
	gameInit.collectAlliedSouls=lobby.settings.collectAlliedSouls;
	gameInit.friendlyFire=lobby.settings.friendlyFire;
	gameInit.damageFactor=options.damageFactor;
	gameInit.botDamageFactor=lobby.settings.botDamageFactor;
	gameInit.friendlyDamageFactor=lobby.settings.friendlyDamageFactor;
	gameInit.gibChance=lobby.settings.gibChance;
	gameInit.alwaysGib=lobby.settings.alwaysGib;
	gameInit.revealBlueSouls=lobby.settings.revealBlueSouls;
	gameInit.dimUnexplored=options.dimUnexplored;
	gameInit.randomCreatureScale=options.randomCreatureScale;
	gameInit.enableDropSoul=options.enableDropSoul;
	gameInit.targetDroppedSouls=options.targetDroppedSouls;
	gameInit.charmNeutralCreatures=options.charmNeutralCreatures;
	gameInit.enableParticles=options.enableParticles;
	gameInit.greenAllySouls=options.greenAllySouls;
	gameInit.fasterStandupTimes=options.fasterStandupTimes;
	gameInit.fasterCastingTimes=options.fasterCastingTimes;
	gameInit.blindOnShield=options.blindOnShield;
	gameInit.terrainScars=options.terrainScars;
	gameInit.alwaysOnMinimap=options.alwaysOnMinimap;
	gameInit.betaPatchBots=options.betaPatchBots;
	gameInit.aiSides=options.aiSides;
	if(gameInit.greenAllySouls){
		foreach(ref slot;slots)
			if(slot.type==LobbySlotType.human&&!slot.observer&&playerSettings(slot.player).refuseGreenSouls)
				gameInit.greenAllySouls=false;
	}
	if(scenario&&(numSlots==1||lobby.campaign)) gameInit.disableMultiplayerSettings();
	return gameInit;
}

// "Play From Here" in the menu of a replay: the next game that this player creates (local, TCP/IP, LAN or Internet) continues the recording
// from the state that the replay shows, however it got there
final class Continuation(B){
	Recording!B recording;
	int frame;
	static bool possible(GameState!B gameState){ // (somebody can still play)
		if(!gameState||gameState.current.trig.missionEnded) return false;
		auto state=gameState.current;
		foreach(ref slot;gameState.slots.data){
			auto side=slot.controlledSide;
			if(!(0<=side&&side<32)||state.isDefeated(side)||state.isVictorious(side)) continue;
			if(state.isValidTarget(slot.wizard,TargetType.creature)) return true;
		}
		return false;
	}
	this(Recording!B recording,GameState!B gameState){
		this.recording=recording;
		frame=gameState.current.frame;
		auto state=new ObjectState!B(recording.map,recording.sides,recording.proximity,recording.pathFinder,recording.triggers);
		state.copyFrom(gameState.current);
		recording.core~=state; // (key frame, so that nothing is simulated again, see Lobby.simulateRecording)
	}
}

enum LobbyState{
	empty,
	initialized,
	offline,
	connected,
	synched,
	commitHashReady,
	incompatibleVersion,
	readyToLoad,
	waitingForClients,
	readyToStart,
}

// why a player is out of the lobby before the game has started (see showLobbyClosed)
enum LobbyClosed{
	no,
	hostQuit,
	booted, // by the host
	dropped, // the connection of this player was lost
}

class Lobby(B){
	LobbyState state;
	this(){}
	Network!B network=null;
	int slot;
	bool isHost(){ return !network||network.isHost; }
	Recording!B playback=null;
	Recording!B toContinue=null;
	ObjectState!B startState=null; // (see Recording.start)
	Continuation!B continuation=null; // (only used if this player hosts the game, on a server this is not known before it is connected)

	SacMap!B map;
	ubyte[] mapData;
	Sides!B sides;
	Proximity!B proximity;
	PathFinder!B pathFinder;
	Triggers!B triggers;

	GameState!B gameState;
	GameInit!B gameInit;
	import campaign: CampaignSession, CampaignSlot, campaignSlots, scenarioSlots;
	// the game is a mission of this campaign (this player is the player of the campaign, and the host unless it was gone, see returnToCampaign)
	CampaignSession campaign=null;
	void delegate(CampaignSession campaign) onReturnToCampaign=null;
	Recording!B recording=null;

	bool hasSlot;
	int wizId;
	Controller!B controller;

	void initialize(int slot,ref Options options)in{
		assert(state==LobbyState.empty);
	}do{
		this.slot=slot;
		state=LobbyState.initialized;
	}

	// the key that identifies this player to the others and in recordings (the same as for the account on a server). Local games do not
	// create one
	private KeyPair loadIdentity(ref Options options,bool create){
		import std.file: exists;
		KeyPair identity;
		options.publicKey=null;
		try if(create||exists(options.playerKey)){
			identity=KeyPair.fromFile(options.playerKey);
			options.publicKey=keyToText(identity.publicKey);
		}catch(Exception e) stderr.writeln("warning: no key that identifies this player: ",e.msg);
		return identity;
	}
	import secure: KeyPair, keyToText;
	private void createNetwork(ref Options options)in{
		assert(!network);
	}do{
		network=new Network!B(options);
		network.identityKey=loadIdentity(options,true).secretKey;
		auto lobbyOptions=&options; // (those of the game, they outlive the lobby)
		network.onHostChanged=(){ hostChanged(*lobbyOptions); };
	}

	import core.time: MonoTime, msecs, seconds;
	MonoTime nextJoinAttempt; // (MonoTime.init: attempt immediately)
	enum joinRetryInterval=200.msecs;

	import zerotier: ZerotierConnector;
	// shared by all lobbies: the ZeroTier node and network connection live until the process exits
	static ZerotierConnector zerotier;
	static bool stepZerotier(ref Options options){
		if(!options.zerotierNetwork||zerotier.ready) return true;
		zerotier.identityFolder=options.zerotierIdentity;
		zerotier.netId=options.zerotierNetwork;
		version(WebAssembly) zerotier.relay=options.zerotierRelay;
		return zerotier.step();
	}

	// --delay-start (for easier recording): count down once per second before connecting
	int delayStartLeft=-1; // (-1: not initialized yet)
	MonoTime nextDelayStartTick;
	bool waitDelayStart(ref Options options){
		if(delayStartLeft==-1) delayStartLeft=max(0,options.delayStart);
		auto now=MonoTime.currTime;
		if(now<nextDelayStartTick) return true;
		if(!delayStartLeft) return false;
		writeln(delayStartLeft);
		delayStartLeft--;
		nextDelayStartTick=now+1.seconds;
		return true;
	}

	import internet: ServerLogin;
	ServerLogin serverLogin; // (with a ticket: a game of a dedicated server instead of the address joinIP)
	// does not block, can be called each frame until it returns true
	bool tryConnect(ref Options options)in{
		assert(state==LobbyState.initialized);
	}do{
		bool useZerotier=!!options.zerotierNetwork;
		if(useZerotier&&(options.host||options.joinIP!="")&&!stepZerotier(options)) return false;
		if(waitDelayStart(options)) return false;
		if(options.host){
			if(!network) createNetwork(options);
			if(options.continueFilename!=""||options.playbackFilename!=""&&options.continueFrame)
				network.acceptingNewConnections=false;
			network.hostGame(options.settings,useZerotier);
			state=LobbyState.connected;
			return true;
		}
		if(options.joinIP!=""){
			auto now=MonoTime.currTime;
			if(now<nextJoinAttempt) return false;
			nextJoinAttempt=now+joinRetryInterval;
			if(!network) createNetwork(options);
			auto result=serverLogin.ticket.length?
				network.joinGame(serverLogin.host,serverLogin.port,options.settings,serverLogin.useZerotier,&serverLogin):
				network.joinGame(options.joinIP,listeningPort,options.settings,useZerotier);
			if(result) state=LobbyState.connected;
			return result;
		}
		loadIdentity(options,false);
		state=LobbyState.offline;
		return true;
	}

	bool canPlayRecording(){ return state==LobbyState.offline && !playback && !toContinue; }
	void initializePlayback(Recording!B recording,int frame,ref Options options)in{
		assert(canPlayRecording);
	}do{
		if(frame<0){
			frame=max(0,to!int(recording.commands.length)+frame);
			options.continueFrame=frame;
		}
		if(recording.start&&frame<recording.start.frame) options.continueFrame=frame=recording.start.frame;
		startState=recording.start;
		playback=recording;
		enforce(isScpFilename(playback.mapName)||playback.mapName.endsWith(".HMAP"));
		options.map=playback.mapName;
		slot=-1;
		map=playback.map;
		sides=playback.sides;
		proximity=playback.proximity;
		pathFinder=playback.pathFinder;
		triggers=playback.triggers;
		options.mapHash=map.crc32;
		enum supportRollback=false;
		gameState=new GameState!B(map,sides,proximity,pathFinder,triggers,supportRollback);
		gameState.commands=playback.commands;
		if(gameState.commands.length<frame+1) gameState.commands.length=frame+1;
		gameState.initMap();
	}

	bool canContinue(){ return state.among(LobbyState.offline, LobbyState.connected, LobbyState.synched) && isHost && !toContinue && !playback; }
	void continueGame(Recording!B recording,int frame,ref Options options)in{
		assert(canContinue);
	}do{
		toContinue=recording;
		startState=recording.start;
		if(startState&&toContinue.commands.length<=startState.frame) toContinue.commands.length=startState.frame+1;
		if(frame!=-1){
			if(frame<0){
				frame=max(0,to!int(toContinue.commands.length)+frame);
				options.continueFrame=frame;
			}
			if(startState&&frame<startState.frame) options.continueFrame=frame=startState.frame;
			toContinue.commands.length=frame;
			toContinue.commands~=Array!(Command!B)();
		}else{
			if(toContinue.commands[$-1].length) toContinue.commands~=Array!(Command!B)();
			frame=max(0,to!int(toContinue.commands.length)-1);
			options.continueFrame=frame;
		}
		options.map=toContinue.map.path; // (the file that was found for the map of the recording)
		if(network){
			if(continuation) network.updateSetting!"map"(options.map); // (on a server the name can be different from the options)
			else network.hostSettings=options.settings;
		}
		options.numSlots=to!int(toContinue.gameInit.slots.length);
		map=toContinue.map;
		sides=toContinue.sides;
		proximity=toContinue.proximity;
		pathFinder=toContinue.pathFinder;
		triggers=toContinue.triggers;
		options.mapHash=map.crc32;
		if(slot!=-1&&!options.slotGiven&&!lobbyShown(options)){ // (the lobby finds the slot itself, see updateOriginalPlayers)
			static struct Seat{ int side=-1; bool human=false; string name; }
			auto seats=new Seat[](options.numSlots);
			foreach(i,ref seat;seats){
				auto info=&toContinue.gameInit.slots[i];
				seat=Seat(info.mapSide,info.sideType==SideType.human,info.mapName);
				if(0<=info.wizardIndex&&info.wizardIndex<toContinue.gameInit.wizards.length){
					auto wizard=&toContinue.gameInit.wizards[info.wizardIndex];
					seat.side=wizard.side;
					if(wizard.name.length) seat.name=wizard.name;
				}
			}
			// (the recording can be from a continued game, where players took other wizards, see takeContinuedSeats)
			foreach(ref commands;toContinue.commands.data) foreach(ref command;commands.data){
				if(!command.type.among(CommandType.setSideType,CommandType.setWizardName)) continue;
				foreach(ref seat;seats){
					if(seat.side==-1||seat.side!=command.side) continue;
					if(command.type==CommandType.setWizardName) seat.name=command.chatMessage.content.title.data.idup;
					else if(command.sideType==SideType.human) seat.human=true; // (a computer player may only replace a player who has dropped)
				}
			}
			bool isOwn(int i){ return seats[i].side!=-1&&seats[i].human&&seats[i].name==options.name; } // (-1: no wizard in this slot)
			auto own=iota(options.numSlots).filter!isOwn;
			if(!own.empty) slot=own.front;
			else writeln("continue: no player '",options.name,"' in the recording, using slot ",slot," (see --name and --slot)");
		}
	}

	private void continueReplay(ref Options options){
		options.continueFrame=continuation.frame;
		continueGame(continuation.recording,continuation.frame,options);
	}

	bool trySynch(){
		network.update(controller); // (may be null)
		bool result=network.synched;
		if(result||network.isHost) state=LobbyState.synched;
		return result;
	}

	void updateSettings(ref Options options)in{
		assert(network&&isHost);
	}do{
		if(options.synchronizeObserverChat) network.synchronizeSetting!"observerChat"();

		if(options.synchronizeLevel) network.synchronizeSetting!"level"();
		if(options.synchronizeSouls) network.synchronizeSetting!"souls"();

		if(options.synchronizeLevelBounds){
			network.synchronizeSetting!"minLevel"();
			network.synchronizeSetting!"maxLevel"();
		}
		if(options.synchronizeXpRate) network.synchronizeSetting!"xpRate"();

		network.synchronizeSetting!"pauseOnDrop"();
		network.synchronizeSetting!"botOnDrop"();
	}

	bool synchronizeSettings(ref Options options)in{
		assert(!!network);
		with(LobbyState) assert(state.among(synched,commitHashReady,waitingForClients,readyToLoad,readyToStart));
	}do{
		//writeln(10);
		if(state<LobbyState.commitHashReady){
			if(isHost) hashMap(options);
			network.updateSetting!"mapHash"(options.mapHash);
			network.updateStatus(PlayerStatus.commitHashReady);
			state=LobbyState.commitHashReady;
		}
		//writeln(20);
		if(state==LobbyState.commitHashReady){
			if(!network.isHost){
				network.update(controller); // (may be null)
				if(!network.hostCommitHashReady)
					return false;
				if(network.hostSettings.commit!=options.commit){
					writeln("incompatible version #");
					writeln("host is using version ",network.hostSettings.commit);
					network.disconnectPlayer(network.host,null);
					state=LobbyState.incompatibleVersion;
					return false;
				}
			}
			state=LobbyState.readyToLoad;
		}
		//writeln(30);
		if(!network.mapHashed){
			if(!network.isHost){
				if(!network.waitingOnData&&!network.hasMapData){
					auto mapName=network.hostSettings.map;
					network.updateSetting!"map"(mapName);
					int localHash=0;
					auto localMap=findLocalMap(options.map,mapName,network.hostSettings.mapHash,localHash);
					if(localMap) options.map=localMap; // (local file of this map, if one was found)
					options.mapHash=localHash; // (0 when none found: never advertise a stale hash from another map or lobby)
					network.updateSetting!"mapHash"(options.mapHash);
					network.updateStatus(PlayerStatus.mapHashed);
				}
			}else{
				network.mapData.length=mapData.length;
				network.mapData.data[]=mapData[];
				network.updateStatus(PlayerStatus.mapHashed);
			}
		}
		//writeln(40);
		void loadMap(string mapName){ // (downloaded map, its hash was already checked)
			options.map=mapName; // (loaded when the game starts)
			options.mapHash=mapFileHash(mapName);
			auto hash=network.hostSettings.mapHash;
			enforce(options.mapHash==hash,"map hash mismatch");
			network.updateSetting!"mapHash"(options.mapHash);
			network.updateStatus(PlayerStatus.mapHashed);
		}
		network.update(controller); // (may be null)
		if(!network.synchronizeMap(&loadMap))
			return false;
		//writeln(50);
		if(options.refuseGreenSouls)
			enforce(network.settings.refuseGreenSouls,"host attempted to override --refuse-green-souls");
		auto localMapName=options.map, localMapHash=options.mapHash; // (this player's verified local copy, not the host's path)
		options.settings=network.settings; // (Options aliases settings: also overwrites options.map and options.mapHash)
		options.map=localMapName;
		options.mapHash=localMapHash;
		slot=network.slot;
		if(!isHost) network.updateStatus(PlayerStatus.pendingGameInit); // TODO: tie this to thumbs up
		return true;
	}

	// network game: the host only reads the map file (for its hash and to send it to other players), the map is loaded when the game starts
	void hashMap(ref Options options){
		options.mapHash=mapFileHash(options.map,&mapData);
		if(map) options.mapHash=map.crc32; // (continued game)
	}

	void initMapSettings(ref Options options){
		if(data.scenario) return; // (the lobby already has them, see initializeLobby)
		if(options.gameMode==GameMode.scenario){ // TODO: move to gameInit!B?
			if(options.slot==0){
				auto side=singlePlayerSide(map.sids);
				if(0<=side&&side<32){
					options.minLevel=to!int(map.levl.singleStartLevel);
					options.level=options.minLevel;
					options.maxLevel=to!int(map.levl.singleMaxLevel);
					options.souls=to!int(map.levl.singleSouls);
					// (the settings of the lobby are what the game initialization uses, see gameInit)
					data.settings.level=data.settings.minLevel=options.minLevel;
					data.settings.maxLevel=options.maxLevel;
					data.settings.souls=options.souls;
					import ntts:God;
					if(map.levl.singleAssociatedGod && map.levl.singleAssociatedGod<=God.max){
						options.god=cast(God)map.levl.singleAssociatedGod;
						options.spellbook=defaultSpells[options.god];
						if(data.gods.length<1) data.gods.length=1;
						data.gods[0]=options.god; // (the scenario's god for the player's slot)
					}
				}
			}
		}else if(options.useMapSettings){
			options.minLevel=to!int(map.levl.multiMinLevel);
			options.level=options.minLevel;
			options.maxLevel=to!int(map.levl.multiMaxLevel);
			options.souls=to!int(map.levl.multiSouls);
		}
	}

	void loadMap(ref Options options){
		if(!map){
			loadingPhase(0.0f,0.4f);
			map=loadSacMap!B(options.map,&mapData); // TODO: compute hash without loading map?
			initMapSettings(options);
		}
		options.mapHash=map.crc32; // TODO: store this somewhere else?
		if(state==LobbyState.offline) state=LobbyState.readyToLoad;
	}

	void initState(){
		if(gameState) return;
		loadingPhase(0.4f,0.5f);
		if(!sides) sides=new Sides!B(map.sids);
		if(!proximity) proximity=new Proximity!B();
		if(!pathFinder) pathFinder=new PathFinder!B(map);
		loadingStep(1,3);
		if(!triggers) triggers=new Triggers!B(map.trig,map.ntts);
		auto supportRollback=network !is null;
		gameState=new GameState!B(map,sides,proximity,pathFinder,triggers,supportRollback);
		loadingStep(2,3);
		gameState.initMap();
		loadingStep(3,3);
	}
	void initGameState(float phaseEnd=0.95f)in{
		assert(!!gameState);
	}do{
		loadingStatus.initializingGame=true; // (the game screen is blacked out while the state is rebuilt)
		scope(exit) loadingStatus.initializingGame=false;
		gameState.rollback();
		loadingPhase(0.5f,phaseEnd-0.1f);
		gameState.initGame(gameInit);
		loadingPhase(phaseEnd-0.1f,phaseEnd);
		preloadAssets(gameState.current);
	}
	// simulates the game of a recording up to options.continueFrame
	void simulateRecording(Recording!B recording,ref Options options){
		playAudio=false;
		scope(exit) playAudio=true;
		if(options.quickContinue&&options.continueFrame>0||startState){
			ObjectState!B bestState=startState;
			if(options.quickContinue) foreach(state;recording.core.data[]){
				if(state.frame>options.continueFrame) continue;
				if(!bestState||bestState.frame<state.frame){
					bestState=state;
				}
			}
			if(bestState){
				writeln("continue: keyframe found at frame ",bestState.frame);
				gameState.replaceState(bestState);
				gameState.rollback();
			}else writeln("continue: replay does not contain a suitable key frame state, resimulating...");
		}
		bool afterStep(){
			recording.report(gameState);
			if(controller&&controller.replay) controller.replay.simulated(gameState.current);
			if(gameState.current.frame%1000==0){
				writeln("continue: simulated ",gameState.current.frame," of ",options.continueFrame," frames");
			}
			if(!controller) loadingStep(gameState.committedFrame,options.continueFrame); // (the loading screen shows the progress)
			else B.processEvents();
			return false;
		}
		gameState.simulateCommittedTo!afterStep(options.continueFrame);
		assert(options.continueFrame==-1||gameState.current.frame==options.continueFrame);
	}

	bool loadGame(ref Options options)in{
		assert(!!map);
		assert(state.among(LobbyState.readyToLoad,LobbyState.waitingForClients));
	}do{
		if(!playback){
			if(!toContinue) initMapSettings(options);
			if(network){
				import serialize_;
				if(network.isHost&&!gameInitReceived){
					if(toContinue) takeContinuedSeats(options);
					else{
						initState();
						initializeGame(options);
					}
					gameInit.serialized(&network.initGame);
				}else{
					network.update(controller); // (may be null)
					if(!network.hasGameInitData())
						return false;
					slot=network.slot; // (the host decides it with the game initialization)
					initState();
					scope gameInitData=network.gameInitData.data;
					deserialize(gameInit,gameState.current,gameInitData);
					if(!network.isHost) network.clearGameInitData(); // (host: for players who join later)
					if(gameInit.campaign.active) returnToCampaign(gameInit.gameId,true,options);
				}
			}else if(continuedGameLoaded) takeContinuedSeats(options);
			else{
				initState();
				if(toContinue) gameInit=toContinue.gameInit;
				else initializeGame(options);
			}
		}else gameInit=playback.gameInit;
		writeln("game id: ",gameIdString(gameInit.gameId));
		if(options.refuseGreenSouls)
			enforce(!gameInit.greenAllySouls||options.slot==-1,"attempted to initialize a game with green souls");
		if(!playback&&options.recordingFilename.length){
			if(!recording) recording=new Recording!B(options.map,map,sides,proximity,pathFinder,triggers);
			recording.gameInit=gameInit;
			recording.start=startState;
			recording.logCore=options.logCore;
			if(options.quickContinue) recording.logCore=max(recording.logCore,1);
		}
		if(!continuedGameLoaded) initGameState();
		hasSlot=0<=slot&&slot<gameState.slots.length;
		wizId=hasSlot?gameState.slots[slot].wizard:0;
		initController(options);
		// TODO: if game init can place additional buildings this would need to be reflected here:
		loadingPhase(0.95f,1.0f);
		if(!gameState.current.map.meshes.length)
			gameState.current.map.makeMeshes(options.enableMapBottom);
		loadingStep(1,1);
		loadingYield(true); // (draw the full bar, what follows does not return to the main loop)
		if(!playback){ // (who plays, for the recording)
			if(toContinue) controller.players=toContinue.players.dup;
			controller.players.length=gameState.slots.length;
			if(!network&&hasSlot) controller.players[slot]=RecordedPlayer(options.name,options.publicKey);
		}
		if(toContinue){
			if(!continuedGameLoaded) gameState.commands=toContinue.commands;
			if(toContinue.views){ // (the new recording also has what was before)
				toContinue.views.truncate(options.continueFrame);
				controller.views=toContinue.views;
				if(recording) recording.views=controller.views;
			}
			if(toContinue.arrivals){
				toContinue.arrivals.truncate(options.continueFrame);
				controller.setArrivals(toContinue.arrivals);
			}
		}
		if(continuedGameLoaded){
			if(network){
				network.continueSynchAt(gameState.committedFrame);
				controller.updateNetworkGameState();
			}
		}else if(toContinue||playback&&options.continueFrame) simulateRecording(toContinue?toContinue:playback,options);
		return true;
	}

	LobbyClosed closed; // (why this player is out of the lobby)
	bool update(ref Options options)in{
		with(LobbyState)
		assert(state.among(offline,connected,synched,commitHashReady,waitingForClients,readyToLoad));
	}do{
		//writeln(state," ",network.players.map!((ref p)=>p.status));
		if(network&&closed==LobbyClosed.no&&(!isHost||network.relayLost)){ // (before the game has started)
			bool dropped=!isHost&&network.me!=-1&&network.players[network.me].status==PlayerStatus.dropped; // (by the host)
			if(dropped&&network.players[network.me].kicked) closed=LobbyClosed.booted;
			else if(dropped||network.connectionLost||network.relayLost) closed=LobbyClosed.dropped;
			else if(network.hostDropped) closed=LobbyClosed.hostQuit;
		}
		if(closed!=LobbyClosed.no){
			B.hideLobby();
			B.showLobbyClosed(closed);
			return false;
		}
		if(network){
			//writeln(1);
			if(state==LobbyState.connected){
				if(!trySynch())
					return false;
				enforce(!campaign||isHost,"another player already hosts this game");
				if(network.hostingOnRelay) // (the joined address was a relay, see Network.joinedRelay)
					options.numSlots=max(options.numSlots,2); // (as Create in the main menu)
				if(continuation&&isHost) continueReplay(options);
			}
			//writeln(2);
			if(isHost) updateSettings(options);
			with(LobbyState)
			if(state.among(synched,commitHashReady,waitingForClients,readyToLoad,readyToStart)){
				if(!synchronizeSettings(options)){
					if(!isHost&&!gameStarting) followLobby(options); // (show the lobby and map download progress also before the first map hash is ready; also when the host changes the map)
					return false;
				}
			}
		}
		else if(continuation&&!toContinue) continueReplay(options);
		//writeln(3);
		if(!playback&&(!toContinue||lobbyShown(options))&&state.among(LobbyState.offline,LobbyState.readyToLoad,LobbyState.waitingForClients))
			return waitForGameStart(options);
		assert(!network);
		loadMap(options);
		if(state==LobbyState.readyToLoad){
			if(!loadGame(options)) return false;
			B.setState(gameState);
			if(hasSlot) B.setSlot(slot);
			if(wizId) B.focusCamera(wizId,false);
			else if(!B.scene.mouse.visible&&!B.scene.fpview.active) B.scene.fpview.active=true;
			state=LobbyState.readyToStart;
		}
		return state==LobbyState.readyToStart;
	}

	// the lobby (see LobbyData): the players set up the game until the host starts it, only then the map is loaded and the game initialized
	// network game: the host sets its own status to pendingGameInit when the game starts: the other players load the map meanwhile,
	// then the host sends them the game initialization and marks them ready to load (as before, in this order)
	LobbyData data;
	bool lobbyInitialized=false, startRequested=false;
	bool gameStarting=false, gameInitialized=false;
	int me(){ return network?network.me:0; }
	bool waitForGameStart(ref Options options)in{
		assert(!playback);
	}do{
		if(toContinue&&!continuedGameLoaded) loadContinuedGame(options);
		if(network){
			state=LobbyState.waitingForClients;
			B.setLobbyNetwork(network,data.gameSlots?data.gameSlots:-1); // (players are shown while waiting)
			network.update(controller); // (may be null)
		}
		bool lateJoining=false;
		if(isHost){
			if(!gameStarting){
				if(network) network.checkHandOverInLobby(); // (to the player who created the game)
				if(!updateLobby(options)) return false;
				B.hideLobby();
				if(network){
					network.acceptingNewConnections=false;
					network.updateStatus(PlayerStatus.pendingGameInit); // (the other players start loading the map)
				}
				gameStarting=true;
			}
		}else{
			lateJoining=network.lateJoining||network.pendingResynch||isDesynchedStatus(network.players[network.me].status);
			auto hostStatus=network.players[network.host].status;
			if(!lateJoining&&!(isConnectedStatus(hostStatus)&&hostStatus>=PlayerStatus.pendingGameInit)){
				if(!gameStarting) followLobby(options);
				return false; // (game not started yet)
			}
			B.closeMainMenu();
			B.hideLobby();
			gameStarting=true;
		}
		if(!network) loadMap(options);
		else if(!map){
			loadingPhase(0.0f,0.4f);
			map=loadSacMap!B(options.map);
			enforce(cast(int)map.crc32==options.mapHash,"map file changed");
		}
		if(!gameInitialized){
			if(!loadGame(options)) // (host: sends the game initialization to the other players)
				return false; // (waiting for the game initialization from the host)
			gameInitialized=true;
		}
		if(network){
			if(isHost){
				// (continued game: the others get its state as after a desynchronization, before it starts)
				auto loaded=toContinue?PlayerStatus.desynched:PlayerStatus.readyToLoad;
				foreach(i,ref player;network.players.data)
					if(i!=network.me&&player.status==PlayerStatus.pendingGameInit&&player.initialized) // (others join late, see Controller.updateNetwork)
						network.updateStatus(to!int(i),loaded);
				network.updateStatus(PlayerStatus.readyToLoad);
			}else if(lateJoining){
				initController(options);
				controller.lateJoining=true;
			}else if(!isReadyToLoadStatus(network.players[network.me].status))
				return false; // (the host marks this player ready to load right after sending the game initialization)
		}
		B.setState(gameState);
		if(hasSlot) B.setSlot(slot);
		if(wizId) B.focusCamera(wizId,false);
		else if(!B.scene.mouse.visible&&!B.scene.fpview.active) B.scene.fpview.active=true;
		state=LobbyState.readyToStart;
		return true;
	}
	// this player took over from a host who had already sent it the game initialization, but the game is not initialized yet
	bool gameInitReceived(){ return network&&network.isHost&&network.tookOver&&network.players[network.me].initialized&&network.hasGameInitData; }
	// game on a relay: this or another player replaced the host (see Network.updateRelay)
	void hostChanged(ref Options options)in{
		assert(!!network);
	}do{
		pendingActions.length=0; // (actions on their way to the previous host are lost)
		network.creatorHosts=data.campaign||gameInit.campaign.active;
		bool inGame=network.players.data.any!((ref player)=>player.initialized);
		if(!inGame){
			if(gameStarting&&!gameInitialized){ // (the previous host was starting the game: back to the lobby)
				gameStarting=false;
				map=null;
				loadingStatus=typeof(loadingStatus).init;
			}
			if(!isHost){
				network.lobbyStateReceived|=!!network.lobbyState.length; // (shown without the lost actions)
				return;
			}
			startRequested=false;
			if(network.lobbyState.length){ // the lobby of the previous host stays as it is
				import serialize_;
				auto stateData=network.lobbyState.data;
				deserialize(data,ObjectState!B.init,stateData);
				lobbyInitialized=true;
				inLobby.length=0;
				foreach(ref player;network.players.data) inLobby~=false;
				foreach(ref slot;data.slots.data) if(slot.type==LobbySlotType.human&&slot.player<inLobby.length) inLobby[slot.player]=true;
				bootedPlayers.length=0;
				options.numSlots=data.gameSlots;
				options.observerChat=data.settings.observerChat;
				network.lobbyState.length=0; // (sent again)
				bool continued=data.continued&&!toContinue; // (only the previous host had the recording: a new game on the same map)
				if(continued){
					data.continuedFrame=-1;
					data.originalNames.length=0;
					data.originalPlayers.length=0;
					foreach(ref slot;data.slots.data) if(slot.type.among(LobbySlotType.open,LobbySlotType.closed)) slot=LobbySlot.init;
				}
				import std.path: baseName;
				hashMap(options);
				auto name=options.map.replace("\\","/").baseName, lobbyMap=data.map.data.replace("\\","/").baseName;
				if(name!=lobbyMap||options.mapHash!=network.settings.mapHash) changeMap(options.map,options); // (this player did not have the map yet)
				else{
					network.mapData.length=mapData.length;
					network.mapData.data[]=mapData[];
					if(continued) updateGameSlots(options);
				}
				if(continued) say("The recording is gone with the previous host: this will be a new game.");
			}
			return;
		}
		if(!isHost) return;
		// for players who join later:
		if(gameInitialized){
			import serialize_;
			gameInit.serialized((scope ubyte[] gameInitData){
				network.gameInitData.length=gameInitData.length;
				network.gameInitData.data[]=gameInitData[];
			});
		}
		mapFileHash(options.map,&mapData);
		network.mapData.length=mapData.length;
		network.mapData.data[]=mapData[];
	}
	enum lobbySlotLimit=12; // (including the slots that are added for observers)
	// the lobby screen is shown in network games, a local game only stops in the lobby with --lobby
	bool lobbyShown(ref Options options){ return network||options.lobby; }
	// nobody joins a local game: its lobby has one slot for this player to observe the computer players
	int maxLobbySlots(int gameSlots,ref Options options){
		if(network) return max(gameSlots,lobbySlotLimit);
		return lobbyShown(options)&&!campaign?gameSlots+1:gameSlots;
	}
	void initializeLobby(ref Options options)in{
		assert(isHost&&!lobbyInitialized);
	}do{
		if(toContinue){
			initializeContinuedLobby(options);
			return;
		}
		if(campaign&&lobbyShown(options)){
			mapSlots=campaignSlots(options.map);
			options.numSlots=to!int(mapSlots.length);
		}
		Levl levl;
		bool scenario=options.scenarioLobby&&!campaign;
		if(scenario){
			mapSlots=scenarioSlots!B(options.map,levl);
			options.numSlots=to!int(mapSlots.length);
		}
		// the host has a slot of the game also with --host=0 (no other players to wait for, the others can only observe)
		data.gameSlots=max(network&&!options.observer?1:0,options.numSlots);
		data.slots.length=data.gameSlots;
		data.maxSlots=maxLobbySlots(data.gameSlots,options);
		data.map.assign(options.map);
		data.settings=LobbySettings(options,!!network);
		if(options.gameMode!=GameMode.scenario) data.teamSizes.assign(options.teamSizes);
		updateGameSlots(options); // (a map already chosen before entering the lobby sets the game slots just like /map)
		data.gods.assign(options.gods);
		if(scenario){
			foreach(i,ref slot;mapSlots){
				data.scenarioSides~=slot.side;
				if(slot.mapWizard) data.mapWizards|=1u<<i;
			}
			if(levl.singleMaxLevel){ // (as in a game for one player, see initMapSettings; the host can change them. 0: the map has none)
				data.settings.level=data.settings.minLevel=to!int(levl.singleStartLevel);
				data.settings.maxLevel=to!int(levl.singleMaxLevel);
				data.settings.souls=to!int(levl.singleSouls);
			}
			data.fixScenarioSettings();
			data.gods.length=0;
			if(levl.singleAssociatedGod&&levl.singleAssociatedGod<=God.max) data.gods~=cast(God)levl.singleAssociatedGod;
		}else if(mapSlots.length){
			data.gods.length=0;
			data.settings.disableMultiplayerSettings();
			foreach(ref slot;mapSlots) data.campaignSides~=slot.side;
			data.campaignWarlords=campaign.rules.warlords;
			data.campaignGame=newGameId();
			if(network&&network.hostingOnRelay) campaign.startGame(gameIdString(data.campaignGame));
		}
		data.applyRules();
		updatePlayers(options); // (this player takes its slot before the computer players)
		if(data.campaign||data.scenario){
			lobbyInitialized=true;
			return;
		}
		foreach(k,botSlot;options.botSlots){
			if(botSlot<0||botSlot>=data.gameSlots||data.slots[botSlot].type!=LobbySlotType.open||data.locked(botSlot)) continue;
			auto slot=LobbySlot(LobbySlotType.computer);
			if(k<options.botNames.length) slot.name.assign(options.botNames[k]);
			if(k<options.botGods.length&&options.botGods[k]!=God.none) slot.god=options.botGods[k];
			if(k<options.botTeams.length) slot.team=options.botTeams[k];
			if(k<options.botDamageFactors.length) slot.damageFactor=options.botDamageFactors[k];
			if(options.botTypes.length) slot.botType=options.botTypes[min(k,$-1)]; // (the last type is for all further computer players)
			data.slots[botSlot]=slot;
		}
		data.applyRules();
		lobbyInitialized=true;
	}
	bool campaignHasLobby(){ return campaign&&(network||data.campaign); } // (see campaignRepeat in app.d)
	// lobby of a campaign mission or scenario: whoever has the slot of a wizard of the map plays this wizard, those that no player has are
	// played by the computer
	CampaignSlot[] mapSlots;
	void updateMapSlots(ref Options options){
		if(!mapSlots.length){ // (this player replaced the host)
			Levl levl;
			if(data.campaign) mapSlots=campaignSlots(options.map);
			else if(data.scenario) mapSlots=scenarioSlots!B(options.map,levl);
		}
		foreach(i,ref info;mapSlots){
			auto slot=&data.slots[i];
			if(info.mapWizard&&slot.type!=LobbySlotType.human){
				if(slot.type!=LobbySlotType.computer){
					*slot=LobbySlot(LobbySlotType.computer);
					if(data.campaignWarlords&&info.team!=0) slot.botType=SideType.warlordBot;
				}
				if(slot.name.data!=info.name) slot.name.assign(info.name);
			}
			if(info.mapWizard) slot.god=info.god;
			else if(campaign) slot.god=campaignGod();
			slot.team=info.team;
		}
	}
	God campaignGod(){ // of the player of the campaign (randomGod: not known before the mission starts)
		auto wiz=&campaign.saved.wiz;
		auto god=0<=wiz.level&&wiz.level<wiz.gods.length?wiz.gods[wiz.level]:0;
		return god&&god<=God.max?cast(God)god:randomGod;
	}
	// Game that is continued from a recording (--continue, network game or with --lobby). The state at the frame where it continues is
	// computed before the lobby opens: nobody has to wait for it at the start, and the lobby knows which wizards are still in the game
	static struct ContinuedSeat{ // (by slot of the game)
		bool available=false; // the wizard is still in the game
		string name; // of the wizard
		RecordedPlayer player; // who played it last in the recording (without a name and a key: not known)
		bool human=false; // (somebody played it, maybe a computer player does at the moment)
		God god=God.none;
		int team=-1;
		SideType sideType=SideType.human;
	}
	ContinuedSeat[] continuedSeats;
	bool continuedGameLoaded=false;
	private string continuedMapFolder; // (for the loading screen)
	private void loadContinuedGame(ref Options options)in{
		assert(toContinue&&isHost&&!controller&&!continuedGameLoaded);
	}do{
		initState();
		gameInit=toContinue.gameInit;
		enum simulationStart=0.7f;
		initGameState(simulationStart);
		gameState.commands=toContinue.commands;
		assert(options.continueFrame+1==gameState.commands.length);
		loadingPhase(simulationStart,1.0f);
		simulateRecording(toContinue,options);
		auto current=gameState.current;
		continuedSeats=new ContinuedSeat[](gameState.slots.length);
		int numTeams=0;
		foreach(i,ref seat;continuedSeats){
			auto side=gameState.slots[i].controlledSide;
			if(!(0<=side&&side<32)) continue;
			seat.name=getSideName(side,current);
			seat.sideType=current.sideType(side);
			if(i<toContinue.players.length) seat.player=toContinue.players[i];
			seat.human=seat.player!=RecordedPlayer.init||i<gameInit.slots.length&&gameInit.slots[i].sideType==SideType.human;
			if(seat.human&&!seat.player.name.length) seat.player.name=seat.name; // (older recordings)
			seat.available=!current.isDefeated(side)&&current.isValidTarget(gameState.slots[i].wizard,TargetType.creature);
			if(auto wizard=current.getWizardForSide(side)) seat.god=spellbookGod(wizard.spellbook);
			foreach(j,ref other;continuedSeats[0..i]){
				auto otherSide=gameState.slots[j].controlledSide;
				if(!(0<=otherSide&&otherSide<32)||current.getStance(side,otherSide)!=Stance.ally) continue;
				if(other.team==-1) other.team=numTeams++;
				seat.team=other.team;
				break;
			}
		}
		continuedMapFolder=loadingStatus.mapFolder;
		loadingStatus=typeof(loadingStatus).init; // (the lobby instead of the loading screen)
		continuedGameLoaded=true;
	}
	private void initializeContinuedLobby(ref Options options)in{
		assert(continuedGameLoaded);
	}do{
		data.continuedFrame=options.continueFrame;
		data.gameSlots=to!int(continuedSeats.length);
		data.slots.length=data.gameSlots;
		data.maxSlots=maxLobbySlots(data.gameSlots,options);
		data.map.assign(options.map);
		data.settings=LobbySettings(options,!!network);
		data.settings.continueGame(gameInit);
		foreach(i,ref seat;continuedSeats){
			data.altars~=seat.available; // (the others are locked)
			data.originalPlayers~=-1;
			data.originalNames.length=i+1;
			data.originalNames[i].assign(seat.human?seat.player.name:seat.name);
			if(!seat.sideType.isBot) continue;
			data.slots[i].type=LobbySlotType.computer;
			data.slots[i].botType=seat.sideType;
		}
		updateContinuedSlots();
		updatePlayers(options);
		if(!network){ // (nobody else can join)
			foreach(i,ref seat;continuedSeats)
				if(seat.available&&data.slots[i].type==LobbySlotType.open) data.slots[i].type=LobbySlotType.computer;
			updateContinuedSlots();
		}
		lobbyInitialized=true;
	}
	void updateContinuedSlots(){ // (the wizards stay in their slots, whoever plays them)
		foreach(i,ref seat;continuedSeats){
			auto slot=&data.slots[i];
			if(slot.type!=LobbySlotType.human){
				if(!seat.available&&slot.type!=LobbySlotType.closed) *slot=LobbySlot(LobbySlotType.closed);
				// the player who had this wizard plays another one: no other wizard gets this name (computer players get a new one,
				// anyone can join in an open slot)
				if(slot.type==LobbySlotType.open&&data.originalPlayers[i]<0){ // (still waits for its player)
					if(slot.name.data!=seat.player.name) slot.name.assign(seat.player.name);
					slot.god=seat.god;
					slot.team=seat.team;
					continue;
				}
				bool taken=slot.type==LobbySlotType.open||seat.available&&data.slots.data.any!((ref other)=>other.type==LobbySlotType.human&&other.name.data==seat.name);
				if(!taken){
					if(slot.name.data!=seat.name) slot.name.assign(seat.name);
				}else if(slot.type!=LobbySlotType.computer||slot.name.data==seat.name) slot.name.length=0;
			}
			slot.god=seat.god;
			slot.team=seat.team;
		}
	}
	// finds out which players of the recording are here: by their keys, which they have proven to have (see Network.challenge), also if
	// they have another name now. Only if the recording does not have the key of a player, the name has to be enough
	private void updateOriginalPlayers(ref Options options){
		if(!data.continued) return;
		foreach(i,ref seat;continuedSeats)
			data.originalPlayers[i]=seat.human&&!seat.player.name.length&&!seat.player.publicKey.length?LobbyData.unidentified:-1;
		void find(int player,ref Settings settings,bool sameName){
			if(data.originalPlayers.data.canFind(player)) return;
			foreach(i,ref seat;continuedSeats){
				if(!seat.available||!seat.human||data.originalPlayers[i]!=-1) continue;
				if((seat.player.name==settings.name)!=sameName) continue;
				if(seat.player.publicKey.length?seat.player.publicKey!=settings.publicKey:!sameName) continue;
				data.originalPlayers[i]=player;
				return;
			}
		}
		foreach(sameName;only(true,false)){ // (several players can have the same key on one computer)
			if(!network) find(me,options.settings,sameName);
			else foreach(i,ref player;network.players.data) if(isConnectedStatus(player.status)) find(to!int(i),player.settings,sameName);
		}
	}
	// players who arrive get their own slot of the recording, others observe until they get one
	private int addContinuedPlayer(int player,ref Settings settings){
		auto slot=to!int(data.originalPlayers.data.countUntil(player));
		if(slot==-1&&settings.name.length&&continuedSeats.any!((ref seat)=>seat.available&&seat.player.publicKey.length&&seat.player.name==settings.name))
			say(settings.name," has another key than the player with this name in the recording.");
		bool available(int i){ return !data.locked(i)&&data.slots[i].type.among(LobbySlotType.open,LobbySlotType.computer); }
		if(slot!=-1&&(settings.observer&&data.settings.observers||!available(slot))) slot=-1;
		int firstOpen(int from,int to,bool all){
			foreach(i;from..to) if(data.slots[i].type==LobbySlotType.open&&!data.locked(i)&&(all||data.originalPlayers[i]==LobbyData.unidentified)) return i;
			return -1;
		}
		auto numSlots=to!int(data.slots.length);
		if(slot==-1&&!settings.observer) slot=firstOpen(0,data.gameSlots,!network); // (local game: nobody else can come)
		if(slot==-1) slot=firstOpen(data.gameSlots,numSlots,true);
		if(slot==-1&&(player==me||data.settings.anySlot)) slot=firstOpen(0,data.gameSlots,true); // (no slots for observers)
		if(slot!=-1) data.slots[slot]=LobbySlot(LobbySlotType.human,player);
		return slot;
	}
	// the game continues with the players of the lobby. Who plays a wizard is a part of the game state, therefore the changes are commands
	// (also in the new recording). They take one frame, because a resynchronization discards commands that were not applied yet
	private void takeContinuedSeats(ref Options options)in{
		assert(continuedGameLoaded&&isHost);
	}do{
		loadingStatus.mapFolder=continuedMapFolder;
		auto frame=gameState.committedFrame;
		bool changed=false;
		void add(Command!B command,int id){
			command.id=id;
			gameState.addCommand(frame,command);
			changed=true;
		}
		foreach(i,ref slot;data.slots.data){
			bool seat=i<data.gameSlots&&continuedSeats[i].available;
			if(!seat&&slot.type==LobbySlotType.human) slot.observer=true;
			if(!seat) continue;
			auto side=gameState.slots[i].controlledSide;
			auto previous=continuedSeats[i].sideType;
			bool human=slot.type==LobbySlotType.human&&!slot.observer;
			auto type=slot.type==LobbySlotType.computer?slot.botType:human||previous.isBot?SideType.human:previous;
			if(type!=previous) add(Command!B(side,type),int.max);
			if((human||slot.type==LobbySlotType.computer)&&slot.name.length&&slot.name.data!=continuedSeats[i].name) add(Command!B(side,slot.name.data),int.max-1);
			if(human&&type==previous){ // (the keys that the player of the recording held down)
				auto wizard=gameState.slots[i].wizard;
				add(Command!B(CommandType.stopMoving,side,wizard,wizard,Target.init,float.init),int.max-3);
				add(Command!B(CommandType.stopTurning,side,wizard,wizard,Target.init,float.init),int.max-2);
			}
		}
		publish();
		auto own=data.slotOf(me);
		slot=own!=-1&&!data.slots[own].observer?own:-1;
		if(changed){
			playAudio=false;
			gameState.simulateCommittedTo(frame+1);
			playAudio=true;
		}
		if(!network) return;
		foreach(i,ref seat;continuedSeats){
			if(!seat.available||data.slots[i].type!=LobbySlotType.open) continue;
			// (its player is here, but took another slot, or is not known: anyone can take it)
			network.addAbsentPlayer(to!int(i),data.slots[i].name.data.idup,data.originalPlayers[i]==-1?seat.player.publicKey:null);
			network.pauseOnDropOnce=true; // (also with --no-pause-on-drop: the game waits for these players)
		}
		foreach(i;0..to!int(network.players.length)) network.resetCommitted(i,gameState.committedFrame);
	}
	// players get a slot when they arrive (as they prefer, if possible) and free it when they leave
	Array!bool inLobby; // (by player id)
	Array!bool bootedPlayers; // (host: by player id, until they are disconnected)
	void updatePlayers(ref Options options)in{
		assert(isHost);
	}do{
		void update(int player,ref Settings settings,bool present,bool ready,int download){
			if(inLobby.length<=player) inLobby.length=player+1;
			if(player<bootedPlayers.length&&bootedPlayers[player]){ // (the chat already says that the host booted the player)
				if(!present) bootedPlayers[player]=false;
				present=false;
				inLobby[player]=false;
			}
			if(inLobby[player]!=present){ // (messages of the original lobby)
				inLobby[player]=present;
				if(player!=me) say(playerName(player,options)," ",present?"has joined the game.":"has left the game."); // (sent to the others)
			}
			auto slot=data.slotOf(player);
			if(!present){
				if(data.campaign&&slot==0) data.slots[slot].ready=false; // (the player of the campaign: the slot is kept)
				else data.removePlayer(player);
				return;
			}
			if(slot==-1){
				slot=data.continued?addContinuedPlayer(player,settings):
					data.addPlayer(player,settings.slot,settings.observer&&data.settings.observers);
				if(slot==-1) return; // (no open slot)
				data.slots[slot].god=lobbyGod(settings);
				data.slots[slot].team=settings.team;
			}
			if(data.slots[slot].name.data!=settings.name) data.slots[slot].name.assign(settings.name);
			data.slots[slot].customSpellbook=settings.customSpellbook.length!=0;
			data.slots[slot].ready=ready&&!data.slots[slot].notReady;
			data.slots[slot].download=download;
		}
		updateOriginalPlayers(options);
		if(network){
			foreach(i,ref player;network.players.data){
				import std.math: floor;
				auto download=player.status==PlayerStatus.waitingOnData?cast(int)floor(100.0f*player.loadingProgress):-1; // (map)
				update(to!int(i),player.settings,isConnectedStatus(player.status),i==network.host||player.status==PlayerStatus.pendingGameInit,download);
			}
		}else update(me,options.settings,true,true,-1);
		data.applyRules();
		updateMapSlots(options);
		updateContinuedSlots();
	}
	// the player of the campaign was gone (or has started the program again) and has joined the game again: it goes on with the saved wizard.
	// The player who hosts the game meanwhile gives the role back (see Network.returnsHost). started: otherwise in the lobby
	private bool returnedToCampaign=false; // (only tried once)
	private void returnToCampaign(ref const GameId game,bool started,ref Options options){
		if(campaign||returnedToCampaign||!network||network.me!=Network!B.creator) return;
		returnedToCampaign=true;
		campaign=CampaignSession.returnToGame(gameIdString(game),started);
		if(!campaign){
			B.lobbyChat(translated("The saved wizard of this campaign was not found on this computer."));
			stderr.writeln("campaign: no saved wizard for the game ",gameIdString(game));
			return;
		}
		writeln("campaign: ",campaign.name,", back in the mission ",campaign.mission);
		options.gameMode=GameMode.scenario; // (as for a mission that starts from the main menu, for when this player hosts the lobby again)
		options.slot=0;
		options.sides=null;
		if(onReturnToCampaign) onReturnToCampaign(campaign);
	}
	// computer players get a random name that no other player in the lobby has (unless they were named with --bot-names)
	void nameComputers(){
		import nttData: randomWizardName;
		foreach(ref slot;data.slots.data){
			if(slot.type!=LobbySlotType.computer||slot.name.length) continue;
			foreach(_;0..16){
				slot.name.assign(randomWizardName());
				int count=0;
				foreach(ref other;data.slots.data) if(other.name.data==slot.name.data) count++;
				if(count==1) break;
			}
		}
	}
	string playerName(int player,ref Options options){
		auto name=network?network.players[player].settings.name:options.name;
		return name.length?name:"Anonymous";
	}
	// the host changes the map (/map): the slots of the game follow the slots of the new map that have an altar
	void changeMap(string map,ref Options options)in{
		assert(isHost);
	}do{
		options.map=map;
		if(network){
			hashMap(options);
			network.changeMap(options.map,options.mapHash,mapData);
		}
		data.map.assign(map);
		updateGameSlots(options);
	}
	// slots of the game: as many as the teams need (/2v2), otherwise those of the map up to the last one with an altar
	// (if the map does not tell: as they are)
	void updateGameSlots(ref Options options,bool teamCommand=false)in{
		assert(isHost);
	}do{
		if(data.campaign||data.scenario) return; // (given by the map)
		Array!bool altars;
		findAltars!B(altars,maxMapSlots,options);
		auto numSlots=gameSlotsFromAltars(altars.data);
		if(auto numPlayers=numTeamPlayers(data.teamSizes.data)){
			auto end=numSlots>0?numSlots:maxMapSlots;
			for(numSlots=0;numSlots<end&&numPlayers;numSlots++) if(altars[numSlots]) numPlayers--;
		}
		if(numSlots>0) options.numSlots=numSlots;
		else numSlots=data.gameSlots;
		altars.length=numSlots;
		data.altars=move(altars);
		if(teamCommand&&numSlots<data.gameSlots) data.fillGameSlots(numSlots,maxLobbySlots(numSlots,options));
		else data.setGameSlots(numSlots,maxLobbySlots(numSlots,options));
		data.updateTeams();
	}
	int maxPlayersOnMap(ref Options options){ // (slots of the map with an altar, maxMapSlots: unknown)
		Array!bool altars;
		findAltars!B(altars,maxMapSlots,options);
		return to!int(altars.data.count(true));
	}
	// map that the host means with "/map name": the name of the file without ".scp", also without the number of players in front ("(2) "),
	// case insensitive, or the start of such a name; if it matches several maps, the one for the number of players (wantedMapPlayers)
	string findMap(const(char)[] query,ref Options options,out string error){
		import std.path: baseName, stripExtension;
		import std.uni: toLower;
		static bool same(const(char)[] a,const(char)[] b){ return a.length==b.length&&a.startsWith!((x,y)=>toLower(x)==toLower(y))(b); }
		static bool starts(const(char)[] a,const(char)[] b){ return a.startsWith!((x,y)=>toLower(x)==toLower(y))(b); }
		string[] matches;
		int quality=0; // (2: name, 1: start of name)
		foreach(candidate;lobbyMaps(options)){
			auto name=candidate.baseName.stripExtension;
			auto withoutPlayers=mapNameWithoutPlayers(name);
			int q=same(name,query)||same(withoutPlayers,query)?2:starts(name,query)||starts(withoutPlayers,query)?1:0;
			if(q==0||q<quality) continue;
			if(q>quality) matches=[], quality=q;
			matches~=candidate;
		}
		if(matches.length>1){
			auto numPlayers=wantedMapPlayers(data);
			auto fitting=matches.filter!(map=>mapPlayers(map.baseName.stripExtension)==numPlayers).array;
			if(fitting.length) matches=fitting;
		}
		if(matches.length==1) return matches[0];
		if(!matches.length) error=translated("There is no map named %s.",query);
		else error=translated("Several maps fit %s: %s",query,matches.map!(map=>map.baseName.stripExtension).join(", "));
		return null;
	}
	// chat commands of this player, those of the original lobby: ":", "/me", "/em" (emote), "/kick", "/boot", "/k", "/b" (the host boots a player,
	// the others ask for it), and "/whisper", "/msg", "/w" (to one player only, as in the original's internet chat),
	// "/report" (to the moderators of a dedicated server), "/ready", "/preset" (see presetCommand), the settings (settingCommand), which the other players propose to the host, who accepts the last proposal with "/accept", and "/help"
	// returns whether to send the action, a command that is not sent gives a line that only this player sees
	Array!char proposal; // (host: the last proposal of another player)
	bool chatCommand(ref LobbyAction action,ref Options options){
		import std.uni: icmp;
		if(action.type!=LobbyActionType.chat) return true;
		auto command=action.text.data.findSplit(" ");
		auto rest=command[2].strip;
		bool isCommand(scope string[] names...){
			foreach(name;names) if(icmp(command[0],name)==0) return true;
			return false;
		}
		if(isCommand(":","/me","/em")){
			action=LobbyAction(LobbyActionType.emote,-1,Array!char(rest));
			return true;
		}
		if(isCommand("/kick","/boot","/k","/b")){
			auto slot=humanSlotNamed(rest,true);
			if(slot==-1){
				B.lobbyChat(translated("There is no other player named %s.",rest));
				return false;
			}
			if(isHost) action=LobbyAction(LobbyActionType.boot,slot);
			else{ // (as the original)
				Array!char request;
				foreach(part;only("requests that ",data.slots[slot].name.data," be booted.")) foreach(char c;part) request~=c;
				action=LobbyAction(LobbyActionType.emote,-1,move(request));
			}
			return true;
		}
		if(isCommand("/whisper","/msg","/w")){
			if(B.internetWhisper(rest)) return false; // (to any player on the server, not only in this lobby)
			auto slot=humanSlotNamed(rest,false);
			if(slot==-1){
				B.lobbyChat(translated(rest.length?"There is no other player whose name starts the message.":"There is no other player whose name is given."));
				return false;
			}
			auto message=rest[data.slots[slot].name.length..$].strip;
			if(!message.length) return false;
			B.lobbyChat(translated("*to %s* %s",data.slots[slot].name.data,message)); // (formats of the original's internet chat)
			action=LobbyAction(LobbyActionType.whisper,slot,Array!char(message));
			return true;
		}
		if(isCommand("/report")){
			B.internetReport(rest);
			return false;
		}
		if(isCommand("/help","/?")){
			B.lobbyChat(translated("Commands: /ready, /observe, /me text, /kick name, /whisper name text."));
			B.lobbyChat(translated("/report name reason (to the moderators of a dedicated server)."));
			B.lobbyChat(translated("Settings (the other players propose them, the host uses /accept):"));
			B.lobbyChat(translated("/ffa, /1v1, /2v2, /2v3, /5ffa etc. (teams and number of slots),"));
			B.lobbyChat(translated("/bots [n] [shiny|warlord], /swap name name (or numbers of slots),"));
			B.lobbyChat(translated("/observe name, /open, /close (the open slots), /start,"));
			B.lobbyChat(translated("/map name, /shuffle, /mode skirmish|slaughter n|domination n|harvest n,"));
			B.lobbyChat(translated("/slaughter n, /domination n, /soulharvest n,"));
			B.lobbyChat(translated("/souls n, /level n, /minlevel n, /maxlevel n, /xp x,"));
			B.lobbyChat(translated("/aidamage x, /friendlydamage x, /gibchance x,"));
			B.lobbyChat(translated("switches (on, off, or nothing to switch): /randomaltar, /randomgods,"));
			B.lobbyChat(translated("/friendlyfire, /alliedsouls, /alliedvision, /bluesouls, /alwaysgib,"));
			B.lobbyChat(translated("/creatures, /mapsouls, /observers, /observerchat, /spellbooks,"));
			B.lobbyChat(translated("/savereplay (on a dedicated server, unless a player uses /allowreplay off)."));
			B.lobbyChat(translated("/preset save name (these settings), /preset name (host: loads them), /preset (list)."));
			return false;
		}
		if(isCommand("/ready")){ // (as the button)
			action=LobbyAction(LobbyActionType.toggleReady,data.slotOf(me));
			return true;
		}
		if(isCommand("/preset","/presets")){
			try presetCommand(rest,options);
			catch(Exception e) B.lobbyChat(translated("Error: %s",e.msg));
			return false;
		}
		if(isCommand("/allowreplay")){ // (of this player only, see Settings.serverReplays)
			if(!rest.among("on","off")) B.lobbyChat(translated("Usage: /allowreplay on|off"));
			else{
				options.serverReplays=rest=="on";
				if(network) network.updateSetting!"serverReplays"(options.serverReplays);
			}
			return false;
		}
		if(isCommand("/accept")){
			if(!isHost){
				B.lobbyChat(translated("Only the host can accept a proposal."));
				return false;
			}
			if(!proposal.length){
				B.lobbyChat(translated("There is no proposal."));
				return false;
			}
			action=LobbyAction(LobbyActionType.chat,-1,move(proposal));
			proposal=Array!char.init;
			Array!char accepted;
			if(settingCommand(action,accepted,options)!=1||alreadyGiven(action)) return false;
			say(playerName(me,options)," accepts ",accepted.data,".");
			return true;
		}
		Array!char effective;
		final switch(settingCommand(action,effective,options)){
			case 0: break;
			case 1:
				if(alreadyGiven(action)) return false;
				if(action.type==LobbyActionType.setSettings) say(playerName(me,options)," sets ",effective.data,"."); // (the others see what changed)
				return true;
			case -1: return false;
		}
		if(command[0].startsWith("/")){
			B.lobbyChat(translated("Unknown command %s (/help: list of commands)",command[0]));
			return false;
		}
		return true;
	}
	// (host: the others propose it, then this is checked with /accept)
	bool alreadyGiven(ref const LobbyAction action){
		if(!(data.campaign||data.scenario||data.continued)||!isHost||data.allowed(me,true,action)) return false;
		B.lobbyChat(translated(data.continued?"This is given by the recording.":data.scenario?"This is given by the scenario.":"This is given by the mission of the campaign."));
		return true;
	}
	// the settings of the game: "/2v2", "/1v3", "/ffa", "/5ffa" etc. (see parseTeamSizes), "/open", "/close" (all closed or open slots of the game),
	// "/bots n shiny|warlord" (number of computer players, without n: in all open slots), "/swap name name" (their slots),
	// "/observe name" (or plays again), "/start", "/map name", "/shuffle" (the slots),
	// "/mode" (game type), "/slaughter n", "/domination n", "/soulharvest n" (short for "/mode slaughter n" etc.), "/souls n", "/level n", "/minlevel n", "/maxlevel n" (of all wizards),
	// "/xp x" (experience rate), "/aidamage x", "/friendlydamage x", "/gibchance x", and switches (no argument: the other value), the other
	// players propose the command to the host instead (the command is checked here, the map only by the host)
	// returns 0: not a setting command, 1: action to send, -1: not sent (the line saying why is shown)
	// effective: the command with the value that the setting really gets, which is limited to its range (for the chat and proposals)
	int settingCommand(ref LobbyAction action,ref Array!char effective,ref Options options){
		import std.uni: icmp, toLower;
		auto text=action.text.data;
		auto command=text.findSplit(" ");
		auto rest=command[2].strip;
		bool isCommand(scope string[] names...){
			foreach(name;names) if(icmp(command[0],name)==0) return true;
			return false;
		}
		effective.assign(text);
		int propose(){
			action=LobbyAction(LobbyActionType.propose,-1,Array!char(effective.data));
			return 1;
		}
		if(isCommand("/map")){
			if(!rest.length){
				B.lobbyChat(translated("Usage: /map name"));
				return -1;
			}
			if(!isHost) return propose();
			action=LobbyAction(LobbyActionType.setMap,-1,Array!char(rest));
			return 1;
		}
		if(isCommand("/shuffle")){
			if(!isHost) return propose();
			action=LobbyAction(LobbyActionType.shuffle);
			return 1;
		}
		int[] teamSizes;
		if(command[0].startsWith("/")&&parseTeamSizes(command[0][1..$],teamSizes)){
			if(data.settings.gameMode==GameMode.scenario){
				B.lobbyChat(translated("The teams of a scenario cannot be changed."));
				return -1;
			}
			effective.assign(command[0]);
			if(!isHost) return propose();
			auto available=maxPlayersOnMap(options);
			if(numTeamPlayers(teamSizes)>available){
				B.lobbyChat(translated("The map only has room for %s players.",available));
				return -1;
			}
			action=LobbyAction(LobbyActionType.setTeams);
			action.teamSizes.assign(teamSizes);
			return 1;
		}
		if(isCommand("/swap")){ // (names may have spaces)
			foreach(i,char c;rest){
				if(c!=' ') continue;
				int a=slotNamed(rest[0..i]), b=slotNamed(rest[i+1..$].strip);
				if(a==-1||b==-1||a==b) continue;
				if(!isHost) return propose();
				action=LobbyAction(LobbyActionType.swapSlots,a);
				action.otherSlot=b;
				if(data.allowed(me,true,action)) return 1;
				B.lobbyChat(translated("Computer players need a slot of the game with an altar."));
				return -1;
			}
			B.lobbyChat(translated("Usage: /swap name name (or the number of a slot instead of a name)"));
			return -1;
		}
		if(isCommand("/observe")){ // (every player for itself)
			auto slot=rest.length?slotNamed(rest):data.slotOf(me);
			if(slot==-1||data.slots[slot].type!=LobbySlotType.human){
				B.lobbyChat(translated("There is no player named %s.",rest));
				return -1;
			}
			if(!data.settings.observers&&!data.slots[slot].observer){
				B.lobbyChat(translated("Observers are not allowed (/observers on)."));
				return -1;
			}
			if(!isHost&&data.slots[slot].player!=me) return propose();
			action=LobbyAction(LobbyActionType.observe,slot);
			return 1;
		}
		if(isCommand("/start")){
			effective.assign(command[0]);
			if(!isHost) return propose();
			auto problem=startProblem(options);
			if(problem.length){
				B.lobbyChat(problem);
				return -1;
			}
			action=LobbyAction(LobbyActionType.start);
			return 1;
		}
		if(isCommand("/open","/close")){
			effective.assign(command[0]);
			if(!isHost) return propose();
			action=LobbyAction(isCommand("/open")?LobbyActionType.openSlots:LobbyActionType.closeSlots);
			return 1;
		}
		if(isCommand("/bots")){
			int numComputers=-1, botType=-1;
			foreach(word;rest.splitter){
				if(word.all!(c=>'0'<=c&&c<='9')&&word.length<=2&&numComputers==-1) numComputers=to!int(word);
				else if(icmp(word,"shiny")==0&&botType==-1) botType=SideType.shinyBot;
				else if(icmp(word,"warlord")==0&&botType==-1) botType=SideType.warlordBot;
				else{
					B.lobbyChat(translated("Usage: /bots [number] [shiny|warlord]"));
					return -1;
				}
			}
			if(!isHost) return propose();
			action=LobbyAction(LobbyActionType.setComputers);
			action.numComputers=numComputers;
			action.botType=botType;
			return 1;
		}
		auto settings=data.settings;
		auto flag=switchOf(settings,toLower(command[0]));
		auto isGameModeCommand=isCommand("/slaughter","/domination","/soulharvest");
		if(flag){
			switch(toLower(rest)){
				case "": *flag=!*flag; break;
				case "on","yes","1": *flag=true; break;
				case "off","no","0": *flag=false; break;
				default:
					B.lobbyChat(translated("Usage: %s [on|off]",command[0]));
					return -1;
			}
		}else if(isCommand("/mode")||isGameModeCommand){
			auto words=(isGameModeCommand?text[1..$]:rest).findSplit(" "); // (the names of these commands are those of the game types)
			void usage(){
				if(isGameModeCommand) B.lobbyChat(translated("Usage: %s [number]",command[0]));
				else B.lobbyChat(translated("Usage: /mode skirmish|slaughter n|domination n|harvest n"));
			}
			GameMode mode;
			switch(toLower(words[0])){
				case "skirmish": mode=GameMode.skirmish; break;
				case "slaughter": mode=GameMode.slaughter; break;
				case "domination": mode=GameMode.domination; break;
				case "harvest","soulharvest": mode=GameMode.soulHarvest; break;
				default:
					usage();
					return -1;
			}
			if(settings.gameMode==GameMode.scenario){
				B.lobbyChat(translated("The game type of a scenario cannot be changed."));
				return -1;
			}
			settings.gameMode=mode;
			if(words[2].strip.length){
				try settings.gameModeParam=to!int(words[2].strip);
				catch(Exception e){
					usage();
					return -1;
				}
			}else if(mode!=GameMode.skirmish&&settings.gameModeParam<=0) settings.gameModeParam=10; // (as in the game settings form)
		}else if(isCommand("/souls","/level","/minlevel","/maxlevel")){
			int value;
			try value=to!int(rest);
			catch(Exception e){
				B.lobbyChat(translated("Usage: %s number",command[0]));
				return -1;
			}
			if(isCommand("/souls")) settings.souls=max(0,value);
			else if(isCommand("/level")){ // (within the level bounds)
				settings.level=max(1,value);
				if(settings.minLevel!=-1&&settings.minLevel>value) settings.minLevel=max(1,value);
				if(settings.maxLevel!=-1&&settings.maxLevel<value) settings.maxLevel=value;
			}else if(isCommand("/minlevel")){ // (the bounds snap to each other, as in the game settings form)
				settings.minLevel=clamp(value,1,LobbySettings.maxLevelSetting);
				if(settings.maxLevel!=-1&&settings.maxLevel<settings.minLevel) settings.maxLevel=settings.minLevel;
				if(settings.level!=-1&&settings.level<settings.minLevel) settings.level=settings.minLevel;
			}else{
				settings.maxLevel=clamp(value,1,LobbySettings.maxLevelSetting);
				if(settings.minLevel!=-1&&settings.minLevel>settings.maxLevel) settings.minLevel=settings.maxLevel;
				if(settings.level!=-1&&settings.level>settings.maxLevel) settings.level=settings.maxLevel;
			}
		}else if(isCommand("/xp","/aidamage","/friendlydamage","/gibchance")){
			import std.math: isNaN;
			float value;
			try value=to!float(rest);
			catch(Exception e){
				B.lobbyChat(translated("Usage: %s number",command[0]));
				return -1;
			}
			if(isNaN(value)||value<0.0f){
				B.lobbyChat(translated("Usage: %s number",command[0]));
				return -1;
			}
			if(isCommand("/xp")) settings.xpRate=value;
			else if(isCommand("/aidamage")) settings.botDamageFactor=value;
			else if(isCommand("/friendlydamage")) settings.friendlyDamageFactor=value;
			else settings.gibChance=value;
		}else return 0;
		settings=data.settings.changedTo(settings);
		effective.assign(command[0]);
		void put(scope const(char)[] text){ foreach(char c;text) effective~=c; }
		void putNumber(T)(T value){
			import std.format: sformat;
			char[32] buffer;
			static if(is(T==int)) put(sformat(buffer[]," %d",value));
			else put(sformat(buffer[]," %g",value));
		}
		if(flag) put(*flag?" on":" off"); // (none of the switches is limited)
		else if(isGameModeCommand) putNumber(settings.gameModeParam);
		else if(isCommand("/mode")){
			final switch(settings.gameMode) with(GameMode){
				case scenario: break; // (see above)
				case skirmish: put(" skirmish"); break;
				case slaughter: put(" slaughter"); break;
				case domination: put(" domination"); break;
				case soulHarvest: put(" harvest"); break;
			}
			if(settings.gameMode!=GameMode.skirmish) putNumber(settings.gameModeParam);
		}else if(isCommand("/souls")) putNumber(settings.souls);
		else if(isCommand("/level")) putNumber(settings.level);
		else if(isCommand("/minlevel")) putNumber(settings.minLevel);
		else if(isCommand("/maxlevel")) putNumber(settings.maxLevel);
		else if(isCommand("/xp")) putNumber(settings.xpRate);
		else if(isCommand("/aidamage")) putNumber(settings.botDamageFactor);
		else if(isCommand("/friendlydamage")) putNumber(settings.friendlyDamageFactor);
		else if(isCommand("/gibchance")) putNumber(settings.gibChance);
		if(!isHost) return propose();
		action=LobbyAction(LobbyActionType.setSettings);
		action.settings=settings;
		return 1;
	}
	// settings that are switched on and off
	static immutable switchCommands=["/randomaltar","/randomgods","/friendlyfire","/alliedsouls","/alliedvision","/bluesouls","/alwaysgib",
		"/creatures","/mapsouls","/observers","/observerchat","/spellbooks","/savereplay","/anyslot"];
	static bool* switchOf(return ref LobbySettings settings,scope const(char)[] command){ // (null: not a switch)
		switch(command){
			case "/randomaltar": return &settings.shuffleSides;
			case "/randomgods": return &settings.randomGods;
			case "/friendlyfire": return &settings.friendlyFire;
			case "/alliedsouls": return &settings.collectAlliedSouls;
			case "/alliedvision": return &settings.alliedVision;
			case "/bluesouls": return &settings.revealBlueSouls;
			case "/alwaysgib": return &settings.alwaysGib;
			case "/creatures": return &settings.mapCreatures;
			case "/mapsouls": return &settings.mapSouls;
			case "/observers": return &settings.observers;
			case "/observerchat": return &settings.observerChat;
			case "/spellbooks": return &settings.customSpellbooks;
			case "/savereplay": return &settings.saveReplay;
			case "/anyslot": return &settings.anySlot;
			default: return null;
		}
	}
	// the settings of the lobby as chat commands, without the map (values that are up to each player are left out)
	string[] settingCommands(){
		string[] lines;
		if(data.teamSizes.length){
			string teams;
			putTeamSizes!((const(char)[] text){ teams~=text; })(data.teamSizes.data);
			lines~="/"~teams.toLower;
		}
		auto computers=data.slots.data.filter!((ref slot)=>slot.type==LobbySlotType.computer);
		if(!computers.empty){
			auto type=computers.front.botType;
			auto line=text("/bots ",computers.count);
			if(computers.all!((ref slot)=>slot.botType==type)) line~=type==SideType.warlordBot?" warlord":" shiny";
			lines~=line;
		}
		auto settings=data.settings;
		with(settings){
			final switch(gameMode) with(GameMode){
				case scenario: break;
				case skirmish: lines~="/mode skirmish"; break;
				case slaughter: lines~=text("/mode slaughter ",gameModeParam); break;
				case domination: lines~=text("/mode domination ",gameModeParam); break;
				case soulHarvest: lines~=text("/mode harvest ",gameModeParam); break;
			}
			if(souls!=-1) lines~=text("/souls ",souls);
			if(minLevel!=-1) lines~=text("/minlevel ",minLevel);
			if(maxLevel!=-1) lines~=text("/maxlevel ",maxLevel);
			if(level!=-1) lines~=text("/level ",level); // (after the bounds)
			if(xpRate>=0.0f) lines~=text("/xp ",xpRate);
			lines~=text("/aidamage ",botDamageFactor);
			lines~=text("/friendlydamage ",friendlyDamageFactor);
			lines~=text("/gibchance ",gibChance);
		}
		foreach(command;switchCommands) lines~=command~(*switchOf(settings,command)?" on":" off");
		return lines;
	}
	// "/preset save name": writes the settings to presets/name.txt, "/preset name": the host runs the commands of this file
	// (it can also be written by hand, e.g. with "/map name"), "/preset": lists them
	enum presetFolder="presets", maxPresetName=40;
	void presetCommand(const(char)[] arguments,ref Options options){
		import std.file: exists, isDir, dirEntries, SpanMode, mkdirRecurse, readText, write;
		import std.path: buildPath, baseName, stripExtension;
		import std.uni: icmp, isAlphaNum;
		string[] files;
		if(exists(presetFolder)&&isDir(presetFolder))
			foreach(entry;dirEntries(presetFolder,"*.txt",SpanMode.shallow)) if(entry.isFile) files~=entry.name;
		files.sort;
		static string nameOf(string file){ return file.baseName.stripExtension; }
		if(!arguments.length){
			if(files.length) B.lobbyChat(translated("Presets: %s",files.map!nameOf.join(", ")));
			else B.lobbyChat(translated("There are no presets. /preset save name: saves the settings of this lobby."));
			return;
		}
		auto words=arguments.findSplit(" ");
		bool save=icmp(words[0],"save")==0;
		auto name=(save?words[2]:arguments).strip.idup;
		if(!name.length){
			B.lobbyChat(translated("Usage: /preset save name"));
			return;
		}
		if(name.length>maxPresetName||!name.all!(c=>isAlphaNum(c)||c==' '||c=='-'||c=='_')){ // (it is the name of a file)
			B.lobbyChat(translated("The name of a preset has at most %s letters, digits, spaces, - and _.",maxPresetName));
			return;
		}
		auto existing=files.find!(file=>icmp(nameOf(file),name)==0);
		if(save){
			auto file=existing.empty?buildPath(presetFolder,name~".txt"):existing.front;
			mkdirRecurse(presetFolder);
			write(file,settingCommands().map!(line=>line~"\n").join);
			B.lobbyChat(translated(existing.empty?"Saved the preset %s (the settings without the map).":"Replaced the preset %s (the settings without the map).",nameOf(file)));
			return;
		}
		if(existing.empty){
			B.lobbyChat(translated("There is no preset named %s. /preset: list of presets.",name));
			return;
		}
		if(!isHost){
			B.lobbyChat(translated("Only the host can load a preset."));
			return;
		}
		say(playerName(me,options)," loads the preset ",nameOf(existing.front),".");
		silent=true; // (the settings are shown next to the chat, only problems are shown in it)
		scope(exit) silent=false;
		foreach(line;readText(existing.front).lineSplitter){
			line=line.strip;
			if(!line.length||line.startsWith("#")) continue;
			auto action=LobbyAction(LobbyActionType.chat,-1,Array!char(line.dup));
			Array!char effective;
			auto result=settingCommand(action,effective,options);
			if(result==0) B.lobbyChat(translated("Unknown command in the preset: %s",line));
			else if(result==1) perform(me,action,options);
		}
	}
	// slot of the player or computer player with this name (case insensitive), or the slot of the game with this number, -1: none
	int slotNamed(scope const(char)[] name){
		import std.uni: icmp;
		if(!name.length) return -1;
		foreach(i,ref slot;data.slots.data)
			if(slot.type.among(LobbySlotType.human,LobbySlotType.computer)&&icmp(slot.name.data,name)==0) return to!int(i);
		if(name.length>2||!name.all!(c=>'0'<=c&&c<='9')) return -1;
		auto number=to!int(name);
		return 1<=number&&number<=min(data.gameSlots,data.slots.length)?number-1:-1;
	}
	// slot of the other human player with this name (case insensitive), or whose name starts the text (followed by a space), -1: none
	// (the longest name that matches, so that names may have spaces)
	int humanSlotNamed(const(char)[] text,bool whole){
		import std.uni: icmp;
		int result=-1;
		size_t length=0;
		foreach(i,ref slot;data.slots.data){
			if(slot.type!=LobbySlotType.human||slot.player==me) continue;
			auto name=slot.name.data;
			if(!name.length||name.length>text.length||result!=-1&&name.length<=length) continue;
			if(name.length<text.length&&(whole||text[name.length]!=' ')) continue;
			if(icmp(text[0..name.length],name)!=0) continue;
			result=to!int(i);
			length=name.length;
		}
		return result;
	}
	// a line of the chat (from its parts), shown here and sent to the other players
	Array!char line;
	bool silent=false; // (while a preset is loaded)
	void say(scope const(char)[][] parts...)in{
		assert(isHost);
	}do{
		import serialize_;
		if(silent) return;
		line.length=0;
		foreach(part;parts) foreach(char c;part) line~=c;
		B.lobbyChat(line.data);
		if(network) line.serialized(&network.sendLobbyMessage);
	}
	void perform(int player,ref LobbyAction action,ref Options options)in{
		assert(isHost);
	}do{
		bool host=player==me;
		if(!data.allowed(player,host,action)) return;
		switch(action.type){
			case LobbyActionType.chat:
				import std.utf: validate;
				validate(action.text.data);
				say(playerName(player,options),": ",action.text.data);
				break;
			case LobbyActionType.emote:
				import std.utf: validate;
				validate(action.text.data);
				say(playerName(player,options)," ",action.text.data);
				break;
			case LobbyActionType.whisper:
				import std.utf: validate;
				validate(action.text.data);
				auto recipient=data.slots[action.slot].player;
				line.length=0;
				foreach(part;only("*",playerName(player,options),"* ",action.text.data)) foreach(char c;part) line~=c;
				if(recipient==me) B.lobbyChat(line.data);
				else if(network){
					import serialize_;
					line.serialized((scope ubyte[] message){ network.sendLobbyMessage(message,recipient); });
				}
				break;
			case LobbyActionType.boot:
				auto bootedPlayer=data.slots[action.slot].player;
				say(playerName(player,options)," boots ",playerName(bootedPlayer,options),"."); // (as the original)
				if(bootedPlayers.length<=bootedPlayer) bootedPlayers.length=bootedPlayer+1;
				bootedPlayers[bootedPlayer]=true;
				if(network) network.kickPlayer(bootedPlayer,null);
				break;
			case LobbyActionType.start: startRequested=true; break;
			case LobbyActionType.setSettings:
				data.apply(player,host,action);
				options.observerChat=data.settings.observerChat; // (the host's setting, which it synchronizes to the other players)
				if(network) network.updateSetting!"observerChat"(data.settings.observerChat);
				break;
			case LobbyActionType.setMap:
				string error;
				auto map=findMap(action.text.data,options,error);
				if(!map.length){
					if(player==me) B.lobbyChat(error);
					break;
				}
				changeMap(map,options);
				import std.path: baseName, stripExtension;
				say(playerName(player,options)," changes the map to ",map.baseName.stripExtension,".");
				auto numPlayers=numTeamPlayers(data.teamSizes.data), available=maxPlayersOnMap(options);
				if(numPlayers>available) B.lobbyChat(translated("The teams are for %s players, but the map only has room for %s.",numPlayers,available));
				break;
			case LobbyActionType.shuffle:
				data.apply(player,host,action);
				say(playerName(player,options)," shuffles the slots.");
				break;
			case LobbyActionType.setTeams:
				data.apply(player,host,action);
				updateGameSlots(options,true);
				Array!char teams;
				putTeamSizes!((const(char)[] text){ foreach(char c;text) teams~=c; })(action.teamSizes.data);
				say(playerName(player,options)," sets the teams to ",teams.data,".");
				break;
			case LobbyActionType.swapSlots:
				string nameOf(int slot){
					return data.slots[slot].name.length?data.slots[slot].name.data.idup:text("slot ",slot+1);
				}
				auto names=[nameOf(action.slot),nameOf(action.otherSlot)];
				data.apply(player,host,action);
				say(playerName(player,options)," swaps ",names[0]," and ",names[1],".");
				break;
			case LobbyActionType.observe:
				auto name=data.slots[action.slot].name.data.idup;
				bool observer=!data.slots[action.slot].observer;
				auto id=data.slots[action.slot].player;
				data.apply(player,host,action);
				if(id==player) say(name,observer?" observes the game.":" plays.");
				else say(playerName(player,options),observer?" makes ":" lets ",name,observer?" an observer.":" play.");
				break;
			case LobbyActionType.openSlots,LobbyActionType.closeSlots:
				data.apply(player,host,action);
				say(playerName(player,options),action.type==LobbyActionType.openSlots?" opens the closed slots.":" closes the open slots.");
				break;
			case LobbyActionType.setComputers:
				data.apply(player,host,action);
				auto numComputers=data.slots.data.count!((ref slot)=>slot.type==LobbySlotType.computer);
				say(playerName(player,options)," sets the number of computer players to ",to!string(numComputers),".");
				break;
			case LobbyActionType.propose:
				import std.utf: validate;
				validate(action.text.data);
				say(playerName(player,options)," proposes ",action.text.data," (host: /accept).");
				proposal.assign(action.text.data);
				break;
			default: data.apply(player,host,action); break;
		}
	}
	// network game: the players' slots and settings follow the lobby, and the lobby is replicated to the other players
	void publish()in{
		assert(isHost);
	}do{
		if(!network) return;
		import serialize_;
		int slotOf(int player){
			auto slot=data.slotOf(player);
			return slot!=-1&&slot<data.gameSlots&&!data.slots[slot].observer?slot:-1;
		}
		foreach(i,ref player;network.players.data) // (a slot is vacated before another player gets it)
			if(player.slot!=-1&&player.slot!=slotOf(to!int(i))) network.updateSlot(to!int(i),-1);
		foreach(i;0..to!int(network.players.length)) network.updateSlot(i,slotOf(i));
		foreach(i;0..min(data.sequences.length,network.players.length)) // (a player who joins again starts counting anew)
			if(!isConnectedStatus(network.players[i].status)) data.sequences[i]=0;
		data.replayDeclined.length=0;
		foreach(ref slot;data.slots.data){
			if(slot.type!=LobbySlotType.human||slot.observer||slot.player<0||slot.player>=network.players.length) continue;
			if(network.players[slot.player].settings.serverReplays) continue;
			if(data.replayDeclined.length) data.replayDeclined~=cast(char[])", ".dup;
			foreach(char c;slot.name.data) data.replayDeclined~=c;
		}
		foreach(ref slot;data.slots.data){
			if(slot.type!=LobbySlotType.human) continue;
			network.updateSetting!"observer"(slot.player,slot.observer);
			network.updateSetting!"team"(slot.player,slot.team);
			network.updateSetting!"randomGod"(slot.player,slot.god==randomGod);
			if(slot.god!=randomGod&&slot.god!=God.none) network.updateSetting!"spellbook"(slot.player,defaultSpells[slot.god]);
			else if(slot.god==God.none&&slot.customSpellbook) // (again, after a god was chosen)
				network.updateSetting!"spellbook"(slot.player,network.players[slot.player].settings.customSpellbook);
		}
		data.serialized(&network.replicateLobbyState);
	}
	// host (or local game): one step of the lobby, returns true once the game starts
	bool updateLobby(ref Options options)in{
		assert(isHost&&!gameStarting);
	}do{
		import serialize_;
		if(!lobbyInitialized) initializeLobby(options);
		updatePlayers(options);
		foreach(ref action;B.lobbyActions.data){
			if(!chatCommand(action,options)) continue;
			try perform(me,action,options);
			catch(Exception e){}
		}
		B.lobbyActions.length=0;
		if(network){
			foreach(ref packet;network.lobbyActions.data){
				try{
					LobbyAction action;
					auto actionData=packet.data.data;
					deserialize(action,ObjectState!B.init,actionData);
					perform(packet.sender,action,options);
					if(packet.sender>=0){
						if(data.sequences.length<=packet.sender) data.sequences.length=packet.sender+1;
						data.sequences[packet.sender]=max(data.sequences[packet.sender],action.sequence); // (also when not allowed)
					}
				}catch(Exception e) network.report!true(packet.sender,"sent a lobby action with wrong encoding: ",e.msg);
			}
			network.lobbyActions.length=0;
		}
		updateMapSlots(options); // (after the actions)
		updateContinuedSlots();
		nameComputers();
		if(network){
			network.advertisedMap=options.map;
			network.advertisedSlots=data.gameSlots;
			network.acceptingNewConnections=data.hasOpenSlot // (the host may have closed all slots)
				||data.campaign&&!isConnectedStatus(network.players[Network!B.creator].status); // (the player of the campaign can come back)
		}
		publish();
		// (the lobby can be opened without a map, e.g. from the main menu: the game only starts once a map is chosen)
		bool canStart=options.map.length&&(!data.campaign||campaign)&&(!data.scenario||data.slots[0].playing)&&(!network||allPlayersWaiting())&&playersReady();
		bool start=canStart&&(startRequested||!lobbyShown(options)||options.autoStart&&enoughPlayers(options));
		startRequested=false;
		if(!start&&lobbyShown(options)) B.showLobby(LobbyView(&data,me,true,canStart,options.map));
		return start;
	}
	// other players of a network game: show the lobby of the host and send it the actions of this player
	bool lobbyFollowed=false; // (the lobby of the host was shown)
	// client-side prediction: actions of this player that change the slots are shown at once, on top of the last lobby of the host,
	// until the host confirms them (LobbyData.sequences)
	LobbyData hostData;
	Array!LobbyAction pendingActions;
	int nextSequence=1;
	static bool predicted(LobbyActionType type){
		with(LobbyActionType) return !!type.among(nextGod,nextTeam,toggleReady,takeSlot);
	}
	bool gettingMap=false;
	void followLobby(ref Options options)in{
		assert(network&&!isHost&&!gameStarting);
	}do{
		import serialize_;
		lobbyFollowed=true;
		// getting the map from the host: the others see how much has arrived (the main loop sends the loading progress)
		if(network.waitingOnData){
			import std.math: isNaN;
			auto progress=network.mapDownloadProgress;
			loadingStatus.progress=isNaN(progress)?0.0f:progress;
			gettingMap=true;
		}else if(gettingMap){
			loadingStatus.progress=0.0f;
			gettingMap=false;
		}
		bool changed=false;
		if(network.lobbyStateReceived){
			network.lobbyStateReceived=false;
			auto stateData=network.lobbyState.data;
			deserialize(hostData,ObjectState!B.init,stateData);
			auto confirmed=me<hostData.sequences.length?hostData.sequences[me]:0;
			size_t kept=0;
			foreach(i;0..pendingActions.length) if(pendingActions[i].sequence>confirmed) swap(pendingActions[kept++],pendingActions[i]);
			pendingActions.length=kept;
			changed=true;
		}
		foreach(ref packet;network.lobbyMessages.data){
			try{
				auto lineData=packet.data.data;
				deserialize(line,ObjectState!B.init,lineData);
				import std.utf: validate;
				validate(line.data);
				B.lobbyChat(line.data);
			}catch(Exception e){}
		}
		network.lobbyMessages.length=0;
		foreach(ref action;B.lobbyActions.data){
			if(!chatCommand(action,options)||!data.allowed(me,false,action)) continue;
			action.sequence=nextSequence++;
			action.serialized(&network.sendLobbyAction);
			if(predicted(action.type)){
				pendingActions~=move(action);
				changed=true;
			}
		}
		B.lobbyActions.length=0;
		if(changed){ // (the lobby as the host will have it once it has performed the actions of this player that are on their way)
			data=hostData;
			foreach(ref action;pendingActions.data){
				if(!data.allowed(me,false,action)) continue;
				data.apply(me,false,action);
				data.applyRules();
			}
		}
		if(data.campaign) returnToCampaign(data.campaignGame,false,options);
		import std.file: exists;
		auto mapFilename=options.map.length&&options.mapHash!=0&&options.mapHash==network.hostSettings.mapHash&&exists(options.map)?options.map:null; // (preview: only a verified local copy of this player's map)
		if(data.slots.length) B.showLobby(LobbyView(&data,me,false,false,mapFilename));
	}
	// the host can start the game once no player in a slot is still connecting or downloading the map
	bool allPlayersWaiting()in{
		assert(network&&isHost);
	}do{
		foreach(i,ref player;network.players.data){
			if(i==network.host||!isConnectedStatus(player.status)) continue;
			if(player.requiredToControlState&&player.status!=PlayerStatus.pendingGameInit) return false;
		}
		return true;
	}
	// why the host cannot start the game yet (null: it can)
	string startProblem(ref Options options){
		if(!options.map.length) return translated("Choose a map first (/map name).");
		string[] names;
		foreach(ref slot;data.slots.data[0..data.gameSlots])
			if(slot.type==LobbySlotType.human&&!slot.observer&&!slot.ready) names~=slot.name.data.idup;
		if(names.length) return translated("Not ready yet: %s",names.join(", "));
		if(data.campaign&&!campaign) return translated("The saved wizard of this campaign was not found on this computer.");
		if(data.scenario&&!data.slots[0].playing) return translated("Somebody has to take the first slot, the player of the scenario.");
		if(network&&!allPlayersWaiting()) return translated("Some players are still connecting or downloading the map.");
		return null;
	}
	// the game only starts once the players in the slots of the game are ready (they can switch to "not ready")
	bool playersReady(){
		return data.slots.data[0..data.gameSlots].all!((ref slot)=>slot.type!=LobbySlotType.human||slot.observer||slot.ready);
	}
	// --auto-start: the host starts the game once enough players are ready to play (at most one for each slot that is not closed)
	bool enoughPlayers(ref Options options){
		int numAvailable=0, numReady=0;
		foreach(i,ref slot;data.slots.data[0..data.gameSlots]){
			if(slot.type==LobbySlotType.closed||data.locked(i)) continue;
			numAvailable++;
			if(slot.playing&&(slot.ready||slot.type==LobbySlotType.computer)) numReady++;
		}
		return numReady>=min(options.numSlots,max(1,numAvailable));
	}
	// game initialization from the lobby: only now the players whose slot does not get a wizard become observers
	// (the map has no altar for it, or it is not a slot of the game), their choices in the lobby are not changed before
	void initializeGame(ref Options options)in{
		assert(isHost&&lobbyInitialized);
	}do{
		Settings playerSettings(int player){ return network?network.players[player].settings:options.settings; }
		gameInit=.gameInit!B(map,sides,data,&playerSettings,options);
		if(campaign){
			import campaign: initCampaignGame;
			initCampaignGame(campaign,map,gameInit);
		}
		updateSpeechDurations();
		foreach(i,ref lobbySlot;data.slots.data){
			if(i<data.gameSlots&&(gameInit.slots[i].wizardIndex!=-1||gameInit.slots[i].mapSide!=-1&&!lobbySlot.observer)) continue;
			if(lobbySlot.type==LobbySlotType.human) lobbySlot.observer=true;
			else lobbySlot=LobbySlot.init;
		}
		publish();
		auto own=data.slotOf(me);
		slot=own!=-1&&!data.slots[own].observer?own:-1;
	}

	void updateSpeechDurations(){
		if(network) return; // (the players can have different languages)
		import maplanguage: localizedSpeechDurations;
		gameInit.speechDurations=localizedSpeechDurations(map.mapFolder);
	}

	void initController(ref Options options)in{
		assert(!!gameState);
	}do{
		if(!controller) controller=new Controller!B(hasSlot?slot:-1,gameState,network,recording,playback);
		if(hasSlot) controller.setControlledSlot(slot);
		controller.shareLag=options.shareLag;
		if(controller.replay){
			controller.replay.useStoredStates=options.quickContinue;
			if(options.replayLag) controller.replay.enableLag();
		}
		B.setState(controller.state);
		B.setController(controller);
	}

	// "Restart" in the defeat form of the original (lose, games without network): a new game from the same game initialization.
	// The recording of the game that ended is saved, the new game is recorded into nextRecordingFilename (if any).
	// Network games: once all players want it (see Network.requestRestart), the host sends the game initialization again
	bool canRestart(){ return state==LobbyState.readyToStart&&(network?network.restartPending:!data.continued)&&!playback&&gameState&&controller; }
	void restart(ref Options options,string nextRecordingFilename)in{
		assert(canRestart());
	}do{
		if(recording){
			recording.finalize(gameState.commands);
			writeln("saving recording to '",options.recordingFilename,"'");
			recording.save(options.recordingFilename,options.compressRecording);
			recording=null;
		}
		options.recordingFilename=nextRecordingFilename;
		startState=null;
		if(campaign) campaign.restartMission();
		updateSpeechDurations(); // (the language can have been changed)
		if(isHost) gameInit.gameId=newGameId(); // (a new game, the rest of the game initialization stays the same)
		if(network){
			import serialize_;
			if(!isHost){
				scope gameInitData=network.gameInitData.data;
				deserialize(gameInit,gameState.current,gameInitData);
				network.clearGameInitData();
				network.confirmRestart();
			}else gameInit.serialized(&network.restartGame);
		}
		writeln("game id: ",gameIdString(gameInit.gameId));
		auto supportRollback=network !is null;
		gameState=new GameState!B(map,sides,proximity,pathFinder,triggers,supportRollback);
		gameState.initMap();
		if(options.recordingFilename.length){
			recording=new Recording!B(options.map,map,sides,proximity,pathFinder,triggers);
			recording.gameInit=gameInit;
			recording.logCore=options.logCore;
			if(options.quickContinue) recording.logCore=max(recording.logCore,1);
		}
		gameState.initGame(gameInit);
		hasSlot=0<=slot&&slot<gameState.slots.length;
		wizId=hasSlot?gameState.slots[slot].wizard:0;
		controller=null;
		B.setState(gameState);
		import core.memory:GC;
		GC.collect();
		start(options);
	}

	void start(ref Options options)in{
		assert(state==LobbyState.readyToStart);
	}do{
		assert(!!gameState);
		gameState.commit();
		if(wizId) B.focusCamera(wizId);
		if(network && network.isHost) network.addSynch(gameState.committed.frame,gameState.committed.hash);
		if(recording) recording.stepCommitted(gameState.committed);
		initController(options);
		controller.start();
		if(toContinue) controller.updateSpeechDurations(); // (it can have been played in another language)
		if(options.focusOnStart) B.grabFocus();
		if(options.captureMouse) B.captureMouse();
		B.hideMouse(); // (should be hidden already, just to make sure)
	}
}
