// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import std.exception, std.string;
import util;

string parseText(ubyte[] data){
	if(data.length&&data[$-1]=='\0') data=data[0..$-1];
	auto text=cast(string)data;
	// TEXT files are in a Windows code page: if this is not valid UTF-8, read it with the code page of the game
	// (bitmap fonts map characters back with the same code page, so they still get the original bytes)
	import std.utf: validate, UTFException;
	try validate(text);
	catch(UTFException){
		import std.array: appender;
		import std.utf: encode;
		auto result=appender!string();
		foreach(ubyte b;data){
			char[4] buf;
			result.put(buf[0..encode(buf,decodeByte(b,codePage))]);
		}
		text=result.data;
	}
	// TEXT files write line breaks as \n
	import std.algorithm: canFind;
	import std.array: replace;
	if(text.canFind(`\n`)) text=text.replace(`\n`,"\n");
	return text;
}
string loadText(string filename){
	enforce(filename.endsWith(".TEXT"));
	return parseText(readFile(filename));
}

// writes a text of the game to buf, with args in place of its %s and %d, in this order (like formattedWrite, buf is advanced).
// The text is from a file: placeholders without an argument and arguments without a placeholder are left out.
void formatText(T...)(ref char[] buf,scope const(char)[] text,T args){
	import std.format: formattedWrite;
	void put(char c){ if(buf.length){ buf[0]=c; buf=buf[1..$]; } }
	size_t next=0;
	for(size_t i=0;i<text.length;i++){
		if(text[i]!='%'||i+1==text.length){ put(text[i]); continue; }
		switch(text[++i]){
			case 's','d','i','u':
				static foreach(k;0..T.length)
					if(next==k) buf.formattedWrite!"%s"(args[k]);
				next++;
				break;
			case '%': put('%'); break;
			default: put('%'); put(text[i]); break;
		}
	}
}

// the code page of the texts of a localized version of the game. The western languages use the same letters in 1252 and 1250,
// the Polish ones that are not letters in 1252 (e.g. l with stroke is a superscript 3) do not follow a letter there. In 1251,
// the letters are the bytes from 0xC0.
struct CodePageDetector{
	size_t letters=0,highLetters=0; // (highLetters: from 0xC0)
	size_t only1250=0,only1252=0; // bytes after a letter that are letters in only one of the code pages
	void put(scope const(ubyte)[] data){
		import std.ascii: isAlpha;
		import std.uni: isLetter=isAlpha;
		import std.utf: validate, UTFException;
		bool ascii=true;
		foreach(b;data) if(b>=0x80){ ascii=false; break; }
		if(!ascii){
			try{ validate(cast(const(char)[])data); return; } // (UTF-8, see parseText)
			catch(UTFException){}
		}
		ubyte previous=0;
		foreach(b;data){
			if(b<0x80) letters+=isAlpha(b);
			else{
				if(b>=0xC0) letters++, highLetters++;
				if(isAlpha(previous)){
					bool in1250=isLetter(decodeByte(b,CodePage.windows1250)), in1252=isLetter(decodeByte(b,CodePage.windows1252));
					only1250+=in1250&&!in1252;
					only1252+=in1252&&!in1250;
				}
			}
			previous=b;
		}
	}
	CodePage codePage(){
		if(highLetters>letters/3) return CodePage.windows1251;
		if(only1250>10&&only1250>highLetters/4&&only1250>10*only1252) return CodePage.windows1250;
		return CodePage.windows1252;
	}
}
