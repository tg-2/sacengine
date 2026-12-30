// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import std.stdio, std.conv, std.string, std.algorithm, std.traits;
import translation: translated;
import util, keycodes;

enum BindableText{
	open="nepo",
	cast_="lpsK",
	gamma="amag",
	creationSpell="?rcK",
	spell="?psK",
	structureSpell="?hsK",
}

enum Bindable:char[4]{
	unknown="\0\0\0\0",
	// control keys
	moveForward="rofM",
	moveBackward="kabM",
	turnLeft="tflM",
	turnRight="tgrM",
	cameraZoomIn="imzM",
	cameraZoomOut="omzM",
	// orders
	attack="ttat",
	guard="augt",
	retreat="ziwp",
	move="otog",
	useAbility="ibaK",
	dropSoul="losd",
	// miscellaneous
	optionsMenu="UNEM",
	skipSpeech="piks",
	openNextSpellTab="nbat", // open
	openCreationSpells="8rcS", // open
	openSpells="gamS", // open
	openStructureSpells="rtsS", // open
	quickSave="vasQ",
	quickLoad="dolQ",
	pause="swap",
	changeCamera="macc",
	sendChatMessage="thcK",
	gammaCorrectionPlus="+mag", // gamma
	gammaCorrectionMinus="-mag", // gamma
	screenShot="tohs",
	// formations
	semicircleFormation="mesf",
	circleFormation="ricf",
	phalanxFormation="ahpf",
	wedgeFormation="jdwf",
	skirmishFormation="rksf",
	lineFormation="nilf",
	flankLeftFormation="llff",
	flankRightFormation="rlff",
	// taunts
	randomTaunt="tntr",
	taunt1="1ntK", // "tntK"
	taunt2="2ntK", // "tntK"
	taunt3="3ntK", // "tntK"
	taunt4="4ntK", // "tntK"
	// cast creation spell #
	castCreationSpell1="1rcK", // cast creationSpell 1
	castCreationSpell2="2rcK", // cast creationSpell 2
	castCreationSpell3="3rcK", // cast creationSpell 3
	castCreationSpell4="4rcK", // cast creationSpell 4
	castCreationSpell5="5rcK", // cast creationSpell 5
	castCreationSpell6="6rcK", // cast creationSpell 6
	castCreationSpell7="7rcK", // cast creationSpell 7
	castCreationSpell8="8rcK", // cast creationSpell 8
	castCreationSpell9="9rcK", // cast creationSpell 9
	castCreationSpell10="01cK", // cast creationSpell 10
	castCreationSpell11="11cK", // cast creationSpell 10
	// cast spell #
	castSpell1="1psK", // cast spell 1
	castSpell2="2psK", // cast spell 2
	castSpell3="3psK", // cast spell 3
	castSpell4="4psK", // cast spell 4
	castSpell5="5psK", // cast spell 5
	castSpell6="6psK", // cast spell 6
	castSpell7="7psK", // cast spell 7
	castSpell8="8psK", // cast spell 8
	castSpell9="9psK", // cast spell 9
	castSpell10="01sK", // cast spell 10
	castSpell11="11sK", // cast spell 11
	// cast structure spell #
	// castStructureSpell1="1hsK", // cast structureSpell 1
	// castStructureSpell2="2hsK," // cast structureSpell 2
	// castStructureSpell3="2hsK," // cast structureSpell 3
	// castStructureSpell4="2hsK," // cast structureSpell 4
	// castStructureSpell5="2hsK," // cast structureSpell 5
	// castStructureSpell6="2hsK," // cast structureSpell 6
	// cast neutral spell
	castManalith="htlm", // cast
	castManahoar="oham", // cast
	castSpeedUp="pups", // cast
	castGuardian="ndrg", // cast
	castConvert="ccas", // cast
	castDesecrate="ucas", // cast
	castTeleport="elet", // cast
	castHeal="laeh", // cast,
	castShrine="pcas", // cast
	// cast a specific spell (Hotkey.parameter: its tag, see castCommand)
	castSpell="lpsK", // cast
	// SacEngine extensions
	moveUp="puvM",
	moveDown="nwdM",
	cameraUp="upcM",
	cameraDown="dncM",
	cameraForward="wfcM",
	cameraBackward="wbcM",
	surrender="rrus",
}

