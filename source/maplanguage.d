// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Maps in other languages: the texts, voices and the loading picture of a map (e.g. of a campaign mission) are in the map file. A
// language (see nttData.findLanguages) can have its own version of a map, with the same name and folder as in maps/, for example
// maps/Deutsch/Campaign/Sacrifice/(ch01).scp for maps/Campaign/Sacrifice/(ch01).scp and the language files in data/local/Deutsch
// (maps/german/... for data/local/lang_german.wad). The game always loads the map without the language, which has to be the same for
// all players: only what is shown and heard is from the other version, and what it does not have is from the map itself.
module maplanguage;

import std.algorithm, std.path, std.stdio, std.exception, std.string;
import util, text_, samp, wadmanager;
import nttData: shownTextFolder, shownVoiceFolder;

// the version of a map in the language: null if there is none
string localizedMap(string path,string language){
	if(!language.length||!isScpFilename(path)) return null;
	import std.array: array;
	import std.uni: icmp;
	auto parts=pathSplitter(path.replace("\\","/")).array;
	auto maps=parts.length-1;
	while(maps&&icmp(parts[maps-1],"maps")) maps--;
	parts=maps?parts[maps..$]:parts[$-1..$];
	// (maps that are kept for recordings or received from other players have their hash in the name, e.g. "name.01234567.scp")
	auto name=parts[$-1].stripExtension, hash=name.extension;
	if(hash.length==9&&hash[1..$].all!(c=>'0'<=c&&c<='9'||'a'<=c&&c<='f')) parts[$-1]=name.stripExtension~parts[$-1].extension;
	return findFileIgnoringCase(["maps"]~pathSplitter(language).array~parts);
}

// all maps in maps/ and its folders, without the ones that are versions of another one in a language: maps/<language>/<name> if there
// is maps/<name> (the languages are not known yet when this is called)
string[] mapsWithoutLanguages(){
	import std.array: array, join;
	import std.file: dirEntries, SpanMode, exists, isDir;
	import std.uni: toLower;
	if(!exists("maps")||!isDir("maps")) return null;
	auto files=dirEntries("maps",SpanMode.depth).filter!(entry=>entry.isFile&&isScpFilename(entry.name)).map!(entry=>cast(string)entry.name).array;
	static string key(string[] parts){ return parts.join("/").toLower; }
	bool[string] known;
	foreach(file;files) known[key(pathSplitter(file).array[1..$])]=true;
	return files.filter!((file){
		auto parts=pathSplitter(file).array;
		return parts.length<3||key(parts[2..$]) !in known;
	}).array;
}

private struct LocalizedMap{
	string folder; // (name of the folder with the files of the map in wadManager)
	const(ubyte)[] triggers;
	string[] samples;
	ubyte[][] variableNameData;
	string[] variableNames;
	void parseVariableNames(){ // (with the code page of the texts that are shown)
		variableNames=null;
		foreach(data;variableNameData) variableNames~=parseText(data.dup);
	}
}
private LocalizedMap*[string] localizedMaps; // by filename (null: not usable)
private LocalizedMap* loadLocalizedMap(string filename){
	if(auto known=filename in localizedMaps) return *known;
	static void handle(ubyte[] data,string name,LocalizedMap* map){
		if(name.endsWith(".LEVL")&&!map.folder) map.folder=name.dirName;
		else if(name.endsWith(".TRIG")&&!map.triggers) map.triggers=data;
		else if(name.endsWith(".SAMP")) map.samples~=name;
		else if(name.endsWith(".TEXT")&&name.dirName.baseName=="TVAR.FLDR") map.variableNameData~=data;
	}
	auto map=new LocalizedMap;
	try{
		if(!wadManager) wadManager=new WadManager();
		wadManager.indexWAD!(handle,0,false)(filename,format("`_language%d",localizedMaps.length),map);
		enforce(map.folder.length,"no level specification");
	}catch(Exception e){
		stderr.writeln("warning: failed to read the map ",filename," (",e.msg,")");
		map=null;
	}
	return localizedMaps[filename]=map;
}

private struct MapLanguage{
	LocalizedMap* texts,voices;
	string path,trigName; // (of the map, see updateMapLanguages)
}
private MapLanguage[string] mapLanguages; // by SacMap.mapFolder

