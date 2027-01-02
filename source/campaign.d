// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// progress of a campaign, as in Sacrifice.exe (campaign game type: vtable 0x4c12e0)
//
// A saved wizard is at a level of the campaign (cmp.d). The level starts with its DEFAULT mission, that is when the wizard is
// saved (0x49ee20). In the ethereal realm the triggers choose one of the other missions of the level ("Set next mission") and end
// the map ("End mission": what happened there does not count, the wizard stays as before). After a mission without a chosen next
// mission, the next level starts. A victory changes the wizard (level, stats with boons, spells) and its campaign variables, a
// defeat does not.
module campaign;

import std.exception, std.string, std.conv: text, to;
import std.path: buildPath, baseName, stripExtension, extension;
import cmp, wiz;
import ntts: God;

enum MissionResult{ // (values of the original)
	restart=-2,
	ended=-1, // "End mission"
	defeat=0,
	victory=1,
}

// names of all campaigns: maps/Campaign/*.txt, *.cmp (0x49e290)
string[] campaignNames(){
	import std.file: dirEntries, SpanMode, isDir;
	import std.algorithm: canFind, sort;
	string[] result;
	auto folder=findPath("maps","Campaign");
	if(!folder||!isDir(folder)) return null;
	try foreach(entry;dirEntries(folder,SpanMode.shallow)){
		if(!isDescription(entry.name.extension)) continue;
		auto name=entry.name.baseName.stripExtension;
		if(!result.canFind!((a,b)=>!compareNoCase(a,b))(name)) result~=name;
	}catch(Exception e){}
	result.sort!((a,b)=>compareNoCase(a,b)<0);
	return result;
}
private bool isDescription(const(char)[] extension){ return !compareNoCase(extension,".cmp")||!compareNoCase(extension,".txt"); }
// the name as in the file system
string campaignFileName(const(char)[] name){
	foreach(existing;campaignNames()) if(!compareNoCase(existing,name)) return existing;
	return name.idup;
}
// a file .cmp is preferred over .txt (0x49ed90)
Campaign loadCampaignNamed(const(char)[] name){
	foreach(ext;[".cmp",".txt"]) if(auto file=findPath("maps","Campaign",(name~ext).idup)) return loadCampaign(file);
	throw new Exception(text("campaign ",name," not found in maps/Campaign"));
}

// how a campaign is played (chosen in the Campaign Options for custom campaigns, see campaignoptions.d)
struct CampaignRules{
	bool warlords=false; // the Warlord bot plays the enemy wizards
	bool lobby=false; // a lobby opens before every mission
	bool multiplayer=false; // other players can join this lobby and play the other wizards of the map (see campaignSlots)
	                        // (when the campaign is chosen: the multiplayer menu opens, where the player chooses whether and how they can)
	bool server=false; // the lobby is a game on the dedicated server (Internet mode, see SacScene.openInternetCampaign)
}

final class CampaignSession{
	string name; // file name of the campaign without extension
	CampaignRules rules;
	Campaign campaign;
	SavedWiz saved;
	Wiz atStart; // before the current mission: what a defeat goes back to
	Wiz atMission; // at the start of the current mission, raised to its level
	string mission=null; // map of the current mission
	string game=null; // current mission as a game on a relay or server: its id (see saveGame)
	bool missionStarted=false; // (atStart and atMission are those of the current mission)

	this(string name,SavedWiz saved,CampaignRules rules=CampaignRules.init){
		this.name=name;
		this.rules=rules;
		this.campaign=loadCampaignNamed(name);
		this.saved=saved;
	}

	string missionMap(const(char)[] filename){ // null: does not exist
		if(!filename.length) return null;
		if(!filename.extension.length) filename~=".scp";
		foreach(ref c;filename.dup) if(c=='/'||c=='\\') return null;
		return findPath("maps","Campaign",name,filename.idup);
	}
	// start of a level of the campaign: the wizard is saved, returns the map or null if this was the last level (0x49ee20)
	string startLevel(){
		auto level=campaign.findLevel(saved.wiz.campaignLevel);
		if(level==-1||!campaign.levels[level].missions[CampaignChoice.default_].length) return null;
		saved.wiz.campaignLevel=level;
		save();
		mission=missionMap(campaign.levels[level].missions[CampaignChoice.default_]);
		enforce(mission.length,text("mission ",campaign.levels[level].missions[CampaignChoice.default_]," of the campaign ",name," not found"));
		return mission;
	}
	void save(){
		import std.stdio: stderr;
		try saveWiz(saved);
		catch(Exception e) stderr.writeln("error writing ",saved.filename,": ",e.msg);
	}

