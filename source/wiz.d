// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// saved wizards saves/characters/<campaign>/<name>.wiz, as in Sacrifice.exe (class CHARACTER, reading 0x4a02b0,
// writing 0x4a0220: the 0x21b8 bytes from offset 0x10 of the object as they are, without checksum or encryption)
module wiz;

import std.exception, std.string, std.conv: text, to;
import std.path: buildPath, baseName, dirName, stripExtension;
import ntts: God;
import cmp: compareNoCase;

struct WizVariable{ // campaign variable
	align(1):
	char[24] name_=0;
	uint kind=0; // (always 0)
	int value=0;
	@property const(char)[] name()const return{ return fromFixed(name_); }
}
static assert(WizVariable.sizeof==32);

enum WizStat{ // indices into Wiz.stats, same order as spells.Wizd.meleeAccuracy to manaGainFactor, in the units of the game data
	meleeAccuracy,
	meleeEvasion,
	aggressiveness,
	runningSpeed,
	flyingSpeed,
	health,
	regeneration,
	drain,
	rangedAccuracy,
	meleeResistance,
	directSpellResistance,
	splashSpellResistance,
	directRangedResistance,
	splashRangedResistance,
	god=18,
	manaGainFactor=20,
}

struct Wiz{
	align(1):
	enum ushort currentSize=0x21b8, currentVersion=3;
	ushort size=currentSize;
	ushort version_=currentVersion;
	char[32] name_=0; // same as the file name
	char[32] campaign_=0; // same as the name of the folder ("Skirmish" and "Scenario" are the other kinds of games)
	int campaignLevel=0; // level of the campaign description (cmp.d), not of the wizard
	char[4] tag="2ewc";
	short[24] stats=0; // base stats, includes level ups and boons, see WizStat
	int maxMana=0;
	int unknown0=0; // WIZD+0x8c, 120 and 18 more for each level
	ubyte[20] gods=0; // god for each level of the wizard, 0: not known yet
	int level=0; // (0 for a new wizard, a map brings the wizard to at least its own level)
	int experience=0; // in the current level
	int numSpells=0;
	char[4][64] spells_=0; // learned spells
	ubyte[8] unknown1=0; // (nothing found that uses this)
	int kills=0; // sums over all missions
	int gibs=0;
	int numVariables=0;
	WizVariable[256] variables_;

	@property const(char)[] name()const return{ return fromFixed(name_); }
	@property const(char)[] campaign()const return{ return fromFixed(campaign_); }
	@property void name(const(char)[] name){ toFixed(name,name_); }
	@property void campaign(const(char)[] campaign){ toFixed(campaign,campaign_); }
	@property inout(char[4])[] spells()inout return{ return spells_[0..numSpells]; }
	@property inout(WizVariable)[] variables()inout return{ return variables_[0..numVariables]; }

	// multiplayer: the wizard serves different gods at levels 1 to 9 (form espb)
	bool hasCustomSpells()const{
		foreach(god;gods[1..10]) if(!god||god>God.max) return false;
		foreach(god;gods[2..10]) if(god!=gods[1]) return true;
		return false;
	}

