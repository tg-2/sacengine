// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Saved games of the original (saves\games\<name>.sac, version "1200"), only for reading.
//
// The file has what the original writes field by field (I_SAVEGAME, records described by tables such as 0x4d4268 in Sacrifice.exe
// and 0x16056568 in Game3d.dll), including much that only its own code can use: processes, models, particles, sounds. So the game
// cannot go on exactly as in the original: the map is started as usual, and then everything is changed to what the file says about
// it. This gives the wizards with their spells, souls and experience, creatures and corpses with their statistics and orders,
// souls, buildings with their health and owners, sides and what they have explored, and the triggers with their variables and
// objectives. What is being done at this moment is not taken over: spells that are cast or have an effect on something, projectiles,
// creatures that are thrown, rituals, speeches, and scars of the terrain. A building that is being built is not finished, the wizard
// gets back the mana. Only the state at the time of saving is known, see Recording.start.
module sac;

import std.exception, std.conv: text, to;
import std.stdio: File, stderr;
import dlib.math;
import savegame: SaveInfo, SavedCampaign, thumbnailSize;
import wiz: Wiz, parseWIZ, findFile, findPath, wizFolder, displayName;
import util;

private enum magic="Sacrifice saved game1200";
private enum headerSize=0x17d, thumbnailBytes=2*thumbnailSize*thumbnailSize, settingsOffset=0x168;
private enum wizSize=0x21b8;
private enum Element{ // (after the header, each with its number)
	end=-1,
	game=1,
	player=2,
	ntt=3,
	sound=4,
	mode=5,
}

private struct Reader{
	const(ubyte)[] data;
	const(ubyte)[] read(size_t length){
		enforce(length<=data.length,"unexpected end of file");
		auto result=data[0..length];
		data=data[length..$];
		return result;
	}
	int readInt(){ return Record(read(4)).get!int(0); }
	size_t readCount(size_t size){ // (number of entries of this size that follow)
		auto count=cast(uint)readInt();
		enforce(count<=data.length/size,"bad number of entries");
		return count;
	}
	Record record(size_t size=0){ // (size: what it must have at least)
		auto result=Record(read(readCount(1)));
		enforce(result.data.length>=size,"bad record");
		return result;
	}
}
// The fields of a record are stored one after the other, the comments have their place in the object of the original
private struct Record{
	const(ubyte)[] data;
	T get(T)(size_t offset)const{
		enforce(offset+T.sizeof<=data.length,"bad record");
		union Value{ T value; ubyte[T.sizeof] bytes; }
		Value result;
		result.bytes[]=data[offset..offset+T.sizeof];
		return result.value;
	}
	string getString(size_t offset,size_t length)const{
		enforce(offset+length<=data.length,"bad record");
		auto result=cast(const(char)[])data[offset..offset+length];
		foreach(i,char c;result) if(!c) return result[0..i].idup;
		return result.idup;
	}
}

private SaveInfo parseHeader(ref Reader reader){
	auto header=Record(reader.read(headerSize));
	enforce(header.data[0..magic.length]==cast(const(ubyte)[])magic,"not a saved game, or not of the last version of the game");
	SaveInfo info;
	info.time=header.get!int(0x18);
	info.mode=header.getString(0x1c,32);
	info.wizard=displayName(header.getString(0x3c,32));
	info.map=header.getString(0x5c,260);
	auto picture=reader.read(thumbnailBytes);
	info.thumbnail=new ubyte[](3*thumbnailSize*thumbnailSize);
	foreach(i;0..thumbnailSize*thumbnailSize){ // (RGB 565)
		auto color=picture[2*i]|picture[2*i+1]<<8;
		info.thumbnail[3*i]=cast(ubyte)((color>>11)*255/31);
		info.thumbnail[3*i+1]=cast(ubyte)((color>>5&63)*255/63);
		info.thumbnail[3*i+2]=cast(ubyte)((color&31)*255/31);
	}
	// the map, as it is called here
	import std.array: split, replace;
	if(auto path=findPath(info.map.replace("/","\\").split("\\"))) info.map=path;
	// the wizard of the campaign
	enforce(reader.readInt()==Element.mode,"unexpected element");
	auto wiz=parseWIZ(reader.read(wizSize).dup), atStart=parseWIZ(reader.read(wizSize).dup);
	reader.read(0x100); // (the next mission if a trigger has chosen it by its file name)
	import campaign: campaignNames, campaignFileName;
	import cmp: compareNoCase;
	foreach(name;campaignNames()){
		if(compareNoCase(name,info.mode)) continue;
		auto saved=new SavedCampaign();
		saved.name=name;
		saved.mission=info.map;
		auto folder=wizFolder(name);
		auto file=(wiz.name~".wiz").idup;
		import std.path: buildPath;
		auto existing=findFile(folder,file);
		saved.filename=existing?existing:buildPath(folder,file);
		saved.wiz=saved.atMission=wiz;
		saved.atStart=atStart;
		info.campaign=saved;
	}
	return info;
}