	// The map was loaded and the game is about to start (0x49e960, 0x457750). randomGod: for a wizard that has not worked for any god yet
	void startMission(God god,int startLevel,lazy God randomGod){
		atStart=saved.wiz;
		saved.wiz.enterMission(god<=God.max?god:God.none,startLevel,randomGod);
		atMission=saved.wiz;
		missionStarted=true;
		saveGame();
	}
	void restartMission(){ // (Restart in the defeat form: the same game again)
		saved.wiz=atMission;
		missionStarted=true;
	}
	void leaveMission(){ // (left before the game has started: the same mission can be started again)
		if(missionStarted) saved.wiz=atStart;
		missionStarted=false;
	}

	// result of the mission (0x49ea00): after a victory finished is what became of the wizard (its level is that of the game)
	void endMission(MissionResult result,lazy Wiz finished){
		saved.wiz=result==MissionResult.victory?finished:atStart;
		missionStarted=false;
	}
	// the same mission from its start, after endMission with a defeat (Restart in the defeat form if the mission has a lobby)
	string repeatMission(){ return mission; }

	// Mission on a relay or server: if the player of the campaign loses the connection (or power), another player hosts the game until this
	// player is back (see Lobby.returnToCampaign). What only this player knows is in a file next to the saved wizard (only the last
	// mission of each wizard), so that the campaign goes on also if the program was started again.
	enum gameFileExtension=".mission";
	private enum gameFileHeader="SacEngine campaign mission 1";
	private string gameFilename(){ return saved.filename~gameFileExtension; }
	void startGame(string game){ // (the lobby of the mission was opened)
		this.game=game;
		missionStarted=false;
		saveGame();
	}
	private void saveGame(){
		import std.stdio: stderr;
		if(!game.length) return;
		auto wiz=missionStarted?&atStart:&saved.wiz;
		auto head=text(gameFileHeader,"\n",game,"\n",name,"\n",mission,"\n",rules.warlords?"warlords":"","\n",missionStarted?"started":"lobby","\n");
		try saveFile(gameFilename,cast(const(ubyte)[])head~wizData(*wiz)~wizData(missionStarted?atMission:*wiz));
		catch(Exception e) stderr.writeln("error writing ",gameFilename,": ",e.msg);
	}
	void endGame(){ // (the mission is over and the player leaves it)
		import std.file: exists, remove;
		if(!game.length) return;
		game=null;
		try if(exists(gameFilename)) remove(gameFilename);
		catch(Exception e){}
	}
	// the player is back in this game, started: the mission has started. null: it is not a game of a wizard on this computer
	static CampaignSession returnToGame(string game,bool started){
		import std.file: exists, dirEntries, SpanMode, read;
		import std.stdio: stderr;
		import std.algorithm: countUntil;
		foreach(campaignName;campaignNames()){
			auto folder=wizFolder(campaignName);
			if(!exists(folder)) continue;
			try foreach(entry;dirEntries(folder,SpanMode.shallow)){
				if(!entry.name.endsWith(gameFileExtension)) continue;
				auto data=cast(const(ubyte)[])read(entry.name);
				string[6] lines;
				bool complete=true;
				foreach(ref line;lines){
					auto length=(cast(const(char)[])data).representation.countUntil('\n');
					if(length==-1){ complete=false; break; }
					line=cast(string)data[0..length].idup;
					data=data[length+1..$];
				}
				if(!complete||lines[0]!=gameFileHeader||lines[1]!=game||data.length!=2*Wiz.sizeof) continue;
				auto atStart=parseWIZ(data[0..Wiz.sizeof]), atMission=parseWIZ(data[Wiz.sizeof..$]);
				if(started&&lines[5]!="started") continue;
				auto rules=CampaignRules(lines[4]=="warlords",true,true,true);
				// (not started: the player left while the mission was starting, and the others are in the lobby again)
				auto result=new CampaignSession(lines[2],SavedWiz(entry.name[0..$-gameFileExtension.length],started?atMission:atStart),rules);
				result.mission=lines[3];
				result.game=game;
				result.atStart=atStart;
				result.atMission=atMission;
				result.missionStarted=started;
				return result;
			}catch(Exception e) stderr.writeln("error reading ",folder,": ",e.msg);
		}
		return null;
	}
	// next map after endMission (0x49ef20, 0x49ea70), null: end of the campaign
	string nextMission(int choice,const(char)[] filename){
		auto level=saved.wiz.campaignLevel;
		if(0<=choice&&choice<=CampaignChoice.max&&0<=level&&level<numCampaignLevels)
			filename=campaign.levels[level].missions[choice]; // (0x49ee90)
		if(auto map=missionMap(filename)) return mission=map;
		saved.wiz.campaignLevel+=1;
		return startLevel();
	}
}