string defaultName(Bindable bindable){
	final switch(bindable) with(Bindable){
		case unknown: return "Unknown";
		// control keys
		case moveForward: return "Move Forward";
		case moveBackward: return "Move Backward";
		case turnLeft: return "Turn Left";
		case turnRight: return "Turn Right";
		case cameraZoomIn: return "Camera zoom in";
		case cameraZoomOut: return "Camera zoom out";
		// orders
		case attack: return "Attack";
		case guard: return "Guard";
		case retreat: return "Retreat!";
		case move: return "Go to";
		case useAbility: return "Use Creature Ability";
		case dropSoul: return "Drop Soul";
		// miscellanneous
		case optionsMenu: return "Options Menu";
		case skipSpeech: return "Skip Speech";
		case openNextSpellTab: return "Open Next Spell Tab";
		case openCreationSpells: return "Open Creation spells";
		case openSpells: return "Open Spells";
		case openStructureSpells: return "Open Structure spells";
		case quickSave: return "Quick Save";
		case quickLoad: return "Quick Load";
		case pause: return "Pause";
		case changeCamera: return "Change camera";
		case sendChatMessage: return "Send Chat Message";
		case gammaCorrectionPlus: return "Gamma Correction +";
		case gammaCorrectionMinus: return "Gamma Correction -";
		case screenShot: return "Screen Shot";
		// formations
		case semicircleFormation: return "Semicircle Formation";
		case circleFormation: return "Circle Formation";
		case phalanxFormation: return "Phalanx Formation";
		case wedgeFormation: return "Wedge Formation";
		case skirmishFormation: return "Skirmish Formation";
		case lineFormation: return "Line Formation";
		case flankLeftFormation: return "Flank left formation";
		case flankRightFormation: return "Flank right formation";
		// taunts
		case randomTaunt: return "Random Taunt";
		static foreach(i;1..4+1) case mixin(text(`taunt`,i)): return mixin(text(`"Taunt #`,i,`"`));
		// spells
		static foreach(i;1..11+1) case mixin(text(`castCreationSpell`,i)): return mixin(text(`"Cast creation spell #`,i,`"`));
		static foreach(i;1..11+1) case mixin(text(`castSpell`,i)): return mixin(text(`"Cast spell #`,i,`"`));
		//static foreach(i;1..6+1) case mixin(text(`castStructureSpell`,i)): return mixin(text(`"Cast structure spell #`,i,`"`));
		case castManalith: return "Cast Manalith";
		case castManahoar: return "Cast Manahoar";
		case castSpeedUp: return "Cast Speed Up";
		case castGuardian: return "Cast Guardian";
		case castConvert: return "Cast Convert";
		case castDesecrate: return "Cast Desecrate";
		case castTeleport: return "Cast Teleport";
		case castHeal: return "Cast Heal";
		case castShrine: return "Cast Shrine";
		case castSpell: return "Cast";
		// SacEngine extensions
		case moveUp: return "Move Up";
		case moveDown: return "Move Down";
		case cameraForward: return "Camera Move Forward";
		case cameraBackward: return "Camera Move Backward";
		case cameraUp: return "Camera Move Up";
		case cameraDown: return "Camera Move Down";
		case surrender: return "Surrender";
	}
}

// string translatedName(Bindable bindable){ } // TODO

