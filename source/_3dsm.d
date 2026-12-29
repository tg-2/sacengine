// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import sacobject;
import dlib.math.portable;
import std.stdio;
import std.exception, std.conv, std.algorithm, std.format, std.string, std.path;
import std.typecons: Tuple, tuple;
import util;

struct Face{
	uint unknown0;
	uint[3] vertices;
	uint[2] unknown1;
	float[3] normal;
	float[2][3] uv;
	char[4] retroName;
	string textureName(){
		return reversedName(retroName[]);
	}
}
static assert(Face.sizeof==64);

struct Model{
	float[3][] positions;
	float[3][] normals;
	float[2][] uv;
	Face[] faces;
}

Model parse3DSM(ubyte[] data,string source="3DSM"){
	enforce(data.length>=12,text(source,": 3DSM file too small for header (",data.length," bytes)"));
	size_t numVertices=*cast(uint*)data[0..4].ptr;
	enforce(data[0..4]==data[4..8],text(source,": 3DSM vertex count fields do not match"));
	size_t vertexOff=0x9c;
	size_t vecBytes=(float[3]).sizeof*numVertices;
	size_t allVecBytes=2*vecBytes;
	enforce(vertexOff<=data.length&&allVecBytes<=data.length-vertexOff,
		text(source,": 3DSM vertex/normal arrays (",numVertices," vertices) exceed file size ",data.length));
	auto positions=cast(float[3][])data[vertexOff..vertexOff+vecBytes];
	auto normals=cast(float[3][])data[vertexOff+vecBytes..vertexOff+allVecBytes];
	size_t faceOff=vertexOff+allVecBytes;
	size_t numFaces=*cast(uint*)data[8..12].ptr;
	size_t faceBytes=Face.sizeof*numFaces;
	enforce(faceOff<=data.length&&faceBytes==data.length-faceOff,
		text(source,": 3DSM face array size mismatch (",numFaces," faces)"));
	auto faces=cast(Face[])data[faceOff..faceOff+faceBytes];
	auto uv=new float[2][](positions.length);
	foreach(fi,ref face;faces){
		foreach(i;0..3){
			auto vertex=face.vertices[i];
			enforce(vertex<positions.length,text(source,": 3DSM face ",fi," references vertex ",vertex," beyond ",positions.length," vertices"));
			enforce(uv[vertex][].all!isNaN || uv[vertex]==face.uv[i],text(source,": 3DSM vertex ",vertex," has inconsistent texture coordinates between faces"));
			uv[vertex]=face.uv[i];
		}
	}
	return Model(positions,normals,uv,faces);
}

Tuple!(B.Mesh[], B.Texture[]) load3DSM(B)(string filename, float scaling){
	enforce(filename.endsWith(".3DSM"),text("not a 3DSM file: ",filename));
	auto dir = dirName(filename);
	auto model = parse3DSM(readFile(filename),filename);
	return inFile(filename,convertModel!B(dir, model, scaling));
}
