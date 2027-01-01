// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Load Game (form lgam, from the main menu) has a button that opens the list of the recorded games (*.rcp), to watch one of them as
// with --play, or to delete it. This module finds the recordings, reads what the list shows about them (without loading them), and
// makes the forms. The original has no replays, so the forms are built in memory from copies of its elements and the texts are
// translated, as in campaignoptions.d. Ids and text tags are as in memory (the original's tags are reversed).
// See SacScene.openReplaysForm (dagonBackend.d) and MainMenuActions.playReplay (app.d).
module replaylist;
import campaignoptions: findElement, addForm, addText, addMouseoverText;
import form, nttData;
import options: Options;
import util: Array;
import std.datetime: SysTime;
import std.exception: enforce;
import std.conv: to;

enum char[4] replaysFormTag="~rpl"; // (opened by the button with the same id in the form "magl", Load Game)
enum char[4] replayPlayId="~rpp", replayDeleteId="~rpd"; // (its buttons, Cancel: "lcnc")
enum char[4] recordGamesId="~rpr"; // (its checkbox, --record-games)
enum char[4] replayDeleteFormTag="~rpq"; // ("Delete this replay?", as del? of the original)

struct ReplayFile{
	string path;
	string name; // (relative to its folder, without extension)
	SysTime modified;
}

// --record-folder=folder[:tag], the colon after a drive (C:\replays, C:/replays:tag) belongs to the folder
string recordingFolderPath(string recordingFolder){ return recordingFolder[0..recordingFolderEnd(recordingFolder)]; }
string recordingTag(string recordingFolder){
	auto end=recordingFolderEnd(recordingFolder);
	return end<recordingFolder.length?recordingFolder[end+1..$]:null;
}
private size_t recordingFolderEnd(string recordingFolder){
	import std.ascii: isAlpha;
	import std.string: indexOf;
	size_t start=0;
	if(recordingFolder.length>=3&&recordingFolder[0].isAlpha&&recordingFolder[1]==':'&&(recordingFolder[2]=='\\'||recordingFolder[2]=='/')) start=2;
	auto index=recordingFolder[start..$].indexOf(':');
	return index==-1?recordingFolder.length:start+index;
}
unittest{
	static void check(string recordingFolder,string path,string tag){
		assert(recordingFolderPath(recordingFolder)==path&&recordingTag(recordingFolder)==tag);
	}
	check("replays","replays","");
	check("replays:tag","replays","tag");
	check("r:tag","r","tag");
	check("C:\\replays","C:\\replays","");
	check("C:\\replays:tag","C:\\replays","tag");
	check("d:/","d:/","");
	check("/home/user/replays:tag","/home/user/replays","tag");
	check("","","");
}

// returns whether the folder is there and games can be recorded
bool createRecordingFolder(string recordingFolder){
	import std.file: mkdirRecurse;
	import std.stdio: stderr;
	try mkdirRecurse(recordingFolderPath(recordingFolder));
	catch(Exception e){
		stderr.writeln("error: games cannot be recorded in '",recordingFolderPath(recordingFolder),"': ",e.msg);
		return false;
	}
	return true;
}

