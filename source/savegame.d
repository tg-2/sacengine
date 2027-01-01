// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Saved games: saves/games/<name>.rcp, in the folder of the original, whose own saved games (.sac, see sac.d) are in the same list.
//
// A saved game is an ordinary recording of the game until now with its current state (see Recording.core), so it can also be used
// with --play and --continue. After the recording, the file has what the recording does not have (see SaveInfo):
// JSON, picture (RGB, compressed), length of the JSON (uint), length of the picture (uint), "SAVE"
module savegame;

import std.exception, std.conv: text, to;
import std.path: buildPath, baseName, stripExtension, extension;
import util;
import cmp: compareNoCase;
import wiz: Wiz, SavedWiz, findFile, wizData, parseWIZ;
import campaign: CampaignSession, CampaignRules;

enum saveExtension=".rcp", originalSaveExtension=".sac";
enum quickSaveName="quicksave"; // (as the original)
enum maxSaveName=32;
enum thumbnailSize=128; // (the whole screen, squashed, as in the saved games of the original)

struct SaveInfo{
	string wizard; // name of the wizard of the player
	string mode; // kind of game, as in the original: "Skirmish", "Scenario", "Tutorial" or the name of the campaign
	string map;
	long time=0; // (unix time)
	int slot=0; // the player's
	string commit; // version of the engine, empty: saved by the original
	ubyte[] thumbnail; // RGB, thumbnailSize x thumbnailSize (empty: none)
	SavedCampaign campaign; // (null: not a mission of a campaign)
}

final class SavedCampaign{ // see CampaignSession
	string name, mission, filename;
	CampaignRules rules;
	Wiz wiz, atStart, atMission;

	this(){}
	this(CampaignSession session){
		name=session.name;
		mission=session.mission;
		filename=session.saved.filename;
		rules=session.rules;
		wiz=session.saved.wiz;
		atStart=session.atStart;
		atMission=session.atMission;
	}
	CampaignSession session(){
		auto result=new CampaignSession(name,SavedWiz(filename,wiz),rules);
		result.atStart=atStart;
		result.atMission=atMission;
		result.mission=mission;
		return result;
	}
}

string saveFolder(){
	string path=null;
	foreach(part;["saves","games"]){
		auto found=findFile(path,part);
		path=found?found:path.length?buildPath(path,part):part;
	}
	return path;
}

bool isOriginalSave(const(char)[] filename){ return !compareNoCase(filename.extension,originalSaveExtension); }

// the saved games, the ones that were saved last are first
string[] savedGames(bool withOriginal){
	import std.file: exists, dirEntries, SpanMode;
	import std.algorithm: sort, map;
	import std.array: array;
	import std.datetime: SysTime;
	import std.stdio: stderr;
	static struct Entry{ string name; SysTime time; }
	Entry[] result;
	auto folder=saveFolder();
	if(!exists(folder)) return null;
	try foreach(entry;dirEntries(folder,SpanMode.shallow)){
		if(!entry.isFile) continue;
		if(compareNoCase(entry.name.extension,saveExtension)&&!(withOriginal&&isOriginalSave(entry.name))) continue;
		result~=Entry(entry.name,entry.timeLastModified);
	}catch(Exception e) stderr.writeln("error reading ",folder,": ",e.msg);
	result.sort!((a,b)=>a.time!=b.time?a.time>b.time:compareNoCase(a.name,b.name)<0);
	return result.map!(entry=>entry.name).array;
}
// (".sac" is shown, as there can be an .rcp with the same name)
string saveTitle(string filename){ return isOriginalSave(filename)?filename.baseName:filename.baseName.stripExtension; }

// the name becomes the name of a file (also on Windows), null: not a valid name
string validSaveName(const(char)[] name){
	import std.string: strip, indexOf, endsWith;
	import std.utf: byDchar;
	import std.algorithm: canFind;
	name=name.strip;
	if(!name.length||name.length>maxSaveName||name[0]=='.'||name.endsWith(".")) return null;
	foreach(c;name.byDchar) if(c<' '||c==0x7f||`/\:*?"<>|`.canFind(c)) return null;
	auto device=name.stripExtension;
	foreach(reserved;["con","prn","aux","nul"]) if(!compareNoCase(device,reserved)) return null;
	if(device.length==4&&'0'<=device[3]&&device[3]<='9')
		foreach(reserved;["com","lpt"]) if(!compareNoCase(device[0..3],reserved)) return null;
	return name.idup;
}
// where a game with this name is saved (an existing file, even if the case of its name is different)
string saveFilename(string name){
	auto folder=saveFolder();
	auto existing=findFile(folder,name~saveExtension);
	return existing?existing:buildPath(folder,name~saveExtension);
}
// for Quick Load (null: none)
string quickSaveFilename(){
	auto folder=saveFolder();
	if(auto existing=findFile(folder,quickSaveName~saveExtension)) return existing;
	return findFile(folder,quickSaveName~originalSaveExtension);
}
void deleteSave(string filename){
	import std.file: exists, remove;
	if(exists(filename)) remove(filename);
}