SaveInfo readSacInfo(File file){
	auto data=file.rawRead(new ubyte[](headerSize+thumbnailBytes+4+2*wizSize+0x100));
	auto reader=Reader(data);
	return parseHeader(reader);
}

private struct SacSide{
	int id;
	uint allies, enemies, flags;
	const(ubyte)[] explored; // (256x256, 0: never seen)
}
private struct SacOrder{
	int type, target;
	Vector3f position;
	float facing;
}
private enum NttClass{ wizard=1, soul=2, creature=4, building=0x10, effect=0x20, marker=0x40, camera=0x80 }
private struct SacNtt{
	NttClass class_;
	int id, mapId, side, flags;
	char[4] tag;
	Vector3f position;
	float facing=0.0f;
	// buildings: components
	int mainComponent, top, damageLevel, health, maxHealth, activeLevel;
	float progress=1.0f;
	// creatures and wizards
	char[4] stateGroup, state; // (of its FSM)
	short[24] stats, baseStats; // (see wiz.WizStat)
	int mana, maxMana, souls, kills, gibs, guarded;
	SacOrder[] orders;
	// souls: number is in souls
	int corpse, collector;
	// wizards
	string name;
	ubyte[20] gods;
	int level, experience, refund;
	char[4][] spells;
	static struct Cooldown{ char[4] tag; int remaining, total; } // (ticks)
	Cooldown[] cooldowns;
}
private struct SacRun{
	int trigger, side;
	uint flags;
	int offset, wakeTick;
	int[8] locals;
}
private struct SacVariable{ int[32] values; }
private struct SacGame{
	int tick, playerNtt, playerSide;
	ubyte[21] settings; // (see 0x4a1b10)
	uint hiddenInterfaceElements;
	int gameTimer;
	bool gameTimerShown;
	uint[] objectives;
	SacVariable[] variables;
	SacRun[] runs;
	SacSide[] sides;
	SacNtt[] ntts;
}

// (what is not used is skipped; its length has to be known, as there is no index)
private void skipModel(ref Reader reader){ // (MODEL::SaveModel in Game3d.dll)
	auto class_=reader.readInt(), tag=reader.readInt();
	if(!class_) return;
	auto record=reader.record();
	switch(class_){
		case 0x10: reader.read(0x140); break; // animation (SAXSINSTANCE::Save)
		case 0x11: // MRMINSTANCE::Save: up to 4 sets of vertices, each either a frame of the model or its own vertices
			foreach(i;0..4){
				if(reader.readInt()!=-1) continue;
				import nttData: bldgModls;
				import util: readFile;
				char[4] name=(cast(char[4]*)&tag)[0..1][0];
				auto file=name in bldgModls;
				enforce(!!file,text("unknown model '",name,"'"));
				auto model=readFile(*file);
				enforce(model.length>=8,text("bad model '",name,"'"));
				reader.read(40*size_t(*cast(uint*)&model[4]));
			}
			break;
		case 0x12: reader.read(24*size_t(record.get!uint(164))); break; // WIDGET::Save
		case 0x2a: reader.read(0x60*size_t(record.get!uint(212))); break; // PARTICLESYSTEM::Save
		default: break;
	}
}
private void skipLand(ref Reader reader){ // (LAND::Save, ATMOS::SaveAll in Game3d.dll)
	enum size=256;
	reader.record();
	foreach(i;0..3) reader.read(2*((size+2)*size+4));
	reader.readInt();
	foreach(i;0..reader.readCount(12+4096)) reader.read(12+4096); // scars
	foreach(i;0..reader.readCount(4)){ // rain, snow
		reader.readInt();
		reader.record();
	}
}
private void skipRelations(ref Reader reader){ reader.read(8*reader.readCount(8)); }

