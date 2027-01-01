// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import dlib.image, dlib.math, dlib.math.portable, dlib.geometry;
import util,txtr;
import levl,envi,maps,sids,ntts,trig;
import std.exception, std.string, std.algorithm, std.conv, std.range;
import std.stdio, std.path;
import std.typecons: tuple,Tuple;

import sacobject;
import nttData: scarImages, ScarImage;
import loading: loadingStatus, loadingStep, loadingYield;

// hash used to synchronize a map (CRC32 of the .scp file, as SacMap.crc32), without loading the map
int mapFileHash(string filename,ubyte[]* mapData=null){
	if(!isScpFilename(filename)) return 0; // (loadSacMap does not compute a hash for other maps)
	import std.file: read;
	import std.digest.crc;
	auto data=cast(ubyte[])read(filename);
	auto result=digest!CRC32(data);
	static assert(result.sizeof==int.sizeof);
	if(mapData) *mapData=data;
	return *cast(int*)&result;
}

SacMap!B loadSacMap(B)(string filename,ubyte[]* mapData=null){
	scope(failure) stderr.writeln("error: failed to load the map ",filename); // (other messages name the files in the map)
	string levlName,enviName;
	string hmapName,tmapName,lmapName;
	string sidsName,nttsName;
	string trigName;
	string tvarName,mbojName;
	string[] tvarFolderNames;
	string[char[4]] missionFilenames;
	uint crc32;
	if(isScpFilename(filename)){
		import wadmanager;
		if(!wadManager) wadManager=new WadManager();
		static void handle(ubyte[] data,string name,string* levlName,string* enviName,string* hmapName,string* tmapName,string* lmapName,string* sidsName,string* nttsName,string* trigName,string* tvarName,string* mbojName,string[]* tvarFolderNames,string[char[4]]* missionFilenames,uint* crc32,ubyte[]* mapData){
			if(name.endsWith(".LEVL")){
				if(*levlName) stderr.writeln("warning: multiple level specifications in scp file");
				else *levlName=name;
			}else if(name.endsWith(".ENVI")){
				if(*enviName) stderr.writeln("warning: multiple environment specifications in scp file");
				else *enviName=name;
			}else if(name.endsWith(".HMAP")){
				if(*hmapName) stderr.writeln("warning: multiple height maps in scp file"); // TODO: just create multiple meshes from those?
				else *hmapName=name;
			}else if(name.endsWith(".TMAP")){
				if(*tmapName) stderr.writeln("warning: multiple tile maps in scp file"); // TODO: just create multiple meshes from those?
				else *tmapName=name;
			}else if(name.endsWith(".LMAP")){
				if(*lmapName) stderr.writeln("warning: multiple light maps in scp file"); // TODO: just create multiple meshes from those?
				else *lmapName=name;
			}else if(name.endsWith(".SIDS")){
				if(*sidsName) stderr.writeln("warning: multiple side specifications in scp file");
				else *sidsName=name;
			}else if(name.endsWith(".NTTS")){
				if(*nttsName) stderr.writeln("warning: multiple ntt specifications in scp file"); // TODO: just place all?
				else *nttsName=name;
			}else if(name.endsWith(".TRIG")){
				if(*trigName) stderr.writeln("warning: multiple trigger specifications in scp file"); // TODO: just use all?
				else *trigName=name;
			}else if(name.endsWith(".TVAR")){
				if(*tvarName) stderr.writeln("warning: multiple variable specifications in scp file");
				else *tvarName=name;
			}else if(name.endsWith(".TEXT")&&(name.canFind("/TVAR.FLDR/")||name.canFind(`\TVAR.FLDR\`))){
				auto content=data;
				try (*tvarFolderNames)~=parseCString(content);
				catch(Exception e) stderr.writeln("warning: failed to parse trigger variable name (",e.msg,")");
			}else if(name.endsWith(".TEXT")&&(name.canFind("/FILE.FLDR/")||name.canFind(`\FILE.FLDR\`))){
				import std.string: strip;
				auto content=data;
				auto base=name[$-"0000.TEXT".length..$-".TEXT".length];
				char[4] tag=[base[3],base[2],base[1],base[0]];
				try (*missionFilenames)[tag]=parseCString(content).strip;
				catch(Exception e) stderr.writeln("warning: failed to parse mission file name (",e.msg,")");
			}else if(name.endsWith(".MOBJ")){
				if(*mbojName) stderr.writeln("warning: multiple objective specifications in scp file");
				else *mbojName=name;
			}
		}
		static void handleData(ubyte[] data,string* levlName,string* enviName,string* hmapName,string* tmapName,string* lmapName,string* sidsName,string* nttsName,string* trigName,string* tvarName,string* mbojName,string[]* tvarFolderNames,string[char[4]]* missionFilenames,uint* crc32,ubyte[]* mapData){
			import std.digest.crc;
			auto result=digest!CRC32(data);
			static assert(result.sizeof==uint.sizeof);
			*crc32=*cast(uint*)&result;
			if(mapData) *mapData=data;
		}
		static int curMapNum=0; // TODO: needed?
		wadManager.indexWAD!(handle,handleData,false)(filename,text("`_map",curMapNum++),&levlName,&enviName,&hmapName,&tmapName,&lmapName,&sidsName,&nttsName,&trigName,&tvarName,&mbojName,&tvarFolderNames,&missionFilenames,&crc32,mapData);
		enforce(levlName!="","No level specification in scp file");
		enforce(enviName!="","No environment specification in scp file");
		enforce(hmapName!="","No height map in scp file");
		enforce(tmapName!="","No tile map in scp file");
		enforce(sidsName!="","No side specification in scp file");
		enforce(nttsName!="","No ntt specification in scp file");
		enforce(trigName!="","No trigger specification in scp file");
	}else{
		enforce(filename.endsWith(".HMAP"),text("expected .scp or .HMAP map file, got: ",filename));
		auto base=filename[0..$-".HMAP".length];
		levlName=base~".LEVL";
		enviName=base~".ENVI";
		hmapName=filename;
		tmapName=base~".TMAP";
		lmapName=base~".LMAP";
		sidsName=base~".SIDS";
		nttsName=base~".NTTS";
		trigName=base~".TRIG";
		tvarName=base~".TVAR";
		mbojName=base~".MOBJ";
		import file=std.file;
		if(!file.exists(tvarName)){
			auto tvarFolder=buildPath(dirName(base),"ENGL.LANG","TVAR.FLDR");
			if(file.exists(tvarFolder)){
				foreach(entry;file.dirEntries(tvarFolder,"*.TEXT",file.SpanMode.shallow).array.sort!((a,b)=>a.name<b.name)){
					auto content=cast(ubyte[])file.read(entry.name);
					try tvarFolderNames~=parseCString(content);
					catch(Exception e) stderr.writeln("warning: failed to parse trigger variable name (",e.msg,")");
				}
			}
		}
	}
	auto mapFolder=dirName(levlName);
	import maplanguage: findMapLanguage;
	findMapLanguage(filename,mapFolder,trigName);
	loadingStatus.mapFolder=mapFolder; // (loading screen picture, description and sample)
	loadingYield(true); // (draw the loading screen with the empty bar once before loading the map)
	loadingStep(1,4);
	auto levl=loadLevl(levlName);
	auto envi=loadEnvi(enviName);
	auto hmap=loadHMap(hmapName);
	auto tmap=loadTMap(tmapName);
	auto lmap=loadLMap(lmapName);
	auto sids=loadSids(sidsName);
	auto ntts=loadNTTs(nttsName);
	Trig trig;
	try trig=loadTRIG(trigName);
	catch(Exception e){ stderr.writeln("warning: failed to parse triggers (",e.msg,")"); }
	if(tvarName!="") try trig.variableNames=loadTVAR(tvarName);
	catch(Exception e){ stderr.writeln("warning: failed to parse trigger variables (",e.msg,")"); }
	if(trig.variableNames.length==0&&tvarFolderNames.length) trig.variableNames=tvarFolderNames;
	trig.filenames=missionFilenames;
	if(mbojName!="") try trig.objectives=loadMBOJ(mbojName);
	catch(Exception e){ stderr.writeln("warning: failed to parse mission objectives (",e.msg,")"); }
	loadingStep(2,4);
	auto map=new SacMap!B(filename,mapFolder,crc32,levl,envi,hmap,tmap,lmap,sids,ntts,trig);
	loadingStep(4,4);
	return map;
}

enum{
	numMapTextures=256,
	bottomIndex=numMapTextures,
	edgeIndex,
	numMapMeshes,

	skyIndex=numMapMeshes,
	skybIndex,
	skytIndex,
	sunIndex,
	undrIndex,
	numSacMapTextures,
	numSkyMeshes=undrIndex+1-skyIndex,
}
enum mapDepth=50.0f;
enum edgeChangesEmptyHash=0xd8f49994; // crc32 hash of 2048 zero uints

static immutable int[2][9] fallingLandChunkNeighborOffsets=[[-1,-1],[0,-1],[1,-1],[1,0],[1,1],[0,1],[-1,1],[-1,0],[0,0]];

struct TerrainTileMeshInfo{
	uint vertexOffset=uint.max;
	uint faceOffset=uint.max;
	uint bottomVertexOffset=uint.max;
	uint bottomFaceOffset=uint.max;
	uint shadowFaceOffset=uint.max; // in SacMap.shadowMesh
	ubyte numFaces=0;
}
struct MinimapTileMeshInfo{
	uint vertexOffset=uint.max;
	uint faceOffset=uint.max;
	ubyte numFaces=0;
}
struct EdgeWallSlotInfo{
	uint[8] faceOffsets=uint.max;
}

struct ZeroDisplacement{
	static opCall()@nogc{ return typeof(this).init; }
	float opCall(float x,float y)@nogc{ return 0.0f; }
}

// Terrain scars: blood stains, scorch marks, cracks, ... (original: LAND::ApplyScarring, LAND::GetFreeScarTexture,
// LAND::ReleaseScarTexture and LAND::MakeScarLUT in game3d.dll)

// Scars in the game state: an immutable linked list of blocks, one block per frame that added scars. A game state only
// points to its newest block, so copying a state copies one pointer, and after a rollback the state points to an older
// block again. Blocks are reference counted and recycled.
struct ScarEntry{
	char[4] tag; // SCAR resource (reversed, like other tags)
	short x,y; // texel coordinates of the center (64 texels per cell)
}
enum scarTexelsPerUnit=6.4;
short scarTexelCoordinate(float x){ return cast(short)clamp(cast(long)(x*scarTexelsPerUnit),short.min,short.max); }
bool isBloodStain(char[4] tag){ return tag=="dulb"; }

struct ScarBlock{
	ScarBlock* previous;
	int refCount;
	int frame;
	uint depth; // number of previous blocks
	ulong count; // number of scars up to and including this block
	import std.digest.crc: CRC32;
	CRC32 crc; // of the hash of the previous block, the frame and the entries
	Array!ScarEntry entries;
	// a block that was received when joining a game stands for all scars before it, with the result in a snapshot
	Array!ubyte snapshot;
	uint snapshotHash;
	uint hash(){
		if(snapshot.length) return snapshotHash;
		auto c=crc;
		auto result=c.finish();
		return *cast(uint*)&result;
	}
}
__gshared Array!(ScarBlock*) freeScarBlocks;
ScarBlock* allocateScarBlock(){
	if(freeScarBlocks.length){
		auto block=freeScarBlocks[$-1];
		freeScarBlocks.length=freeScarBlocks.length-1;
		block.refCount=1;
		return block;
	}
	import core.stdc.stdlib: malloc;
	import core.lifetime: emplace;
	auto block=cast(ScarBlock*)enforce(malloc(ScarBlock.sizeof),"out of memory");
	emplace(block);
	block.refCount=1;
	return block;
}
void releaseScarBlock(ScarBlock* block){
	while(block){
		if(--block.refCount>0) return;
		auto previous=block.previous;
		block.previous=null;
		block.entries.length=0;
		block.snapshot.length=0;
		freeScarBlocks~=block;
		block=previous;
	}
}
struct ScarLog{
	ScarBlock* last;
	this(this){ if(last) ++last.refCount; }
	~this(){ releaseScarBlock(last); last=null; }
	static ScarLog retain(ScarBlock* block){
		ScarLog result;
		result.last=block;
		if(block) ++block.refCount;
		return result;
	}
	@property ulong count(){ return last?last.count:0; }
	@property uint hash(){ return last?last.hash:0; }
	ScarBlock* root(){
		auto block=last;
		while(block&&block.previous) block=block.previous;
		return block;
	}
	void add(int frame,ScarEntry entry){
		if(!last||last.refCount>1||last.frame!=frame||last.snapshot.length){
			auto block=allocateScarBlock();
			block.previous=last; // takes over the reference
			block.frame=frame;
			block.depth=last?last.depth+1:0;
			block.count=last?last.count:0;
			block.crc.start();
			uint previousHash=last?last.hash:0;
			block.crc.put((cast(ubyte*)&previousHash)[0..previousHash.sizeof]);
			block.crc.put((cast(ubyte*)&frame)[0..frame.sizeof]);
			last=block;
		}
		last.entries~=entry;
		last.count+=1;
		last.crc.put((cast(ubyte*)&entry)[0..entry.sizeof]);
	}
	void setSnapshot(ulong count,uint hash,const(ubyte)[] snapshot){
		releaseScarBlock(last);
		last=allocateScarBlock();
		last.count=count;
		last.snapshotHash=hash;
		last.snapshot.length=snapshot.length;
		last.snapshot.data[]=snapshot[];
	}
}

// Data of the tileset that is needed to apply scars
struct ScarTerrain{
	ubyte[3][256] palette;
	ubyte[] tilePixels; // palette indices of the 256 MAPT tiles, 64*64 each
	bool[256] hasTile;
	bool[256] cannotScar; // tiles with property flag 2
	ubyte[] lut; // RGB555 -> nearest color of the land palette (LAND::MakeScarLUT)
	ubyte[][] tiles; // tile of each cell
}
struct ScarSlot{
	int cell=-1; // 256*j+i
	ubyte baseTile;
	short priority; // map scars: 1, others: 0
	uint lastUse; // frame
	ubyte[64*64] pixels; // palette indices
}
// changes of a ScarPool, so that they can be undone after a rollback
struct ScarJournal{
	Array!int slots;
	Array!ScarSlot slotStates; // before the first change
	Array!(int[2]) cells; // cell, previous slot
	bool savedLists;
	Array!int free,used;
	uint time;
}
// the scarred copies of tile textures, with the replacement rule of the original game
struct ScarPool{
	ScarTerrain* terrain;
	int limit;
	Array!ScarSlot slots;
	Array!int cellSlots; // 1+slot for each of the 256*256 cells, 0 if the cell is not scarred
	Array!int free; // stack of unused slots
	Array!int used; // most recent allocation first
	uint time;
	ScarJournal* journal;
	Array!int changedSlots; // for the renderer
	Array!ubyte slotChanged;

	void initialize(ScarTerrain* terrain,int limit){
		this.terrain=terrain;
		this.limit=max(1,limit);
		slots.length=0;
		slots.length=this.limit;
		cellSlots.length=0;
		cellSlots.length=256*256;
		free.length=0;
		foreach_reverse(slot;0..this.limit) free~=slot;
		used.length=0;
		time=0;
		journal=null;
		changedSlots.length=0;
		slotChanged.length=0;
		slotChanged.length=this.limit;
	}
	void beginJournal(ScarJournal* journal){
		journal.slots.length=0;
		journal.slotStates.length=0;
		journal.cells.length=0;
		journal.savedLists=false;
		journal.time=time;
		this.journal=journal;
	}
	void undo(ref ScarJournal journal){
		assert(this.journal is null);
		foreach_reverse(change;journal.cells.data) cellSlots[change[0]]=change[1];
		foreach(k,slot;journal.slots.data){
			slots[slot]=journal.slotStates[k];
			markChanged(slot);
		}
		if(journal.savedLists){
			free=journal.free;
			used=journal.used;
		}
		time=journal.time;
	}
	private void markChanged(int slot){
		if(slotChanged[slot]) return;
		slotChanged[slot]=1;
		changedSlots~=slot;
	}
	private void touch(int slot){
		if(journal&&!journal.slots.data.canFind(slot)){
			journal.slots~=slot;
			journal.slotStates~=slots[slot];
		}
		markChanged(slot);
	}
	private void saveLists(){
		if(!journal||journal.savedLists) return;
		journal.savedLists=true;
		journal.free=free;
		journal.used=used;
	}
	private void setCell(int cell,int value){
		if(journal) journal.cells~=[cell,cellSlots[cell]];
		cellSlots[cell]=value;
	}
	private void release(int cell){ // LAND::ReleaseScarTexture
		auto slot=cellSlots[cell]-1;
		if(slot<0) return;
		saveLists();
		touch(slot);
		auto position=used.data.countUntil(slot);
		enforce(position!=-1);
		foreach(k;position..used.length-1) used[k]=used[k+1];
		used.length=used.length-1;
		free~=slot;
		setCell(cell,0);
		slots[slot].cell=-1;
	}
	private int getSlot(int cell,short priority){ // LAND::GetFreeScarTexture
		auto baseTile=terrain.tiles[cell/256][cell%256];
		if(terrain.cannotScar[baseTile]||!terrain.hasTile[baseTile]) return -1;
		if(auto index=cellSlots[cell]){
			auto slot=index-1;
			touch(slot);
			slots[slot].priority=max(slots[slot].priority,priority);
			slots[slot].lastUse=time;
			return slot;
		}
		if(!free.length){
			// lowest priority first, then least recently used. ties keep the most recent allocation
			int victim=-1;
			short lowest=short.max;
			int oldest=cast(int)time;
			foreach(slot;used.data){
				if(slots[slot].priority<lowest||slots[slot].priority==lowest&&cast(int)slots[slot].lastUse<oldest){
					victim=slot;
					lowest=slots[slot].priority;
					oldest=cast(int)slots[slot].lastUse;
				}
			}
			if(victim==-1) return -1;
			release(slots[victim].cell);
		}
		saveLists();
		auto slot=free[$-1];
		free.length=free.length-1;
		used~=slot;
		foreach_reverse(k;1..used.length) used[k]=used[k-1];
		used[0]=slot;
		touch(slot);
		slots[slot].cell=cell;
		slots[slot].baseTile=baseTile;
		slots[slot].priority=priority;
		slots[slot].lastUse=time;
		slots[slot].pixels[]=terrain.tilePixels[64*64*baseTile..64*64*(baseTile+1)];
		setCell(cell,slot+1);
		return slot;
	}
	// blends the scar centered at the texel (x,y) into the textures of all cells it touches (LAND::ApplyScarring)
	// width and height select the top left part of the scar image, 0 means everything
	void apply(ref const ScarImage scar,int x,int y,int width,int height,short priority){
		if(!width) width=scar.width;
		if(!height) height=scar.height;
		width=min(width,scar.width);
		height=min(height,scar.height);
		long x0=x-(width>>1),y0=y-(height>>1);
		long xend=x0+width,yend=y0+height;
		for(long cy=max(y0>>6,0);cy<=(yend-1)>>6&&cy<256;cy++){
			for(long cx=max(x0>>6,0);cx<=(xend-1)>>6&&cx<256;cx++){
				auto slot=getSlot(cast(int)(256*cy+cx),priority);
				if(slot==-1) continue;
				auto pixels=slots[slot].pixels[];
				foreach(gy;max(y0,64*cy)..min(yend,64*(cy+1))){
					foreach(gx;max(x0,64*cx)..min(xend,64*(cx+1))){
						auto texel=scar.texels[cast(size_t)((gy-y0)*scar.width+(gx-x0))];
						uint alpha=texel[1];
						if(!alpha) continue;
						auto color=scar.palette[texel[0]];
						auto pixel=&pixels[(gy&63)*64+(gx&63)];
						auto tile=terrain.palette[*pixel];
						uint key=0;
						foreach(c;0..3) key|=((((tile[c]*(8-alpha))>>3)+((color[c]*alpha)>>3))>>3)<<(10-5*c);
						*pixel=terrain.lut[key];
					}
				}
			}
		}
	}
	void applyMapScars(Scar[] scars){
		foreach(ref scar;scars){
			char[4] tag=scar.tag; // reversed like other tags
			auto image=tag in scarImages;
			if(!image) continue;
			apply(*image,cast(int)(scar.x*scarTexelsPerUnit),cast(int)(scar.y*scarTexelsPerUnit),scar.width,scar.height,1);
		}
	}
	void applyScars(ScarBlock* block,bool enableBloodStains=true,bool enableScars=true){
		time=block.frame;
		foreach(entry;block.entries.data){
			bool blood=isBloodStain(entry.tag);
			if(blood?!enableBloodStains:!enableScars) continue;
			auto image=entry.tag in scarImages;
			if(!image) continue;
			apply(*image,entry.x,entry.y,blood?8:0,blood?8:0,0);
		}
	}

	// another number of slots (the limit is a client option, a snapshot from another player may have another one): the slots
	// that are kept are chosen as when slots are replaced (highest priority, then most recently used), in the order of used
	void resize(int newLimit){
		newLimit=max(1,newLimit);
		if(newLimit==limit) return;
		auto oldSlots=slots.data.dup;
		auto oldUsed=used.data.dup;
		auto kept=oldUsed.dup;
		if(kept.length>newLimit){
			import std.algorithm: sort, SwapStrategy;
			sort!((a,b)=>oldSlots[a].priority>oldSlots[b].priority||oldSlots[a].priority==oldSlots[b].priority&&cast(int)(oldSlots[a].lastUse-oldSlots[b].lastUse)>0,SwapStrategy.stable)(kept);
			kept=kept[0..newLimit];
		}
		auto savedTime=time;
		initialize(terrain,newLimit);
		time=savedTime;
		free.length=0;
		foreach(oldSlot;oldUsed){ // (keeps the order of used)
			if(!kept.canFind(oldSlot)) continue;
			auto slot=cast(int)used.length;
			slots[slot]=oldSlots[oldSlot];
			cellSlots[slots[slot].cell]=slot+1;
			used~=slot;
		}
		foreach_reverse(slot;cast(int)used.length..limit) free~=slot;
		foreach(slot;0..limit) markChanged(slot);
	}

	// Snapshot: the state of the pool, with the pixels as differences to the tiles. Its size depends on the number of
	// scar textures, but not on the number of scars.
	void writeSnapshot(ref Array!ubyte data){
		void put(T)(T value){ data~=(cast(ubyte*)&value)[0..T.sizeof]; }
		put(limit);
		put(time);
		put(cast(int)used.length);
		foreach(slot;used.data){
			auto s=&slots[slot];
			put(slot);
			put(s.cell);
			put(s.baseTile);
			put(s.priority);
			put(s.lastUse);
			auto base=terrain.tilePixels[64*64*s.baseTile..64*64*(s.baseTile+1)];
			int numRuns=0;
			for(int k=0;k<64*64;){
				if(s.pixels[k]==base[k]){ k++; continue; }
				int start=k;
				while(k<64*64&&s.pixels[k]!=base[k]) k++;
				numRuns++;
			}
			put(cast(ushort)numRuns);
			for(int k=0;k<64*64;){
				if(s.pixels[k]==base[k]){ k++; continue; }
				int start=k;
				while(k<64*64&&s.pixels[k]!=base[k]) k++;
				put(cast(ushort)start);
				put(cast(ushort)(k-start));
				data~=s.pixels[start..k];
			}
		}
		put(cast(int)free.length);
		foreach(slot;free.data) put(slot);
	}
	void readSnapshot(const(ubyte)[] data){
		T get(T)(){
			enforce(data.length>=T.sizeof,"bad scar snapshot");
			T value=*cast(T*)data.ptr;
			data=data[T.sizeof..$];
			return value;
		}
		initialize(terrain,get!int);
		time=get!uint;
		auto numUsed=get!int;
		enforce(0<=numUsed&&numUsed<=limit,"bad scar snapshot");
		free.length=0;
		foreach(i;0..numUsed){
			auto slot=get!int;
			enforce(0<=slot&&slot<limit,"bad scar snapshot");
			auto s=&slots[slot];
			s.cell=get!int;
			enforce(0<=s.cell&&s.cell<256*256,"bad scar snapshot");
			s.baseTile=get!ubyte;
			s.priority=get!short;
			s.lastUse=get!uint;
			s.pixels[]=terrain.tilePixels[64*64*s.baseTile..64*64*(s.baseTile+1)];
			auto numRuns=get!ushort;
			foreach(r;0..numRuns){
				int start=get!ushort,length=get!ushort;
				enforce(start+length<=64*64&&length<=data.length,"bad scar snapshot");
				s.pixels[start..start+length]=data[0..length];
				data=data[length..$];
			}
			used~=slot;
			cellSlots[s.cell]=slot+1;
			markChanged(slot);
		}
		auto numFree=get!int;
		enforce(numFree+numUsed==limit,"bad scar snapshot");
		foreach(i;0..numFree) free~=get!int;
		enforce(data.length==0,"bad scar snapshot");
	}
}
// the snapshot of all scars in the log (for players that join a running game)
void writeScarSnapshot(ScarTerrain* terrain,Scar[] mapScars,ref ScarLog scars,int limit,ref Array!ubyte data){
	ScarPool pool;
	Array!(ScarBlock*) blocks;
	for(auto block=scars.last;block;block=block.previous) blocks~=block;
	pool.terrain=terrain;
	if(blocks.length&&blocks[$-1].snapshot.length) pool.readSnapshot(blocks[$-1].snapshot.data);
	else{
		pool.initialize(terrain,limit);
		pool.applyMapScars(mapScars);
	}
	foreach_reverse(block;blocks.data) if(!block.snapshot.length) pool.applyScars(block);
	pool.writeSnapshot(data);
}

// What the terrain textures show: applies the scar log of the game state incrementally. After a rollback, only the
// blocks that are not in the game state anymore are undone (using a journal of their changes).
struct ScarView{
	ScarPool pool;
	bool initialized=false;
	ScarLog applied; // the scars that the pool shows
	static struct AppliedBlock{
		ScarBlock* block;
		ScarJournal journal;
	}
	Array!AppliedBlock journals; // for the applied blocks that may still be rolled back, oldest first
	Array!(ScarBlock*) blocksToApply;
	enum maxJournals=1024; // in case the committed frame is unknown

	private void reset(ScarTerrain* terrain,Scar[] mapScars,ref ScarLog scars,int limit){
		journals.length=0;
		pool.initialize(terrain,limit);
		initialized=true;
		auto root=scars.root;
		if(root&&root.snapshot.length){ // joined a running game
			pool.readSnapshot(root.snapshot.data);
			pool.resize(limit); // (the snapshot has the limit of the player who sent it)
			applied=ScarLog.retain(root);
		}else{
			pool.applyMapScars(mapScars);
			applied=ScarLog.init;
		}
	}
	// returns whether the pool was reset (then all slots may have changed)
	bool update(ScarTerrain* terrain,Scar[] mapScars,ref ScarLog scars,int limit,int committedFrame,bool enableBloodStains,bool enableScars){
		bool wasReset=false;
		if(!initialized||pool.limit!=max(1,limit)){
			reset(terrain,mapScars,scars,limit);
			wasReset=true;
		}
		foreach(attempt;0..2){
			auto target=scars.last,current=applied.last;
			blocksToApply.length=0;
			bool rebuild=false;
			while(current!=target){
				if(target&&(!current||target.depth>current.depth)){
					if(target.snapshot.length){ rebuild=true; break; } // the state was replaced (late join): start from its snapshot
					blocksToApply~=target;
					target=target.previous;
					continue;
				}
				if(!journals.length||journals[$-1].block!=current){ rebuild=true; break; }
				pool.undo(journals[$-1].journal);
				journals.length=journals.length-1;
				current=current.previous;
			}
			if(rebuild&&attempt==0){ // new snapshot, or the undo information is gone: start over
				reset(terrain,mapScars,scars,limit);
				wasReset=true;
				continue;
			}
			foreach_reverse(block;blocksToApply.data){
				if(block.snapshot.length) continue;
				journals.length=journals.length+1;
				pool.beginJournal(&journals[$-1].journal);
				journals[$-1].block=block;
				pool.applyScars(block,enableBloodStains,enableScars);
				pool.journal=null;
			}
			break;
		}
		applied=scars;
		// blocks up to the committed frame cannot be rolled back anymore
		size_t numCommitted=0;
		while(numCommitted<journals.length&&(journals[numCommitted].block.frame<=committedFrame||journals.length-numCommitted>maxJournals))
			numCommitted++;
		if(numCommitted){
			foreach(k;0..journals.length-numCommitted) swap(journals[k],journals[k+numCommitted]);
			journals.length=journals.length-numCommitted;
		}
		return wasReset;
	}
}

final class SacMap(B){
	string path;
	string mapFolder;
	uint crc32;
	float originalHeight=0.0f; // (height 0 here is this height in the original)

	Levl levl;
	Envi envi;
	int n,m;
	bool[][] baseEdges;
	bool[][] edges;
	float[][] heights;
	Tileset tileset;
	ubyte[][] tiles;
	ubyte[] dti;
	uint appliedEdgeChangesHash=uint.max;
	uint renderedEdgeChangesHash=edgeChangesEmptyHash;
	uint[2048] renderedEdgeChanges=0;
	TerrainTileMeshInfo[] terrainTileMeshInfos;
	MinimapTileMeshInfo[] minimapTileMeshInfos;
	EdgeWallSlotInfo[] edgeWallSlots;
	B.TerrainMesh dynamicEdgeMesh;
	bool enableMapBottom=false;
	static struct FallingLandChunkMesh{
		int vertexI,vertexJ,spawnFrame;
		B.TerrainMesh[4] topMeshes;
		B.TerrainMesh[4] bottomMeshes;
		B.TerrainMesh edgeMesh;
	}
	Array!FallingLandChunkMesh fallingLandChunkMeshes;
	B.TerrainMesh[] meshes; // by texture: for the tiles (0..bottomIndex) all the same mesh, tileMesh
	B.TerrainMesh tileMesh; // all tiles, drawn with texture arrays (layers per vertex, see createMeshes)
	B.TextureArray tileTextureArray,detailTextureArray; // (layers: the tile textures, details)
	B.TerrainMesh shadowMesh; // the whole terrain in one mesh for the shadow pass, see createShadowMesh
	B.MinimapMesh[] minimapMeshes;
	B.Texture[] textures;
	B.Texture[] details;
	B.Texture color, lightFloor, hdrColor;
	// light of the lava on creatures, buildings and widgets (see prepareLavaGlow), null without lava
	B.Texture lavaGlow;
	Vector3f lavaGlowColor=Vector3f(0.0f,0.0f,0.0f);
	Vector2f lavaGlowHeight=Vector2f(0.0f,0.0f);
	B.Material material; // TODO: get rid of this completely?
	Side[] sids;
	NTTs ntts;
	Trig trig;

	// terrain damage (lava), see TerrainDamage
	TerrainDamage terrainDamage;
	// terrain scars (see ScarPool)
	ScarTerrain scarTerrain;
	ScarView scarView;
	@property ref ScarPool scarPool(){ return scarView.pool; }
	Array!(B.Texture) scarTextures; // for each slot of the pool (falling land chunks, see cellTexture)
	B.TextureArray scarTextureArray; // the same, one layer per slot (the slots that have a layer, see scarLayers)
	Array!int scarCells; // the cell shown with the texture of each slot (its vertices have the scar layer), or -1

	this(LMap)(string path,string mapFolder,uint crc32,Levl levl,Envi envi,HMap hmap,TMap tmap,LMap lmap,Side[] sids,NTTs ntts,Trig trig){
		this.path=path;
		this.mapFolder=mapFolder;
		this.crc32=crc32;
		this.levl=levl;
		this.envi=envi;
		baseEdges=hmap.edges.map!(row=>row.dup).array;
		edges=baseEdges.map!(row=>row.dup).array;
		heights=hmap.heights;
		tiles=tmap.tiles;
		enforce(edges.length>=2,text("terrain edge grid must have at least 2 rows, got ",edges.length));
		m=to!int(edges[0].length);
		enforce(m>=2,text("terrain edge grid must have at least 2 columns, got ",m));
		enforce(edges.all!(x=>x.length==m),"terrain edge rows have inconsistent lengths");
		n=to!int(edges.length);
		enforce(heights.length==n,text("terrain height row count ",heights.length," does not match edge row count ",n));
		enforce(heights.all!(x=>x.length==m),text("terrain height column count does not match edge column count ",m));
		enforce(tiles.length>=n,text("terrain tile map has ",tiles.length," rows, need at least ",n));
		foreach(j;0..n) enforce(tiles[j].length>=m,text("terrain tile map row ",j," has ",tiles[j].length," entries, need at least ",m));
		auto minHeight=float.infinity;
		foreach(j,h;hmap.heights) foreach(i,x;h) if(!edges[j][i]) minHeight=min(minHeight,x);
		if(minHeight!=float.infinity){
			originalHeight=minHeight;
			foreach(h;hmap.heights) foreach(ref x;h) x-=minHeight;
			// Marker heights use the same world origin as the normalized terrain.
			// Keep authored elevation (and MarkerAtHeight offsets) relative to that origin.
			foreach(ref marker;ntts.markers) marker.z-=minHeight;
		}
		import nttData: landFolders;
		tileset=levl.detectTileset;
		auto land=landFolders[tileset];
		dti=loadDTIndex(land).dts;
		auto mapts=loadMAPTs(land);
		scarTerrain=loadScarTerrain(land,tiles);
		terrainDamage=loadTerrainDamage(land);
		auto bumps=loadDTs(land);
		loadingStep(3,4);
		auto edge=loadTXTR(buildPath(land,chain(retro(envi.edge[]),".TXTR").to!string));
		auto sky_=loadTXTR(buildPath(land,"SKY_.TXTR"));
		loadSkyFilm();
		auto skyb=loadTXTR(buildPath(land,chain(retro(envi.skyb[]),".TXTR").to!string));
		auto skyt=loadTXTR(buildPath(land,chain(retro(envi.skyt[]),".TXTR").to!string));
		auto sun_=loadTXTR(buildPath(land,chain(retro(envi.sun_[]),".TXTR").to!string));
		auto undr=loadTXTR(buildPath(land,chain(retro(envi.undr[]),".TXTR").to!string));
		auto mirroredRepeat=iota(numSacMapTextures).map!(i=>i!=skyIndex);
		textures=zip(chain(mapts,only(edge,edge,sky_,skyb,skyt,sun_,undr)),mirroredRepeat).map!(x=>B.makeTexture(x.expand)).array;
		details=bumps.map!(B.makeTexture).array;
		tileTextureArray=B.makeTextureArray(mapts); // (all 64x64, as the scar textures)
		detailTextureArray=B.makeTextureArray(bumps);
		setLavaMask(lmap,terrainDamage,tiles);
		// Preserve the original LMAP for --hdr; the new path adds the altitude strip.
		hdrColor=B.makeTexture(lmap.dup);
		// Combine the original LMAP and the BGR altitude strip once per map.
		// Keep the vertex minima separate so the shadow pass cannot erase lava.
		auto minima=prepareLandLighting(land,lmap,tiles,edges,heights);
		color=B.makeTexture(lmap);
		lightFloor=B.makeTexture(minima);
		auto glow=prepareLavaGlow(terrainDamage,scarTerrain,minima,tiles,edges,heights);
		if(glow.image){
			lavaGlow=B.makeInterfaceTexture(glow.image); // (always interpolated)
			lavaGlowColor=glow.color;
			lavaGlowHeight=glow.height;
		}
		material=B.createMaterial(this);
		this.sids=sids;
		this.ntts=ntts;
		this.trig=trig;
	}
	// the clouds can be a film (original: LAND::SetSky, Game3d.dll 0x16040000). It is small (64x64, 59 frames), so all of its
	// frames are loaded with the map
	B.Texture[] skyFilm;
	int skyFrameTime; // in 1/100000 s
	private void loadSkyFilm(){
		import std.string: indexOf;
		import std.uni: toLower;
		import dlib.image.unmanaged: UnmanagedImageRGBA8;
		import dlib.core.memory: New;
		import util: findFileIgnoringCase;
		import smk: SmkFilm;
		auto length=envi.sky_[].indexOf('\0');
		auto name=(length==-1?envi.sky_[]:envi.sky_[0..length]).idup.toLower.replace("\\","/");
		if(!name.endsWith(".smk")) return;
		auto filename=findFileIgnoringCase(name.split("/"));
		string error;
		SmkFilm film;
		if(filename) try{
			auto file=File(filename,"rb");
			Array!ubyte data;
			data.length=to!size_t(file.size);
			if(data.length) enforce(file.rawRead(data.data).length==data.length,"cannot read the file");
			error=film.load(data);
			if(!error&&(film.numFrames>256||film.width>256||film.height>256)) error="too large";
			if(!error) foreach(i;0..film.numFrames){
				enforce(film.decodeNext(),"damaged frame");
				auto image=New!UnmanagedImageRGBA8(film.width,film.height);
				foreach(k,index;film.indices.data){
					image.data[4*k..4*k+3]=film.palette[index];
					image.data[4*k+3]=255;
				}
				skyFilm~=B.makeTexture(image,false);
			}
			skyFrameTime=film.frameTime;
		}catch(Exception e) error=e.msg;
		else error="file not found";
		if(!error) return;
		skyFilm=[];
		stderr.writeln("warning: no moving sky from ",name," (",error,")");
	}
	B.Texture skyTexture(int frame){
		import state: updateFPS;
		if(!skyFilm.length) return textures[skyIndex];
		return skyFilm[cast(size_t)(100000L*frame/(long(updateFPS)*skyFrameTime)%$)];
	}
	bool applyEdgeChanges(uint hash,scope const(uint)[] changes){
		if(appliedEdgeChangesHash==hash) return false;
		enforce(32*changes.length>=n*m);
		bool updated=false;
		foreach(j;0..n){
			foreach(i;0..m){
				auto edge=baseEdges[j][i]^!!((changes[(j*m+i)/32]>>((j*m+i)%32))&1);
				if(edges[j][i]==edge) continue;
				edges[j][i]=edge;
				updated=true;
			}
		}
		appliedEdgeChangesHash=hash;
		return updated;
	}
	private int cellScarSlot(int j,int i){
		if(!scarView.initialized||j<0||j>=256||i<0||i>=256) return -1;
		auto slot=scarPool.cellSlots[256*j+i]-1;
		if(slot<0||slot>=scarCells.length||scarCells[slot]!=256*j+i) return -1;
		return slot;
	}
	B.Texture cellTexture(int j,int i){
		auto slot=cellScarSlot(j,i);
		if(slot!=-1&&scarTextures[slot]) return scarTextures[slot];
		return textures[tiles[j][i]];
	}
	// the number of slots with a layer in scarTextureArray (the others show the tile texture)
	@property int scarLayers(){ return scarTextureArray?scarTextureArray.numLayers:0; }
	// the scar layer of the vertices of a cell in tileMesh (-1: the tile texture)
	private void setCellScarLayer(int cell,int slot){
		if(cell==-1||!tileMesh) return;
		int j=cell/256,i=cell%256;
		if(j>=n-1||i>=m-1) return;
		auto info=terrainTileMeshInfos[j*(m-1)+i];
		if(!info.numFaces) return;
		auto layers=tileMesh.layers[info.vertexOffset..info.vertexOffset+4];
		foreach(ref layer;layers) layer.y=slot;
		B.updateTerrainMeshLayers(tileMesh,info.vertexOffset,layers);
	}
	// shows the texture of the slot on its cell
	private void attachScar(int slot){
		auto cell=scarPool.slots[slot].cell;
		scarCells[slot]=cell;
		if(slot<scarLayers) setCellScarLayer(cell,slot);
	}
	// shows the tile texture on the cell of the slot again
	private void detachScar(int slot){
		auto cell=scarCells[slot];
		scarCells[slot]=-1;
		setCellScarLayer(cell,-1);
	}
	private void syncScarSlot(int slot){
		auto cell=scarPool.slots[slot].cell;
		if(scarCells[slot]!=cell){
			if(scarCells[slot]!=-1) detachScar(slot);
			attachScar(slot);
		}
		if(cell==-1) return;
		import dagon: New, UnmanagedImageRGBA8;
		if(!scarTextures[slot]) scarTextures[slot]=B.makeTexture(New!UnmanagedImageRGBA8(64,64));
		auto data=scarTextures[slot].image.data;
		foreach(k,index;scarPool.slots[slot].pixels){
			data[4*k..4*k+3]=scarTerrain.palette[index][];
			data[4*k+3]=255;
		}
		B.updateTexture(scarTextures[slot],true);
		if(slot<scarLayers) B.setTextureArrayLayer(scarTextureArray,slot,scarTextures[slot].image);
	}
	// shows the scars of the game state (original: 0x44cb90)
	int maxScarTextures=256; // (client option, also the size of snapshots for players who join; see updateScars)
	void updateScars(ref ScarLog scars,int maxScarTextures,int committedFrame,bool enableBloodStains,bool enableScars){
		this.maxScarTextures=max(1,maxScarTextures);
		if(scarView.update(&scarTerrain,ntts.scars,scars,maxScarTextures,committedFrame,enableBloodStains,enableScars)){
			foreach(slot;0..cast(int)scarCells.length) if(scarCells[slot]!=-1) detachScar(slot);
			scarTextures.length=scarPool.limit;
			auto numScarLayers=min(scarPool.limit,B.maxTextureArrayLayers());
			if(scarLayers!=numScarLayers){
				if(scarTextureArray) B.destroyTextureArray(scarTextureArray);
				scarTextureArray=B.makeTextureArray(64,64,numScarLayers);
			}
			scarCells.length=scarPool.limit;
			scarCells.data[]=-1;
			foreach(slot;0..scarPool.limit) scarPool.slotChanged[slot]=0;
			scarPool.changedSlots.length=0;
			foreach(slot;0..scarPool.limit) syncScarSlot(slot);
			return;
		}
		// A cell can move to another slot in one update (rollbacks, full pool). Detach all cells that leave their slot
		// first, otherwise detaching a cell from its old slot could undo the layer of its new slot.
		foreach(slot;scarPool.changedSlots.data)
			if(scarCells[slot]!=-1&&scarCells[slot]!=scarPool.slots[slot].cell) detachScar(slot);
		foreach(slot;scarPool.changedSlots.data){
			scarPool.slotChanged[slot]=0;
			syncScarSlot(slot);
		}
		scarPool.changedSlots.length=0;
	}

	// the underside of the map switched in Engine Options during the game: the meshes of the terrain (and those of the falling
	// land chunks) are made again as when the map was loaded, the changed edges are applied to them again when they are drawn
	// next (updateEdgeMeshes)
	void setMapBottom(bool enableMapBottom){
		if(this.enableMapBottom==enableMapBottom||!meshes.length) return;
		foreach(i;0..meshes.length){
			auto mesh=meshes[i];
			if(!mesh) continue;
			foreach(ref other;meshes[i..$]) if(other is mesh) other=null; // (textures can share a mesh, destroy it only once)
			B.destroyTerrainMesh(mesh);
		}
		foreach(ref chunk;fallingLandChunkMeshes.data){ // (made again by updateFallingLandChunkMeshes)
			foreach(ref mesh;chunk.topMeshes) if(mesh) B.destroyTerrainMesh(mesh);
			foreach(ref mesh;chunk.bottomMeshes) if(mesh) B.destroyTerrainMesh(mesh);
			if(chunk.edgeMesh) B.destroyTerrainMesh(chunk.edgeMesh);
		}
		fallingLandChunkMeshes.length=0;
		makeMeshes(enableMapBottom);
	}
	void makeMeshes(bool enableMapBottom){
		this.enableMapBottom=enableMapBottom;
		auto detailLayers=iota(numMapTextures).map!(t=>t<dti.length&&dti[t]<details.length?cast(int)dti[t]:-1).array;
		meshes=createMeshes!B(baseEdges,heights,tiles,detailLayers,enableMapBottom,terrainTileMeshInfos,edgeWallSlots); // TODO: allow dynamic retexturing
		tileMesh=null;
		foreach(mesh;meshes[0..bottomIndex]) if(mesh){ tileMesh=mesh; break; }
		if(shadowMesh) B.destroyTerrainMesh(shadowMesh);
		shadowMesh=createShadowMesh!B(baseEdges,heights,terrainTileMeshInfos); // (after createMeshes: numFaces)
		minimapMeshes=createMinimapMeshes!B(baseEdges,tiles,minimapTileMeshInfos);
		renderedEdgeChangesHash=edgeChangesEmptyHash;
		renderedEdgeChanges[]=0;
		foreach(slot;0..cast(int)scarCells.length){ // (the new mesh has no scar layers yet)
			if(scarCells[slot]==-1) continue;
			attachScar(slot);
		}
	}
	void updateEdgeMeshes(T)(ref T edgeChanges){
		if(!meshes.length||renderedEdgeChangesHash==edgeChanges.hash) return;
		bool[255*255] dirtyTiles=false;
		bool[255*255] dirtyNormalTiles=false;
		bool[255*255] dirtyWallTiles=false;
		foreach(wordIndex;0..renderedEdgeChanges.length){
			auto diff=renderedEdgeChanges[wordIndex]^edgeChanges.changes[wordIndex];
			if(!diff) continue;
			foreach(bit;0..32){
				if(!(diff&(1u<<bit))) continue;
				auto index=to!int(32*wordIndex+bit);
				auto i=index%256,j=index/256;
				foreach(tj;max(0,j-1)..min(n-1,j+1)){
					foreach(ti;max(0,i-1)..min(m-1,i+1))
						dirtyTiles[tj*(m-1)+ti]=true;
				}
				foreach(tj;max(0,j-2)..min(n-1,j+2)){
					foreach(ti;max(0,i-2)..min(m-1,i+2)){
						dirtyNormalTiles[tj*(m-1)+ti]=true;
						dirtyWallTiles[tj*(m-1)+ti]=true;
					}
				}
			}
		}
		uint[3][2] collectedFaces;
		int collectedNumFaces=0;
		struct CollectFaces{
			void put(uint[3] face){
				if(collectedNumFaces<collectedFaces.length) collectedFaces[collectedNumFaces++]=face;
			}
		}
		void patchTerrainTile(int j,int i){
			auto info=terrainTileMeshInfos[j*(m-1)+i];
			if(!info.numFaces) return;
			collectedNumFaces=0;
			getFaces(edges,j,i,CollectFaces());
			if(shadowMesh){
				setShadowMeshFaces(shadowMesh,m,j,i,info,collectedFaces[0..collectedNumFaces]);
				B.updateTerrainMeshIndices(shadowMesh,info.shadowFaceOffset,shadowMesh.indices[info.shadowFaceOffset..info.shadowFaceOffset+info.numFaces]);
			}
			auto texture=tiles[j][i];
			if(auto mesh=meshes[texture]){
				foreach(k;0..info.numFaces){
					auto offset=info.faceOffset+k;
					if(k<collectedNumFaces){
						auto face=collectedFaces[k];
						mesh.indices[offset]=[info.vertexOffset+face[0],info.vertexOffset+face[1],info.vertexOffset+face[2]];
					}else mesh.indices[offset]=[info.vertexOffset,info.vertexOffset,info.vertexOffset];
				}
				B.updateTerrainMeshIndices(mesh,info.faceOffset,mesh.indices[info.faceOffset..info.faceOffset+info.numFaces]);
			}
			if(info.bottomFaceOffset!=uint.max){
				if(auto mesh=meshes[bottomIndex]){
					foreach(k;0..info.numFaces){
						auto offset=info.bottomFaceOffset+k;
						if(k<collectedNumFaces){
							auto face=collectedFaces[k];
							mesh.indices[offset]=[info.bottomVertexOffset+face[0],info.bottomVertexOffset+face[2],info.bottomVertexOffset+face[1]];
						}else mesh.indices[offset]=[info.bottomVertexOffset,info.bottomVertexOffset,info.bottomVertexOffset];
					}
					B.updateTerrainMeshIndices(mesh,info.bottomFaceOffset,mesh.indices[info.bottomFaceOffset..info.bottomFaceOffset+info.numFaces]);
				}
			}
			auto minimapInfo=minimapTileMeshInfos[j*(m-1)+i];
			if(minimapInfo.numFaces){
				if(auto mesh=minimapMeshes[texture]){
					foreach(k;0..minimapInfo.numFaces){
						auto offset=minimapInfo.faceOffset+k;
						if(k<collectedNumFaces){
							auto face=collectedFaces[k];
							mesh.indices[offset]=[minimapInfo.vertexOffset+face[0],minimapInfo.vertexOffset+face[1],minimapInfo.vertexOffset+face[2]];
						}else mesh.indices[offset]=[minimapInfo.vertexOffset,minimapInfo.vertexOffset,minimapInfo.vertexOffset];
					}
					B.updateMinimapMeshIndices(mesh,minimapInfo.faceOffset,mesh.indices[minimapInfo.faceOffset..minimapInfo.faceOffset+minimapInfo.numFaces]);
				}
			}
		}
		void patchTerrainTileNormals(int j,int i){
			auto info=terrainTileMeshInfos[j*(m-1)+i];
			if(!info.numFaces) return;
			Vector3f[4] tileNormals;
			foreach(k;0..4) tileNormals[k]=computeVertexNormal(n,m,edges,heights,j+dj(k),i+di(k));
			if(auto mesh=meshes[tiles[j][i]]){
				foreach(k;0..4) mesh.normals[info.vertexOffset+k]=tileNormals[k];
				B.updateTerrainMeshNormals(mesh,info.vertexOffset,mesh.normals[info.vertexOffset..info.vertexOffset+4]);
			}
			if(info.bottomVertexOffset!=uint.max){
				if(auto mesh=meshes[bottomIndex]){
					foreach(k;0..4) mesh.normals[info.bottomVertexOffset+k]=-tileNormals[k];
					B.updateTerrainMeshNormals(mesh,info.bottomVertexOffset,mesh.normals[info.bottomVertexOffset..info.bottomVertexOffset+4]);
				}
			}
		}
		void patchWallTile(int j,int i){
			auto mesh=meshes[edgeIndex];
			if(!mesh) return;
			foreach(slot,faceOffset;edgeWallSlots[j*(m-1)+i].faceOffsets){
				if(faceOffset==uint.max) continue;
				auto vertexOffset=2*faceOffset;
				if(edgeWallExists(n,m,edges,j,i,cast(int)slot)){
					mesh.indices[faceOffset]=[vertexOffset+0,vertexOffset+2,vertexOffset+1];
					mesh.indices[faceOffset+1]=[vertexOffset+2,vertexOffset+0,vertexOffset+3];
				}else{
					mesh.indices[faceOffset]=[vertexOffset,vertexOffset,vertexOffset];
					mesh.indices[faceOffset+1]=[vertexOffset,vertexOffset,vertexOffset];
				}
				B.updateTerrainMeshIndices(mesh,faceOffset,mesh.indices[faceOffset..faceOffset+2]);
			}
		}
		foreach(j;0..n-1) foreach(i;0..m-1) if(dirtyTiles[j*(m-1)+i]) patchTerrainTile(j,i);
		foreach(j;0..n-1) foreach(i;0..m-1) if(dirtyNormalTiles[j*(m-1)+i]) patchTerrainTileNormals(j,i);
		foreach(j;0..n-1) foreach(i;0..m-1) if(dirtyWallTiles[j*(m-1)+i]) patchWallTile(j,i);
		Array!Vector3f edgeVertices,edgeNormals;
		Array!Vector2f edgeCoords,edgeTexcoords;
		Array!(uint[3]) edgeFaces;
		foreach(j;0..n-1){
			foreach(i;0..m-1){
				foreach(slot;0..8){
					if(!edgeWallExists(n,m,edges,j,i,slot)||edgeWallExists(n,m,baseEdges,j,i,slot)) continue;
					appendEdgeWall(n,m,edges,heights,j,i,slot,edgeVertices,edgeNormals,edgeCoords,edgeTexcoords,edgeFaces);
				}
			}
		}
		if(dynamicEdgeMesh) B.destroyTerrainMesh(dynamicEdgeMesh);
		dynamicEdgeMesh=null;
		if(edgeFaces.length){
			dynamicEdgeMesh=B.makeTerrainMesh(edgeVertices.length,edgeFaces.length);
			dynamicEdgeMesh.vertices[]=edgeVertices.data;
			dynamicEdgeMesh.normals[]=edgeNormals.data;
			dynamicEdgeMesh.coords[]=edgeCoords.data;
			dynamicEdgeMesh.texcoords[]=edgeTexcoords.data;
			dynamicEdgeMesh.indices[]=edgeFaces.data;
			B.finalizeTerrainMesh(dynamicEdgeMesh);
		}
		renderedEdgeChanges[]=edgeChanges.changes[];
		renderedEdgeChangesHash=edgeChanges.hash;
	}

	private static immutable int[3][4] fallingLandChunkQuadrantVertices=[[1,7,0],[1,3,2],[7,5,6],[3,5,4]];
	private static immutable int[3][4] fallingLandChunkFullTriangles=[[1,8,7],[1,3,8],[8,5,7],[8,3,5]];
	private static immutable int[3][4] fallingLandChunkO1HoleTriangles=[[0,8,7],[2,3,8],[8,5,6],[8,4,5]];
	private static immutable int[3][4] fallingLandChunkO2HoleTriangles=[[0,1,8],[1,2,8],[8,6,7],[8,3,4]];
	private static immutable float[2][9][4] fallingLandChunkTexcoords=[
		[[0,0],[1,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,1],[1,1]],
		[[0,0],[0,0],[1,0],[1,1],[0,0],[0,0],[0,0],[0,0],[0,1]],
		[[0,0],[0,0],[0,0],[0,0],[0,0],[1,1],[0,1],[0,0],[1,0]],
		[[0,0],[0,0],[0,0],[1,0],[1,1],[0,1],[0,0],[0,0],[0,0]],
	];
	private static bool fallingLandChunkTriangle(uint presentMask,int q,ref int[3] triangle){
		auto o1=fallingLandChunkQuadrantVertices[q][0],o2=fallingLandChunkQuadrantVertices[q][1],d=fallingLandChunkQuadrantVertices[q][2];
		bool p1=!!(presentMask&(1<<o1)),p2=!!(presentMask&(1<<o2)),pd=!!(presentMask&(1<<d));
		if(p1&&p2) triangle=fallingLandChunkFullTriangles[q];
		else if(p1&&pd) triangle=fallingLandChunkO2HoleTriangles[q];
		else if(p2&&pd) triangle=fallingLandChunkO1HoleTriangles[q];
		else return false;
		return true;
	}
	private static FallingLandChunkMesh makeFallingLandChunkMesh(bool enableMapBottom,int vertexI,int vertexJ,int spawnFrame,uint presentMask,float[9] heights,Vector3f[9] normals){
		FallingLandChunkMesh result;
		result.vertexI=vertexI;
		result.vertexJ=vertexJ;
		result.spawnFrame=spawnFrame;
		auto centerZ=heights[8];
		Vector3f position(int k){
			return Vector3f(10.0f*fallingLandChunkNeighborOffsets[k][0],10.0f*fallingLandChunkNeighborOffsets[k][1],heights[k]-centerZ);
		}
		Vector2f coord(int k){
			return Vector2f(vertexI+fallingLandChunkNeighborOffsets[k][0],vertexJ+fallingLandChunkNeighborOffsets[k][1])/256.0f;
		}
		int[3][4] triangles;
		int numTriangles=0;
		foreach(q;0..4){
			if(!fallingLandChunkTriangle(presentMask,q,triangles[numTriangles])) continue;
			auto mesh=B.makeTerrainMesh(3,1);
			auto bottomMesh=enableMapBottom?B.makeTerrainMesh(3,1):null;
			foreach(v;0..3){
				auto k=triangles[numTriangles][v];
				mesh.vertices[v]=position(k);
				mesh.normals[v]=normals[k];
				mesh.coords[v]=coord(k);
				mesh.texcoords[v]=Vector2f(fallingLandChunkTexcoords[q][k][0],fallingLandChunkTexcoords[q][k][1]);
				if(bottomMesh){
					bottomMesh.vertices[v]=position(k)+Vector3f(0.0f,0.0f,-mapDepth);
					bottomMesh.normals[v]=-normals[k];
					bottomMesh.coords[v]=coord(k);
					bottomMesh.texcoords[v]=Vector2f(fallingLandChunkTexcoords[q][k][0],1);
				}
			}
			mesh.indices[0]=[0,1,2];
			B.finalizeTerrainMesh(mesh);
			result.topMeshes[q]=mesh;
			if(bottomMesh){
				bottomMesh.indices[0]=[0,2,1];
				B.finalizeTerrainMesh(bottomMesh);
				result.bottomMeshes[q]=bottomMesh;
			}
			numTriangles++;
		}
		Array!Vector3f edgeVertices;
		Array!Vector3f edgeNormals;
		Array!Vector2f edgeCoords;
		Array!Vector2f edgeTexcoords;
		Array!(uint[3]) edgeFaces;
		foreach(t1;0..numTriangles){
			foreach(v;0..3){
				auto a=triangles[t1][v],b=triangles[t1][(v+1)%3];
				bool boundary=true;
				foreach(t2;0..numTriangles){
					if(t1==t2) continue;
					foreach(w;0..3){
						if(triangles[t2][w]==b&&triangles[t2][(w+1)%3]==a){
							boundary=false;
							break;
						}
					}
					if(!boundary) break;
				}
				if(!boundary) continue;
				auto off=to!uint(edgeVertices.length);
				edgeVertices~=position(a);
				edgeVertices~=position(b);
				edgeVertices~=position(b)+Vector3f(0.0f,0.0f,-mapDepth);
				edgeVertices~=position(a)+Vector3f(0.0f,0.0f,-mapDepth);
				auto normal=cross(edgeVertices[off+2]-edgeVertices[off+3],edgeVertices[off+1]-edgeVertices[off+3]);
				foreach(k;0..4) edgeNormals~=normal.normalized;
				edgeCoords~=coord(a);
				edgeCoords~=coord(b);
				edgeCoords~=coord(b);
				edgeCoords~=coord(a);
				edgeTexcoords~=Vector2f(0,0);
				edgeTexcoords~=Vector2f(1,0);
				edgeTexcoords~=Vector2f(1,1);
				edgeTexcoords~=Vector2f(0,1);
				uint[3] f0=[off+0,off+2,off+1],f1=[off+2,off+0,off+3];
				edgeFaces~=f0;
				edgeFaces~=f1;
			}
		}
		if(edgeFaces.length){
			auto edgeMesh=B.makeTerrainMesh(edgeVertices.length,edgeFaces.length);
			edgeMesh.vertices[]=edgeVertices.data;
			edgeMesh.normals[]=edgeNormals.data;
			edgeMesh.coords[]=edgeCoords.data;
			edgeMesh.texcoords[]=edgeTexcoords.data;
			edgeMesh.indices[]=edgeFaces.data;
			B.finalizeTerrainMesh(edgeMesh);
			result.edgeMesh=edgeMesh;
		}
		return result;
	}

	void updateFallingLandChunkMeshes(T)(T chunks){
		for(int k=0;k<fallingLandChunkMeshes.length;){
			bool found=false;
			foreach(ref chunk;chunks.data){
				if(chunk.vertexI==fallingLandChunkMeshes[k].vertexI&&chunk.vertexJ==fallingLandChunkMeshes[k].vertexJ&&chunk.spawnFrame==fallingLandChunkMeshes[k].spawnFrame){
					found=true;
					break;
				}
			}
			if(found){
				k++;
				continue;
			}
			foreach(mesh;fallingLandChunkMeshes[k].topMeshes) if(mesh) B.destroyTerrainMesh(mesh);
			foreach(mesh;fallingLandChunkMeshes[k].bottomMeshes) if(mesh) B.destroyTerrainMesh(mesh);
			if(fallingLandChunkMeshes[k].edgeMesh) B.destroyTerrainMesh(fallingLandChunkMeshes[k].edgeMesh);
			if(k+1<fallingLandChunkMeshes.length) fallingLandChunkMeshes[k]=fallingLandChunkMeshes[$-1];
			fallingLandChunkMeshes.length=fallingLandChunkMeshes.length-1;
		}
		foreach(ref chunk;chunks.data){
			bool found=false;
			foreach(ref cached;fallingLandChunkMeshes.data){
				if(cached.vertexI==chunk.vertexI&&cached.vertexJ==chunk.vertexJ&&cached.spawnFrame==chunk.spawnFrame){
					found=true;
					break;
				}
			}
			if(found) continue;
			fallingLandChunkMeshes~=makeFallingLandChunkMesh(enableMapBottom,chunk.vertexI,chunk.vertexJ,chunk.spawnFrame,chunk.presentMask,chunk.heights,chunk.normals);
		}
	}

	// Widgets (decorations on the ground) are not part of the game state: the renderer draws them instanced and
	// computes their heights on the GPU from the terrain (also on falling land chunks).
	static struct WidgetInstances{
		SacObject!B sacObject;
		float[] instances; // x, y, rotation around the z axis, 0 for each widget
	}
	private WidgetInstances[] widgets_;
	private bool widgetsPlaced=false;
	WidgetInstances[] widgets(){ // (uses GC the first time)
		if(!widgetsPlaced){
			widgetsPlaced=true;
			HashMap!(SacObject!B,uint) groupIndex; // index in widgets_
			foreach(w;ntts.widgetss){
				auto sacObject=SacObject!B.getWIDG(w.tag);
				WidgetInstances* group=null;
				if(auto index=sacObject in groupIndex) group=&widgets_[*index];
				else{
					groupIndex[sacObject]=cast(uint)widgets_.length;
					widgets_~=WidgetInstances(sacObject,null);
					group=&widgets_[$-1];
				}
				foreach(pos;w.positions){
					if(!isOnGround(Vector3f(pos[0],pos[1],0.0f))) continue;
					// original engine screws up widget rotations
					// values look like angles in degrees, but they are actually radians
					group.instances~=[pos[0],pos[1],-pos[2],0.0f];
				}
			}
		}
		return widgets_;
	}

	Tuple!(int,"j",int,"i") getTile(Vector3f pos)@nogc{
		return tuple!("j","i")(cast(int)(pos.y/10),cast(int)(pos.x/10));
	}
	// tile cost of the original pathfinder (byte 3 of the tile properties) of the tile (i,j), 0 outside the map
	ubyte tileCost(int i,int j){
		if(i<0||j<0||j>=tiles.length||i>=tiles[j].length) return 0;
		return terrainDamage.pathCost[tiles[j][i]];
	}
	// whether the texture t (as in textures and minimapMeshes) is a tile of lava or its shore
	bool isLavaTile(size_t t){ return t<terrainDamage.pathCost.length&&terrainDamage.pathCost[t]>0; }
	// LAND::GetTileProperties (game3d.dll 0x160420d0), only the bytes used for terrain damage
	TileDamage terrainDamageAt(Vector3f pos){
		if(!terrainDamage.any) return TileDamage.init;
		auto x=0.1f*pos.x,y=0.1f*pos.y;
		auto i=cast(int)x,j=cast(int)y;
		if(x<0.0f||y<0.0f||j>=tiles.length||i>=tiles[j].length) return TileDamage.init;
		auto tile=tiles[j][i];
		with(terrainDamage){
			if(!isJoin[tile]) return plain[tile];
			// joined tiles blend the two groups with the 16x16 join mask of the tile (XMNU join.DATA)
			auto subI=max(0,min(15,cast(int)(16.0f*(x-i)))),subJ=max(0,min(15,cast(int)(16.0f*(y-j))));
			int alpha=joinMasks.length?joinMasks[256*joinPattern[tile]+16*subJ+subI]:0;
			auto a=joinA[tile],b=joinB[tile],dominant=alpha>0x80?b:a;
			TileDamage result;
			result.flags=cast(ubyte)((a.flags|b.flags)&~0x20|dominant.flags&0x20);
			result.type=dominant.type;
			result.rate=cast(ubyte)(a.rate+(((b.rate-a.rate)*alpha)>>8));
			return result;
		}
	}
	Vector3f getVertex(T)(int j,int i,T displacement){
		return Vector3f(10.0f*i,10.0f*j,heights[max(0,min(j,cast(int)$-1))][max(0,min(i,cast(int)$-1))]+displacement(i,j));
	}
	// edges of the map as they are now
	static struct MapEdges{
		bool[][] edges;
		static MapEdges opCall(bool[][] edges)@nogc{ MapEdges r; r.edges=edges; return r; }
		bool opCall(int j,int i)@nogc{ return edges[j][i]; }
	}
	Tuple!(Tuple!(int,"j",int,"i")[3][2],"tri",int,"nt") getTriangles(bool invert=false)(int j,int i)@nogc{
		return getTrianglesWith!invert(j,i,MapEdges(edges));
	}
	// edge(j,i) is true if vertex (i,j) is an edge (used to look at the terrain as it was at an earlier frame)
	Tuple!(Tuple!(int,"j",int,"i")[3][2],"tri",int,"nt") getTrianglesWith(bool invert=false,E)(int j,int i,E edge)@nogc{
		if(j<0||j+1>=n||i<0||i+1>=m) return typeof(return).init;
		Tuple!(int,"j",int,"i")[3][2] tri;
		int nt=0;
		void makeTri(int[] idx)()@nogc{
			static immutable indices=idx;
			foreach(k,ref x;tri[nt++]){
				x=tuple!("j","i")(j+dj(indices[k]),i+di(indices[k]));
			}
		}
		static if(!invert){
			if(!edge(j,i)){
				if(!edge(j+1,i+1)&&!edge(j,i+1)) makeTri!([0,1,2]);
			}else if(!edge(j,i+1)&&!edge(j+1,i+1)&&!edge(j+1,i)) makeTri!([1,2,3]);
			if(!edge(j+1,i+1)){
				if(!edge(j,i)&&!edge(j+1,i)) makeTri!([2,3,0]);
			}else if(!edge(j,i)&&!edge(j,i+1)&&!edge(j+1,i)) makeTri!([0,1,3]);
		}else{
			if(edge(j,i)){
				if(!edge(j+1,i+1)&&!edge(j,i+1)) makeTri!([2,3,0]);
			}else if(!edge(j,i+1)&&!edge(j+1,i+1)&&!edge(j+1,i)) makeTri!([0,1,3]);
			if(!edge(j+1,i+1)){
				if(!edge(j,i)&&!edge(j+1,i)) makeTri!([0,1,2]);
			}else if(!edge(j,i)&&!edge(j,i+1)&&!edge(j+1,i)) makeTri!([1,2,3]);
			if(nt==0){
				makeTri!([0,1,2]);
				makeTri!([2,3,0]);
			}
		}
		return tuple!("tri","nt")(tri,nt);
	}
	// The triangles are halves of grid cells: three of the corners 0=(i,j), 1=(i+1,j), 2=(i+1,j+1), 3=(i,j+1)
	// (see di, dj). A triangle is identified by its cell and its missing corner.
	static struct CellTriangle{
		int i,j; // cell
		int missing=-1; // missing corner, -1: no triangle
	}
	static CellTriangle cellTriangle(Tuple!(int,"j",int,"i")[3] tri)@nogc{
		CellTriangle r;
		if(tri[0]==tri[1]) return r;
		r.i=min(tri[0].i,tri[1].i,tri[2].i);
		r.j=min(tri[0].j,tri[1].j,tri[2].j);
		int present=0;
		foreach(ref v;tri){
			auto a=v.i-r.i, b=v.j-r.j; // corner (a,b): 0=(0,0), 1=(1,0), 2=(1,1), 3=(0,1)
			present|=1<<(b?(a?2:3):(a?1:0));
		}
		switch(present^0b1111){
			case 1<<0: r.missing=0; break;
			case 1<<1: r.missing=1; break;
			case 1<<2: r.missing=2; break;
			case 1<<3: r.missing=3; break;
			default: assert(0,"not a half of a grid cell");
		}
		return r;
	}
	// whether the point with cell coordinates (fx,fy) is in the triangle (boundary included)
	static bool cellInside(int missing,float fx,float fy)@nogc{
		switch(missing){
			case 3: return fy>=0.0f&&fx<=1.0f&&fy<=fx; // [0,1,2]
			case 1: return fy<=1.0f&&fx>=0.0f&&fy>=fx; // [2,3,0]
			case 0: return fx<=1.0f&&fy<=1.0f&&fx+fy>=1.0f; // [1,2,3]
			case 2: return fy>=0.0f&&fx>=0.0f&&fx+fy<=1.0f; // [0,1,3]
			default: return false;
		}
	}
	// the plane of a triangle as z = h + gx·fx + gy·fy, with fx, fy the cell coordinates (in tiles)
	static struct CellPlane{
		float h=float.nan,gx=float.nan,gy=float.nan;
		float opCall(float fx,float fy)@nogc{ return h+gx*fx+gy*fy; }
	}
	CellPlane getCellPlane(T)(CellTriangle t,T displacement){
		CellPlane r;
		float corner(int k){ return getVertex(t.j+dj(k),t.i+di(k),displacement).z; }
		switch(t.missing){
			case 3:{ auto h0=corner(0),h1=corner(1),h2=corner(2); r.h=h0; r.gx=h1-h0; r.gy=h2-h1; break; }
			case 1:{ auto h0=corner(0),h2=corner(2),h3=corner(3); r.h=h0; r.gx=h2-h3; r.gy=h3-h0; break; }
			case 0:{ auto h1=corner(1),h2=corner(2),h3=corner(3); r.gx=h2-h3; r.gy=h2-h1; r.h=h2-r.gx-r.gy; break; }
			case 2:{ auto h0=corner(0),h1=corner(1),h3=corner(3); r.h=h0; r.gx=h1-h0; r.gy=h3-h0; break; }
			default: break; // no triangle: NaN
		}
		return r;
	}
	static Vector2f cellCoordinates(CellTriangle t,Vector3f pos)@nogc{
		return Vector2f((pos.x-10.0f*t.i)*0.1f,(pos.y-10.0f*t.j)*0.1f);
	}
	// plane through the (displaced) corners of a triangle, height(x,y)=-(a·x+b·y+d)/c (not normalized)
	Plane getPlane(T)(Tuple!(int,"j",int,"i")[3] tri,T displacement){
		auto t=cellTriangle(tri);
		auto p=getCellPlane(t,displacement);
		Plane plane;
		plane.a=0.1f*p.gx; plane.b=0.1f*p.gy; plane.c=-1.0f;
		plane.d=p.h-plane.a*(10.0f*t.i)-plane.b*(10.0f*t.j);
		return plane;
	}
	bool isInside(Tuple!(int,"j",int,"i")[3] tri,Vector3f pos)@nogc{
		auto t=cellTriangle(tri);
		auto f=cellCoordinates(t,pos);
		return cellInside(t.missing,f.x,f.y);
	}
	Tuple!(int,"j",int,"i")[3] getTriangle(bool invert=false)(Vector3f pos)@nogc{
		return getTriangleWith!invert(pos,MapEdges(edges));
	}
	Tuple!(int,"j",int,"i")[3] getTriangleWith(bool invert=false,E)(Vector3f pos,E edge)@nogc{
		auto tile=getTile(pos);
		int i=tile.i,j=tile.j;
		auto triNt=getTrianglesWith!invert(j,i,edge),tri=triNt[0],nt=triNt[1];
		if(nt==0) return typeof(return).init;
		// cell coordinates of pos (all triangles of the tile are halves of the same cell)
		auto fx=(pos.x-10.0f*i)*0.1f, fy=(pos.y-10.0f*j)*0.1f;
		if(!invert){
			if(cellInside(cellTriangle(tri[0]).missing,fx,fy)) return tri[0];
			else if(nt==2) return tri[1];
			else return typeof(return).init;
		}else{
			if(nt==1||!cellInside(cellTriangle(tri[1]).missing,fx,fy)) return tri[0];
			else return tri[1];
		}
	}

	bool isOnGround(Vector3f pos)@nogc{
		auto triangle=getTriangle(pos);
		return triangle[0]!=triangle[1];
	}
	private float getHeightImpl(T)(Tuple!(int,"j",int,"i")[3] triangle,Vector3f pos,T displacement){
		auto t=cellTriangle(triangle); // no triangle: NaN
		auto f=cellCoordinates(t,pos);
		return getCellPlane(t,displacement)(f.x,f.y);
	}
	float getHeight(T)(Vector3f pos,T displacement){
		auto triangle=getTriangle(pos);
		if(triangle[0]==triangle[1]) triangle=getTriangle!true(pos);
		if(triangle[0]==triangle[1]) return 0.0f;
		return getHeightImpl(triangle,pos,displacement);
	}
	float getGroundHeight(T)(Vector3f pos,T displacement){
		auto triangle=getTriangle(pos);
		return getHeightImpl(triangle,pos,displacement);
	}
	// isOnGround and getGroundHeight for given edges and displacement (e.g., the terrain at an earlier frame)
	bool isOnGroundWith(E)(Vector3f pos,E edge)@nogc{
		auto triangle=getTriangleWith(pos,edge);
		return triangle[0]!=triangle[1];
	}
	float getHeightWith(T,E)(Vector3f pos,T displacement,E edge){
		auto triangle=getTriangleWith(pos,edge);
		if(triangle[0]==triangle[1]) triangle=getTriangleWith!true(pos,edge);
		if(triangle[0]==triangle[1]) return 0.0f;
		return getHeightImpl(triangle,pos,displacement);
	}
	float getGroundHeightWith(T,E)(Vector3f pos,T displacement,E edge){
		auto triangle=getTriangleWith(pos,edge);
		return getHeightImpl(triangle,pos,displacement);
	}
	float getGroundHeightDerivative(T)(Vector3f pos,Vector3f direction,T displacement){
		auto t=cellTriangle(getTriangle(pos)); // no triangle: NaN
		auto p=getCellPlane(t,displacement);
		return 0.1f*(p.gx*direction.x+p.gy*direction.y);
	}
	Vector3f moveOnGround(T)(Vector3f position,Vector3f direction,T displacement)in{
		assert(isOnGround(position));
	}do{
		auto newPosition=position+direction;
		if(isOnGround(newPosition)){
			newPosition.z=getGroundHeight(newPosition,displacement);
			return newPosition;
		}
		static immutable Vector2f[8] directions=cartesianProduct([-1,0,1],[-1,0,1]).filter!(x=>x[0]||x[1]).map!(x=>Vector2f(x[0],x[1],0.0f).normalized).array;
		// slide along the edge at 0.8 times the ground speed (the original slides at about 0.7-0.9 times
		// the ground speed, depending on the angle), but slow down smoothly when walking almost straight
		// into the edge, so that creatures do not jitter around the point closest to their target
		enum slideSpeedFactor=0.8f;
		enum slideSlowdownFactor=4.0f;
		auto stepLength=direction.xy.length;
		Vector3f bestNewPosition=position;
		float largestDotProduct=0.0f;
		foreach(i;0..8){
			auto dotProduct=dot(directions[i],direction.xy);
			if(dotProduct>largestDotProduct){
				auto slideLength=min(slideSpeedFactor*stepLength,slideSlowdownFactor*dotProduct);
				auto newPosition2D=position.xy+slideLength*directions[i];
				newPosition=Vector3f(newPosition2D.x,newPosition2D.y,0.0f);
				if(isOnGround(newPosition)){
					bestNewPosition=newPosition;
					largestDotProduct=dotProduct;
				}
			}
		}
		bestNewPosition.z=getGroundHeight(bestNewPosition,displacement);
		return bestNewPosition;
	}
	// Fast ray queries.
	// A displacement type can opt into tile culling by providing
	//   uint permanentDisplacementKey()              (changes whenever the permanent displacement changes)
	//   float permanentDisplacementAt(int i,int j)    (the permanent part of displacement(i,j))
	//   float transientDisplacementBound(float minX,float minY,float maxX,float maxY)
	//                                                 (upper bound on displacement(i,j)-permanentDisplacementAt(i,j)
	//                                                  for vertices inside the given rectangle; must be >=0)
	enum canCullTiles(T)=is(typeof((T d){ uint k=d.permanentDisplacementKey(); float p=d.permanentDisplacementAt(0,0); float b=d.transientDisplacementBound(0.0f,0.0f,0.0f,0.0f); }));
	// Per tile: max over the tile's four corners of base height + permanent displacement.
	// Cached by permanent displacement key. Two slots, as rollback switches between states
	// whose permanent displacement can differ.
	private static struct TileMaxCache{
		bool valid=false;
		uint key;
		float[] data;
	}
	private TileMaxCache[2] tileMaxCaches;
	private int nextTileMaxCache=0;
	private float[] tileMaxHeights(T)(ref T displacement){
		auto key=displacement.permanentDisplacementKey();
		foreach(ref cache;tileMaxCaches)
			if(cache.valid&&cache.key==key)
				return cache.data;
		auto cache=&tileMaxCaches[nextTileMaxCache];
		nextTileMaxCache^=1;
		cache.data.length=n*m;
		foreach(j;0..n){
			foreach(i;0..m){
				float result=-float.infinity;
				if(j+1<n&&i+1<m){
					foreach(a;0..2) foreach(b;0..2)
						result=max(result,heights[j+a][i+b]+displacement.permanentDisplacementAt(i+b,j+a));
				}
				cache.data[j*m+i]=result;
			}
		}
		cache.key=key;
		cache.valid=true;
		return cache.data;
	}
	float rayIntersection(T)(Vector3f start,Vector3f direction,T displacement,float limit=float.infinity){
		float result=float.infinity;
		auto tile=getTile(start);
		int dj=direction.y<0?-1:1, di=direction.x<0?-1:1;
		float current=0.0f;
		static if(canCullTiles!T){
			// A tile can only contain an intersection if the ray gets below the highest corner of the
			// tile (the triangles are flat). Tiles where the ray stays above that are skipped without
			// evaluating displacement or planes. Margins absorb rounding in the exact test below
			// (which may accept points slightly outside the tile), so results are unchanged.
			auto tileMax=tileMaxHeights(displacement);
			// bounding rectangle of all tile corners the loop below can evaluate
			auto end=start+(limit<float.infinity?limit:0.0f)*direction;
			float minX=min(start.x,end.x),maxX=max(start.x,end.x);
			float minY=min(start.y,end.y),maxY=max(start.y,end.y);
			if(!(limit<float.infinity)){
				if(direction.x<0) minX=-float.infinity; else if(direction.x>0) maxX=float.infinity;
				if(direction.y<0) minY=-float.infinity; else if(direction.y>0) maxY=float.infinity;
			}
			enum float slack=11.0f; // tile corners can be up to one tile away from the segment
			minX-=slack; minY-=slack; maxX+=slack; maxY+=slack;
			auto transientBound=displacement.transientDisplacementBound(minX,minY,maxX,maxY);
			// optionally only evaluate displacement sources that can reach the ray
			static if(is(typeof(displacement.restrictedTo(minX,minY,maxX,maxY))))
				auto vertexDisplacement=displacement.restrictedTo(minX,minY,maxX,maxY);
			else alias vertexDisplacement=displacement;
			// rounding slack on the ray height, scaled for steep rays (xy errors become z errors)
			auto horizontal=max(abs(direction.x),abs(direction.y));
			auto zSlack=horizontal>0.0f?0.02f*abs(direction.z)/horizontal:float.infinity;
		}else alias vertexDisplacement=displacement;
		while(current<=limit&&current<result&&(dj<0?tile.j>=0:tile.j<n)&&(di<0?tile.i>=0:tile.i<m)){
			// next grid line crossing (same arithmetic as getVertex(...).x/.y, without evaluating displacement)
			auto tj=(10.0f*(tile.j+(dj==1))-start.y)/direction.y;
			auto ti=(10.0f*(tile.i+(di==1))-start.x)/direction.x;
			bool stepJ=isNaN(ti)||tj<ti;
			auto next=stepJ?tj:ti;
			bool test=true;
			static if(canCullTiles!T){
				if(0<=tile.j&&tile.j+1<n&&0<=tile.i&&tile.i+1<m){
					auto t0=min(current,next), t1=max(current,next);
					if(t1<float.infinity){
						auto lowest=min(start.z+t0*direction.z,start.z+t1*direction.z)-zSlack;
						auto top=tileMax[tile.j*m+tile.i]+transientBound;
						if(lowest>top+0.01f+1e-5f*abs(top)) test=false;
					}
				}
			}
			if(test){
				auto trianglesNt=getTriangles(tile.expand),triangles=trianglesNt[0],nt=trianglesNt[1];
				if(nt){
					// each displaced corner is evaluated once per tile (getPlane would evaluate shared corners twice)
					Vector3f[2][2] corners;
					bool[2][2] haveCorner=false;
					Vector3f corner(int j,int i){
						auto a=j-tile.j, b=i-tile.i;
						if(!haveCorner[a][b]){
							corners[a][b]=getVertex(j,i,vertexDisplacement);
							haveCorner[a][b]=true;
						}
						return corners[a][b];
					}
					foreach(k;0..nt){
						Plane plane;
						plane.fromPoints(corner(triangles[k][0].expand),corner(triangles[k][1].expand),corner(triangles[k][2].expand));
						auto t=-plane.distance(start)/plane.dot(direction);
						if(0<=t&&t<=limit&&t<result){
							auto intersectionPoint=start+t*direction;
							if(isInside(triangles[k],intersectionPoint))
								result=t;
						}
					}
				}
			}
			current=next;
			if(stepJ) tile.j+=dj;
			else tile.i+=di;
		}
		return result;
	}

	// Fog of war vision: horizon sweep over the vertex grid (one cell per vertex, 10 units apart), in the
	// style of the XDraw viewshed algorithm. Cells are visited ring by ring (square rings around the
	// observer's cell). The line from the observer to a cell crosses the previous ring between two cells;
	// the cell's horizon (steepest elevation slope of the terrain as seen from the eye, along the line) is
	// the interpolated horizon of those two cells combined with the terrain at the crossing point. A cell is
	// visible iff the target point above it is not below that horizon. This is O(1) per cell instead of a
	// ray cast per cell; results can differ slightly from exact per-cell ray casts on sharp ridges.
	private static struct SweepEntry{
		short dx,dy;
		int ring; // max(|dx|,|dy|)
		int[2] parents; // indices into sweepTable of the two previous-ring cells around the crossing, -1 for ring<=1
		float weight; // interpolation weight of parents[1]
		float crossX,crossY; // crossing point relative to the observer's cell, in cells
	}
	private static SweepEntry[] sweepTable; // sorted by ring, so parents come before children
	private static int sweepTableRadius=-1;
	private static float[] sweepHorizon, sweepHeight;
	private static int[] sweepVisible;
	enum float noHorizon=-1e30f; // finite, so that interpolation never produces NaN
	private static void prepareSweepTable(int radius){
		if(radius<=sweepTableRadius) return;
		radius=max(radius,2*sweepTableRadius,16);
		SweepEntry[] entries;
		foreach(dy;-radius..radius+1) foreach(dx;-radius..radius+1)
			entries~=SweepEntry(cast(short)dx,cast(short)dy,max(abs(dx),abs(dy)),[-1,-1],0.0f,0.0f,0.0f);
		sort!((a,b)=>a.ring<b.ring||a.ring==b.ring&&(a.dy<b.dy||a.dy==b.dy&&a.dx<b.dx))(entries);
		int indexOf(int dx,int dy){ // position in the sorted table
			auto ring=max(abs(dx),abs(dy));
			auto lo=0, hi=cast(int)entries.length;
			while(lo<hi){
				auto mid=(lo+hi)/2;
				auto e=&entries[mid];
				if(e.ring<ring||e.ring==ring&&(e.dy<dy||e.dy==dy&&e.dx<dx)) lo=mid+1;
				else hi=mid;
			}
			assert(entries[lo].dx==dx&&entries[lo].dy==dy);
			return lo;
		}
		foreach(ref e;entries){
			if(e.ring<=1) continue; // adjacent to the observer: nothing in between
			double s=double(e.ring-1)/e.ring;
			if(abs(int(e.dx))>=abs(int(e.dy))){
				int x=e.dx>0?e.ring-1:-(e.ring-1);
				double y=e.dy*s;
				int y0=cast(int)floor(y);
				e.parents=[indexOf(x,y0),indexOf(x,min(y0+1,e.ring-1))];
				e.weight=cast(float)(y-y0);
				e.crossX=x; e.crossY=cast(float)y;
			}else{
				int y=e.dy>0?e.ring-1:-(e.ring-1);
				double x=e.dx*s;
				int x0=cast(int)floor(x);
				e.parents=[indexOf(x0,y),indexOf(min(x0+1,e.ring-1),y)];
				e.weight=cast(float)(x-x0);
				e.crossX=cast(float)x; e.crossY=y;
			}
		}
		sweepTable=entries;
		sweepTableRadius=radius;
		sweepHorizon.length=entries.length;
		sweepHeight.length=entries.length;
	}
	// Returns indices y*gridSize+x of the cells visible from an observer at `position` (eye at position.z+eyeHeight),
	// whose own cell is (cx,cy), within sightRange and the r-square around (cx,cy). Same cell filter as the former
	// per-cell ray casts in ObjectState.updateVision. The returned slice is reused by the next call.
	int[] visibleCells(T)(int cx,int cy,int r,int gridSize,Vector3f position,float sightRange,float eyeHeight,float facing,bool directional,T displacement){
		static if(is(typeof(displacement.restrictedTo(0.0f,0.0f,0.0f,0.0f)))){
			auto extent=10.0f*(r+2);
			auto localDisplacement=displacement.restrictedTo(position.x-extent,position.y-extent,position.x+extent,position.y+extent);
		}else alias localDisplacement=displacement;
		prepareSweepTable(r);
		sweepVisible.length=0;
		sweepVisible.assumeSafeAppend();
		auto sr2=sightRange^^2;
		auto eyeZ=position.z+eyeHeight;
		auto cosFacing=cos(facing), sinFacing=sin(facing);
		auto numEntries=(2*r+1)*(2*r+1); // rings 0..r
		foreach(k,ref e;sweepTable[0..numEntries]){
			// horizon of the line of sight where it crosses the previous ring
			float crossHorizon=noHorizon;
			if(e.parents[0]>=0){
				auto w=e.weight;
				auto p0=e.parents[0], p1=e.parents[1];
				crossHorizon=(1.0f-w)*sweepHorizon[p0]+w*sweepHorizon[p1];
				auto h0=sweepHeight[p0], h1=sweepHeight[p1];
				if(h0!=noHorizon&&h1!=noHorizon){
					auto px=10.0f*(cx+e.crossX)-position.x, py=10.0f*(cy+e.crossY)-position.y;
					auto d2=px*px+py*py;
					if(d2>0.0f) crossHorizon=max(crossHorizon,((1.0f-w)*h0+w*h1-eyeZ)/sqrt(d2));
				}
			}
			auto x=cx+e.dx, y=cy+e.dy;
			if(!(0<=x&&x<gridSize&&0<=y&&y<gridSize&&y<n&&x<m)){
				sweepHorizon[k]=crossHorizon;
				sweepHeight[k]=noHorizon;
				continue;
			}
			auto offx=10.0f*x-position.x, offy=10.0f*y-position.y;
			auto d2=offx*offx+offy*offy;
			auto distance=sqrt(d2);
			// removed vertices (holes) do not block sight
			auto height=edges[y][x]?noHorizon:heights[y][x]+localDisplacement(x,y);
			sweepHeight[k]=height;
			sweepHorizon[k]=d2>0.0f&&height!=noHorizon?max(crossHorizon,(height-eyeZ)/distance):crossHorizon;
			if(d2>sr2) continue;
			if(directional&&d2>0.25f*sr2){
				// decide the clear cases without the (slow) angle: the cosine is accurate to much better than the tolerance
				enum tolerance=1e-3f, cosQuarter=0.70710678f; // cos(π/4)
				auto cosine=(offy*cosFacing-offx*sinFacing)/distance;
				if(cosine<-tolerance) continue;
				if(!(cosine>cosQuarter+tolerance)){
					auto a=acos(max(-1.0f,min(1.0f,cos(atan2(-offx,offy)-facing))));
					if(a>=0.5f*pi!float){ continue; }
					else if(a>0.25f*pi!float){
						auto range=(0.5f+2.0f/pi!float*(0.5f*pi!float-a))*sightRange;
						if(d2>range*range) continue;
					}
				}
			}
			if(d2>=1.0f){
				auto targetHeight=edges[y][x]?getHeight(Vector3f(10.0f*x,10.0f*y,0.0f),localDisplacement):height;
				if((targetHeight+eyeHeight-eyeZ)/distance<crossHorizon) continue;
			}
			sweepVisible~=y*gridSize+x;
		}
		return sweepVisible;
	}
}

// Terrain damage (lava). Original: the creature tick (0x45a3da) asks LAND::GetTileProperties for the 12 property bytes
// of the point where a creature on the ground stands: flags (byte 0; 0x10: damage, 0x20: burning visual), damage
// type (byte 2) and damage per second (byte 3). Each tile has its properties after the mipmaps of its MAPT file;
// LAND::SetMapGroup (0x160404b0) merges in the properties of its map group, and the tiles of a group that joins two
// other groups are blended at run time with the 16x16 masks of XMNU join.DATA. In the data, only the Pyro tileset has
// such tiles: lava (MG04, flags 0x38, type 2, 250 HP/s) and its join with MG05.
struct TileDamage{
	ubyte flags;
	ubyte type;
	ubyte rate;
}
struct TerrainDamage{
	TileDamage[256] plain; // tiles that are not in a joining group
	bool[256] isJoin;
	ubyte[256] joinPattern; // the position of the tile in the list of its joining group (at most 11, otherwise 11)
	TileDamage[256] joinA,joinB; // properties of the two joined groups
	ubyte[] joinMasks; // 12 masks of 16x16
	bool any; // some tile has flag 0x10 or 0x20
	// byte 3 of the merged tile properties, for every tile: the original pathfinder's tile cost (0x470260 copies it into
	// the base of its cost map). Lava (MG04) 250, lava shore (MG12, the average of both groups, no join mask) 125, others 0.
	ubyte[256] pathCost;
}
TerrainDamage loadTerrainDamage(string directory){
	TerrainDamage result;
	ubyte[12][256] tileProperties;
	foreach(k;0..256){
		auto maptFile=buildPath(directory,format("%04d.MAPT",k));
		if(!fileExists(maptFile)) continue;
		auto data=readFile(maptFile);
		if(data.length==5476) tileProperties[k][]=data[5464..5476]; // properties after the 7 mipmap levels
	}
	ubyte[][] groups;
	for(int k=0;fileExists(buildPath(directory,format("MG%02d.MAPG",k)));k++){
		auto data=readFile(buildPath(directory,format("MG%02d.MAPG",k)));
		groups~=data.length==60?data.dup:null;
	}
	ubyte[256] tileGroup=0;
	foreach(g,group;groups){ // LAND::SetMapGroup, in the order of the groups
		if(!group) continue;
		if(group[32]==1){ // joins two other groups
			auto a=parseLE(group[0..4]),b=parseLE(group[4..8]);
			if(a<groups.length&&groups[a]&&b<groups.length&&groups[b]){
				auto pa=groups[a][48..60],pb=groups[b][48..60];
				group[48]=pa[0]|pb[0];
				group[50]=pa[2];
				group[51]=cast(ubyte)((pa[3]+pb[3])/2);
			}
		}
		foreach(tile;group[34..34+min(group[33],14)]){
			tileGroup[tile]=cast(ubyte)g;
			if(!(tileProperties[tile][0]&0x10)){
				tileProperties[tile][2]=group[50];
				tileProperties[tile][3]=group[51];
			}
			tileProperties[tile][0]|=group[48];
		}
	}
	static TileDamage damage(const(ubyte)[] properties){ return TileDamage(properties[0],properties[2],properties[3]); }
	foreach(tile;0..256) result.pathCost[tile]=tileProperties[tile][3];
	foreach(tile;0..256){
		auto g=tileGroup[tile];
		auto group=g<groups.length?groups[g]:null;
		if(group&&group[32]==1){
			auto a=parseLE(group[0..4]),b=parseLE(group[4..8]);
			if(!(a<groups.length&&groups[a]&&b<groups.length&&groups[b])) continue;
			result.isJoin[tile]=true;
			result.joinA[tile]=damage(groups[a][48..60]);
			result.joinB[tile]=damage(groups[b][48..60]);
			ubyte pattern=11;
			foreach(index,t;group[34..34+min(group[33],11)]) if(t==tile){ pattern=cast(ubyte)index; break; }
			result.joinPattern[tile]=pattern;
			if((result.joinA[tile].flags|result.joinB[tile].flags)&0x30) result.any=true;
		}else{
			result.plain[tile]=damage(tileProperties[tile]);
			if(result.plain[tile].flags&0x30) result.any=true;
		}
	}
	if(result.any){
		enum joinFile="extracted/xmenu/XMNU.WAD!/join.DATA";
		if(fileExists(fixPath(joinFile))){
			import data_: loadDATA;
			auto data=loadDATA(joinFile);
			if(data.length>=12*256) result.joinMasks=data[0..12*256];
		}
	}
	return result;
}

ScarTerrain loadScarTerrain(string directory,ubyte[][] tiles){
	ScarTerrain result;
	result.tiles=tiles;
	auto paltPath=buildPath(directory,"LAND.PALT");
	auto palt=readFile(paltPath);
	enforce(palt.length>=8+3*256,text("palette '",paltPath,"' is too small (",palt.length," bytes, expected at least ",8+3*256,")"));
	foreach(k;0..256) result.palette[k]=palt[8+3*k..8+3*(k+1)][0..3];
	result.tilePixels=new ubyte[](256*64*64);
	ubyte[256] flags=0;
	foreach(k;0..256){
		auto maptFile=buildPath(directory,format("%04d.MAPT",k));
		if(!fileExists(maptFile)) continue;
		auto data=readFile(maptFile);
		if(data.length<64*64) continue;
		result.tilePixels[64*64*k..64*64*(k+1)]=data[0..64*64];
		result.hasTile[k]=true;
		if(data.length==5476) flags[k]=data[5464]; // properties after the 7 mipmap levels
	}
	// map groups add their flags to their tiles (LAND::SetMapGroup)
	ubyte[][] groups;
	for(int k=0;fileExists(buildPath(directory,format("MG%02d.MAPG",k)));k++){
		auto data=readFile(buildPath(directory,format("MG%02d.MAPG",k)));
		groups~=data.length==60?data:null;
	}
	foreach(group;groups){
		if(!group) continue;
		ubyte groupFlags=group[48];
		if(group[32]==1){ // joins two other groups
			auto a=parseLE(group[0..4]),b=parseLE(group[4..8]);
			groupFlags=cast(ubyte)((a<groups.length&&groups[a]?groups[a][48]:0)|(b<groups.length&&groups[b]?groups[b][48]:0));
		}
		foreach(tile;group[34..34+min(group[33],14)]) flags[tile]|=groupFlags;
	}
	foreach(k;0..256) result.cannotScar[k]=!!(flags[k]&2);
	result.lut=new ubyte[](32768); // LAND::MakeScarLUT
	foreach(key;0..32768){
		int red=(key>>10)*8,green=((key>>5)&31)*8,blue=(key&31)*8;
		int best=0x100000;
		foreach(k;0..256){
			int dr=result.palette[k][0]-red,dg=result.palette[k][1]-green,db=result.palette[k][2]-blue;
			if(dr*dr+dg*dg+db*db<best){
				best=dr*dr+dg*dg+db*db;
				result.lut[key]=cast(ubyte)k;
			}
		}
	}
	return result;
}

// LAND::PrepareTileLighting. Channels at property offsets 8..10 are RGB.
// A tile can override its group. For joined groups the four corners have
// independent parents (top left, top right, bottom left, bottom right).
SuperImage prepareLandLighting(string dir,SuperImage lightMap,ubyte[][] tiles,bool[][] edges,float[][] heights) {
    alias RGB = ubyte[3];
    RGB[4][256] corners;
    enum string[12] patterns = ["0011","1100","0101","1010","1000","0100",
                                "0001","0010","0111","1011","1110","1101"];
    ubyte[][] groups;
    for (int i=0; i<256; ++i) {
        auto path=buildPath(dir,format("MG%02d.MAPG",i));
        if (!fileExists(path)) break;
        auto raw=readFile(path);
        enforce(raw.length==60,text("map group '",path,"' has invalid size ",raw.length," (expected 60 bytes)"));
        groups~=raw;
    }
    static RGB minimum(ubyte[] prop) {
        RGB value=0;
        if (prop[0]&8) value[]=prop[8..11];
        return value;
    }
    foreach (g;groups) {
        foreach (index,tile;g[34..34+min(14,g[33])]) {
            if (g[32]==1) {
                auto a=parseLE(g[0..4]), b=parseLE(g[4..8]);
                if (a>=groups.length || b>=groups.length) continue;
                foreach (k,which;patterns[min(index,11)]) {
                    auto parent=groups[which=='0'?a:b];
                    corners[tile][k]=minimum(parent[48..60]);
                }
            } else foreach (ref c;corners[tile]) c=minimum(g[48..60]);
        }
    }
    foreach (i;0..256) {
        auto file=buildPath(dir,format("%04d.MAPT",i));
        if (!fileExists(file)) continue;
        auto raw=readFile(file);
        if (raw.length>=5476 && (raw[5464]&8))
            foreach (ref c;corners[i]) c=minimum(raw[5464..5476]);
    }
    auto result=image(256,256,4);
    auto dest=result.data;
    dest[]=0;
    auto stripePath=buildPath(dir,"STRI.DATA");
    ubyte[] stripe;
    if (fileExists(stripePath)) stripe=readFile(stripePath);
    float peak=0.0f;
    foreach (y,row;heights) foreach (x,h;row) if (!edges[y][x]) peak=max(peak,h);
    auto src=lightMap.data;
    foreach (y;0..256) foreach (x;0..256) {
        if (y>=heights.length || x>=heights[y].length) continue;
        int p=4*(256*y+x);
        auto row=255-clamp(cast(int)(256.0f*heights[y][x]/(peak+0.1f)),0,255);
        if (stripe.length>=1024) foreach (c;0..3)
            src[p+c]=cast(ubyte)((src[p+c]*stripe[4*row+2-c]+127)/255);
        if (x==255 || y==255) continue;
        foreach (k,ref rgb;corners[tiles[y][x]]) {
            auto q=p+4*((k&1)+256*(k>>1));
            foreach (c;0..3) dest[q+c]=max(dest[q+c],rgb[c]);
        }
    }
    return result;
}

// The alpha channel of the light map (not used otherwise) tells the terrain shader where lava is, for its emission: 0 at
// vertices of lava tiles, 255 elsewhere. The other side of a shore tile stays dark, as in prepareLandLighting.
void setLavaMask(SuperImage lightMap,ref TerrainDamage terrainDamage,ubyte[][] tiles){
	auto data=lightMap.data;
	foreach(k;0..256*256) data[4*k+3]=255;
	int maxCost=0;
	foreach(cost;terrainDamage.pathCost) maxCost=max(maxCost,cost);
	if(!maxCost) return;
	foreach(j;0..min(256,cast(int)tiles.length)) foreach(i;0..min(256,cast(int)tiles[j].length)){
		if(terrainDamage.pathCost[tiles[j][i]]!=maxCost) continue; // (the shore: half)
		foreach(k;0..4){
			auto x=i+(k&1),y=j+(k>>1);
			if(x<256&&y<256) data[4*(256*y+x)+3]=0;
		}
	}
}

// Light of the lava on the ground around it and on what stands there. (In the original, only the tiles of the shore are lit,
// see prepareLandLighting.) For every cell:
// red: how much lava is around it (0 to 1), green: the height of that lava (mostly of the closest), from height.x (0) to height.y (1).
struct LavaGlow{
	SuperImage image; // null: there is no lava
	Vector3f color; // of the lava as it is drawn (linear), the brightest channel is 1
	Vector2f height; // lowest, highest
}
LavaGlow prepareLavaGlow(ref TerrainDamage terrainDamage,ref ScarTerrain terrain,SuperImage lightFloor,ubyte[][] tiles,bool[][] edges,float[][] heights){
	enum size=256;
	enum range=5; // in cells
	LavaGlow result;
	int maxCost=0;
	foreach(cost;terrainDamage.pathCost) maxCost=max(maxCost,cost);
	if(!maxCost) return result;
	float kernel(int dx,int dy){
		auto rest=max(0.0f,1.0f-float(dx*dx+dy*dy)/(range*range));
		return rest*rest;
	}
	float total=0.0f;
	foreach(dy;-range..range+1) foreach(dx;-range..range+1) total+=kernel(dx,dy);
	Vector3f[256] tileColors; // average color of the texture (linear)
	bool[256] hasColor=false;
	Vector3f tileColor(ubyte tile){
		if(!hasColor[tile]){
			hasColor[tile]=true;
			auto sum=Vector3f(0.0f,0.0f,0.0f);
			foreach(index;terrain.tilePixels[64*64*tile..64*64*(tile+1)])
				foreach(c;0..3) sum[c]+=(terrain.palette[index][c]/255.0f)^^2.2f;
			tileColors[tile]=sum/(64.0f*64.0f);
		}
		return tileColors[tile];
	}
	auto amounts=new float[](size*size),lavaHeights=new float[](size*size),heightWeights=new float[](size*size);
	amounts[]=0.0f;
	lavaHeights[]=0.0f;
	heightWeights[]=0.0f;
	auto color=Vector3f(0.0f,0.0f,0.0f);
	foreach(j;0..min(size,cast(int)tiles.length,cast(int)heights.length-1)){
		foreach(i;0..min(size,cast(int)tiles[j].length,cast(int)heights[j].length-1)){
			auto tile=tiles[j][i];
			auto amount=float(terrainDamage.pathCost[tile])/maxCost;
			if(amount==0.0f) continue;
			int corners=0;
			float height=0.0f;
			foreach(k;0..4) if(!edges[j+(k>>1)][i+(k&1)]){
				corners++;
				height+=heights[j+(k>>1)][i+(k&1)];
			}
			if(corners<3) continue; // no ground
			height/=corners;
			auto lava=tileColor(tile);
			foreach(c;0..3) color[c]+=amount*lava[c]*lightFloor.data[4*(size*j+i)+c]/255.0f;
			foreach(y;max(0,j-range)..min(size,j+range+1)){
				foreach(x;max(0,i-range)..min(size,i+range+1)){
					auto weight=amount*kernel(x-i,y-j);
					amounts[size*y+x]+=weight;
					// on a slope, the average of all lava in the range would be far below what stands at the top
					auto distance=1.0f+(x-i)*(x-i)+(y-j)*(y-j);
					auto heightWeight=weight/(distance*distance);
					lavaHeights[size*y+x]+=heightWeight*height;
					heightWeights[size*y+x]+=heightWeight;
				}
			}
		}
	}
	auto brightest=max(color.x,color.y,color.z);
	if(brightest<=0.0f) return result;
	result.color=color/brightest;
	auto lowest=float.infinity,highest=-float.infinity;
	foreach(k,weight;heightWeights) if(weight>0.0f){
		lavaHeights[k]/=weight;
		lowest=min(lowest,lavaHeights[k]);
		highest=max(highest,lavaHeights[k]);
	}
	result.height=Vector2f(lowest,highest);
	result.image=image(size,size,4);
	auto data=result.image.data;
	data[]=0;
	foreach(k,amount;amounts){
		auto rest=1.0f-min(1.0f,amount/total);
		data[4*k]=cast(ubyte)(255.0f*(1.0f-rest*rest)+0.5f); // (narrow lava also gives light: the shore of a lake 3/4)
		if(heightWeights[k]>0.0f&&highest>lowest) data[4*k+1]=cast(ubyte)(255.0f*(lavaHeights[k]-lowest)/(highest-lowest)+0.5f);
		data[4*k+3]=255;
	}
	return result;
}

SuperImage loadLMap(string filename){
	enforce(filename.endsWith(".LMAP"),text("not an LMAP file: ",filename));
	auto img=image(256,256,4);
	auto idata=img.data,data=readFile(filename);
	enforce(idata.length==data.length,text("light map '",filename,"' has invalid size (expected ",idata.length," bytes, got ",data.length,")"));
	img.data[]=data[];
	return img;
}

SuperImage[] loadDTs(string directory){
	auto r=iota(0,100).until!(i=>!fileExists(buildPath(directory,format("DT%02d.TXTR",i)))).map!(i=>loadTXTR(buildPath(directory,format("DT%02d.TXTR",i)))).array;
	foreach(ref img;r){
		enforce(img.width==r[0].width&&img.height==r[0].height,text("the detail textures in '",directory,"' have different sizes (",r[0].width,"x",r[0].height," and ",img.width,"x",img.height,")"));
		foreach(j;0..img.width){ // (replaced textures can be larger than 256x256)
			foreach(i;0..img.height){
				img[j,i]=Color4f(img[j,i].r,img[j,i].g,img[j,i].b,img[j,i].b);
			}
		}
	}
	return r;
}

SuperImage[] loadMAPTs(string directory){
	auto palFile=buildPath(directory, "LAND.PALT");
	auto palt=readFile(palFile);
	enforce(palt.length>=8+3*256,text("palette '",palFile,"' is too small (",palt.length," bytes)"));
	palt=palt[8..8+3*256]; // header bytes (TODO: figure out what they mean)
	return iota(0,256).map!((i){
			auto maptFile=buildPath(directory,format("%04d.MAPT",i));
			auto img=image(64,64);
			if(!fileExists(maptFile)) return img;
			auto data=readFile(maptFile);
			enforce(data.length>=64*64,text("tile texture '",maptFile,"' is too small (",data.length," bytes, need at least ",64*64,")"));
			foreach(y;0..64){
				foreach(x;0..64){
					uint ccol=data[64*y+x];
					img[x,y]=Color4f(Color4(palt[3*ccol],palt[3*ccol+1],palt[3*ccol+2]));
				}
			}
			return img;
		}).array;
}

int di(int k)@nogc{ return k==1||k==2; }
int dj(int k)@nogc{ return k==2||k==3; }
void getFaces(O)(bool[][] edges,int j,int i,O o){
	if(!edges[j][i]){
		if(!edges[j+1][i+1]&&!edges[j][i+1]) o.put([0,1,2]);
	}else if(!edges[j][i+1]&&!edges[j+1][i+1]&&!edges[j+1][i]) o.put([1,2,3]);
	if(!edges[j+1][i+1]){
		if(!edges[j][i]&&!edges[j+1][i]) o.put([2,3,0]);
	}else if(!edges[j][i]&&!edges[j][i+1]&&!edges[j+1][i]) o.put([0,1,3]);
}
Vector3f getVertex(int n,int m,float[][] heights,int j,int i){ return Vector3f(10*i,10*j,heights[j][i]); }
Vector2f getVertex2D(int n,int m,int j,int i){ return Vector2f(10*i,10*j); }

Vector3f[][] generateNormals(int n,int m,bool[][] edges, float[][] heights){
	auto normals=new Vector3f[][](n,m);
	foreach(j;0..n) normals[j][]=Vector3f(0,0,0);
	foreach(j;0..n-1){
		foreach(i;0..m-1){
			struct ProcessFaces{
				void put(uint[3] f){
					Vector3f[3] v;
					foreach(k;0..3){
						v[k]=getVertex(n,m,heights,j+dj(f[k]),i+di(f[k]));
					}
					Vector3f p=cross(v[1]-v[0],v[2]-v[0]);
					foreach(k;0..3){
						normals[j+dj(f[k])][i+di(f[k])]+=p;
					}
				}
			}
			getFaces(edges,j,i,ProcessFaces());
		}
	}
	foreach(j;0..n)
		foreach(i;0..m)
			normals[j][i]=normals[j][i].normalized;
	return normals;
}

Vector3f computeVertexNormal(int n,int m,bool[][] edges,float[][] heights,int j,int i){
	Vector3f normal=Vector3f(0,0,0);
	foreach(tj;max(0,j-1)..min(n-1,j+1)){
		foreach(ti;max(0,i-1)..min(m-1,i+1)){
			struct ProcessFaces{
				void put(uint[3] f){
					Vector3f[3] v;
					foreach(k;0..3)
						v[k]=getVertex(n,m,heights,tj+dj(f[k]),ti+di(f[k]));
					Vector3f p=cross(v[1]-v[0],v[2]-v[0]);
					foreach(k;0..3)
						if(tj+dj(f[k])==j&&ti+di(f[k])==i)
							normal+=p;
				}
			}
			getFaces(edges,tj,ti,ProcessFaces());
		}
	}
	if(normal.lengthsqr==0.0f) return Vector3f(0.0f,0.0f,1.0f);
	return normal.normalized;
}

bool edgeWallExists(int n,int m,bool[][] edges,int j,int i,int slot)@nogc{
	final switch(slot){
		case 0: return (!j||edges[j-1][i]&&edges[j-1][i+1])&&!edges[j][i]&&!edges[j][i+1]&&(!edges[j+1][i]||!edges[j+1][i+1]);
		case 1: return (j+1==n-1||edges[j+2][i+1]&&edges[j+2][i])&&!edges[j+1][i+1]&&!edges[j+1][i]&&(!edges[j][i]||!edges[j][i+1]);
		case 2: return (!i||edges[j+1][i-1]&&edges[j][i-1])&&!edges[j+1][i]&&!edges[j][i]&&(!edges[j+1][i+1]||!edges[j][i+1]);
		case 3: return (i+1==m-1||edges[j][i+2]&&edges[j+1][i+2])&&!edges[j][i+1]&&!edges[j+1][i+1]&&(!edges[j][i]||!edges[j+1][i]);
		case 4: return edges[j][i+1]&&!edges[j][i]&&!edges[j+1][i+1]&&!edges[j+1][i];
		case 5: return edges[j+1][i+1]&&!edges[j][i+1]&&!edges[j+1][i]&&!edges[j][i];
		case 6: return edges[j+1][i]&&!edges[j+1][i+1]&&!edges[j][i]&&!edges[j][i+1];
		case 7: return edges[j][i]&&!edges[j+1][i]&&!edges[j][i+1]&&!edges[j+1][i+1];
	}
}
void appendEdgeWall(V,N,C,T,F)(int n,int m,bool[][] edges,float[][] heights,int j,int i,int slot,
                    ref V edgeVertices,ref N edgeNormals,ref C edgeCoords,ref T edgeTexcoords,ref F edgeFaces){
	if(!edgeWallExists(n,m,edges,j,i,slot)) return;
	int x1,y1,x2,y2;
	final switch(slot){
		case 0: x1=i;   y1=j;   x2=i+1; y2=j;   break;
		case 1: x1=i+1; y1=j+1; x2=i;   y2=j+1; break;
		case 2: x1=i;   y1=j+1; x2=i;   y2=j;   break;
		case 3: x1=i+1; y1=j;   x2=i+1; y2=j+1; break;
		case 4: x1=i;   y1=j;   x2=i+1; y2=j+1; break;
		case 5: x1=i+1; y1=j;   x2=i;   y2=j+1; break;
		case 6: x1=i+1; y1=j+1; x2=i;   y2=j;   break;
		case 7: x1=i;   y1=j+1; x2=i+1; y2=j;   break;
	}
	Vector3f getVertex(int j,int i){ return .getVertex(n,m,heights,j,i); }
	auto off=to!uint(edgeVertices.length);
	edgeVertices~=getVertex(y1,x1);
	edgeVertices~=getVertex(y2,x2);
	edgeVertices~=getVertex(y2,x2)+Vector3f(0,0,-mapDepth);
	edgeVertices~=getVertex(y1,x1)+Vector3f(0,0,-mapDepth);
	auto normal=cross(edgeVertices[off+2]-edgeVertices[off+3],edgeVertices[off+1]-edgeVertices[off+3]);
	foreach(k;0..4) edgeNormals~=normal.normalized;
	edgeCoords~=Vector2f(x1,y1)/256.0;
	edgeCoords~=Vector2f(x2,y2)/256.0;
	edgeCoords~=Vector2f(x2,y2)/256.0;
	edgeCoords~=Vector2f(x1,y1)/256.0;
	edgeTexcoords~=Vector2f(0,0);
	edgeTexcoords~=Vector2f(1,0);
	edgeTexcoords~=Vector2f(1,1);
	edgeTexcoords~=Vector2f(0,1);
	uint[3] f0=[off+0,off+2,off+1],f1=[off+2,off+0,off+3];
	edgeFaces~=f0;
	edgeFaces~=f1;
}

Tuple!(uint[],uint[]) getVertexAndFaceCount(int n,int m,bool[][] edges,ubyte[][] tiles,bool addBottom=false){
	auto numVertices=new uint[](257);
	auto numFaces=new uint[](257);
	foreach(j;0..n-1){
		foreach(i;0..m-1){
			auto t=tiles[j][i];
			int faces=0;
			struct FaceCounter{
				void put(uint[3]){
					faces++;
				}
			}
			getFaces(edges,j,i,FaceCounter());
			if(faces){
				numVertices[t]+=4;
				numFaces[t]+=faces;
				if(addBottom){
					numVertices[bottomIndex]+=4;
					numFaces[bottomIndex]+=faces;
				}
			}
		}
	}
	return tuple(numVertices,numFaces);
}

// The tiles are in one mesh with texture layers per vertex (TerrainMesh.layers: tile texture, scar slot -1, detail
// layer from detailLayers, see TerrainBackend2); meshes[t] is that mesh for each texture t of a tile with faces.
B.TerrainMesh[] createMeshes(B)(bool[][] edges, float[][] heights, ubyte[][] tiles, int[] detailLayers, bool addBottom, ref TerrainTileMeshInfo[] tileMeshInfos, ref EdgeWallSlotInfo[] edgeWallSlots){
	//foreach(e;edges) e[]=false;
	auto n=to!int(edges.length);
	enforce(n>=2,text("terrain mesh grid needs at least 2 rows, got ",n));
	auto m=to!int(edges[0].length);
	enforce(m>=2,text("terrain mesh grid needs at least 2 columns, got ",m));
	enforce(heights.length==n,text("terrain mesh height rows ",heights.length," do not match edge rows ",n));
	enforce(edges.all!(x=>x.length==m),"terrain edge rows have inconsistent lengths");
	enforce(heights.all!(x=>x.length==m),"terrain height rows have inconsistent lengths");
	enforce(tiles.length>=n,text("terrain tile rows ",tiles.length," fewer than mesh rows ",n));
	foreach(j;0..n) enforce(tiles[j].length>=m,text("terrain tile row ",j," shorter than mesh columns ",m));
	tileMeshInfos.length=(n-1)*(m-1);
	edgeWallSlots.length=(n-1)*(m-1);
	Vector3f getVertex(int j,int i){ return .getVertex(n,m,heights,j,i); }
	void getFaces(O)(int j,int i,O o){ .getFaces(edges,j,i,o); }
	auto normals=generateNormals(n,m,edges,heights);
	auto numVerticesNumFaces=getVertexAndFaceCount(n,m,edges,tiles,addBottom);
	auto numVertices=numVerticesNumFaces[0], numFaces=numVerticesNumFaces[1];
	auto curVertex=new uint[](numMapMeshes-1);
	auto curFace=new uint[](numMapMeshes-1);
	auto meshes=new B.TerrainMesh[](numMapMeshes);
	uint numTileVertices=0,numTileFaces=0;
	foreach(t;0..numMapTextures){
		numTileVertices+=numVertices[t];
		numTileFaces+=numFaces[t];
	}
	auto tileMesh=numTileFaces?B.makeTerrainMesh(numTileVertices,numTileFaces,true):null;
	uint tileVertex=0,tileFace=0; // (in tileMesh)
	foreach(j;0..n-1){
		foreach(i;0..m-1){
			auto t=tiles[j][i];
			if(!meshes[t]){
				if(!numFaces[t]) continue;
				meshes[t]=tileMesh;
			}
			if(!meshes[bottomIndex])
				meshes[bottomIndex]=B.makeTerrainMesh(numVertices[bottomIndex], numFaces[bottomIndex]);
			int faces=0;
			struct FaceCounter2{
				void put(uint[3]){
					faces++;
				}
			}
			getFaces(j,i,FaceCounter2());
			if(!faces) continue;
			auto tileMeshInfo=&tileMeshInfos[j*(m-1)+i];
			tileMeshInfo.vertexOffset=tileVertex;
			tileMeshInfo.faceOffset=tileFace;
			tileMeshInfo.numFaces=cast(ubyte)faces;
			if(addBottom){
				tileMeshInfo.bottomVertexOffset=curVertex[bottomIndex];
				tileMeshInfo.bottomFaceOffset=curFace[bottomIndex];
			}
			foreach(k;0..4){
				tileMesh.vertices[tileVertex+k]=getVertex(j+dj(k),i+di(k));
				tileMesh.normals[tileVertex+k]=normals[j+dj(k)][i+di(k)];
				tileMesh.coords[tileVertex+k]=Vector2f(i+di(k),j+dj(k))/256.0f;
				tileMesh.texcoords[tileVertex+k]=Vector2f(di(k),dj(k));
				tileMesh.layers[tileVertex+k]=Vector3f(t,-1,detailLayers[t]);
				if(addBottom){
					meshes[bottomIndex].vertices[curVertex[bottomIndex]+k]=getVertex(j+dj(k),i+di(k))+Vector3f(0,0,-mapDepth);
					meshes[bottomIndex].normals[curVertex[bottomIndex]+k]=-normals[j+dj(k)][i+di(k)];
					meshes[bottomIndex].coords[curVertex[bottomIndex]+k]=Vector2f(i+di(k),j+dj(k))/256.0f;
					meshes[bottomIndex].texcoords[curVertex[bottomIndex]+k]=Vector2f(di(k),1);
				}
			}
			struct ProcessFaces2{
				void put(uint[3] f){
					tileMesh.indices[tileFace++]=[tileVertex+f[0],tileVertex+f[1],tileVertex+f[2]];
					if(addBottom){
						meshes[bottomIndex].indices[curFace[bottomIndex]++]=[curVertex[bottomIndex]+f[0],curVertex[bottomIndex]+f[2],curVertex[bottomIndex]+f[1]];
					}
				}
			}
			getFaces(j,i,ProcessFaces2());
			tileVertex+=4;
			if(addBottom) curVertex[bottomIndex]+=4;
		}
	}
	assert(tileVertex==numTileVertices && tileFace==numTileFaces);
	assert(curVertex[bottomIndex]==numVertices[bottomIndex] && curFace[bottomIndex]==numFaces[bottomIndex]);
	Vector3f[] edgeVertices;
	Vector3f[] edgeNormals;
	Vector2f[] edgeCoords;
	Vector2f[] edgeTexcoords;
	uint[3][] edgeFaces;
	foreach(j;0..n-1){
		foreach(i;0..m-1){
			foreach(slot;0..8){
				auto faceOffset=to!uint(edgeFaces.length);
				appendEdgeWall(n,m,edges,heights,j,i,slot,edgeVertices,edgeNormals,edgeCoords,edgeTexcoords,edgeFaces);
				if(edgeFaces.length>faceOffset)
					edgeWallSlots[j*(m-1)+i].faceOffsets[slot]=faceOffset;
			}
		}
	}
	meshes[edgeIndex]=B.makeTerrainMesh(edgeVertices.length,edgeFaces.length);
	meshes[edgeIndex].vertices[]=edgeVertices[];
	meshes[edgeIndex].normals[]=edgeNormals[];
	meshes[edgeIndex].coords[]=edgeCoords[];
	meshes[edgeIndex].texcoords[]=edgeTexcoords[];
	meshes[edgeIndex].indices[]=edgeFaces[];
	foreach(mesh;meshes){
		if(!mesh) continue;
		B.finalizeTerrainMesh(mesh);
	}
	return meshes;
}

// The whole terrain in one mesh for the shadow pass, which needs neither the textures nor the scars: one draw call
// instead of one per texture and scarred cell. The vertices of the height map (positions and the coordinates of the
// terrain displacement, as in the other meshes) and the faces of each tile with faces, in as many slots as the other
// meshes have for it (TerrainTileMeshInfo.numFaces, degenerate when it has fewer), patched with the other meshes when
// edges change (SacMap.updateEdgeMeshes). The bottom and the edge walls are not included.
B.TerrainMesh createShadowMesh(B)(bool[][] edges,float[][] heights,TerrainTileMeshInfo[] tileMeshInfos){
	auto n=to!int(edges.length),m=to!int(edges[0].length);
	uint numSlots=0;
	foreach(ref info;tileMeshInfos){
		if(!info.numFaces) continue;
		info.shadowFaceOffset=numSlots;
		numSlots+=info.numFaces;
	}
	auto mesh=B.makeTerrainMesh(n*m,numSlots);
	foreach(j;0..n){
		foreach(i;0..m){
			auto vertex=j*m+i;
			mesh.vertices[vertex]=getVertex(n,m,heights,j,i);
			mesh.normals[vertex]=Vector3f(0,0,1);
			mesh.coords[vertex]=Vector2f(i,j)/256.0f;
			mesh.texcoords[vertex]=Vector2f(0,0);
		}
	}
	uint[3][2] faces;
	int numFaces=0;
	struct CollectFaces{
		void put(uint[3] face){
			if(numFaces<faces.length) faces[numFaces++]=face;
		}
	}
	foreach(j;0..n-1){
		foreach(i;0..m-1){
			auto info=tileMeshInfos[j*(m-1)+i];
			if(!info.numFaces) continue;
			numFaces=0;
			getFaces(edges,j,i,CollectFaces());
			setShadowMeshFaces(mesh,m,j,i,info,faces[0..numFaces]);
		}
	}
	B.finalizeTerrainMesh(mesh);
	return mesh;
}
// the faces of a tile in its slots of the shadow mesh (corners as in getFaces)
void setShadowMeshFaces(M)(M mesh,int m,int j,int i,TerrainTileMeshInfo info,uint[3][] faces){
	uint vertex(uint corner){ return (j+dj(corner))*m+(i+di(corner)); }
	foreach(k;0..info.numFaces){
		auto offset=info.shadowFaceOffset+k;
		if(k<faces.length) mesh.indices[offset]=[vertex(faces[k][0]),vertex(faces[k][1]),vertex(faces[k][2])];
		else mesh.indices[offset]=[0,0,0];
	}
}

B.MinimapMesh[] createMinimapMeshes(B)(bool[][] edges, ubyte[][] tiles, ref MinimapTileMeshInfo[] tileMeshInfos){
	//foreach(e;edges) e[]=false;
	auto n=to!int(edges.length);
	enforce(n>=2,text("minimap grid needs at least 2 rows, got ",n));
	auto m=to!int(edges[0].length);
	enforce(m>=2,text("minimap grid needs at least 2 columns, got ",m));
	enforce(edges.all!(x=>x.length==m),"minimap edge rows have inconsistent lengths");
	enforce(tiles.length>=n,text("minimap tile rows ",tiles.length," fewer than grid rows ",n));
	foreach(j;0..n) enforce(tiles[j].length>=m,text("minimap tile row ",j," shorter than grid columns ",m));
	tileMeshInfos.length=(n-1)*(m-1);
	Vector2f getVertex(int j,int i){ return .getVertex2D(n,m,j,i); }
	void getFaces(O)(int j,int i,O o){ .getFaces(edges,j,i,o); }
	auto numVerticesNumFaces=getVertexAndFaceCount(n,m,edges,tiles); // TODO: share with createMeshes?
	auto numVertices=numVerticesNumFaces[0], numFaces=numVerticesNumFaces[1];
	auto curVertex=new uint[](numMapMeshes-1);
	auto curFace=new uint[](numMapMeshes-1);
	auto meshes=new B.MinimapMesh[](numMapMeshes);
	foreach(j;0..n-1){
		foreach(i;0..m-1){
			auto t=tiles[j][i];
			if(!meshes[t]){
				if(!numFaces[t]) continue;
				meshes[t]=B.makeMinimapMesh(numVertices[t], numFaces[t]);
			}
			int faces=0;
			struct FaceCounter2{
				void put(uint[3]){
					faces++;
				}
			}
			getFaces(j,i,FaceCounter2());
			if(!faces) continue;
			auto tileMeshInfo=&tileMeshInfos[j*(m-1)+i];
			tileMeshInfo.vertexOffset=curVertex[t];
			tileMeshInfo.faceOffset=curFace[t];
			tileMeshInfo.numFaces=cast(ubyte)faces;
			foreach(k;0..4){
				meshes[t].vertices[curVertex[t]+k]=getVertex(j+dj(k),i+di(k));
				meshes[t].texcoords[curVertex[t]+k]=Vector2f(di(k),dj(k));
			}
			struct ProcessFaces2{
				void put(uint[3] f){
					meshes[t].indices[curFace[t]++]=[curVertex[t]+f[0],curVertex[t]+f[1],curVertex[t]+f[2]];
				}
			}
			getFaces(j,i,ProcessFaces2());
			curVertex[t]+=4;
		}
	}
	assert(curVertex==numVertices && curFace==numFaces);
	foreach(mesh;meshes){
		if(!mesh) continue;
		B.finalizeMinimapMesh(mesh);
	}
	return meshes;
}