// all recordings in the folders where the settings put them, the most recent one first
ReplayFile[] findReplays(ref Options options){
	import std.algorithm: sort, SwapStrategy;
	import std.file: dirEntries, exists, isDir, SpanMode;
	import std.path: absolutePath, buildNormalizedPath, dirName, extension, relativePath, stripExtension;
	import std.array: replace;
	import std.stdio: stderr;
	import std.uni: icmp, toLower;
	ReplayFile[] result;
	bool[string] found; // (the folders can be the same, or one inside of the other)
	void search(string folder,bool subfolders){
		if(!folder.length) return;
		try{
			if(!exists(folder)||!isDir(folder)) return;
			foreach(entry;dirEntries(folder,subfolders?SpanMode.breadth:SpanMode.shallow,false)){
				if(icmp(entry.name.extension,".rcp")||!entry.isFile) continue;
				auto key=entry.name.absolutePath.buildNormalizedPath;
				version(Windows) key=key.toLower;
				if(key in found) continue;
				found[key]=true;
				auto name=relativePath(entry.name.absolutePath.buildNormalizedPath,folder.absolutePath.buildNormalizedPath);
				result~=ReplayFile(entry.name,name.stripExtension.replace("\\","/"),entry.timeLastModified);
			}
		}catch(Exception e) stderr.writeln("error reading ",folder,": ",e.msg);
	}
	search(recordingFolderPath(options.recordingFolder),true);
	search(options.replayFolder,true); // (from a dedicated server)
	if(options.recordingFilename.length) search(options.recordingFilename.dirName,false); // (can be the folder of the game)
	result.sort!((a,b)=>a.modified>b.modified,SwapStrategy.stable);
	return result;
}

struct ReplayInfo{
	string error; // (null: it can be played)
	string commit; // version of the engine that has made the recording
	string mapName; // (as it is in the recording)
	string mapFile; // the file that is loaded for it
	bool hasDetails=false; // (not if its version had another format: then it cannot be loaded either)
	string[] players;
	int numFrames=0;
}

// reads the start of a recording, see Recording.save (recording_.d) and replay.d for the format
ReplayInfo readReplayInfo(B)(string filename){
	import std.algorithm: startsWith;
	import std.stdio: File;
	import std.file: exists;
	import translation: translated;
	import serialize_: recordingMapFile;
	import state: GameInit;
	ReplayInfo result;
	uint mapHash;
	void readStart(ref Reader reader){
		reader.read(result.mapName);
		reader.read(mapHash);
	}
	void readGameInit(ref Reader reader){
		GameInit!B gameInit;
		reader.read(gameInit);
		result.players=playerNames(gameInit);
	}
	try{
		auto file=File(filename,"rb");
		const(ubyte)[] take(size_t length){
			enforce(length<=file.size-file.tell,"not enough data");
			if(!length) return null;
			auto data=file.rawRead(new ubyte[](length));
			enforce(data.length==length,"not enough data");
			return data;
		}
		uint takeUint(){ // (as on all supported platforms: little endian)
			auto data=take(4);
			return data[0]|data[1]<<8|data[2]<<16|data[3]<<24;
		}
		auto format=cast(const(char)[])take(4);
		enforce(format=="RCPC"||format=="RCP_"||format=="RCPS","not a recording");
		result.commit=cast(string)take(takeUint()).idup;
		if(format!="RCPS"){
			enum maxLength=1<<18; // (far more than a GameInit needs)
			auto left=to!size_t(file.size-file.tell);
			auto reader=Reader(format=="RCPC"?uncompressStart(take(left<maxLength?left:maxLength),maxLength):take(left<maxLength?left:maxLength));
			readStart(reader);
			try{
				readGameInit(reader);
				bool finalized;
				reader.read(finalized);
				ulong numFrames;
				reader.read(numFrames);
				enforce(finalized&&numFrames&&numFrames<=int.max,"unknown format");
				result.numFrames=to!int(numFrames-1); // (the last one has no commands, there is no frame after it)
				result.hasDetails=true;
			}catch(Exception e){} // (from another version)
		}else{ // parts, the end can be missing
			import replay: PartType;
			bool started=false;
			while(file.size-file.tell>=8){
				auto length=takeUint(), type=takeUint();
				if(length>file.size-file.tell) break;
				if(type==PartType.start&&!started){
					auto reader=Reader(uncompressStart(take(length),1<<24));
					readStart(reader);
					started=true;
					try{
						readGameInit(reader);
						result.hasDetails=true;
					}catch(Exception e){}
				}else if(type==PartType.commands){
					auto reader=Reader(uncompressStart(take(length),8));
					int first,numFrames;
					reader.read(first);
					reader.read(numFrames);
					enforce(0<=first&&0<=numFrames&&first<=int.max-numFrames,"a part of the recording is broken");
					result.numFrames=first+numFrames; // (replaces everything from its first frame)
				}else file.seek(length,1);
			}
			enforce(started,"the recording is empty");
		}
		result.mapFile=recordingMapFile(result.mapName,mapHash);
		if(!result.hasDetails) result.error=translated("This replay is from another version of the game (%s) and cannot be played.",shortCommit(result.commit));
		else if(!exists(result.mapFile)) result.error=translated("The map is missing.");
	}catch(Exception e){
		import std.stdio: stderr;
		stderr.writeln("error reading ",filename,": ",e.msg);
		result.error=translated("This replay cannot be read.");
	}
	return result;
}