private SacSide parseSide(ref Reader reader){
	SacSide side;
	side.id=reader.readInt();
	auto record=reader.record(444); // 0x4d4a38
	side.allies=record.get!uint(4); // +0x14
	side.enemies=record.get!uint(8); // +0x18
	side.flags=record.get!uint(12); // +0x1c
	skipRelations(reader);
	if(record.get!int(200)){ // +0x13c
		reader.readInt();
		side.explored=reader.read(256*256);
	}
	if(record.get!int(204)) reader.record(); // +0xd8: its AI
	return side;
}
private SacNtt parseNtt(ref Reader reader){
	import std.math: atan2;
	import std.traits: EnumMembers;
	SacNtt ntt;
	ntt.class_=cast(NttClass)reader.readInt();
	{
		auto record=reader.record(504); // 0x4d4268
		ntt.facing=atan2(-record.get!float(24+4*3),record.get!float(24+4*4)); // +0x194: matrix, the second row points forward
		foreach(i,ref x;ntt.position.arrayof) x=record.get!float(60+4*i); // +0x1b8
		ntt.side=record.get!int(80); // +0x1c8
		ntt.flags=record.get!int(188); // +0x238
		ntt.mapId=record.get!int(492); // +0x414
		ntt.id=record.get!int(496); // +0x418
		ntt.tag=record.get!(char[4])(500); // +0x41c
	}
	reader.record(); // 0x4d41f8
	foreach(i;0..4) foreach(j;0..reader.readCount(24)) reader.record(); // 0x4d40d8
	skipModel(reader);
	switch(ntt.class_) with(NttClass){
		case effect: reader.record(); break; // 0x4d4488
		case marker: reader.read(12*size_t(reader.record(40).get!uint(36))); break; // 0x4d44a8
		case camera: break;
		case soul:
			auto record=reader.record(80); // 0x4d4528
			ntt.corpse=record.get!int(0); // +0x430
			ntt.souls=record.get!int(16); // +0x440
			ntt.collector=record.get!int(52); // +0x464
			break;
		case building:
			reader.record(); // 0x4d4618
			auto record=reader.record(200); // 0x4d4668
			ntt.progress=record.get!float(0); // +0x444
			ntt.mainComponent=record.get!int(4); // +0x448
			ntt.top=record.get!int(64); // +0x47c: what is built on this manafount
			ntt.damageLevel=record.get!int(68); // +0x480 (0x465360: 1: damaged, 2: destroyed)
			ntt.tag=record.get!(char[4])(76); // +0x488
			ntt.health=record.get!int(80); // +0x48c
			ntt.maxHealth=record.get!int(84); // +0x490
			ntt.activeLevel=record.get!int(192); // +0x4fc
			break;
		case creature, wizard:
			reader.record(); // 0x4d4618
			auto record=reader.record(976); // 0x4d4728
			ntt.guarded=record.get!int(36); // +0x5c8
			auto group=record.get!(ubyte[4])(68), state=record.get!(ubyte[4])(72); // +0x5fc
			foreach(i;0..4) ntt.stateGroup[i]=group[3-i], ntt.state[i]=state[3-i];
			ntt.stats=record.get!(short[24])(776); // +0x8c4
			ntt.baseStats=record.get!(short[24])(824); // +0x8f4
			ntt.mana=record.get!int(928); // +0xb20
			ntt.maxMana=record.get!int(932); // +0xb24
			ntt.souls=record.get!int(956); // +0xb44
			ntt.kills=record.get!int(960); // +0xb48
			ntt.gibs=record.get!int(964); // +0xb4c
			reader.read(20);
			foreach(i;0..reader.readCount(32)){ // (the current one is first)
				auto order=Record(reader.read(32));
				if(order.get!int(28)&0x20) continue; // (a target that the creature has chosen by itself)
				ntt.orders~=SacOrder(order.get!int(0),order.get!int(4),Vector3f(order.get!float(8),order.get!float(12),order.get!float(16)),order.get!float(20));
			}
			if(ntt.class_==creature) break;
			record=reader.record(2272); // 0x4d4978
			auto manaLeft=record.get!int(8), manaSteps=record.get!int(12), manaCost=record.get!int(16); // +0xb84, for the spell that is being cast
			if(manaSteps>0&&0<manaLeft&&manaLeft<manaSteps) ntt.refund=cast(int)(long(manaCost)*(manaSteps-manaLeft)/manaSteps);
			foreach(category;0..3){ // +0xba0
				auto offset=36+0x1c4*category;
				auto count=record.get!int(offset);
				enforce(0<=count&&count<=16,"bad number of spells");
				foreach(i;0..count){
					auto entry=offset+4+0x1c*i;
					ntt.cooldowns~=SacNtt.Cooldown(record.get!(char[4])(entry),record.get!int(entry+20),record.get!int(entry+24));
				}
			}
			ntt.gods=record.get!(ubyte[20])(1928); // +0x1308
			ntt.level=record.get!int(1956); // +0x1324
			ntt.experience=record.get!int(1960);
			auto numSpells=record.get!int(1964);
			enforce(0<=numSpells&&numSpells<=68,"bad number of spells");
			foreach(i;0..numSpells) ntt.spells~=record.get!(char[4])(1968+4*i); // +0x1330
			ntt.name=displayName(record.getString(2240,32)); // +0x1440
			break;
		default: throw new Exception(text("unknown class of objects ",cast(int)ntt.class_));
	}
	return ntt;
}
private SacGame parseGame(ref Reader reader,size_t numObjectives,size_t numVariables,const(uint)[] triggerSides){
	SacGame game;
	enforce(reader.readInt()==Element.game,"unexpected element");
	{
		auto record=reader.record(669); // 0x4d4138
		foreach(i;1..4) game.hiddenInterfaceElements|=record.get!uint(4*i);
		game.tick=record.get!int(304); // +0x27c
		game.playerNtt=record.get!int(316); // +0x290
		game.playerSide=record.get!int(320); // +0x294
		game.settings=record.get!(ubyte[21])(592); // +0x29c
	}
	foreach(i;0..12) skipRelations(reader);
	reader.record(); // music, 0x4c8b30
	{
		auto record=reader.record(8); // 0x4d17e0
		game.gameTimer=record.get!int(0);
		game.gameTimerShown=record.get!int(4)!=0;
	}
	foreach(i;0..numObjectives) game.objectives~=reader.readInt();
	foreach(i;0..numVariables){
		game.variables~=SacVariable(reader.record(132).get!(int[32])(0)); // 0x4d16f0
		reader.readInt();
	}
	foreach(trigger,sides;triggerSides){
		auto running=cast(uint)reader.readInt();
		enforce(!(running&~sides),"the triggers of the map are different");
		foreach(side;0..32){
			if(!(running&1u<<side)) continue;
			auto record=reader.record(44); // 0x4d1720
			game.runs~=SacRun(cast(int)trigger,side,record.get!uint(0),record.get!int(4),record.get!int(8),record.get!(int[8])(12));
		}
	}
	foreach(i;0..reader.readCount(12)){ // speech history
		reader.record();
		reader.record();
		reader.readInt();
	}
	skipLand(reader);
	for(;;){
		auto element=reader.readInt();
		switch(element){
			case Element.end: return game;
			case Element.sound:
				reader.readInt();
				reader.record();
				if(Reader(reader.data).readInt()==28) reader.record();
				break;
			case Element.player: game.sides~=parseSide(reader); break;
			case Element.ntt: game.ntts~=parseNtt(reader); break;
			default: throw new Exception(text("unknown element ",element));
		}
	}
}

