// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import util;
import sacobject;
import txtr;
import dlib.math;
import std.algorithm, std.range, std.exception;
import std.stdio, std.path, std.conv;
import std.typecons: Tuple, tuple;

struct Vertex{
	float[3] pos;
	float[2] uv;
}
static assert(Vertex.sizeof==20);
struct Face{
	ubyte[3] indices;
	ubyte unknown;
}
static assert(Face.sizeof==4);


struct Model{
	char[] retroTextureName;
	string textureName(){
		return reversedName(retroTextureName);
	}
	Vertex[] vertices;
	Face[] faces;
}

Model parseWIDG(ubyte[] data,string source="WIDG"){
	enforce(data.length>=12,text(source,": WIDG file too small for header (",data.length," bytes)"));
	size_t numVertices=*cast(uint*)data[0..4].ptr;
	long numFaces=*cast(short*)data[4..6].ptr;
	auto retroTextureName=cast(char[])data[8..12];
	enforce(numFaces>=0,text(source,": WIDG has negative face count ",numFaces));
	size_t vertexBytes=numVertices*Vertex.sizeof;
	enforce(12+vertexBytes<=data.length,text(source,": WIDG vertex array (",numVertices," vertices) exceeds file size ",data.length));
	auto vertices=cast(Vertex[])data[12..12+vertexBytes];
	size_t facesOffset=12+vertexBytes;
	size_t faceBytes=cast(size_t)numFaces*Face.sizeof;
	enforce(facesOffset<=data.length&&data.length-facesOffset==faceBytes,
		text(source,": WIDG face data size mismatch (header says ",numFaces," faces (",faceBytes," bytes), file has ",facesOffset<=data.length?data.length-facesOffset:0," remaining bytes)"));
	auto faces=cast(Face[])data[facesOffset..facesOffset+faceBytes];
	foreach(i,ref face;faces){
		foreach(v;face.indices)
			enforce(v<numVertices,text(source,": WIDG face ",i," references vertex ",v," but model has ",numVertices," vertices"));
	}
	return Model(retroTextureName,vertices,faces);
}

Tuple!(B.Mesh, B.Texture) loadWIDG(B)(string filename){
	enforce(filename.endsWith(".WIDG"),text("not a WIDG file: ",filename));
	auto data=readFile(filename);
	Model model=parseWIDG(data,filename);
	auto dir=dirName(filename);
	auto nvertices=to!int(model.vertices.length);
	auto mesh=B.makeMesh(2*nvertices,2*model.faces.length);
	foreach(i,ref vertex;model.vertices){
		mesh.vertices[i] = Vector3f(vertex.pos);
		mesh.vertices[i+nvertices] = Vector3f(vertex.pos);
	}
	foreach(i,ref vertex;model.vertices){
		mesh.texcoords[i] = Vector2f(vertex.uv[0],-vertex.uv[1]);
		mesh.texcoords[i+nvertices] = Vector2f(vertex.uv[0],-vertex.uv[1]);
	}
	foreach(i;0..model.faces.length){
		auto indices=model.faces[i].indices;
		mesh.indices[i]=[indices[0],indices[1],indices[2]];
		mesh.indices[i+model.faces.length]=[nvertices+indices[0],nvertices+indices[2],nvertices+indices[1]];
	}
	mesh.generateNormals();
	B.finalizeMesh(mesh);
	auto txtr=inFile(filename,loadTXTR(buildPath(dir,model.textureName~".TXTR")));
	auto texture=B.makeCutoutTexture(txtr,false);
	return tuple(mesh,texture);
}