private enum trailerMagic=cast(immutable(ubyte)[])"SAVE";
private ubyte[4] uintData(size_t value){
	ubyte[4] result;
	foreach(i,ref b;result) b=cast(ubyte)(value>>8*i);
	return result;
}
private uint uintFrom(scope const(ubyte)[] data){ return data[0]|data[1]<<8|data[2]<<16|uint(data[3])<<24; }

private const(ubyte)[] trailer(ref const(SaveInfo) info){
	import std.json: JSONValue;
	import std.base64: Base64;
	import std.zlib: compress;
	auto json=JSONValue(["wizard": JSONValue(info.wizard), "mode": JSONValue(info.mode), "map": JSONValue(info.map),
	                     "time": JSONValue(info.time), "slot": JSONValue(info.slot), "state": JSONValue(stateFormat)]);
	if(info.campaign) with(info.campaign)
		json["campaign"]=JSONValue(["name": JSONValue(name), "mission": JSONValue(mission), "filename": JSONValue(filename),
		                            "warlords": JSONValue(rules.warlords), "lobby": JSONValue(rules.lobby), "multiplayer": JSONValue(rules.multiplayer),
		                            "wizard": JSONValue(Base64.encode(wizData(wiz)).idup), "atStart": JSONValue(Base64.encode(wizData(atStart)).idup),
		                            "atMission": JSONValue(Base64.encode(wizData(atMission)).idup)]);
	auto description=cast(const(ubyte)[])json.toString();
	auto picture=info.thumbnail.length?cast(const(ubyte)[])compress(info.thumbnail):null;
	return description~picture~uintData(description.length)[]~uintData(picture.length)[]~trailerMagic;
}
// length of the part after the recording (0: an ordinary recording)
size_t trailerLength(scope const(ubyte)[] data){
	import std.algorithm: endsWith;
	if(data.length<12||!data.endsWith(trailerMagic)) return 0;
	auto length=12+size_t(uintFrom(data[$-12..$-8]))+uintFrom(data[$-8..$-4]);
	return length<=data.length?length:0;
}

// A state can only be read if everything in it is stored in the same way. So that saved games survive most updates of the engine,
// this does not only depend on the version: stateFormat is a hash of the types, names and order of all fields of the state and the
// values of its enumerations. (Another order in serialize_.d itself would not be noticed.)
private ulong typeFormatAdd(ulong hash,string s){ // (FNV-1a)
	foreach(char c;s) hash=(hash^c)*0x100000001b3;
	return (hash^0xff)*0x100000001b3;
}
private ulong typeFormat(T)(ulong hash,ref bool[string] seen){
	alias add=typeFormatAdd;
	import std.traits: isPointer, Fields, FieldNameTuple, Unqual, BaseClassesTuple;
	enum name=T.stringof;
	hash=add(hash,name);
	if(name in seen) return hash;
	seen[name]=true;
	static if(is(T==enum)){
		static foreach(member;__traits(allMembers,T)) hash=add(hash,member);
	}else static if(is(T==U[n],U,size_t n)) hash=typeFormat!(Unqual!U)(hash,seen);
	else static if(is(T==U[],U)) hash=typeFormat!(Unqual!U)(hash,seen);
	else static if(is(T==U*,U)){ static if(is(U==struct)) hash=typeFormat!(Unqual!U)(hash,seen); }
	else static if(is(T==struct)){
		static foreach(i,F;Fields!T){
			hash=add(hash,FieldNameTuple!T[i]);
			hash=typeFormat!(Unqual!F)(hash,seen);
		}
	}
	return hash;
}
private string stateFormat_;
string stateFormat(){ return stateFormat_; } // (set by the application, which knows the backend)
void initStateFormat(B)(){
	import state: ObjectState, Command, GameInit;
	import std.traits: Fields, FieldNameTuple, Unqual;
	import std.meta: AliasSeq;
	import std.format: format;
	bool[string] seen;
	ulong hash=0xcbf29ce484222325;
	import bots.shiny: ShinyAI;
	static foreach(T;AliasSeq!(ObjectState!B,ShinyAI!B)) static foreach(i,F;Fields!T){ // (classes)
		hash=typeFormat!(Unqual!F)(typeFormatAdd(hash,FieldNameTuple!T[i]),seen);
	}
	hash=typeFormat!(Command!B)(hash,seen);
	hash=typeFormat!(GameInit!B)(hash,seen);
	stateFormat_=format("%016x",hash);
}

enum SaveStatus{ ok, invalid, otherVersion }