// spells of the gods, with the names that the hotkey file uses (English, e.g. "Cast Fireball: k")
struct GodSpell{ char[4] tag; string name; }
import nttData: SpellTag;
static immutable GodSpell[] godSpells=[
	// persephone creatures, spells
	{SpellTag.druid,"Druid"},{SpellTag.ranger,"Ranger"},{SpellTag.shrike,"Shrike"},{SpellTag.scarab,"Scarab"},{SpellTag.troll,"Troll"},
	{SpellTag.gnome,"Gnome"},{SpellTag.gremlin,"Gremlin"},{SpellTag.mutant,"Mutant"},{SpellTag.ent,"Ent"},{SpellTag.dragon,"Dragon"},
	{SpellTag.wrath,"Wrath"},{SpellTag.etherealForm,"Ethereal Form"},{SpellTag.graspingVines,"Grasping Vines"},{SpellTag.rainbow,"Rainbow"},
	{SpellTag.rainOfFrogs,"Rain of Frogs"},{SpellTag.healingAura,"Healing Aura"},{SpellTag.vinewall,"Vinewall"},{SpellTag.charm,"Charm"},
	{SpellTag.meanstalks,"Meanstalks"},
	// pyro creatures, spells
	{SpellTag.cog,"Cog"},{SpellTag.flameMinion,"Flame Minion"},{SpellTag.spitfire,"Spitfire"},{SpellTag.tickferno,"Tickferno"},
	{SpellTag.firefist,"Firefist"},{SpellTag.pyromaniac,"Pyromaniac"},{SpellTag.pyrodactyl,"Pyrodactyl"},{SpellTag.bombard,"Bombard"},
	{SpellTag.warmonger,"Warmonger"},{SpellTag.phoenix,"Phoenix"},
	{SpellTag.fireball,"Fireball"},{SpellTag.fireform,"Fireform"},{SpellTag.ringsOfFire,"Rings of Fire"},{SpellTag.dragonfire,"Dragonfire"},
	{SpellTag.explosion,"Explosion"},{SpellTag.firewall,"Firewall"},{SpellTag.rainOfFire,"Rain of Fire"},{SpellTag.blindRage,"Blind Rage"},
	{SpellTag.volcano,"Volcano"},
	// james creatures, spells
	{SpellTag.trogg,"Trogg"},{SpellTag.earthfling,"Earthfling"},{SpellTag.gargoyle,"Gargoyle"},{SpellTag.basilisk,"Basilisk"},
	{SpellTag.taurock,"Taurock"},{SpellTag.flummox,"Flummox"},{SpellTag.ikarus,"Ikarus"},{SpellTag.boulderdash,"Boulderdash"},
	{SpellTag.jabberocky,"Jabberocky"},{SpellTag.rhinok,"Rhinok"},
	{SpellTag.rock,"Rock"},{SpellTag.skinOfStone,"Skin of Stone"},{SpellTag.soulMole,"Soul Mole"},{SpellTag.erupt,"Erupt"},
	{SpellTag.haloOfEarth,"Halo of Earth"},{SpellTag.wallOfSpikes,"Wall of Spikes"},{SpellTag.bombardment,"Bombardment"},
	{SpellTag.bovineIntervention,"Bovine Intervention"},{SpellTag.bore,"Bore"},
	// stratos creatures, spells
	{SpellTag.frostwolf,"Frostwolf"},{SpellTag.sylph,"Sylph"},{SpellTag.brainiac,"Brainiac"},{SpellTag.vortick,"Vortick"},
	{SpellTag.squall,"Squall"},{SpellTag.stormGiant,"Storm Giant"},{SpellTag.seraph,"Seraph"},{SpellTag.flurry,"Flurry"},{SpellTag.yeti,"Yeti"},
	{SpellTag.silverback,"Silverback"},
	{SpellTag.lightning,"Lightning"},{SpellTag.airShield,"Air Shield"},{SpellTag.freeze,"Freeze"},{SpellTag.chainLightning,"Chain Lightning"},
	{SpellTag.soulWind,"Soul Wind"},{SpellTag.frozenGround,"Frozen Ground"},{SpellTag.fence,"Fence"},{SpellTag.cloudkill,"Cloudkill"},
	{SpellTag.tornado,"Tornado"},
	// charnel creatures, spells
	{SpellTag.scythe,"Scythe"},{SpellTag.fallen,"Fallen"},{SpellTag.locust,"Locust"},{SpellTag.necryl,"Necryl"},{SpellTag.blight,"Blight"},
	{SpellTag.netherfiend,"Netherfiend"},{SpellTag.deadeye,"Deadeye"},{SpellTag.abomination,"Abomination"},{SpellTag.styx,"Styx"},
	{SpellTag.hellmouth,"Hellmouth"},
	{SpellTag.insectSwarm,"Insect Swarm"},{SpellTag.protectiveSwarm,"Protective Swarm"},{SpellTag.slime,"Slime"},
	{SpellTag.animateDead,"Animate Dead"},{SpellTag.demonicRift,"Demonic Rift"},{SpellTag.wailingWall,"Wailing Wall"},{SpellTag.plague,"Plague"},
	{SpellTag.intestinalVaporization,"Intestinal Vaporization"},{SpellTag.death,"Death"},
];
bool isNeutralSpellCommand(Bindable bindable){
	with(Bindable) return !!bindable.among(castManalith,castManahoar,castSpeedUp,castGuardian,castConvert,castDesecrate,castTeleport,castHeal,castShrine);
}
// the command that casts a spell (the neutral spells have their own commands, whose values are the tags)
CommandKeys castCommand(char[4] tag){
	auto bindable=cast(Bindable)tag;
	if(isNeutralSpellCommand(bindable)) return CommandKeys(bindable,null);
	return CommandKeys(Bindable.castSpell,tag[].idup);
}
// name of a command in the hotkey file; spells without a name there (e.g. heroes): Cast "Hsir" (the tag)
string commandName(Bindable action,string parameter){
	if(action==Bindable.castSpell){
		foreach(ref spell;godSpells) if(spell.tag[]==parameter) return defaultName(action)~" "~spell.name;
		string tag;
		foreach_reverse(char c;parameter) tag~=c;
		return defaultName(action)~" \""~tag~"\"";
	}
	return defaultName(action)~(parameter.length?" \""~parameter~"\"":"");
}

enum Modifiers{
	none=0,
	ctrl=1,
	shift=2,
	shiftCtrl=3,
}

struct Hotkey{
	int keycode;
	Bindable action;
	string parameter;
}

struct ModHotkey{
	Modifiers mod;
	Hotkey hotkey;
	alias hotkey this;
}

// the keys of a command, in the order of the hotkey file (Options, Keyboard: as the original, the first one is the newest)
struct CommandKeys{
	Bindable action;
	string parameter;
	ModKeycode[] keys;
}

