// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import util;
import std.stdio, std.exception, std.string, std.path, std.file, std.conv;

struct HMap{
	bool[][] edges;
	float[][] heights;
}

HMap parseHMap(ubyte[] data,string source="HMAP"){
	enforce(data.length>=4,text(source,": HMAP too small for dimensions (",data.length," bytes)"));
	uint width=parseLE(data[0..2]), height=parseLE(data[2..4]);
	enforce(width>=2&&height>=2,text(source,": invalid HMAP dimensions ",width,"x",height," (need at least 2x2)"));
	size_t pixelCount=cast(size_t)width*height;
	enforce(2*pixelCount<=data.length-4,text(source,": HMAP dimensions ",width,"x",height," need ",2*pixelCount+4," bytes, file has ",data.length)); // (files are longer, usually by 1020 bytes)
	auto hmapData=cast(ushort[])data[4..4+2*pixelCount];
	auto edges=new bool[][](height,width);
	auto heights=new float[][](height,width);
	foreach(y;0..height){
		foreach(x;0..width){
			auto elevation=hmapData[y*width+x];
			auto isVoid=!!(elevation&(1<<15));
			elevation&=~(1<<15);
			edges[y][x]=isVoid;
			heights[y][x]=elevation*0.1f;
		}
	}
	return HMap(edges,heights);
}

HMap loadHMap(string filename){
	enforce(filename.endsWith(".HMAP"));
	return parseHMap(readFile(filename),filename);
}


struct TMap{
	ubyte[][] tiles;
}
TMap loadTMap(string filename){
	enforce(filename.endsWith(".TMAP"),text("not a TMAP file: ",filename));
	auto data=readFile(filename);
	enforce(data.length>=512+256*256,text("TMAP '",filename,"' too small: expected at least ",512+256*256," bytes, got ",data.length));
	data=data[512..$]; // TODO: what is this data?
	auto tiles=new ubyte[][](256);
	foreach(y;0..256) tiles[y]=data[256*y..256*(y+1)];
	return TMap(tiles);
}

struct DTIndex{
	ubyte[] dts; // texture index to detail texture
}

struct MapGroup{
	ubyte[33] unknown0;
	ubyte num;
	ubyte[14] indices;
	ubyte[7] unknown1;
	ubyte dt;
	ubyte[4] unknown2;
}
static assert(MapGroup.sizeof==60);

DTIndex loadDTIndex(string dir){
	auto dts=new ubyte[](256);
	for(int i=0;fileExists(buildPath(dir,format("MG%02d.MAPG",i)));i++){
		auto path=buildPath(dir,format("MG%02d.MAPG",i));
		auto mapgData=readFile(path);
		enforce(mapgData.length==MapGroup.sizeof,text("map group '",path,"' has invalid size ",mapgData.length," (expected ",MapGroup.sizeof,")"));
		auto mapg=*cast(MapGroup*)mapgData.ptr;
		enforce(mapg.num<=mapg.indices.length,text("map group '",path,"' declares ",int(mapg.num)," tile indices, maximum is ",mapg.indices.length));
		foreach(j;0..mapg.num){
			dts[mapg.indices[j]]=mapg.dt;
		}
	}
	return DTIndex(dts);
}

struct LMap{
	ubyte[4][][] colors;
}

LMap parseLMap(ubyte[] data,string source="LMAP"){
	enforce(data.length==4*256*256,text(source,": LMAP size mismatch (expected ",4*256*256," bytes, got ",data.length,")"));
	auto colors=new ubyte[4][][](256);
	foreach(y;0..256) colors[y]=cast(ubyte[4][])data[4*256*y..4*256*(y+1)];
	return LMap(colors);
}

LMap loadLMap(string filename){
	enforce(filename.endsWith(".LMAP"));
	auto data=readFile(filename);
	return parseLMap(data,filename);
}