import state, sacmap, sacobject, recording_, nttData, stats;
import ntts: God, Flags, Wizard;
import options: SpellSpec;
import options: GameMode;
import sacspell: SacSpell;
import std.algorithm: min, max, swap;

Recording!B loadSac(B)(string filename,out SaveInfo info){
	import std.file: read;
	scope(failure) stderr.writeln("error: failed to read the saved game of the original ",filename);
	auto data=cast(const(ubyte)[])read(filename);
	auto reader=Reader(data);
	info=parseHeader(reader);
	auto gameType=cast(GameMode)data[settingsOffset+8]; // (the table of the original at 0x4d3f50 has the same numbers)
	enforce(GameMode.min<=gameType&&gameType<=GameMode.max,"unknown game type");
	// the map (as serialize_.loadRecordingMap)
	import std.file: exists;
	enforce(exists(info.map),text("map not found: ",info.map));
	auto map=loadSacMap!B(info.map);
	auto recording=new Recording!B(info.map,map,new Sides!B(map.sids),new Proximity!B(),new PathFinder!B(map),new Triggers!B(map.trig,map.ntts));
	auto numObjectives=recording.triggers.objectives.length, numVariables=recording.triggers.variableNames.length;
	uint[] triggerSides;
	foreach(ref trigger;map.trig.triggers) triggerSides~=trigger.sides;
	if(gameType!=GameMode.scenario){ // instead of the triggers of the map, the original has those of the game type (Scapex.wad): dflt, kill, domn, soul
		numObjectives=0;
		numVariables=gameType==GameMode.skirmish?0:gameType==GameMode.domination?4:3;
		triggerSides=new uint[](gameType==GameMode.skirmish?2:gameType==GameMode.domination?8:6);
		triggerSides[]=-1;
	}
	auto game=parseGame(reader,numObjectives,numVariables,triggerSides);
	foreach(ref ntt;game.ntts){
		ntt.position.z-=map.originalHeight;
		foreach(ref order;ntt.orders) order.position.z-=map.originalHeight;
	}

	recording.gameInit=initialization!B(game,gameType,info,map);
	// the start of the game, then what has changed since then
	auto gameState=new GameState!B(map,recording.sides,recording.proximity,recording.pathFinder,recording.triggers,false);
	auto oldPlayAudio=playAudio;
	playAudio=false;
	scope(exit) playAudio=oldPlayAudio;
	gameState.initMap();
	gameState.rollback();
	gameState.initGame(recording.gameInit);
	Import!B(gameState.current,&game,gameState.slots.length?gameState.slots[0].wizard:0).run();
	recording.start=new ObjectState!B(map,recording.sides,recording.proximity,recording.pathFinder,recording.triggers);
	recording.start.copyFrom(gameState.current);
	Array!(Array!(Command!B)) commands;
	commands.length=game.tick+1;
	recording.finalize(commands);
	return recording;
}

