// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import std.exception, std.string;
import std.conv: text;
import util;

struct SkelEvent{
	uint frame;
	char[4] tag;
	float parameter;
}
struct SkelHand{
	ushort bone;
	ushort unknown;
	float[3] offset;
}
struct Skel{
	uint unknown0;
	uint framerate;
	uint numEvents;
	SkelEvent[8] events;
	SkelHand[2] hands;
}
static assert(Skel.sizeof==140);

Skel parseSkel(ubyte[] data,string source="SKEL"){
	enforce(data.length>=Skel.sizeof,text(source,": SKEL file too small (",data.length," bytes, expected at least ",Skel.sizeof,")"));
	auto skel=*cast(Skel*)data.ptr;
	enforce(skel.numEvents<=skel.events.length,text(source,": SKEL declares ",skel.numEvents," events, maximum is ",skel.events.length));
	return skel;
}

Skel loadSkel(string filename){
	enforce(filename.endsWith(".SKEL"),text("not an SKEL file: ",filename));
	return parseSkel(readFile(filename),filename);
}