struct Hotkeys{
	bool capsIsCtrl=true;
	int[] moveForward,moveBackward,turnLeft,turnRight;
	int[] moveUp,moveDown;
	int[] cameraUp,cameraDown,cameraLeft,cameraRight,cameraForward,cameraBackward;
	int[] cameraZoomIn,cameraZoomOut;
	Hotkey[][Modifiers.max+1] hotkeys;
	alias hotkeys this;
	void add(ModHotkey modHotkey){
		hotkeys[modHotkey.mod]~=modHotkey.hotkey;
	}
	CommandKeys[] commands; // (the same bindings by command, see rebuild)
	// the bindings from commands (after they were changed)
	void rebuild(){
		auto commands=this.commands;
		this=Hotkeys.init;
		this.commands=commands;
		foreach(ref command;commands) foreach(key;command.keys) addKey(this,command.action,command.parameter,key);
	}
	// Options, Keyboard (as Sacrifice.exe 0x463d40): the key is bound to the command and removed from the others; it becomes the
	// command's first key, the command keeps at most one of its previous keys
	void bind(Bindable action,string parameter,ModKeycode key){
		if(isControlKey(action)) key.mod=Modifiers.none; // (control keys are held, without modifiers)
		foreach(ref command;commands){
			import std.algorithm: remove;
			command.keys=command.keys.remove!(k=>k==key);
		}
		auto index=commandIndex(action,parameter);
		if(index==-1){
			commands~=CommandKeys(action,parameter,[key]);
		}else{
			auto previous=commands[index].keys;
			commands[index].keys=[key]~previous[0..min(1,$)];
		}
		rebuild();
	}
	// Options, Keyboard: Remove Binding (all keys of the command, as Sacrifice.exe 0x40e260)
	void unbind(Bindable action,string parameter){
		auto index=commandIndex(action,parameter);
		if(index==-1) return;
		commands[index].keys=[];
		rebuild();
	}
	ModKeycode[] keysOf(Bindable action,string parameter=null){
		auto index=commandIndex(action,parameter);
		return index==-1?[]:commands[index].keys;
	}
	int commandIndex(Bindable action,string parameter){
		foreach(i,ref command;commands) if(command.action==action&&command.parameter==parameter) return cast(int)i;
		return -1;
	}
}

// keys that move or turn while they are held (Options, Keyboard: Control Keys)
bool isControlKey(Bindable bindable){
	with(Bindable) return !!bindable.among(moveForward,moveBackward,turnLeft,turnRight,cameraZoomIn,cameraZoomOut,moveUp,moveDown,cameraUp,
	                                       cameraDown,cameraForward,cameraBackward);
}
static immutable Bindable[] controlKeys=[Bindable.moveForward,Bindable.moveBackward,Bindable.turnLeft,Bindable.turnRight,
                                         Bindable.cameraZoomIn,Bindable.cameraZoomOut,Bindable.moveUp,Bindable.moveDown,
                                         Bindable.cameraForward,Bindable.cameraBackward,Bindable.cameraUp,Bindable.cameraDown];

// adds a key of a command to the bindings that the game uses
void addKey(ref Hotkeys hotkeys,Bindable bindable,string parameter,ModKeycode modKeycode){
	if(modKeycode.keycode==KEY_CAPSLOCK) hotkeys.capsIsCtrl=false;
	switch(bindable) with(Bindable){
		case moveForward: hotkeys.moveForward~=modKeycode.keycode; break;
		case moveBackward: hotkeys.moveBackward~=modKeycode.keycode; break;
		case turnLeft: hotkeys.turnLeft~=modKeycode.keycode; break;
		case turnRight: hotkeys.turnRight~=modKeycode.keycode; break;
		case moveUp: hotkeys.moveUp~=modKeycode.keycode; break;
		case moveDown: hotkeys.moveDown~=modKeycode.keycode; break;

		case cameraUp: hotkeys.cameraUp~=modKeycode.keycode; break;
		case cameraDown: hotkeys.cameraDown~=modKeycode.keycode; break;
		case cameraForward: hotkeys.cameraForward~=modKeycode.keycode; break;
		case cameraBackward: hotkeys.cameraBackward~=modKeycode.keycode; break;
		case cameraZoomIn: hotkeys.cameraZoomIn~=modKeycode.keycode; break;
		case cameraZoomOut: hotkeys.cameraZoomOut~=modKeycode.keycode; break;

		default: hotkeys.add(ModHotkey(modKeycode.mod,Hotkey(modKeycode.keycode,bindable,parameter)));
	}
}

// the commands of bindings that were made without them (defaultHotkeys)
void addCommands(ref Hotkeys hotkeys){
	void add(Bindable action,string parameter,ModKeycode key){
		auto index=hotkeys.commandIndex(action,parameter);
		if(index==-1) hotkeys.commands~=CommandKeys(action,parameter,[key]);
		else hotkeys.commands[index].keys~=key;
	}
	static foreach(member;["moveForward","moveBackward","turnLeft","turnRight","moveUp","moveDown","cameraUp","cameraDown","cameraForward",
	                       "cameraBackward","cameraZoomIn","cameraZoomOut"])
		foreach(keycode;__traits(getMember,hotkeys,member)) add(__traits(getMember,Bindable,member),null,ModKeycode(Modifiers.none,keycode));
	foreach(mod;0..Modifiers.max+1) foreach(ref hotkey;hotkeys.hotkeys[mod]) add(hotkey.action,hotkey.parameter,ModKeycode(cast(Modifiers)mod,hotkey.keycode));
}