private enum SettingsFlags{ alwaysGib=2, friendlyFire=8, alliedVision=0x40, revealBlueSouls=0x400 } // (0x4dabc5)
private GameInit!B initialization(B)(ref SacGame game,GameMode gameType,ref SaveInfo info,SacMap!B map){
	import lobby: newGameId;
	import bots.shiny: SideType;
	GameInit!B gameInit;
	gameInit.gameId=newGameId();
	auto settings=Record(game.settings[]);
	auto flags=settings.get!uint(9);
	bool skirmish=gameType!=GameMode.scenario;
	gameInit.gameMode=gameType;
	gameInit.gameModeParam=settings.get!int(13);
	void addWizard(ref SacNtt ntt,bool human){
		GameInit!B.Wizard wizard;
		foreach(tag;wizards) if(tag==ntt.tag) wizard.tag=tag;
		if(wizard.tag!=ntt.tag) throw new Exception(text("unknown wizard '",ntt.tag,"'"));
		wizard.name=ntt.name;
		wizard.side=ntt.side;
		if(skirmish){
			wizard.souls=settings.get!ubyte(1);
			wizard.level=wizard.minLevel=settings.get!ubyte(2);
			wizard.maxLevel=settings.get!ubyte(3);
			wizard.xpRate=settings.get!ubyte(6)/32.0f;
		}else{
			wizard.souls=to!int(map.levl.singleSouls);
			wizard.level=wizard.minLevel=to!int(map.levl.singleStartLevel);
			wizard.maxLevel=to!int(map.levl.singleMaxLevel);
		}
		wizard.spellbook=getSpellbook!B(spellsFromGods(ntt.gods));
		gameInit.slots~=GameInit!B.Slot(cast(int)gameInit.wizards.length,human?SideType.human:SideType.shinyBot);
		gameInit.wizards~=wizard;
	}
	foreach(ref ntt;game.ntts) if(ntt.class_==NttClass.wizard&&ntt.id==game.playerNtt) addWizard(ntt,true);
	enforce(gameInit.slots.length==1,"the player has no wizard");
	if(skirmish){
		foreach(ref ntt;game.ntts) if(ntt.class_==NttClass.wizard&&ntt.id!=game.playerNtt) addWizard(ntt,false);
		foreach(ref side;game.sides) foreach(ref other;game.sides){
			if(side.id==other.id) continue;
			auto stance=side.allies&1u<<other.id?Stance.ally:side.enemies&1u<<other.id?Stance.enemy:Stance.neutral;
			gameInit.stanceSettings~=GameInit!B.StanceSetting(side.id,other.id,stance);
		}
		gameInit.alliedVision=!!(flags&SettingsFlags.alliedVision);
		gameInit.revealBlueSouls=!!(flags&SettingsFlags.revealBlueSouls);
		gameInit.alwaysGib=!!(flags&SettingsFlags.alwaysGib);
		gameInit.fasterStandupTimes=false;
		gameInit.fasterCastingTimes=false;
		gameInit.botDamageFactor=settings.get!ubyte(7)/64.0f;
	}else gameInit.disableMultiplayerSettings();
	gameInit.friendlyFire=!!(flags&SettingsFlags.friendlyFire);
	gameInit.friendlyDamageFactor=settings.get!ubyte(4)/128.0f;
	gameInit.gibChance=settings.get!ubyte(5)/32.0f;
	import maplanguage: localizedSpeechDurations;
	gameInit.speechDurations=localizedSpeechDurations(map.mapFolder);
	if(info.campaign){ // (the mission as it would start again, for Restart)
		import campaign: initCampaignGame;
		auto session=info.campaign.session();
		session.saved.wiz=info.campaign.atStart;
		initCampaignGame(session,map,gameInit);
	}
	return gameInit;
}
private immutable(SpellSpec)[] spellsFromGods(ref const ubyte[20] gods){
	foreach(god;gods[1..10]) if(!god||god>God.max) return defaultSpells[God.none];
	return customSpells(gods[]);
}

private struct Import(B){
	ObjectState!B state;
	SacGame* game;
	int playerId; // (wizard of the player after the start of the game)
	int[int] ids; // objects of the game by the number of the object in the file (buildings: by all of their components)
	bool[int] imported; // (creatures and wizards)

	void run(){
		state.frame=game.tick;
		importSides();
		importBuildings();
		importCreatures();
		importSouls();
		foreach(ref ntt;game.ntts){
			if(!ntt.class_.isMoving||ntt.id !in ids) continue;
			importGuardian(ntt);
			importOrders(ntt);
		}
		importTriggers();
		recount();
	}
	int byMapId(int mapId){ return mapId==-1?0:state.triggers.associatedId(mapId); }

	void importSides(){
		foreach(ref side;game.sides){
			if(!(0<=side.id&&side.id<state.sid.sides.length)) continue;
			auto data=&state.sid.sides[side.id];
			data.alliedSides=side.allies;
			data.enemySides=side.enemies;
			if(!side.explored.length) continue;
			data.activateVision();
			static assert(visionGridSize==256);
			foreach(i,value;side.explored) if(value) data.exploredTerrain[i>>5]|=1u<<(i&31);
		}
	}