// called when the map in path is loaded, before its texts are used
void findMapLanguage(string path,string mapFolder,string trigName){
	LocalizedMap* find(string language){
		auto filename=localizedMap(path,language);
		if(!filename) return null;
		auto map=loadLocalizedMap(filename);
		if(map&&map.triggers!=readFile(trigName)){ // (its texts would be shown in the wrong places)
			stderr.writeln("warning: ",filename," is not a version of ",path,", it is not used");
			return null;
		}
		return map;
	}
	auto language=MapLanguage(find(shownTextFolder),find(shownVoiceFolder),path,trigName);
	if(language.texts) language.texts.parseVariableNames();
	mapLanguages[mapFolder]=language;
	if(language.texts) writeln("using texts of the map: ",shownTextFolder);
	if(language.voices) writeln("using voices of the map: ",shownVoiceFolder);
}
// the language was changed (see nttData.loadLanguage)
void updateMapLanguages(){
	foreach(mapFolder;mapLanguages.keys) findMapLanguage(mapLanguages[mapFolder].path,mapFolder,mapLanguages[mapFolder].trigName);
}
private string shownFile(string mapFolder,LocalizedMap* map,string[] file...){
	if(map){
		auto localized=buildPath(map.folder~file);
		if(fileExists(localized)) return localized;
	}
	return buildPath(mapFolder~file);
}
// a text or picture of the map as it is shown: in the language if it has it (the file does not need to exist)
string shownMapFile(string mapFolder,string[] file...){ return shownFile(mapFolder,mapLanguages.get(mapFolder,MapLanguage.init).texts,file); }
string shownMapSample(string mapFolder,string name){ return shownFile(mapFolder,mapLanguages.get(mapFolder,MapLanguage.init).voices,"SAMP.FLDR",name~".SAMP"); }
// trigger variables without a .TVAR file: the names are texts that can be displayed (see sacmap.loadSacMap). The game itself uses the
// names in the map, "[SIDE]" and "[CAMPAIGN]" have a meaning.
string shownVariableName(string mapFolder,size_t index,string[] names){
	if(auto map=mapLanguages.get(mapFolder,MapLanguage.init).texts)
		if(map.variableNames.length==names.length) return map.variableNames[index];
	return names[index];
}

// How long speeches take depends on the voices, or on the length of the text without a voice. The durations are part of the game: all
// players have to use the same ones, and a recording the ones of the game. By default, they are the ones of the map in maps/. In games
// for one player they are the ones that fit what is shown and heard, see GameInit.speechDurations, and are changed together with the
// language, see Controller.updateSpeechDurations.
struct SpeechDuration{
	char[4] tag;
	int duration;
}
struct SpeechDurations{
	SpeechDuration[] samples,texts; // (only the ones that are different)
}
SpeechDurations localizedSpeechDurations(string mapFolder){
	import trig_state: genericSpeechSampleDuration, textSpeechDuration, shownTextSpeechDuration, triggerResourceFilename;
	import state: updateFPS;
	SpeechDurations result;
	auto language=mapLanguages.get(mapFolder,MapLanguage.init);
	static char[4] tagOf(string filename){
		auto name=unnormalizeFilename(filename.baseName.stripExtension);
		char[4] tag="\0\0\0\0";
		if(name.length==4) foreach(i;0..4) tag[i]=name[3-i];
		return tag;
	}
	if(language.voices) foreach(file;language.voices.samples){
		auto tag=tagOf(file);
		if(!fileExists(buildPath(mapFolder,"SAMP.FLDR",triggerResourceFilename(tag)~".SAMP"))) continue;
		int duration;
		try duration=sampDuration(loadSAMP(file),updateFPS);
		catch(Exception e) continue; // (damaged, the duration of the original is used)
		if(duration!=genericSpeechSampleDuration(tag,mapFolder)) result.samples~=SpeechDuration(tag,duration);
	}
	if(language.texts){
		auto folder=buildPath(language.texts.folder,"ENGL.LANG","TRIG.FLDR")~dirSeparator;
		foreach(file;wadManager.byExt.get("TEXT",[])){
			if(!file.startsWith(folder)) continue;
			auto tag=tagOf(file);
			auto duration=shownTextSpeechDuration(tag,mapFolder);
			if(duration!=textSpeechDuration(tag,mapFolder)) result.texts~=SpeechDuration(tag,duration);
		}
	}
	return result;
}