string shortCommit(string commit){ return commit.length>11?commit[0..11]:commit.length?commit:"?"; } // (as in the main menu)

private string[] playerNames(T)(ref T gameInit){ // (a line for each slot of the game)
	import bots.shiny: SideType;
	import translation: translated;
	string[] result;
	foreach(ref slot;gameInit.slots){
		auto name=0<=slot.wizardIndex&&slot.wizardIndex<gameInit.wizards.length?gameInit.wizards[slot.wizardIndex].name:slot.mapName;
		bool computer=slot.sideType==SideType.shinyBot||slot.sideType==SideType.warlordBot;
		if(!name.length){
			if(slot.wizardIndex==-1&&slot.mapSide==-1) continue; // (nobody)
			if(!computer&&0<=slot.wizardIndex&&slot.wizardIndex<gameInit.wizards.length) name=texts.get(cast(char[4])gameInit.wizards[slot.wizardIndex].tag,null);
		}
		if(computer) name=name.length?translated("%s (computer)",name):translated("Computer");
		if(name.length) result~=name;
	}
	return result;
}

// Reads data as serialize_.d writes it. Unlike deserialize, it does not look up spells, which fails for data of another format.
private struct Reader{
	const(ubyte)[] data;
	const(ubyte)[] take(size_t length){
		enforce(length<=data.length,"not enough data");
		auto result=data[0..length];
		data=data[length..$];
		return result;
	}
	void read(T)(ref T value){
		static if(is(T==class)) take(4); // (tag of a spell)
		else static if(is(T==string)){
			import std.utf: validate;
			ulong length;
			read(length);
			enforce(length<=data.length,"not enough data");
			auto text=cast(string)take(cast(size_t)length).idup;
			validate(text);
			value=text;
		}else static if(is(T==S[],S)||is(T==Array!S,S)){
			ulong length;
			read(length);
			enforce(length<=data.length,"not enough data"); // (each element has at least a byte)
			foreach(i;0..length){
				S element;
				read(element);
				value~=element;
			}
		}else static if(is(T==S[n],S,size_t n)){
			foreach(ref element;value) read(element);
		}else static if(is(T==struct)){
			foreach(ref field;value.tupleof) read(field);
		}else{
			static assert(is(T==enum)||__traits(isArithmetic,T));
			(cast(ubyte*)&value)[0..T.sizeof]=take(T.sizeof)[];
		}
	}
}

// at most maxLength bytes from the start (the rest is not uncompressed, the states in a recording can be large)
private const(ubyte)[] uncompressStart(const(ubyte)[] data,size_t maxLength){
	import etc.c.zlib;
	z_stream stream;
	stream.next_in=data.ptr;
	stream.avail_in=to!uint(data.length);
	enforce(inflateInit(&stream)==Z_OK,"cannot uncompress the recording");
	scope(exit) inflateEnd(&stream);
	ubyte[] result;
	while(result.length<maxLength){
		ubyte[4096] buffer=void;
		auto length=maxLength-result.length<buffer.length?maxLength-result.length:buffer.length;
		stream.next_out=buffer.ptr;
		stream.avail_out=to!uint(length);
		auto status=inflate(&stream,Z_NO_FLUSH);
		result~=buffer[0..length-stream.avail_out];
		if(status==Z_STREAM_END||status==Z_BUF_ERROR) break; // (all of it, or all that is there)
		enforce(status==Z_OK,"cannot uncompress the recording");
	}
	return result;
}