	void importBuildings(){
		// (map buildings, also those that are only scenery: their main component has the number that they have in the map)
		SacNtt*[int] mains, byMap;
		int[int] manafounts; // (by what is built on them)
		foreach(ref ntt;game.ntts){
			if(ntt.class_!=NttClass.building||ntt.mainComponent) continue;
			mains[ntt.id]=&ntt;
			if(ntt.mapId!=-1&&ntt.mapId !in byMap) byMap[ntt.mapId]=&ntt;
			if(ntt.top) manafounts[ntt.top]=ntt.id;
		}
		int[] existing;
		state.eachBuilding!((ref building,int[]* existing){ *existing~=building.id; })(&existing);
		int[int] mapIds;
		foreach(mapId,id;state.triggers.objectIds) mapIds[id]=mapId;
		foreach(id;existing){
			auto mapId=id in mapIds;
			if(!mapId) continue; // (several with the same number)
			auto ntt=*mapId in byMap;
			if(!ntt){
				destroyBuilding(id);
				continue;
			}
			ids[(*ntt).id]=id;
			if((*ntt).damageLevel>=2) destroyBuilding(id);
			else state.buildingById!((ref building,ntt){
				building.flags=building.flags&AdditionalBuildingFlags.inactive|ntt.flags&~Flags.damaged&~Flags.destroyed&~Flags.initiallyInactive;
				building.activeValue=ntt.activeLevel;
				if(ntt.maxHealth>0) building.health=ntt.health;
				building.side=ntt.side;
			},(){})(id,*ntt);
		}
		// built by the wizards (on manafounts)
		foreach(ref ntt;game.ntts){
			if(ntt.class_!=NttClass.building||ntt.mainComponent||ntt.id in ids) continue;
			if(ntt.progress<1.0f||ntt.damageLevel>=2) continue;
			if(ntt.mapId!=-1&&byMapId(ntt.mapId)) continue;
			auto manafount=manafounts.get(ntt.id,0);
			if(manafount&&manafount !in ids) continue;
			try{
				auto id=makeBuilding!B(ntt.side,ntt.tag,ntt.position,ntt.flags&~Flags.damaged&~Flags.destroyed,state);
				if(manafount) state.buildingById!((ref building,ids,ntt,manafount,state){
					if(ntt.maxHealth>0) building.health=ntt.health;
					state.buildingById!((ref manafount,building,state){
						if(manafount.isManafount) putOnManafount(*building,manafount,state);
					},(){})((*ids)[manafount],&building,state);
				},(){})(id,&ids,&ntt,manafount,state);
				ids[ntt.id]=id;
			}catch(Exception e) stderr.writeln("warning: building '",ntt.tag,"': ",e.msg);
		}
		// manafounts of the map that do not have their building anymore (or have another one)
		foreach(ref ntt;game.ntts)
			if(ntt.class_==NttClass.building&&ntt.mainComponent&&ntt.mainComponent in ids) ids[ntt.id]=ids[ntt.mainComponent];
	}
	// as at the end of updateBuildingDestruction, without the explosions
	void destroyBuilding(int id){
		if(state.buildingById!((ref building,state){
			building.health=0.0f;
			building.activeValue=0;
			building.flags|=Flags.destroyed;
			int newLength=0;
			foreach(i,componentId;building.componentIds.data){
				auto destroyed=building.sacBuilding.components[i].destroyed;
				if(destroyed!="\0\0\0\0"){
					auto component=state.staticObjectById!((ref StaticObject!B object)=>object,()=>StaticObject!B.init)(componentId);
					auto newId=state.addObject(StaticObject!B(SacObject!B.getBLDG(destroyed),building.id,component.position,component.rotation,component.scale,component.flags));
					state.obj.opaqueObjects.effects.replaceComponent(componentId,newId);
					building.componentIds[newLength++]=newId;
				}
				state.removeObject(componentId);
			}
			building.componentIds.length=newLength;
			if(building.base) state.buildingById!(freeManafount,(){})(building.base,state);
			return newLength==0;
		},()=>false)(id,state)) state.removeObject(id);
	}

