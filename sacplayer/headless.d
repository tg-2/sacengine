// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Backend without window, graphics and sound: for programs that only simulate (or join) a game.
module headless;

import dlib.math, dlib.image, dlib.math.portable;
import std.typecons;
import sacobject, sacspell, sacmap, nttData, state, sset, options;
import saxs: Saxs;
import core.time: MonoTime;
import util: Array;
import lobby: LobbyAction,LobbyView, LobbyClosed;
import controller: Controller;
import network: Network;

class HTexture{ SuperImage image; int width,height; this(SuperImage i){ if(i){ width=i.width; height=i.height; } } }
class HMaterial{ HTexture normal,diffuse; this(){} }
class HMesh{
	Vector3f[] vertices,normals; Vector2f[] texcoords; uint[3][] indices; Color4f[] colors; Vector2f[] coords; Vector3f[] layers;
	bool dataReady,canRender;
	void generateNormals(T...)(T args){}
	void prepareVAO(){}
}
class HMesh2D{ Vector2f[] vertices,texcoords; uint[3][] indices; bool dataReady,canRender; void prepareVAO(){} }
class HBoneMesh{
	Vector3f[][3] vertices; Vector3f[] normals; Vector2f[] texcoords; uint[3][] boneIndices; Vector3f[] weights; uint[3][] indices;
	Matrix4x4f[32] pose; bool dataReady,canRender;
	size_t seamFaceStart,seamFaceCount;
	void generateNormals(T...)(T args){}
	void prepareVAO(){}
	static bool hideSxmdSeams=false;
}
class HTextureArray{ int numLayers; int width,height; this(){} this(int n){ numLayers=n; } void setLayer(int l,SuperImage i){} }
class HSubQuad{ Vector2f[4] texcoords; }
struct HParticleInstance{ Vector4f[3] rows; float alpha,energy,flags,morphProgress; Vector4f information; }
enum HMeshInstanceFlags{ alpha=1,energy=2,information=4,color=8,untextured=16 }
class HBuf{ void set(T)(T[] x){} }
struct HRC{}