	// 0x4a0640 (the names are not case sensitive), 0: variable does not exist
	int getVariable(const(char)[] name)const{
		foreach(ref variable;variables) if(!compareNoCase(variable.name,name)) return variable.value;
		return 0;
	}
	void setVariable(const(char)[] name,int value){ // 0x4a0720
		foreach(ref variable;variables_[0..numVariables]) if(!compareNoCase(variable.name,name)){
			variable.value=value;
			return;
		}
		if(numVariables==variables_.length) return;
		auto variable=&variables_[numVariables++];
		*variable=WizVariable.init;
		toFixed(name,variable.name_);
		variable.value=value;
	}
	bool learnSpell(char[4] tag){ // 0x44fab0
		foreach(ref spell;spells) if(spell==tag) return false;
		if(numSpells==spells_.length) return false;
		spells_[numSpells++]=tag;
		return true;
	}
	// spells that a wizard gets at a level, from the god for that level (0x44fb50)
	void learnLevelSpells(int level,God god){
		if(god==God.none||god>God.max) return;
		import nttData: creatureSpells, normalSpells, SpellTag;
		void learn(SpellTag tag){ learnSpell(tag); }
		if(level==1){
			learn(normalSpells[god][2]);
			foreach(tag;creatureSpells[god][1..4]) learn(tag);
			with(SpellTag) static foreach(tag;[manalith,manahoar,speedup,guardian,convert,desecrate,teleport,heal]) learn(tag);
		}else if(2<=level&&level<=7){
			learn(normalSpells[god][level+1]);
			learn(creatureSpells[god][level+2]);
			if(level==3) learn(SpellTag.shrine);
		}else if(level==8){
			foreach(tag;normalSpells[god][9..11]) learn(tag);
		}else if(level==9){
			learn(creatureSpells[god][10]);
		}
	}
	// level up without experience (0x44fd20, constants 0x4ce864)
	void levelUp(){
		stats[WizStat.meleeAccuracy]+=50;
		stats[WizStat.meleeEvasion]+=50;
		stats[WizStat.health]+=50;
		maxMana+=100;
		unknown0+=18;
		level+=1;
		experience=0;
		auto god=0<=level&&level<gods.length?gods[level]:0;
		stats[WizStat.god]=cast(short)god;
		learnLevelSpells(level,cast(God)god);
	}
	// start of a mission (0x457750, 0x4a0440): the god of the map decides about its level and all levels after it.
	// God.none (ethereal realm): as before; randomGod is only used if there is none yet
	void enterMission(God god,int startLevel,lazy God randomGod){
		int start=startLevel<0?0:startLevel>gods.length?cast(int)gods.length:startLevel;
		if(god==God.none) god=start<gods.length&&gods[start]?cast(God)gods[start]:randomGod;
		stats[WizStat.god]=cast(short)god;
		foreach(ref g;gods[0..start]) if(!g) g=cast(ubyte)god;
		gods[start..$]=cast(ubyte)god;
		while(level<startLevel&&level<14) levelUp(); // (0x44fc90)
		stats[WizStat.manaGainFactor]=1000; // (the original does this when it reads the file)
	}
}
static assert(Wiz.sizeof==Wiz.currentSize);
static assert(Wiz.campaignLevel.offsetof==68&&Wiz.stats.offsetof==76&&Wiz.maxMana.offsetof==124&&Wiz.gods.offsetof==132);
static assert(Wiz.level.offsetof==152&&Wiz.spells_.offsetof==164&&Wiz.kills.offsetof==428&&Wiz.variables_.offsetof==440);

private const(char)[] fromFixed(return const(char)[] data){
	foreach(i,c;data) if(c==0) return data[0..i];
	return data;
}
private void toFixed(const(char)[] value,char[] data){
	auto length=value.length<data.length?value.length:data.length-1;
	data[]=0;
	data[0..length]=value[0..length];
}

Wiz parseWIZ(const(ubyte)[] data){
	enforce(data.length==Wiz.sizeof,"saved wizard: wrong size");
	auto wiz=*cast(const(Wiz)*)data.ptr;
	enforce(wiz.size==Wiz.currentSize&&wiz.version_==Wiz.currentVersion,"saved wizard: wrong version");
	enforce(0<=wiz.numSpells&&wiz.numSpells<=wiz.spells_.length,"saved wizard: invalid number of spells");
	enforce(0<=wiz.numVariables&&wiz.numVariables<=wiz.variables_.length,"saved wizard: invalid number of variables");
	return wiz;
}
const(ubyte)[] wizData(return ref const(Wiz) wiz){ return (cast(const(ubyte)*)&wiz)[0..Wiz.sizeof]; }

// new wizard for a campaign (0x4a00b0, 0x4a03e0), wizd is the data of its type
import spells: Wizd;
Wiz newWiz(const(char)[] name,const(char)[] campaign,char[4] tag,ref const(Wizd) wizd){
	Wiz wiz;
	wiz.name=name;
	wiz.campaign=campaign;
	wiz.tag=tag;
	wiz.stats[]=(cast(const(short)*)&wizd.meleeAccuracy)[0..wiz.stats.length];
	wiz.stats[WizStat.god]=0;
	wiz.maxMana=wizd.mana;
	wiz.unknown0=wizd.unknown24;
	return wiz;
}

// 0x49fb90: 1 to 16 letters, digits or some other characters, the first one is a letter (no letters with accents: isalnum and
// isalpha without a locale)
// (the original also allows characters that cannot be in a file name on Windows or that separate folders)
bool validWizName(const(char)[] name){
	import std.ascii: isAlpha, isAlphaNum;
	if(!name.length||name.length>16||!isAlpha(name[0])) return false;
	foreach(c;name) if(!isAlphaNum(c)&&"!@#$^&()_-+=[]{}';,.~".indexOf(c)==-1) return false;
	return name[$-1]!='.';
}