private string shownDefaultName(Bindable bindable){ // (commands with a number, e.g. "Cast spell #2", have one text, the number follows its #)
	auto name=defaultName(bindable).findSplitAfter("#");
	if(!name[0].length) return translated(name[1]);
	auto category=name[0]=="Cast creation spell #"?castText("?rcK",name[0]):name[0]=="Cast spell #"?castText("?psK",name[0]):translated(name[0]);
	import std.array: replaceFirst;
	return category.replaceFirst("#","#"~name[1]);
}
// "Cast" and the text with this tag (the first one is empty in German)
private string castText(char[4] tag,string fallback=null){
	import nttData: texts;
	if(auto text=tag in texts) return strip(texts.get("lpsK","Cast").strip~" "~*text);
	return translated(fallback);
}
// name of a command as shown (Options, Keyboard: from the texts of the WADs where they have it)
string bindableText(Bindable bindable){
	import nttData: texts;
	with(Bindable) if(bindable.among(moveForward,moveBackward,turnLeft,turnRight,cameraZoomIn,cameraZoomOut)){
		static immutable char[4][6] tags=["rofM","kabM","tflM","tgrM","imzM","omzM"]; // (menu/keys/move)
		static immutable Bindable[6] order=[moveForward,moveBackward,turnLeft,turnRight,cameraZoomIn,cameraZoomOut];
		foreach(i,b;order) if(b==bindable) return texts.get(tags[i],shownDefaultName(bindable));
	}
	if(isNeutralSpellCommand(bindable))
		if(cast(char[4])bindable in texts) return castText(cast(char[4])bindable);
	if(auto text=cast(char[4])bindable in texts) return *text;
	return shownDefaultName(bindable);
}
// with the parameter: the spell to cast (as Sacrifice.exe 0x40dd23), the text of Send Chat Message
string commandText(Bindable action,string parameter){
	import nttData: texts;
	if(action==Bindable.castSpell&&parameter.length==4){
		char[4] tag=parameter[0..4];
		if(tag in texts) return castText(tag);
		return commandName(action,parameter);
	}
	return bindableText(action)~(parameter.length?" \""~parameter~"\"":"");
}
// keys as shown or in the hotkey file ("Ctrl-r or Shift-b")
string modKeycodeText(ModKeycode key,bool file=false){
	string result;
	if(key.mod&Modifiers.ctrl) result~=file?"Ctrl-":ctrlDash;
	if(key.mod&Modifiers.shift) result~=file?"Shift-":shiftDash;
	return result~(file?keycodeName(key.keycode):keycodeText(key.keycode));
}
string keysText(const(ModKeycode)[] keys,bool file=false){
	string result;
	foreach(i,key;keys){
		if(i) result~=file?" or ":" "~_or_~" ";
		result~=modKeycodeText(key,file);
	}
	return result;
}

// categories of commands (Options, Keyboard, Add New Binding, as Sacrifice.exe 0x4c92e8)
enum BindableCategory{ orders, miscellaneous, formations, taunts, creationSpells, spells, neutralSpells, persephoneSpells, persephoneCreatures,
	pyroSpells, pyroCreatures, jamesSpells, jamesCreatures, stratosSpells, stratosCreatures, charnelSpells, charnelCreatures, controlKeys }
