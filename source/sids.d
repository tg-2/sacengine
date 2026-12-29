// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import std.exception, std.string;
import util;
import dlib.image.color;

auto sideColors=[Color4f(1.0f,1.0f,1.0f,1.0f), // white
                 Color4f(0.0f,0.0f,1.0f,1.0f), // blue
                 Color4f(0.0f,1.0f,0.0f,1.0f), // green
                 Color4f(1.0f,1.0f,0.0f,1.0f), // yellow
                 Color4f(1.0f,0.0f,1.0f,1.0f), // purple
                 Color4f(182.0f/255.0f,47.0f/255.0f,0.0f,1.0f), // brown
                 Color4f(47.0f/255.0f,0.0f,182.0f/255.0f,1.0f), // dark blue
                 Color4f(0.0f,1.0f,1.0f,1.0f)]; // blue-green

enum SideColor{
	white,
	blue,
	green,
	yellow,
	purple,
	brown,
	darkBlue,
	blueGreen,
}

enum PlayerAssignment{
	none,
	multiplayerMask=31,
	singleplayerSide=32,
	aiSide=64,
}

struct Side{
	uint id;
	uint allies;
	uint enemies;
	uint assignment;
	SideColor color;
}
static assert(Side.sizeof==20);

// the side of the player in a single player game, -1 if there is none (original: 0x457764): the first one that is the first
// multiplayer side or no multiplayer side but marked for a single player (some campaign maps also mark another multiplayer side)
int singlePlayerSide(scope const(Side)[] sides){
	foreach(ref side;sides) with(PlayerAssignment){
		auto multiplayer=side.assignment&multiplayerMask;
		if(multiplayer?multiplayer==1:!!(side.assignment&singleplayerSide)) return cast(int)side.id;
	}
	return -1;
}

Side[] parseSids(ubyte[] data,string source="SIDS"){
	import std.conv: text;
	enforce(data.length>=4,text(source,": SIDS file too small for side count (",data.length," bytes)"));
	size_t numSides=*cast(uint*)data[0..4].ptr;
	enforce(numSides*Side.sizeof==data.length-4,text(source,": SIDS side count ",numSides," does not match file size (",data.length," bytes)"));
	auto sides=cast(Side[])data[4..$];
	foreach(i,ref side;sides) enforce(0<=side.id&&side.id<32,text(source,": the id ",side.id," of side #",i," is not in 0..31"));
	return sides;
}

Side[] loadSids(string filename){
	enforce(filename.endsWith(".SIDS"));
	return parseSids(readFile(filename),filename);
}