// adds the texts in the current language (whenever the texts have been loaded, see nttData.loadLanguage)
void addReplayTexts(){
	addText(replaysFormTag,"Replays");
	addMouseoverText(replaysFormTag,"Watch recorded games");
	addText(replayPlayId,"Play");
	addMouseoverText(replayPlayId,"Watch the chosen replay");
	addText(replayDeleteId,"Delete");
	addMouseoverText(replayDeleteId,"Delete the chosen replay");
	addText(replayDeleteFormTag,"Delete this replay?");
	addText(recordGamesId,"Record games");
	addMouseoverText(recordGamesId,"Saves a replay of every game you play (--record-games)");
}

private enum replaysWidth=512, replaysListWidth=240, replaysRight=264, replaysRightWidth=208, replaysTextHeight=296, replaysCheckboxTop=312,
	replaysButtonTop=336,
	belowLastButton=72, buttonPitch=24; // (distances as in the original's forms)

// adds the forms, and the button to the form of the original (after initNTTData has loaded the forms of the WADs)
void addReplayForms(){
	if("magl" !in forms||"magc" !in forms||"?led" !in forms||"tpoc" !in forms) return; // (no menus)
	// the list as in Load Game, next to it the map and what is known about the game
	auto list=findElement("magl","tsil");
	list.text="\0\0\0\0";
	list.top=list.left=8;
	list.width=replaysListWidth;
	list.height=replaysTextHeight;
	auto map=findElement("magc","pam_"); // (Game Settings: the map)
	map.top=8;
	map.left=replaysRight+(replaysRightWidth-to!int(map.width))/2;
	auto description=findElement("magl","csed");
	description.text="\0\0\0\0";
	description.left=replaysRight;
	description.top=map.top+map.height+8;
	description.width=replaysRightWidth;
	description.height=list.top+list.height-description.top;
	auto record=findElement("tpoc","xcsw"); // (Other Options: Window Scroll X)
	record.id=record.text=record.mouseover=recordGamesId;
	record.left=list.left;
	record.top=replaysCheckboxTop;
	record.width=replaysListWidth;
	auto cancel=findElement("magl","lcnc");
	auto delete_=findElement("magl","magd");
	delete_.id=delete_.text=delete_.mouseover=replayDeleteId;
	auto play=findElement("magl","magl");
	play.id=play.text=play.mouseover=replayPlayId;
	cancel.top=delete_.top=play.top=replaysButtonTop;
	cancel.left=list.left;
	play.left=replaysRight+replaysRightWidth-to!int(play.width);
	delete_.left=(cancel.left+play.left)/2;
	FormHeader header=*forms["?led"].header;
	header.title=replaysFormTag;
	header.width=replaysWidth;
	header.height=replaysButtonTop+belowLastButton;
	header.default_=replayPlayId;
	header.escape="lcnc";
	addForm(replaysFormTag,header,[list,map,description,record,cancel,delete_,play]);
	// the question before a replay is deleted
	auto question=forms["?led"];
	auto questionElements=question.elements.dup;
	foreach(ref e;questionElements) if(e.id=="txet") e.text=replayDeleteFormTag;
	FormHeader questionHeader=*question.header;
	questionHeader.title=replayDeleteId;
	addForm(replayDeleteFormTag,questionHeader,questionElements);
	// lgam: the button below the others
	auto loadGame=forms["magl"];
	auto button=findElement("magl","magd");
	button.id=button.text=button.mouseover=replaysFormTag;
	button.top+=buttonPitch;
	FormHeader loadGameHeader=*loadGame.header;
	loadGameHeader.height+=buttonPitch;
	addForm("magl",loadGameHeader,loadGame.elements.dup~button);
}
