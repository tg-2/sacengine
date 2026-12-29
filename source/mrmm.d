// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import sacobject;
import dlib.math;
import std.algorithm, std.range, std.exception;
import std.stdio, std.path;
import std.typecons: Tuple, tuple;
import std.conv: text;
import util;

struct Vertex{
	float[3] pos;
	float[2] uv;
	uint unknown1=0xffffffff;
	uint unknown2=0;
	float[3] normal;
}
static assert(Vertex.sizeof==40);

// How the axis-aligned hitbox of a rotated building is computed (MODEL::GetCollision, game3d.dll 0x1601b550).
enum HitboxRotation:uint{
	corners,     // bounding box of the rotated corners (no building uses it)
	faceCenters, // bounding box of the rotated face centers (almost all buildings)
	none,        // the hitbox does not rotate (tops of altars, pillars of Stratos' altar)
}
struct Hitbox{
	HitboxRotation rotation;
	float[3][2] coords;
}
static assert(Hitbox.sizeof==28);

struct Face{
	uint[3] vertices;
	uint unknown0=0x00010001;
	char[4] retroName;
	string textureName(){
		return reversedName(retroName[]);
	}
	float[3] normal;
	uint lod;
}
static assert(Face.sizeof==36);

struct Model{
	Vertex[][] vertices;
	Face[] faces;
	Hitbox[] hitboxes;
}

Model parseMRMM(ubyte[] data,string source="MRMM"){
	enforce(data.length>=192,text(source,": MRMM header too small (",data.length," bytes, expected at least 192)"));
	auto fileSize=*cast(uint*)&data[0];
	enforce(fileSize==data.length,text(source,": MRMM file size field ",fileSize," does not match actual size ",data.length));
	auto numVertices=*cast(uint*)&data[4];
	auto numFaces=*cast(uint*)&data[12];
	auto numFrames=*cast(uint*)&data[24];
	auto numHitboxes=*cast(uint*)&data[68];
	size_t hitboxesSize=cast(size_t)Hitbox.sizeof*numHitboxes;
	enforce(hitboxesSize<=data.length-72,text(source,": MRMM hitbox table (",numHitboxes," hitboxes) exceeds file size ",data.length));
	auto hitboxes=cast(Hitbox[])data[72..72+hitboxesSize];
	foreach(i,ref hitbox;hitboxes) enforce(hitbox.rotation<=HitboxRotation.max,text(source,": MRMM hitbox ",i," has invalid rotation type ",cast(uint)hitbox.rotation));
	auto vertexOff=*cast(uint*)&data[184];
	auto faceOff=*cast(uint*)&data[188];
	size_t verticesSize=cast(size_t)Vertex.sizeof*numVertices;
	enforce(vertexOff<=data.length&&numFrames<=(data.length-vertexOff)/max(1,verticesSize), // (the product could overflow)
		text(source,": MRMM vertex data (",numFrames," frames x ",numVertices," vertices) exceeds file size ",data.length));
	size_t facesSize=cast(size_t)Face.sizeof*numFaces;
	enforce(faceOff<=data.length&&facesSize<=data.length-faceOff,
		text(source,": MRMM face data (",numFaces," faces) exceeds file size ",data.length));
	auto faces=cast(Face[])data[faceOff..faceOff+facesSize];
	foreach(i,ref face;faces){
		foreach(j;face.vertices)
			enforce(j<numVertices,text(source,": MRMM face ",i," references vertex ",j," but model has only ",numVertices," vertices"));
	}
	auto vertices=new Vertex[][](numFrames);
	foreach(i;0..numFrames){
		size_t start=vertexOff+cast(size_t)i*verticesSize;
		vertices[i]=cast(Vertex[])data[start..start+verticesSize];
	}
	return Model(vertices, faces, hitboxes);
}

Tuple!(B.Mesh[][], B.Texture[], Vector3f[2][], HitboxRotation[]) loadMRMM(B)(string filename, float scaling){
	enforce(filename.endsWith(".MRMM"),text("not an MRMM file: ",filename));
	auto dir = dirName(filename);
	auto model = parseMRMM(readFile(filename),filename);
	return tuple(inFile(filename,convertModel!B(dir, model, scaling)).expand,model.hitboxes.map!(b=>[Vector3f(b.coords[0])*scaling,Vector3f(b.coords[1])*scaling].staticArray).array,model.hitboxes.map!(b=>b.rotation).array);
}