string categoryText(BindableCategory category){
	import nttData: texts;
	final switch(category) with(BindableCategory){
		case orders: return texts.get("rdro","Orders");
		case miscellaneous: return texts.get("csim","Miscellaneous");
		case formations: return texts.get("mrof","Formations");
		case taunts: return texts.get("nuat","Taunts");
		case creationSpells: return castText("?rcK","Cast creation spell #");
		case spells: return castText("?psK","Cast spell #");
		case neutralSpells: return texts.get("eerf","Neutral Spell");
		case persephoneSpells: return texts.get("filS",defaultCategoryName(category));
		case persephoneCreatures: return texts.get("filC",defaultCategoryName(category));
		case pyroSpells: return texts.get("rifS",defaultCategoryName(category));
		case pyroCreatures: return texts.get("rifC",defaultCategoryName(category));
		case jamesSpells: return texts.get("raeS",defaultCategoryName(category));
		case jamesCreatures: return texts.get("raeC",defaultCategoryName(category));
		case stratosSpells: return texts.get("riaS",defaultCategoryName(category));
		case stratosCreatures: return texts.get("riaC",defaultCategoryName(category));
		case charnelSpells: return texts.get("aedS",defaultCategoryName(category));
		case charnelCreatures: return texts.get("aedC",defaultCategoryName(category));
		case controlKeys: return texts.get("myek","Control Keys");
	}
}
Bindable[] categoryBindables(BindableCategory category){
	with(Bindable) final switch(category) with(BindableCategory){
		case orders: return [attack,guard,retreat,move,useAbility,dropSoul];
		case miscellaneous: return [optionsMenu,skipSpeech,openNextSpellTab,openCreationSpells,openSpells,openStructureSpells,quickSave,
		                            quickLoad,pause,changeCamera,sendChatMessage,gammaCorrectionPlus,gammaCorrectionMinus,screenShot,surrender];
		case formations: return [semicircleFormation,circleFormation,phalanxFormation,wedgeFormation,skirmishFormation,lineFormation,
		                         flankLeftFormation,flankRightFormation];
		case taunts: return [randomTaunt,taunt1,taunt2,taunt3,taunt4];
		case creationSpells: return [castCreationSpell1,castCreationSpell2,castCreationSpell3,castCreationSpell4,castCreationSpell5,
		                             castCreationSpell6,castCreationSpell7,castCreationSpell8,castCreationSpell9,castCreationSpell10,
		                             castCreationSpell11];
		case spells: return [castSpell1,castSpell2,castSpell3,castSpell4,castSpell5,castSpell6,castSpell7,castSpell8,castSpell9,castSpell10,
		                     castSpell11];
		case neutralSpells: return [castManalith,castManahoar,castSpeedUp,castGuardian,castConvert,castDesecrate,castTeleport,castHeal,
		                            castShrine];
		case persephoneSpells,persephoneCreatures,pyroSpells,pyroCreatures,jamesSpells,jamesCreatures,stratosSpells,stratosCreatures,
		     charnelSpells,charnelCreatures: return []; // (see categoryCommands)
		case controlKeys: return .controlKeys.dup;
	}
}
// the commands of a category, without their keys (the spells of the gods: castSpell with the tag of the spell)
CommandKeys[] categoryCommands(BindableCategory category){
	static import nttData;
	CommandKeys[] cast_(const(SpellTag)[] tags){
		CommandKeys[] result;
		foreach(tag;tags) result~=castCommand(cast(char[4])tag);
		return result;
	}
	switch(category) with(BindableCategory){
		static foreach(god;["persephone","pyro","james","stratos","charnel"]){
			case mixin(god~"Spells"): return cast_(mixin("nttData."~god~"Spells"));
			case mixin(god~"Creatures"): return cast_(mixin("nttData."~god~"Creatures"));
		}
		default:
			CommandKeys[] result;
			foreach(bindable;categoryBindables(category)) result~=CommandKeys(bindable,null);
			return result;
	}
}

// the hotkey file (as the one that sacengine reads, with all commands, also those without keys)
string formatHotkeys(ref Hotkeys hotkeys){
	string result="# sacengine hotkeys (Options, Keyboard)\n# Control Keys\n";
	void line(Bindable bindable){
		foreach(ref command;hotkeys.commands){
			if(command.action!=bindable||command.parameter.length) continue;
			result~=defaultName(bindable)~":"~(command.keys.length?" "~keysText(command.keys,true):"")~"\n";
			return;
		}
		result~=defaultName(bindable)~":\n";
	}
	foreach(bindable;controlKeys) line(bindable);
	result~="# Command Bindings\n";
	foreach(category;[BindableCategory.orders,BindableCategory.miscellaneous,BindableCategory.formations,BindableCategory.taunts,
	                  BindableCategory.creationSpells,BindableCategory.spells,BindableCategory.neutralSpells]){
		result~="## "~defaultCategoryName(category)~"\n";
		foreach(bindable;categoryBindables(category)) line(bindable);
	}
	foreach(ref command;hotkeys.commands) // (with a parameter: Cast Fireball, Send Chat Message "text")
		if(command.parameter.length&&command.keys.length)
			result~=commandName(command.action,command.parameter)~": "~keysText(command.keys,true)~"\n";
	return result;
}
string defaultCategoryName(BindableCategory category){
	final switch(category) with(BindableCategory){
		case orders: return "Orders";
		case miscellaneous: return "Miscellaneous";
		case formations: return "Formations";
		case taunts: return "Taunts";
		case creationSpells: return "Cast creation spell #";
		case spells: return "Cast spell #";
		case neutralSpells: return "Neutral Spells";
		case persephoneSpells: return "Persephone Spell";
		case persephoneCreatures: return "Persephone's Faithful";
		case pyroSpells: return "Pyro Spell";
		case pyroCreatures: return "Pyro's Prole";
		case jamesSpells: return "James Spell";
		case jamesCreatures: return "James' Men O' The Glebe";
		case stratosSpells: return "Stratos Spell";
		case stratosCreatures: return "Stratos Servants";
		case charnelSpells: return "Charnel Spell";
		case charnelCreatures: return "Charnel's Minions";
		case controlKeys: return "Control Keys";
	}
}