// Mithras and Marduk can only be chosen in custom games once the campaign was won in the two different ways (0x49fff0), other
// wizards always. (The variable BeatCampaign is 1 or 2 after the last mission. See also Options.lockCampaignRewards.)
bool wizardAvailable(char[4] tag){
	int needed=tag=="1ewc"?1:tag=="2awc"?2:0;
	if(!needed) return true;
	foreach(name;campaignNames()) foreach(ref saved;savedWizards(name))
		if(saved.wiz.getVariable("BeatCampaign")==needed) return true;
	return false;
}
// own spellbooks for multiplayer games: once the campaign was won in either way (0x4a0060)
bool customSpellbooksAvailable(){
	foreach(name;campaignNames()) foreach(ref saved;savedWizards(name))
		if(saved.wiz.getVariable("BeatCampaign")) return true;
	return false;
}

import state, sacmap, sacspell, nttData, stats;
import sids: singlePlayerSide;
import levl: Levl;

// The slots in the lobby of a mission: the player of the campaign, then the other wizards of the map (one for each side), first those
// that are hostile to the player. In the game, whoever has such a slot controls the wizard that the map places, with its level, souls
// and spells, instead of the computer. Wizards that only appear in scenes have no slot: their sides are not played by the computer,
// or they are not on the minimap (e.g. Abraxus in PE02, Shakti in PE03). Many missions have no other wizard (e.g. all of the first level).
struct CampaignSlot{
	int side=-1;
	string name; // (of the wizard, for the player of the campaign: null)
	God god;
	int team=-1; // (as shown in the lobby: 0: the player and allies, 1: enemies, -1: neutral)
	bool mapWizard=false; // (the map places the wizard of this slot, otherwise whoever has the slot brings an own one)
}
CampaignSlot[] campaignSlots(string map){
	import lobby: readMapSides;
	import ntts: NTTs, Flags;
	import sids: Side, PlayerAssignment;
	import std.algorithm: sort, canFind, SwapStrategy;
	Side[] sides;
	NTTs entities;
	readMapSides(map,sides,entities);
	auto player=singlePlayerSide(sides);
	enforce(player!=-1,"campaign: the map has no side for the player");
	uint allies=0, enemies=0, computers=0;
	foreach(ref side;sides){
		if(side.id==player) allies=side.allies, enemies=side.enemies;
		if(side.assignment&PlayerAssignment.aiSide) computers|=1u<<side.id;
	}
	CampaignSlot[] result;
	foreach(ref wizard;entities.wizards){
		if(wizard.side>=neutralSide||wizard.side==player||!(computers&1u<<wizard.side)||wizard.flags&(Flags.corpse|Flags.notOnMinimap)) continue;
		if(result.canFind!(slot=>slot.side==wizard.side)) continue;
		string name="Wizard";
		foreach(ref known;campaignWizards) if(known.tag==wizard.tag) name=known.name;
		auto team=allies&1u<<wizard.side?0:enemies&1u<<wizard.side?1:-1;
		result~=CampaignSlot(cast(int)wizard.side,name,wizard.allegiance<=God.max?wizard.allegiance:God.none,team,true);
	}
	static int order(int team){ return team==1?0:team==-1?1:2; }
	result.sort!((a,b)=>order(a.team)<order(b.team),SwapStrategy.stable);
	return CampaignSlot(player,null,God.none,0)~result;
}
// The slots in the lobby of a scenario ("Open Lobby" on the scenario screen): its player, then sides for more players, if the map has any
// (they are marked for a player and have an altar, but no wizard, and they are not played by the computer), then the other wizards of the
// map as above. In the first ones players have their own wizards.
CampaignSlot[] scenarioSlots(B)(string map,out Levl levl){
	import lobby: readMapSides, altarSides;
	import ntts: NTTs;
	import sids: Side, PlayerAssignment;
	import std.algorithm: any;
	Side[] sides;
	NTTs entities;
	readMapSides(map,sides,entities,&levl);
	auto mapSides=new Sides!B(sides);
	auto result=singlePlayerSide(sides)!=-1?campaignSlots(map):[CampaignSlot(mapSides.scenarioSide(0),null,God.none,0)];
	auto player=result[0].side, altars=altarSides(entities);
	CampaignSlot[] others;
	foreach(i;1..32){ // (in the order of the slots of a scenario from the command line)
		auto side=mapSides.scenarioSide(i);
		if(!(0<=side&&side<31)||side==player||!(altars&1u<<side)||entities.wizards.any!(wizard=>wizard.side==side)) continue;
		foreach(ref info;sides){
			if(info.id!=side||info.assignment&PlayerAssignment.aiSide) continue;
			if(!(info.assignment&(PlayerAssignment.multiplayerMask|PlayerAssignment.singleplayerSide))) continue;
			others~=CampaignSlot(side,null,God.none,info.allies&1u<<player?0:info.enemies&1u<<player?1:-1);
		}
	}
	return result[0]~others~result[1..$];
}