	void importCreatures(){
		foreach(ref ntt;game.ntts){
			if(!ntt.class_.isMoving) continue;
			bool wizard=ntt.class_==NttClass.wizard;
			if(!wizard&&ntt.tag==SpellTag.sacDoctor) continue;
			int id=ntt.id==game.playerNtt?playerId:byMapId(ntt.mapId);
			if(id&&!state.movingObjectById!((ref obj,wizard)=>obj.isWizard==wizard,()=>false)(id,wizard)) id=0;
			if(id&&id!=playerId&&!state.movingObjectById!((ref obj,tag)=>obj.sacObject.tag==tag,()=>false)(id,ntt.tag)) id=0;
			if(!id&&wizard) if(auto info=state.getWizardForSide(ntt.side)) if(info.id !in imported&&info.id!=playerId) id=info.id;
			if(id in imported) id=0;
			try{
				if(!id){
					if(wizard) id=state.placeWizard(SacObject!B.getSAXS!Wizard(ntt.tag),ntt.name,ntt.flags&~Flags.corpse&~Flags.damaged,ntt.side,ntt.level,ntt.souls,0.0f,ntt.level,globalMaxLevel,1.0f,getSpellbook!B(spellsFromGods(ntt.gods)),ntt.position,ntt.facing);
					else id=state.placeCreature(ntt.tag,ntt.flags&~Flags.corpse&~Flags.damaged,ntt.side,ntt.position,ntt.facing);
				}
			}catch(Exception e){
				stderr.writeln("warning: creature '",ntt.tag,"': ",e.msg);
				continue;
			}
			imported[id]=true;
			ids[ntt.id]=id;
			state.movingObjectById!((ref obj,ntt,state){ importCreature(obj,*ntt,state); },(){})(id,&ntt,state);
			updateRenderMode(id,state);
			if(wizard) if(auto info=state.getWizard(id)) importWizard(*info,ntt);
		}
		// the others are gone
		int[] moving;
		state.eachMoving!((ref obj,int[]* moving){ *moving~=obj.id; })(&moving);
		foreach(id;moving) if(id !in imported) state.removeObject(id);
	}
	static void importCreature(ref MovingObject!B obj,ref SacNtt ntt,ObjectState!B state){
		import std.traits: EnumMembers;
		import campaign: getWizStat, setWizStat;
		import wiz: WizStat;
		obj.side=ntt.side;
		obj.position=ntt.position;
		obj.rotation=facingQuaternion(ntt.facing);
		with(CreatureMode) switch(ntt.stateGroup){
			case "DETH": obj.creatureState.mode=obj.isWizard?idleGhost:dead; break;
			case "RESP": obj.creatureState.mode=idleGhost; break; // (the spirit of a wizard)
			case "PDED": obj.creatureState.mode=ntt.state=="play"?playingDead:idle; break;
			default: obj.creatureState.mode=idle; break;
		}
		obj.creatureState.facing=ntt.facing;
		auto ground=state.isOnGround(obj.position)?state.getGroundHeight(obj.position):-float.infinity;
		bool landed=obj.position.z<ground+1.0f, dead=obj.creatureState.mode==CreatureMode.dead;
		if(obj.sacObject.mustFly&&!dead) obj.creatureState.movement=CreatureMovement.flying;
		else if(landed) obj.creatureState.movement=CreatureMovement.onGround;
		else if(obj.sacObject.canFly&&!dead) obj.creatureState.movement=CreatureMovement.flying;
		else obj.creatureState.movement=CreatureMovement.tumbling;
		if(landed) obj.position.z=max(obj.position.z,ground);
		obj.creatureStats.flags=ntt.flags&~Flags.corpse&~Flags.damaged;
		static foreach(stat;EnumMembers!WizStat){{ // (only what has changed, as the other values are not rounded)
			short value=ntt.baseStats[stat];
			getWizStat(obj.creatureStats,stat,value);
			if(value!=ntt.baseStats[stat]) setWizStat(obj.creatureStats,stat,ntt.baseStats[stat]);
		}}
		obj.creatureStats.health=obj.creatureState.mode==CreatureMode.dead?0.0f:ntt.stats[WizStat.health];
		obj.creatureStats.maxMana=ntt.maxMana;
		obj.creatureStats.mana=min(ntt.mana+ntt.refund,ntt.maxMana);
		obj.creatureStatistics.foesKilled=ntt.kills;
		obj.creatureStatistics.foesGibbed=ntt.gibs;
		obj.soulId=0; // (see importSouls)
		obj.setCreatureState(state);
		obj.updateCreaturePosition(state);
	}
	static void importWizard(ref WizardInfo!B wizard,ref SacNtt ntt){
		wizard.level=ntt.level;
		wizard.experience=ntt.experience;
		wizard.souls=ntt.souls;
		wizard.minLevel=min(wizard.minLevel,ntt.level);
		wizard.maxLevel=max(wizard.maxLevel,ntt.level);
		wizard.wizardStatistics.foesKilled=ntt.kills;
		wizard.wizardStatistics.foesGibbed=ntt.gibs;
		if(ntt.name.length) wizard.name=ntt.name;
		// the spells that it has, and those that it will get at higher levels
		import std.algorithm: canFind;
		auto known=ntt.spells;
		size_t numSpells=0;
		foreach(ref entry;wizard.spellbook.spells.data){
			if(entry.level<=ntt.level&&!known.canFind(entry.spell.tag)) continue;
			if(&entry!is &wizard.spellbook.spells[numSpells]) swap(entry,wizard.spellbook.spells[numSpells]);
			numSpells++;
		}
		wizard.spellbook.spells.length=numSpells;
		foreach(tag;known){
			if(tag !in spels&&tag !in cre8s&&tag !in strcs) continue;
			wizard.spellbook.grantSpell(ntt.level,SacSpell!B.get(tag));
		}
		wizard.spellbook.sort();
		if(ntt.refund) return; // (the building was not finished, it can be started again at once)
		foreach(ref cooldown;ntt.cooldowns) foreach(ref entry;wizard.spellbook.spells.data){
			if(entry.spell.tag!=cooldown.tag||cooldown.remaining<=0) continue;
			entry.cooldown=cooldown.remaining/60.0f;
			entry.maxCooldown=max(cooldown.total,cooldown.remaining)/60.0f;
			entry.ready=false;
			entry.readyFrame=0;
		}
	}