Hotkeys defaultHotkeys(){
	Hotkeys result;
	// control keys
	result.moveForward=[KEY_E,KEY_UP];
	result.moveBackward=[KEY_D,KEY_DOWN];
	result.turnLeft=[KEY_S,KEY_LEFT];
	result.turnRight=[KEY_F,KEY_RIGHT];
	result.cameraZoomIn=[KEY_KP_PLUS,KEY_EQUALS];
	result.cameraZoomOut=[KEY_KP_MINUS,KEY_MINUS];
	// orders
	result[Modifiers.ctrl]~=Hotkey(KEY_R,Bindable.attack);
	result[Modifiers.ctrl]~=Hotkey(KEY_A,Bindable.guard);
	result[Modifiers.ctrl]~=Hotkey(KEY_SPACE,Bindable.retreat);
	result[Modifiers.ctrl]~=Hotkey(KEY_T,Bindable.move);
	result[Modifiers.ctrl]~=Hotkey(KEY_Q,Bindable.useAbility);
	result[Modifiers.shift]~=Hotkey(KEY_B,Bindable.useAbility);
	result[Modifiers.none]~=Hotkey(KEY_P,Bindable.dropSoul);
	// miscellanneous
	result[Modifiers.none]~=Hotkey(KEY_F1,Bindable.quickSave);
	result[Modifiers.none]~=Hotkey(KEY_F2,Bindable.quickLoad);
	result[Modifiers.none]~=Hotkey(KEY_RETURN,Bindable.sendChatMessage);
	result[Modifiers.none]~=Hotkey(KEY_ESCAPE,Bindable.skipSpeech);
	result[Modifiers.shift]~=Hotkey(KEY_RIGHTBRACKET,Bindable.gammaCorrectionPlus);
	result[Modifiers.shift]~=Hotkey(KEY_LEFTBRACKET,Bindable.gammaCorrectionMinus);
	result[Modifiers.none]~=Hotkey(KEY_F11,Bindable.screenShot);
	// formations
	result[Modifiers.ctrl]~=Hotkey(KEY_U,Bindable.semicircleFormation);
	result[Modifiers.ctrl]~=Hotkey(KEY_O,Bindable.circleFormation);
	result[Modifiers.ctrl]~=Hotkey(KEY_X,Bindable.phalanxFormation);
	result[Modifiers.ctrl]~=Hotkey(KEY_W,Bindable.wedgeFormation);
	result[Modifiers.ctrl]~=Hotkey(KEY_Y,Bindable.skirmishFormation);
	result[Modifiers.ctrl]~=Hotkey(KEY_L,Bindable.lineFormation);
	result[Modifiers.ctrl]~=Hotkey(KEY_Z,Bindable.flankLeftFormation);
	result[Modifiers.ctrl]~=Hotkey(KEY_V,Bindable.flankRightFormation);
	// taunts
	result[Modifiers.none]~=Hotkey(KEY_KP_0,Bindable.randomTaunt);
	result[Modifiers.none]~=Hotkey(KEY_KP_1,Bindable.taunt1);
	result[Modifiers.none]~=Hotkey(KEY_KP_2,Bindable.taunt2);
	result[Modifiers.none]~=Hotkey(KEY_KP_3,Bindable.taunt3);
	result[Modifiers.none]~=Hotkey(KEY_KP_4,Bindable.taunt4);
	// cast creation spell #
	result[Modifiers.none]~=Hotkey(KEY_Q,Bindable.castCreationSpell1);
	result[Modifiers.shift]~=Hotkey(KEY_Q,Bindable.castCreationSpell2);
	result[Modifiers.shift]~=Hotkey(KEY_W,Bindable.castCreationSpell3);
	result[Modifiers.shift]~=Hotkey(KEY_R,Bindable.castCreationSpell4);
	result[Modifiers.shift]~=Hotkey(KEY_T,Bindable.castCreationSpell5);
	result[Modifiers.shift]~=Hotkey(KEY_A,Bindable.castCreationSpell6);
	result[Modifiers.shift]~=Hotkey(KEY_Z,Bindable.castCreationSpell7);
	result[Modifiers.shift]~=Hotkey(KEY_X,Bindable.castCreationSpell8);
	result[Modifiers.shift]~=Hotkey(KEY_C,Bindable.castCreationSpell9);
	result[Modifiers.shift]~=Hotkey(KEY_V,Bindable.castCreationSpell10);
	result[Modifiers.shift]~=Hotkey(KEY_SPACE,Bindable.castCreationSpell11);
	// cast spell #
	result[Modifiers.none]~=Hotkey(KEY_X,Bindable.castSpell1);
	result[Modifiers.none]~=Hotkey(KEY_R,Bindable.castSpell2);
	result[Modifiers.none]~=Hotkey(KEY_C,Bindable.castSpell3);
	result[Modifiers.none]~=Hotkey(KEY_LALT,Bindable.castSpell4);
	result[Modifiers.none]~=Hotkey(KEY_W,Bindable.castSpell5);
	result[Modifiers.none]~=Hotkey(KEY_T,Bindable.castSpell6);
	result[Modifiers.none]~=Hotkey(KEY_SPACE,Bindable.castSpell7);
	result[Modifiers.none]~=Hotkey(KEY_V,Bindable.castSpell8);
	result[Modifiers.none]~=Hotkey(KEY_Z,Bindable.castSpell9);
	result[Modifiers.none]~=Hotkey(KEY_Y,Bindable.castSpell10);
	result[Modifiers.none]~=Hotkey(KEY_H,Bindable.castSpell11);
	// cast neutral spell
	result[Modifiers.ctrl]~=Hotkey(KEY_LALT,Bindable.castManalith);
	result[Modifiers.ctrl]~=Hotkey(KEY_G,Bindable.castGuardian);
	result[Modifiers.ctrl]~=Hotkey(KEY_C,Bindable.castConvert);
	result[Modifiers.shift]~=Hotkey(KEY_G,Bindable.castDesecrate);
	result[Modifiers.none]~=Hotkey(KEY_G,Bindable.castTeleport);
	result[Modifiers.shift]~=Hotkey(KEY_LALT,Bindable.castShrine);
	addCommands(result);
	return result;
}