// the game initialization of a mission (single player: the wizard of the first slot is the saved one)
void initCampaignGame(B)(CampaignSession session,SacMap!B map,ref GameInit!B gameInit){
	import std.random: uniform;
	import std.algorithm: min, max, countUntil;
	auto startLevel=to!int(map.levl.singleStartLevel);
	repairWizard!B(session.saved.wiz);
	session.startMission(map.levl.singleAssociatedGod,startLevel,cast(God)uniform!"[]"(1,5));
	auto side=singlePlayerSide(map.sids);
	auto index=gameInit.wizards.countUntil!(wizard=>wizard.side==side);
	enforce(side!=-1&&index!=-1,"campaign: the map has no side for the player");
	auto wiz=&session.saved.wiz;
	with(gameInit.wizards[index]){
		tag=to!WizardTag(wiz.tag);
		name=displayName(wiz.name);
		souls=to!int(map.levl.singleSouls);
		level=wiz.level;
		experience=wiz.experience;
		minLevel=min(startLevel,wiz.level);
		maxLevel=max(min(9,to!int(map.levl.singleMaxLevel)),wiz.level); // (a wizard above the level of the map stays as it is)
		spellbook=typeof(spellbook).init;
		void addSpell(int level,char[4] tag){
			if(tag !in spels&&tag !in cre8s&&tag !in strcs) return;
			spellbook.addSpell(level,SacSpell!B.get(tag));
		}
		foreach(tag;wiz.spells) addSpell(0,tag);
		Wiz later=*wiz; // (what it learns when it reaches another level in the game)
		while(later.level<maxLevel){
			auto known=later.numSpells;
			later.levelUp();
			foreach(tag;later.spells[known..$]) addSpell(later.level,tag);
		}
	}
	gameInit.mapWarlords=session.rules.warlords;
	gameInit.campaign.active=true;
	foreach(i,stat;wiz.stats) gameInit.campaign.stats[i]=stat;
	gameInit.campaign.maxMana=wiz.maxMana;
	gameInit.campaign.variables=null;
	foreach(ref variable;wiz.variables) gameInit.campaign.variables~=GameInit!B.CampaignVariable(variable.name.idup,variable.value);
}

// Earlier versions saved the speed without what e.g. Speed Up or being a ghost had added to it, down to 0, so that the wizard could
// not move in the next mission. No mission makes the wizard slower than at the start.
void repairWizard(B)(ref Wiz wiz){
	import sacobject: SacObject;
	import ntts: Wizard;
	auto tag=to!WizardTag(wiz.tag);
	auto stats=SacObject!B.getSAXS!Wizard(tag).creatureStats(0);
	foreach(stat;[WizStat.runningSpeed,WizStat.flyingSpeed]){
		short usual;
		getWizStat(stats,stat,usual);
		if(wiz.stats[stat]<usual) wiz.stats[stat]=usual;
	}
}