	void importSouls(){
		int[] existing;
		state.eachSoul!((ref soul,int[]* existing){ *existing~=soul.id; })(&existing);
		foreach(id;existing) state.removeObject(id);
		foreach(ref ntt;game.ntts){
			if(ntt.class_!=NttClass.soul||ntt.souls<=0) continue;
			auto corpse=ids.get(ntt.corpse,0);
			if(ntt.corpse&&!corpse) continue;
			if(!corpse){
				state.addObject(Soul!B(ntt.souls,ntt.position,SoulState.normal));
				continue;
			}
			auto id=state.addObject(Soul!B(corpse,ntt.side,ntt.souls,ntt.position,SoulState.normal));
			state.movingObjectById!((ref obj,id){ obj.soulId=id; },(){})(corpse,id);
		}
	}

	void importGuardian(ref SacNtt ntt){ // (see state.guardian)
		auto building=ids.get(ntt.guarded,0), id=ids[ntt.id];
		if(!building||!state.isValidBuilding(building)) return;
		state.movingObjectById!((ref obj,building,state){
			if(obj.isWizard||obj.creatureState.mode==CreatureMode.dead) return;
			state.buildingById!((ref building,id){ building.guardianIds~=id; },(){})(building,obj.id);
			obj.creatureStats.effects.isGuardian=true;
			obj.creatureStats.effects.guardianBuilding=building;
			state.addEffect(Guardian(obj.id,building,GuardianStatus.steady));
		},(){})(id,building,state);
	}
	void importOrders(ref SacNtt ntt){
		if(ntt.class_!=NttClass.creature) return;
		auto id=ids[ntt.id];
		bool first=true;
		foreach(ref sacOrder;ntt.orders){
			Order order;
			auto target=ids.get(sacOrder.target,0);
			order.target=OrderTarget(TargetType.terrain,0,sacOrder.position);
			bool needsTarget=false;
			with(CommandType) switch(sacOrder.type){ // (table 0x4cff08)
				case 1,2: order.command=move; break;
				case 3: order.command=move; order.follow=needsTarget=true; break;
				case 4: order.command=guardArea; break;
				case 5: order.command=guard; needsTarget=true; break;
				case 6: order.command=attack; needsTarget=true; break;
				case 7: order.command=advance; break;
				default: continue; // (also 0x21: it guards the place where it appeared)
			}
			if(needsTarget){
				if(!target) continue;
				if(state.isValidBuilding(target)) target=state.buildingById!((ref building)=>building.componentIds.length?building.componentIds[0]:0,()=>0)(target);
				if(!target||!state.isValidTarget(target)) continue;
				order.target=centerTarget(target,state);
			}
			order.targetFacing=sacOrder.facing;
			state.movingObjectById!((ref obj,order,first,state){
				if(obj.creatureState.mode!=CreatureMode.idle) return;
				.order(obj,*order,first?CommandQueueing.none:CommandQueueing.post,state,obj.side);
			},(){})(id,&order,first,state);
			first=false;
		}
	}

	void importTriggers(){
		import trig_state: initializeTriggers, displayValue;
		if(state.settings.gameMode!=GameMode.scenario) return; // (the other game types do not need triggers here)
		auto triggers=state.triggers, trig=&state.trig;
		if(!trig.initialized) initializeTriggers(*trig,state);
		trig.tick=game.tick;
		trig.fade=typeof(trig.fade).init;
		trig.hiddenInterfaceElements=game.hiddenInterfaceElements;
		trig.gameTimer=game.gameTimer;
		if(game.gameTimerShown) displayValue(*trig,TriggerState!B.displayedTimer);
		foreach(i,flags;game.objectives) trig.objectiveFlags[i]=flags;
		foreach(i,ref variable;game.variables){
			auto offset=triggers.variableOffsets[i];
			foreach(side;0..triggers.variablePerSide[i]?32:1) trig.variableValues[offset+side]=variable.values[side];
		}
		trig.runs.length=0;
		foreach(ref sacRun;game.runs){
			auto trigger=&triggers.trig.triggers[sacRun.trigger];
			TriggerRun run;
			run.id=++trig.nextRunId;
			run.trigger=sacRun.trigger;
			run.side=sacRun.side;
			run.flags=sacRun.flags&(TriggerRunFlags.active|TriggerRunFlags.runOnce|TriggerRunFlags.actionsPhase); // (it does not wait for the end of a speech)
			run.wakeTick=sacRun.wakeTick;
			run.locals=sacRun.locals;
			if(run.flags&TriggerRunFlags.actionsPhase){ // (the next action: in the file, it is where its data starts)
				while(run.actionIndex<trigger.actionOffsets.length&&trigger.actionOffsets[run.actionIndex]<sacRun.offset) run.actionIndex++;
			}
			trig.runs~=run;
		}
	}

	void recount(){ // (as at the end of initGame)
		state.trig.beginTriggers(state);
		state.eachMoving!countNTT(state);
		state.eachBuilding!countNTT(state);
		state.eachWizard!countWizard(state);
	}
}
private bool isMoving(NttClass class_){ return class_==NttClass.creature||class_==NttClass.wizard; }