string _or_,shift,ctrl,shiftDash,ctrlDash;
Bindable[string] bindableTable;
void initHotkeys(){
	initKeycodes();
	import nttData:texts;
	_or_=texts.get("_ro_",translated("or"));
	shift=texts.get("tfsK","Shift");
	shiftDash=shift~"-";
	ctrl=texts.get("ltcK","Ctrl");
	ctrlDash=ctrl~"-";
	void add(string name,Bindable bindable){
		bindableTable[toLower(name)]=bindable;
	}
	static foreach(bindable;EnumMembers!Bindable)
		add(defaultName(bindable),bindable);
}

Bindable parseBindable(string name){ return bindableTable.get(toLower(name),Bindable.unknown); }

struct ModKeycode{
	Modifiers mod;
	int keycode;
}
ModKeycode parseModKeycode(string key){
	ModKeycode result;
	for(;;){
		if(key.startsWith(ctrlDash)){
			result.mod|=Modifiers.ctrl;
			key=key[(ctrlDash).length..$];
		}else if(key.startsWith("Ctrl-")||key.startsWith("ctrl-")){
			result.mod|=Modifiers.ctrl;
			key=key["Ctrl-".length..$];
		}else if(key.startsWith(shiftDash)){
			result.mod|=Modifiers.shift;
			key=key[shiftDash.length..$];
		}else if(key.startsWith("Shift-")||key.startsWith("shift-")){
			result.mod|=Modifiers.shift;
			key=key["Shift-".length..$];
		}else break;
	}
	auto keycode=parseKeycode(key);
	if(!keycode){
		stderr.writeln("unknown key: ",key);
		return ModKeycode.init;
	}
	result.keycode=keycode;
	return result;
}

Hotkeys parseHotkeys(string hotkeys){
	Hotkeys result;
	foreach(line;hotkeys.lineSplitter){
		line=line.strip;
		if(!line.length||line[0]=='#') continue;
		auto colon=line.indexOf(':');
		if(colon==line.length-1) continue;
		if(colon==-1){
			stderr.writeln("malformed hotkey description, missing ':': ",line);
			continue;
		}
		auto command=line[0..colon].strip;
		auto quote=line.indexOf('"');
		string parameter;
		if(quote!=-1){
			parameter=command[quote+1..$];
			if(!parameter.endsWith('"')){
				stderr.writeln("malformed hotkey description, missing '\"' before ':': ",line);
				continue;
			}
			parameter=parameter[0..$-1];
			command=command[0..quote].strip;
		}
		auto bindable=parseBindable(command);
		if(bindable==Bindable.unknown){ // (Cast Fireball)
			foreach(ref spell;godSpells){
				if(icmp(command,defaultName(Bindable.castSpell)~" "~spell.name)) continue;
				bindable=Bindable.castSpell;
				parameter=spell.tag[].idup;
				break;
			}
		}else if(bindable==Bindable.castSpell){ // (Cast "firb": the tag)
			if(parameter.length!=4){
				stderr.writeln("malformed hotkey description, unknown spell: ",line);
				continue;
			}
			string tag;
			foreach_reverse(char c;parameter) tag~=c;
			parameter=tag;
		}
		if(bindable==Bindable.unknown){
			stderr.writeln("unknown bindable command: ",command);
			continue;
		}
		if(quote!=-1&&!bindable.among(Bindable.sendChatMessage,Bindable.castSpell)){
			stderr.writeln("malformed hotkey description, unexpected string parameter: ",line);
			continue;
		}
		auto index=result.commandIndex(bindable,parameter);
		if(index==-1){
			result.commands~=CommandKeys(bindable,parameter,[]);
			index=cast(int)result.commands.length-1;
		}
		foreach(key;line[colon+1..$].strip.splitter(" or ")){
			auto modKeycode=parseModKeycode(key);
			if(!modKeycode.keycode) continue;
			result.commands[index].keys~=modKeycode;
			addKey(result,bindable,parameter,modKeycode);
		}
	}
	return result;
}

Hotkeys loadHotkeys(string filename){
	return parseHotkeys(cast(string)readFile(filename));
}