struct HeadlessBackend{
static:
	alias B=HeadlessBackend;
	alias Texture=HTexture; alias Material=HMaterial; alias Mesh=HMesh; alias BoneMesh=HBoneMesh; alias TerrainMesh=HMesh; alias MinimapMesh=HMesh2D;
	alias TextureArray=HTextureArray; alias SubQuad=HSubQuad; alias RenderContext=HRC*;
	alias ParticleInstance=HParticleInstance; alias ParticleInstanceBuffer=HBuf; alias ParticleTable=HBuf;
	alias MeshInstance=HParticleInstance; alias MeshInstanceFlags=HMeshInstanceFlags;
	Texture makeTexture(SuperImage i,bool m=true){ return new HTexture(i); }
	Texture makeCutoutTexture(SuperImage i,bool m=true){ return makeTexture(i,m); }
	Texture makeInterfaceTexture(SuperImage i,bool m=true){ return new HTexture(i); }
	void updateTexture(Texture t,bool m=false){}
	Mesh makeMesh(size_t nv,size_t nf){ auto m=new HMesh; m.vertices=new Vector3f[](nv); m.normals=new Vector3f[](nv); m.texcoords=new Vector2f[](nv); m.indices=new uint[3][](nf); return m; }
	Mesh makeColorMesh(size_t nv,size_t nf){ auto m=makeMesh(nv,nf); m.colors=new Color4f[](nv); return m; }
	void finalizeMesh(Mesh m){}
	BoneMesh makeBoneMesh(size_t nv,size_t nf){ auto m=new HBoneMesh; foreach(j;0..3){ m.vertices[j]=new Vector3f[](nv); m.vertices[j][]=Vector3f(0,0,0); } m.normals=new Vector3f[](nv); m.texcoords=new Vector2f[](nv); m.boneIndices=new uint[3][](nv); m.weights=new Vector3f[](nv); m.weights[]=Vector3f(0,0,0); m.indices=new uint[3][](nf); return m; }
	void finalizeBoneMesh(BoneMesh m){}
	TerrainMesh makeTerrainMesh(size_t nv,size_t nf,bool l=false){ auto m=makeMesh(nv,nf); m.coords=new Vector2f[](nv); if(l) m.layers=new Vector3f[](nv); return m; }
	void finalizeTerrainMesh(TerrainMesh m){}
	void updateTerrainMeshIndices(TerrainMesh m,size_t o,uint[3][] f){}
	void updateTerrainMeshNormals(TerrainMesh m,size_t o,Vector3f[] f){}
	void updateTerrainMeshLayers(TerrainMesh m,size_t o,Vector3f[] f){}
	void destroyTerrainMesh(ref TerrainMesh m){ m=null; }
	MinimapMesh makeMinimapMesh(size_t nv,size_t nf){ auto m=new HMesh2D; m.vertices=new Vector2f[](nv); m.texcoords=new Vector2f[](nv); m.indices=new uint[3][](nf); return m; }
	void finalizeMinimapMesh(MinimapMesh m){}
	void updateMinimapMeshIndices(MinimapMesh m,size_t o,uint[3][] f){}
	TextureArray makeTextureArray(int w,int h,int n){ return new HTextureArray(n); }
	TextureArray makeTextureArray(SuperImage[] i){ return new HTextureArray; }
	void setTextureArrayLayer(TextureArray a,int l,SuperImage i){}
	void destroyTextureArray(ref TextureArray a){ a=null; }
	int maxTextureArrayLayers(){ return 2048; }
	SubQuad makeSubQuad(float a,float b,float c,float d){ return new HSubQuad; }
	ParticleInstanceBuffer makeParticleInstanceBuffer(){ return new HBuf; }
	ParticleTable makeParticleTable(){ return new HBuf; }
	int particleInstanceFlags(int,bool,int,int){ return 0; }
	enum particleTableWidth=1024;
	void computeParticleBounces(T...)(T args){}
	void drawParticleInstances(T...)(T args){}
	void modModelLoaded(char[4] tag,char[4] model,ref Saxs!HeadlessBackend saxs){}
	void setFrozenGround(T...)(T args){}
	void setVolcano(T...)(T args){}
	void setTornado(T...)(T args){}
	void setSoulWind(T...)(T args){}
	void setEffectTerrain(T...)(T args){}
	Material createMaterial(T)(T x){ return new HMaterial; }
	Material[] createMaterials(SacObject!B s,SacObject!B.MaterialConfig c){ return new Material[](s.numParts); }
	Material[] createTransparentMaterials(SacObject!B s){ return new Material[](s.numParts); }
	Material[] createShadowMaterials(SacObject!B s){ return new Material[](s.numParts); }
	std.typecons.Tuple!(Material[],Material[],Material,Material) createMaterials(SacCursor!B c){ return typeof(return).init; }
	Material[] createMaterials(SacHud!B h){ return null; }
	enum hasAudio=false;
	void updateAudioAfterRollback(){}
	// (the game logic uses the durations of some sounds, as AudioBackend.getDuration)
	private int[char[4]] soundDurations;
	int getSoundDuration(char[4] sound){
		if(auto duration=sound in soundDurations) return *duration;
		import samp: loadSAMP,sampDuration;
		return soundDurations[sound]=sampDuration(loadSAMP(samps[sound]),updateFPS);
	}

	// ---- what the lobby, the network and the controller use ----
	MonoTime time(){ return MonoTime.currTime(); }
	struct Scene{ struct View{ bool active; } struct Mouse{ bool visible; } View fpview; Mouse mouse; }
	Scene scene;
	Array!LobbyAction lobbyActions; // (taken by the lobby)
	void delegate(string text) onLobbyChat;
	void delegate(LobbyView view) onLobby;
	void delegate(LobbyClosed reason) onLobbyClosed;
	void lobbyChat(T...)(T parts){ import std.conv: text; if(onLobbyChat) onLobbyChat(text(parts)); }
	void showLobby(LobbyView view){ if(onLobby) onLobby(view); }
	void showLobbyClosed(LobbyClosed reason){ if(onLobbyClosed) onLobbyClosed(reason); }
	void setLobbyNetwork(Network!B network,int slots){}
	void hideLobby(){}
	void closeMainMenu(){}
	void setState(GameState!B state){}
	void setController(Controller!B controller){}
	void setSlot(int slot){}
	void focusCamera(int id,bool switchToWizard=true){}
	void clearSidechannelMessages(){}
	bool processEvents(){ return true; }
	void unpause(){}
	void grabFocus(){}
	void captureMouse(){}
	void hideMouse(){}
	bool internetWhisper(T...)(T args){ return false; }
	bool internetReport(T...)(T args){ return false; }
}