// file in a folder, without regard to the case of the name if there is no file with exactly this name; null: does not exist
string findFile(string folder,const(char)[] name){
	import std.file: exists, dirEntries, SpanMode;
	auto path=folder.length?buildPath(folder,name):name.idup;
	if(exists(path)) return path;
	if(folder.length&&!exists(folder)) return null;
	try foreach(entry;dirEntries(folder.length?folder:".",SpanMode.shallow))
		if(!compareNoCase(entry.name.baseName,name)) return folder.length?entry.name:entry.name.baseName;
	catch(Exception e){}
	return null;
}
string findPath(string[] parts...){ // folder/folder/file, null: does not exist
	string path=null;
	foreach(part;parts){
		path=findFile(path,part);
		if(!path) return null;
	}
	return path;
}
string wizFolder(const(char)[] campaign){ // (where the original has its saved wizards, in the game folder)
	string path=null;
	foreach(part;["saves","characters",campaign.idup]){
		auto found=findFile(path,part);
		path=found?found:path.length?buildPath(path,part):part;
	}
	return path;
}

struct SavedWiz{
	string filename;
	Wiz wiz;
}
// the bytes in the file are in the code page of the game and always stay as they are, this is the name as UTF-8
string displayName(const(char)[] name){
	import text_: parseText;
	return parseText(cast(ubyte[])name.dup);
}
private bool sameName(const(char)[] name,const(char)[] filename){ // (the name of the file can be in UTF-8 or as in the wizard)
	return !compareNoCase(name,filename)||!compareNoCase(displayName(name),filename);
}
SavedWiz loadWiz(string filename){
	import std.file: read;
	auto result=SavedWiz(filename,parseWIZ(cast(const(ubyte)[])read(filename)));
	// (the original ignores files where these do not match)
	enforce(sameName(result.wiz.name_[].fromFixed,filename.baseName.stripExtension),"saved wizard: the wizard and the file have different names");
	return result;
}
SavedWiz[] savedWizards(const(char)[] campaign){
	import std.file: exists, dirEntries, SpanMode;
	import std.algorithm: sort;
	import std.stdio: stderr;
	SavedWiz[] result;
	auto folder=wizFolder(campaign);
	if(!exists(folder)) return null;
	try foreach(entry;dirEntries(folder,SpanMode.shallow)){
		if(entry.name.length<4||compareNoCase(entry.name[$-4..$],".wiz")) continue;
		try{
			auto saved=loadWiz(entry.name);
			enforce(!compareNoCase(saved.wiz.campaign,campaign),"saved wizard: from another campaign");
			result~=saved;
		}catch(Exception e) stderr.writeln("error reading ",entry.name,": ",e.msg);
	}catch(Exception e) stderr.writeln("error reading ",folder,": ",e.msg);
	result.sort!((a,b)=>compareNoCase(a.wiz.name,b.wiz.name)<0);
	return result;
}

void saveWiz(ref const(SavedWiz) saved){ saveFile(saved.filename,wizData(saved.wiz)); }
// The file is written completely under another name first and then replaces the old one: whatever goes wrong, there is a complete file.
void saveFile(string filename,const(ubyte)[] data){
	import std.file: exists, mkdirRecurse, rename, remove, read;
	import std.stdio: File;
	auto folder=filename.dirName;
	if(!exists(folder)) mkdirRecurse(folder);
	auto temporary=filename~".new";
	scope(failure) if(exists(temporary)) try remove(temporary); catch(Exception e){}
	{
		auto file=File(temporary,"wb");
		file.rawWrite(data);
		file.flush();
		file.sync();
		file.close();
	}
	enforce(cast(const(ubyte)[])read(temporary)==data,"saved wizard: writing failed");
	rename(temporary,filename); // (replaces the old file in one step)
}
void deleteWiz(ref const(SavedWiz) saved){
	import std.file: exists, remove;
	if(saved.filename.length&&exists(saved.filename)) remove(saved.filename);
}
bool sameFile(string a,string b){ // (e.g. names that only differ in case on a file system that ignores it)
	import std.file: exists, DirEntry;
	if(a==b) return true;
	if(!exists(a)||!exists(b)) return false;
	version(Posix){
		auto x=DirEntry(a).statBuf, y=DirEntry(b).statBuf;
		return x.st_dev==y.st_dev&&x.st_ino==y.st_ino;
	}else return !compareNoCase(a,b);
}