// what the list shows about a saved game
SaveStatus readSaveInfo(string filename,out SaveInfo info){
	import std.stdio: File, stderr;
	try{
		auto file=File(filename,"rb");
		if(isOriginalSave(filename)){
			import sac: readSacInfo;
			info=readSacInfo(file);
			return SaveStatus.ok;
		}
		// (only the start and the end are read)
		auto size=file.size;
		enforce(size>=20,"too small");
		ubyte[] read(ulong offset,size_t length){
			file.seek(offset);
			auto result=file.rawRead(new ubyte[](length));
			enforce(result.length==length,"cannot be read");
			return result;
		}
		auto start=read(0,8);
		enforce(start[0..3]==cast(const(ubyte)[])"RCP","not a recording");
		auto commitLength=uintFrom(start[4..8]);
		enforce(commitLength<=min(1024,size-8),"not a recording");
		info.commit=cast(string)read(8,commitLength).idup;
		auto end=read(size-12,12);
		ulong length=12+ulong(uintFrom(end[0..4]))+uintFrom(end[4..8]);
		if(end[8..12]!=trailerMagic||length>size){ // (an ordinary recording that was copied here)
			import std.file: timeLastModified;
			info.time=timeLastModified(filename).toUnixTime;
			return info.commit==commit?SaveStatus.ok:SaveStatus.otherVersion;
		}
		auto data=read(size-length,to!size_t(length));
		auto format=parseTrailer(data,info);
		return info.commit==commit||format.length&&format==stateFormat?SaveStatus.ok:SaveStatus.otherVersion;
	}catch(Exception e){
		stderr.writeln("error reading ",filename,": ",e.msg);
		return SaveStatus.invalid;
	}
}
private string parseTrailer(ubyte[] data,ref SaveInfo info){ // (data: the whole part after the recording), returns the format of the state
	import std.json: parseJSON;
	import std.base64: Base64;
	import std.zlib: uncompress;
	auto length=uintFrom(data[$-12..$-8]);
	auto json=parseJSON(cast(const(char)[])data[0..length]);
	info.wizard=json["wizard"].str;
	info.mode=json["mode"].str;
	info.map=json["map"].str;
	info.time=json["time"].integer;
	info.slot=to!int(json["slot"].integer);
	if(auto saved="campaign" in json){
		auto campaign=new SavedCampaign();
		campaign.name=(*saved)["name"].str;
		campaign.mission=(*saved)["mission"].str;
		campaign.filename=(*saved)["filename"].str;
		campaign.rules.warlords=(*saved)["warlords"].boolean;
		campaign.rules.lobby=(*saved)["lobby"].boolean;
		campaign.rules.multiplayer=(*saved)["multiplayer"].boolean;
		campaign.wiz=parseWIZ(Base64.decode((*saved)["wizard"].str));
		campaign.atStart=parseWIZ(Base64.decode((*saved)["atStart"].str));
		campaign.atMission=parseWIZ(Base64.decode((*saved)["atMission"].str));
		info.campaign=campaign;
	}
	auto picture=data[length..$-12];
	if(picture.length) try info.thumbnail=cast(ubyte[])uncompress(picture,3*thumbnailSize*thumbnailSize);
	catch(Exception e){}
	if(info.thumbnail.length!=3*thumbnailSize*thumbnailSize) info.thumbnail=null;
	return json["state"].str;
}

import state: GameState, ObjectState;
import recording_: Recording;
import playerview: PlayerViews;

// start: the state with which the game started if it does not start with its initialization, see Recording.start
// The file is written completely under another name first and then replaces the old one: whatever goes wrong, there is a complete file.
void saveGame(B)(string filename,GameState!B gameState,ObjectState!B start,PlayerViews views,ref SaveInfo info){
	import std.file: exists, mkdirRecurse, rename, remove;
	import std.path: dirName;
	import std.stdio: File;
	import std.datetime: Clock;
	auto recording=new Recording!B(gameState);
	recording.start=start;
	recording.views=views;
	if(recording.commands.length<=gameState.committed.frame) recording.commands.length=gameState.committed.frame+1; // (the game continues with the last one, see Lobby.continueGame)
	recording.core~=gameState.committed;
	info.time=Clock.currTime.toUnixTime;
	info.commit=commit;
	auto folder=filename.dirName;
	if(!exists(folder)) mkdirRecurse(folder);
	auto temporary=filename~".new";
	scope(failure) if(exists(temporary)) try remove(temporary); catch(Exception e){}
	{
		auto file=File(temporary,"wb");
		recording.save((scope const(ubyte)[] data){ file.rawWrite(data); });
		file.rawWrite(trailer(info));
		file.flush();
		version(WebAssembly){}else file.sync();
		file.close();
	}
	rename(temporary,filename);
}

Recording!B loadSavedGame(B)(string filename,out SaveInfo info){
	if(isOriginalSave(filename)){
		import sac: loadSac;
		return loadSac!B(filename,info);
	}
	auto status=readSaveInfo(filename,info);
	enforce(status!=SaveStatus.invalid,"not a saved game");
	enforce(status!=SaveStatus.otherVersion,text("it was saved with another version of the engine (",info.commit[0..min($,11)],")"));
	import recording_: loadRecording;
	return loadRecording!B(filename);
}

private auto min(A,B)(A a,B b){ return a<b?a:b; }
