// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// sacengine's own texts in other languages (the texts of the original are in the WADs of the language, see nttData.d): the files
// languages/<name>.txt, for a language with lang_<name>.wad. See languages/german.txt for the format. The texts in the source are
// in English, a text without a translation is shown as it is there.
// Not to be used for what is sent to other players or is part of the game state.
module translation;

private string[string] translations;

string translated(string text){
	if(auto translation=text in translations) return *translation;
	return text;
}

// text with "%s" for each of the values, in this order. A value is a text, a number, or a delegate that writes it.
void putTranslated(T...)(scope void delegate(scope const(char)[]) sink,string text,scope T values){ // (does not allocate)
	import std.string: indexOf;
	const(char)[] rest=translated(text);
	foreach(ref value;values){
		auto i=rest.indexOf("%s");
		if(i==-1) break;
		sink(rest[0..i]);
		rest=rest[i+2..$];
		static if(is(typeof(value()))) value();
		else static if(is(typeof(value):const(char)[])) sink(value);
		else{
			import std.format: formattedWrite;
			sink.formattedWrite!"%s"(value);
		}
	}
	sink(rest);
}
string translated(T...)(string text,scope T values)if(T.length!=0){
	string result;
	putTranslated((scope const(char)[] part){ result~=part; },text,values);
	return result;
}

string[string] parseTranslations(string data){
	import std.string: lineSplitter, strip, startsWith, chompPrefix;
	import std.algorithm: findSplit;
	import std.array: replace;
	string[string] result;
	foreach(line;data.chompPrefix("\uFEFF").lineSplitter){
		line=line.strip;
		if(!line.length||line.startsWith("#")) continue;
		auto parts=line.findSplit(" = ");
		auto original=parts[0].strip, translation=parts[2].strip;
		if(original.length&&translation.length) result[original.replace(`\n`,"\n")]=translation.replace(`\n`,"\n");
	}
	return result;
}

// language: the name in lang_<name>.wad
void loadTranslations(string language){
	import std.stdio: stderr;
	import std.file: readText;
	import std.uni: toLower;
	import util: findFileIgnoringCase;
	translations=null;
	auto filename=findFileIgnoringCase(["languages",language.toLower~".txt"]);
	if(!filename) return;
	try translations=parseTranslations(readText(filename));
	catch(Exception e) stderr.writeln("warning: failed to read ",filename," (",e.msg,")");
}
