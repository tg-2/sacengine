// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import util;
import std.exception, std.string;

import ntts:God;
struct Levl{
	uint[3] unknown;
	uint multiSouls;
	uint multiMinLevel;
	uint multiMaxLevel;
	uint singleSouls;
	uint singleStartLevel;
	uint singleMaxLevel;
	God singleAssociatedGod;
	char[4] retroTileset;
}
static assert(Levl.sizeof==44);

Levl parseLevl(ubyte[] data,string source="LEVL"){
	import std.conv: text;
	enforce(data.length==Levl.sizeof,text(source,": invalid LEVL size (expected ",Levl.sizeof," bytes, got ",data.length,")"));
	auto levl=*cast(Levl*)data.ptr;
	return levl;
}

Levl loadLevl(string filename){
	enforce(filename.endsWith(".LEVL"));
	auto data=readFile(filename);
	auto levl=parseLevl(data,filename);
	detectTileset(levl,filename); // (so that the error names the file)
	return levl;
}

enum Tileset{
	ethereal,
	persephone,
	pyro,
	james,
	stratos,
	charnel
}

Tileset detectTileset(ref Levl levl,string source="LEVL"){
	switch(levl.retroTileset) with(Tileset){
		case "rhte": return ethereal;
		case "csrp": return persephone;
		case "A_YP": return pyro;
		case "A_AJ": return james;
		case "A_TS": return stratos;
		case "rahc": return charnel;
		default:
			import std.format: format;
			enforce(0,format("%s: unknown tileset (reversed tag, in hexadecimal: %(%02x %))",source,cast(ubyte[])levl.retroTileset[]));
			assert(0);
	}
}