// at the start of the game: stats with boons, and the campaign variables (called from state.initGame)
// wizardId: the wizard of the player (a map can have other wizards on the same side, e.g. CR01)
void initCampaignMission(B)(ref GameInit!B gameInit,int wizardId,ObjectState!B state){
	import trig_state: initializeTriggers;
	state.movingObjectById!((ref obj,campaign){
		foreach(stat;__traits(allMembers,WizStat)) setWizStat(obj.creatureStats,__traits(getMember,WizStat,stat),campaign.stats[__traits(getMember,WizStat,stat)]);
		obj.creatureStats.health=obj.creatureStats.maxHealth;
		obj.creatureStats.mana=obj.creatureStats.maxMana=campaign.maxMana;
	},(){})(wizardId,&gameInit.campaign);
	initializeTriggers(state.trig,state);
	state.trig.campaign=true;
	auto triggers=state.triggers;
	foreach(i,name;triggers.campaignVariables){
		if(name is null) continue;
		foreach(ref variable;gameInit.campaign.variables)
			if(!compareNoCase(variable.name,name)) state.trig.variableValues[triggers.variableOffsets[i]]=variable.value;
	}
}

// the saved wizard after the game (0x44fee0, 0x4a04d0), and its campaign variables (0x47d9d0)
Wiz finishedWizard(B)(CampaignSession session,int wizardId,ObjectState!B state){
	import std.algorithm: min, max;
	auto result=session.saved.wiz;
	if(auto wizard=state.getWizard(wizardId)){
		auto difference=wizard.level-result.level;
		while(result.level<wizard.level) result.levelUp();
		result.level=wizard.level;
		result.experience=max(0,min(cast(int)wizard.experience,xpForLevel[wizard.level+1]-1));
		result.kills+=wizard.wizardStatistics.foesKilled;
		result.gibs+=wizard.wizardStatistics.foesGibbed;
		auto stats=session.saved.wiz.stats;
		state.movingObjectById!((ref obj,stats,result){
			foreach(stat;__traits(allMembers,WizStat)) getWizStat(obj.creatureStats,__traits(getMember,WizStat,stat),(*stats)[__traits(getMember,WizStat,stat)]);
			result.maxMana=statToRetailUnits(obj.creatureStats.maxMana,1.0f);
		},(){})(wizard.id,&stats,&result);
		stats[WizStat.meleeAccuracy]+=50*difference; // (level ups in the game do not change these two in sacengine)
		stats[WizStat.meleeEvasion]+=50*difference;
		stats[WizStat.god]=0<=result.level&&result.level<result.gods.length?result.gods[result.level]:0;
		result.stats=stats;
		result.unknown0=session.saved.wiz.unknown0+18*difference;
	}
	foreach(i,name;state.triggers.campaignVariables)
		if(name !is null) result.setVariable(name,state.trig.variableValues[state.triggers.variableOffsets[i]]);
	return result;
}

// base stats in the units of the game data (without the effects that change the current stats for some time, see InterpolatedStat)
private import trig_state: statToRetailUnits;
private void wizStat(alias access)(ref CreatureStats stats,WizStat stat){
	// stat of the creature, its unit
	final switch(stat) with(WizStat){
		case meleeAccuracy: return access(stats.meleeAccuracy,1.0f);
		case meleeEvasion: return access(stats.meleeEvasion,1.0f);
		case runningSpeed: return access(stats.runningSpeed,1e2f);
		case flyingSpeed: return access(stats.flyingSpeed,1e2f);
		case health: return access(stats.maxHealth,1.0f);
		case regeneration: return access(stats.regeneration,60.0f);
		case drain: return access(stats.drain,1e3f);
		case rangedAccuracy: return access(stats.rangedAccuracy,1.0f);
		case meleeResistance: return access(stats.meleeResistance,1e3f);
		case directSpellResistance: return access(stats.directSpellResistance,1e3f);
		case splashSpellResistance: return access(stats.splashSpellResistance,1e3f);
		case directRangedResistance: return access(stats.directRangedResistance,1e3f);
		case splashRangedResistance: return access(stats.splashRangedResistance,1e3f);
		case aggressiveness, god, manaGainFactor: return; // (not among the stats of a creature in sacengine)
	}
}
void setWizStat(ref CreatureStats stats,WizStat stat,int value){
	wizStat!((ref base,factor){ base=value/factor; })(stats,stat);
}
void getWizStat(ref CreatureStats stats,WizStat stat,ref short value){
	auto result=&value;
	wizStat!((ref base,factor){ *result=cast(short)statToRetailUnits(base,factor); })(stats,stat);
}
