// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import std.exception, std.string;
import util;

enum BldgFlags:uint{
	none=0,
	unknown=1<<3,
	burnable=1<<6, // original: 0x465412
	shelter=1<<15, // TODO: correct?
	ground=1<<31,
}
struct BldgHeader{
	BldgFlags flags;
	ubyte[8][8] ground;
	uint maxHealth;
	float[4] unknown1; // 0: fraction of maxHealth, see burnThreshold in sacobject.d
	float[3] flamePosition;
	float[3] victimPosition;
	char[4] tileset;
	char[4] unknown2;
	uint numComponents;
	char[4] base;
}
static assert(BldgHeader.sizeof==128);
struct BldgComponent{
	char[4] kind;
	char[4] tag;
	char[4] unknown0;
	char[4] destroyed;
	char[4] unknown1;
	float x,y,z;
	float facing;
	char[4] spell;
	char[4] unknown2;
	char[4] destruction;
}
static assert(BldgComponent.sizeof==48);

struct Bldg{
	BldgHeader* header;
	alias header this;
	BldgComponent[] components;
}

Bldg parseBldg(ubyte[] data,string source="BLDG"){
	import std.conv: text;
	enforce(data.length>=BldgHeader.sizeof,text(source,": BLDG too small for header (",data.length," bytes)"));
	auto header=cast(BldgHeader*)data.ptr;
	size_t expectedSize=BldgHeader.sizeof+cast(size_t)header.numComponents*BldgComponent.sizeof;
	enforce(data.length==expectedSize,text(source,": BLDG size mismatch (",header.numComponents," components; expected ",expectedSize," bytes, got ",data.length,")"));
	auto components=cast(BldgComponent[])data[BldgHeader.sizeof..$];
	auto bldg=Bldg(header,components);
	return bldg;
}

Bldg loadBldg(string filename){
	enforce(filename.endsWith(".BLDG"));
	return parseBldg(readFile(filename),filename);
}
