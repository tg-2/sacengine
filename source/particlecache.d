// Particles of the emitters drawn on the GPU (renderer only, the game state is unchanged).
// Each emission (one call of a particle function at one frame) is generated once, when it first needs to be drawn,
// and stored in an instance buffer of its particle group. The vertex shader (ParticleInstancedBackend in dagon)
// computes position, size, transparency and animation frame of each particle at the current frame.
// Every frame the cache is compared with the emitters of the game state: emissions that are gone or dead are freed and
// missing ones are generated, so rewinds and replaced game states just work.
// Particles that bump off the ground get their positions from a transform feedback pass (ParticleBounceProgram in
// dagon), with the terrain histories of their emitters and the map uploaded here.
module particlecache;

import std.algorithm: min, max, swap, sort;
import std.typecons: tuple, Tuple;
import core.lifetime: move;
import dlib.math;
import util;
import state, sacobject, sacmap;

// Map heights and the current edges on the GPU (ParticleBounceProgram, WidgetPlacementProgram):
// entry j*columns+i: height, edge (1 or 0) of vertex (i,j). Uploaded when the map or its edges change.
struct TerrainMapTable(B){
	B.ParticleTable table;
	SacMap!B map;
	int columns,rows;
	Array!float values;
	void update(SacMap!B newMap){
		if(!table) table=B.makeParticleTable();
		auto heights=newMap.heights, edges=newMap.edges;
		bool changed=newMap !is map||rows!=heights.length||columns!=(heights.length?heights[0].length:0);
		if(!changed){
			outer: foreach(j;0..rows) foreach(i;0..columns){
				auto edge=j<edges.length&&i<edges[j].length&&edges[j][i];
				if(values[4*(j*columns+i)+1]!=(edge?1.0f:0.0f)){ changed=true; break outer; }
			}
		}
		if(!changed) return;
		map=newMap;
		rows=cast(int)heights.length;
		columns=rows?cast(int)heights[0].length:0;
		values.length=0;
		foreach(j;0..rows) foreach(i;0..columns){
			auto edge=j<edges.length&&i<edges[j].length&&edges[j][i];
			values~=heights[j][i]; values~=edge?1.0f:0.0f; values~=0.0f; values~=0.0f;
		}
		if(!values.length) foreach(k;0..4) values~=0.0f;
		table.set(values.data);
	}
}

struct ParticleCache(B){
	// a run of the state (EmissionRun) with the births that are generated
	static struct Run{
		int serial,birth;
		ubyte[maxParticleArgsSize] args;
		int lo=0,hi=-1; // generated births [lo,hi]
		int maxLifetime=0; // of the particles of the run
		Array!int batches; // batch of birth lo+k
	}
	static struct Emitter{
		int id,function_,phase;
		uint seed;
		int terrainSlot=-1; // terrain history on the GPU (particles that bump off the ground)
		Array!Run runs; // ordered by serial, as in the state
	}
	static struct Batch{
		int start,count; // slots [start,start+count) of Group.instances, count -1: unused entry
	}
	static struct Group{
		bool prepared=false;
		float gravity;
		int framesPerMesh,numMeshes;
		Vector4f quad;
		B.ParticleInstanceBuffer buffer;
		B.ParticleTable curves,atlas;
		int numCurves=0;
		Array!(B.ParticleInstance) instances;
		size_t dirtyLo=size_t.max,dirtyHi=0;
		int dead=0; // freed slots in instances
		Array!Batch batches;
		Array!int freeBatches;
		Array!Emitter emitters; // sorted by id, as in the state
	}
	Array!Group groups; // indexed by particle group
	int lastFrame=int.min;

	// base objects of relative particles: positions and rotations uploaded every frame
	static struct Base{ int id; int refs; }
	Array!Base bases;
	Array!int freeBases;
	int lastBaseId=0,lastBaseIndex=-1;
	B.ParticleTable basesTable;
	Array!float baseValues;

	// terrain histories of emitters of particles that bump off the ground (ParticleBounceProgram)
	static struct TerrainRun{
		int frame; // first frame of the recorded terrain
		int offset; // in terrainValues (entries)
	}
	static struct TerrainSlot{
		bool used=false;
		int i0,j0,width,height; // recorded vertices
		float maxGround;
		Array!TerrainRun runs; // ordered by frame
	}
	Array!TerrainSlot terrainSlots;
	Array!int freeTerrainSlots;
	Array!float terrainValues; // entry: displacement, edge, 0, 0
	size_t terrainDirtyLo=size_t.max,terrainDirtyHi=0;
	size_t terrainDead=0; // entries of terrainValues that are not used any more
	B.ParticleTable terrainTable,slotsTable,runsTable;
	Array!float slotValues,runValues;
	TerrainMapTable!B mapTable;
	bool bounces=false; // some particles bump off the ground

	// scratch
	Array!TerrainRun terrainRunScratch;
	Array!Emitter emitterScratch;
	Array!Run runScratch;
	Array!(B.ParticleInstance) generated;
	Array!int order;
	Array!float curveValues;

	// whether the particles of a group bump off the ground (their positions are computed in a transform feedback pass)
	static bool bumpsOffGround(int group){
		return SacParticle!B.bumpsOffGround(particleTypeOfGroup(group));
	}

	// bring the cache in line with the emitters of the state and upload the changes
	void update(ObjectState!B state){
		auto stateGroups=&state.obj.opaqueObjects.particleEmitters.groups;
		if(groups.length<stateGroups.length) groups.length=stateGroups.length;
		// Freed particles that were dead or not born yet stay in the instance buffer until it is compacted. If the frame
		// goes back they could be drawn again, so then the buffers are compacted right away.
		bool rewound=state.frame<lastFrame;
		lastFrame=state.frame;
		foreach(g;0..cast(int)groups.length){
			ParticleEmitter!B[] stateEmitters=g<stateGroups.length?(*stateGroups)[g].data:null;
			auto group=&groups[g];
			if(!stateEmitters.length&&!group.emitters.length&&!group.instances.length) continue;
			if(!group.prepared) prepare(*group,g,state);
			syncGroup(*group,stateEmitters,state,bumpsOffGround(g));
			compact(*group,rewound);
			if(group.dirtyLo<group.dirtyHi){
				if(!group.buffer) group.buffer=B.makeParticleInstanceBuffer();
				group.buffer.upload(group.instances.data,group.dirtyLo,min(group.dirtyHi,group.instances.length));
				group.dirtyLo=size_t.max; group.dirtyHi=0;
			}
		}
		updateBases(state);
		updateTerrain(state);
	}
	bool hasInstances(int group){ return group<groups.length&&groups[group].instances.length; }
	// draw the particles of a group with the material of its particle type
	void draw(int g,B.Material material,int now,int renderSide,B.RenderContext rc){
		auto group=&groups[g];
		auto count=cast(int)group.instances.length;
		bool bounced=bounces&&bumpsOffGround(g);
		if(bounced) B.computeParticleBounces(group.buffer,count,now,group.gravity,mapTable.table,mapTable.columns,mapTable.rows,mapTable.map.n,mapTable.map.m,slotsTable,runsTable,terrainTable);
		B.drawParticleInstances(material,group.buffer,count,now,renderSide,group.gravity,group.framesPerMesh,group.numMeshes,
		                        group.quad,group.curves,group.atlas,basesTable,bounced,rc);
	}

private:
	void prepare(ref Group group,int g,ObjectState!B state){
		auto sacParticle=particleOfGroup(state,g);
		group.gravity=sacParticle.gravity?15.0f/updateFPS:0.0f; // change of velocity.z per frame, as in eachEmitterParticle
		group.framesPerMesh=updateAnimFactor*sacParticle.delay;
		auto meshes=sacParticle.meshes;
		group.numMeshes=cast(int)meshes.length;
		// sprites from makeSpriteMeshes: corners 0 and 2 give the quad and the texture coordinates
		group.quad=Vector4f(meshes[0].vertices[0].x,meshes[0].vertices[0].y,meshes[0].vertices[2].x,meshes[0].vertices[2].y);
		curveValues.length=0;
		foreach(mesh;meshes){
			curveValues~=mesh.texcoords[0].x; curveValues~=mesh.texcoords[0].y;
			curveValues~=mesh.texcoords[2].x; curveValues~=mesh.texcoords[2].y;
		}
		group.atlas=B.makeParticleTable();
		group.atlas.set(curveValues.data);
		group.curves=B.makeParticleTable();
		setCurves(group,sacParticle,64);
		group.prepared=true;
	}
	// scale factor and alpha for each remaining lifetime in [0,n)
	void setCurves(ref Group group,SacParticle!B sacParticle,int n){
		curveValues.length=0;
		foreach(l;0..n){
			curveValues~=sacParticle.getScale(l); curveValues~=sacParticle.getAlpha(l);
			curveValues~=0.0f; curveValues~=0.0f;
		}
		group.curves.set(curveValues.data);
		group.numCurves=n;
	}

	void syncGroup(ref Group group,ParticleEmitter!B[] stateEmitters,ObjectState!B state,bool bump){
		emitterScratch.length=0;
		size_t c=0;
		foreach(ref se;stateEmitters){
			while(c<group.emitters.length&&group.emitters[c].id<se.id) freeEmitter(group,group.emitters[c++],state.frame);
			if(c<group.emitters.length&&group.emitters[c].id==se.id){
				auto ce=&group.emitters[c++];
				if(ce.function_==se.function_&&ce.seed==se.seed&&ce.phase==se.phase&&sameTerrain(*ce,se,bump)){
					emitterScratch~=move(*ce);
					if(emitterScratch.back.terrainSlot!=-1) syncTerrain(terrainSlots[emitterScratch.back.terrainSlot],se);
					syncEmitter(group,emitterScratch.back,se,state);
					continue;
				}
				freeEmitter(group,*ce,state.frame);
			}
			Emitter e;
			e.id=se.id; e.function_=se.function_; e.seed=se.seed; e.phase=se.phase;
			if(bump&&se.tracksTerrain){
				e.terrainSlot=allocateTerrainSlot(se);
				syncTerrain(terrainSlots[e.terrainSlot],se);
			}
			emitterScratch~=move(e);
			syncEmitter(group,emitterScratch.back,se,state);
		}
		while(c<group.emitters.length) freeEmitter(group,group.emitters[c++],state.frame);
		swap(group.emitters,emitterScratch);
		emitterScratch.length=0;
	}
	// whether the terrain slot of a cached emitter fits the emitter of the state (after a rollback, e.g. a late command in
	// multiplayer, an emitter with the same id, function, seed and phase can record a different terrain rectangle)
	bool sameTerrain(ref Emitter e,ref ParticleEmitter!B se,bool bump){
		if(!(bump&&se.tracksTerrain)) return e.terrainSlot==-1;
		if(e.terrainSlot==-1) return false;
		auto slot=&terrainSlots[e.terrainSlot];
		return slot.i0==se.terrainI&&slot.j0==se.terrainJ&&slot.width==se.terrainWidth&&slot.height==se.terrainHeight;
	}
	void freeEmitter(ref Group group,ref Emitter emitter,int now){
		foreach(ref run;emitter.runs.data) freeRun(group,run,now);
		emitter.runs.length=0;
		if(emitter.terrainSlot!=-1){
			freeTerrainSlot(emitter.terrainSlot);
			emitter.terrainSlot=-1;
		}
	}

	void syncEmitter(ref Group group,ref Emitter ce,ref ParticleEmitter!B se,ObjectState!B state){
		runScratch.length=0;
		size_t c=0;
		foreach(r;0..se.emissions.length){
			auto sr=&se.emissions[r];
			while(c<ce.runs.length&&ce.runs[c].serial<sr.serial) freeRun(group,ce.runs[c++],state.frame);
			if(c<ce.runs.length&&ce.runs[c].serial==sr.serial){
				auto cr=&ce.runs[c++];
				if(cr.birth==sr.birth&&cr.args==sr.args){
					runScratch~=move(*cr);
					syncRun(group,ce,runScratch.back,se,*sr,state);
					continue;
				}
				freeRun(group,*cr,state.frame);
			}
			Run run;
			run.serial=sr.serial; run.birth=sr.birth; run.args=sr.args;
			runScratch~=move(run);
			syncRun(group,ce,runScratch.back,se,*sr,state);
		}
		while(c<ce.runs.length) freeRun(group,ce.runs[c++],state.frame);
		swap(ce.runs,runScratch);
		runScratch.length=0;
	}
	// particles that are dead or not born yet at frame now are not drawn by the shader anyway, the others are hidden
	void freeRun(ref Group group,ref Run run,int now){
		bool visible=run.lo<=run.hi&&run.lo<=now&&now<=run.hi+run.maxLifetime;
		foreach(batch;run.batches.data) freeBatch(group,batch,visible);
		run.batches.length=0;
		run.lo=0; run.hi=-1;
	}

	// generate the births of the run that can have live particles, free the others
	void syncRun(ref Group group,ref Emitter ce,ref Run run,ref ParticleEmitter!B se,ref EmissionRun sr,ObjectState!B state){
		auto now=state.frame;
		run.maxLifetime=max(run.maxLifetime,sr.maxLifetime);
		// births before lo are dead and births after hi are not born yet: the shader does not draw them
		int lo=max(sr.birth,now-sr.maxLifetime), hi=min(sr.birth+sr.count-1,now);
		if(lo>hi||run.lo>run.hi||run.hi<lo||run.lo>hi){
			foreach(batch;run.batches.data) freeBatch(group,batch,false);
			run.batches.length=0;
			run.lo=0; run.hi=-1;
		}else{
			auto dropFront=max(0,lo-run.lo), dropBack=max(0,run.hi-hi);
			auto batches=run.batches.data;
			foreach(k;0..dropFront) freeBatch(group,batches[k],false);
			foreach(k;batches.length-dropBack..batches.length) freeBatch(group,batches[k],false);
			if(dropFront) foreach(k;0..batches.length-dropFront-dropBack) batches[k]=batches[k+dropFront];
			run.batches.length=batches.length-dropFront-dropBack;
			run.lo+=dropFront; run.hi-=dropBack;
		}
		if(lo>hi) return;
		if(run.lo>run.hi){
			foreach(b;lo..hi+1) run.batches~=generate(group,ce,se,sr,b,state);
			run.lo=lo; run.hi=hi;
			return;
		}
		if(lo<run.lo){ // earlier births are needed again (rewind)
			order.length=0;
			foreach(b;lo..run.lo) order~=generate(group,ce,se,sr,b,state);
			foreach(batch;run.batches.data) order~=batch;
			swap(run.batches,order);
			order.length=0;
			run.lo=lo;
		}
		foreach(b;run.hi+1..hi+1) run.batches~=generate(group,ce,se,sr,b,state);
		run.hi=max(run.hi,hi);
	}

	// the particles of one emission
	static struct Generation{
		ParticleCache!B* cache;
		int birth;
		int maxLifetime;
		int terrainSlot; // of the emitter, -1: none
	}
	static void sink(ref ParticleRecord!B r,void* data){
		auto gen=cast(Generation*)data;
		B.ParticleInstance instance;
		instance.positionScale=[r.position.x,r.position.y,r.position.z,r.scale];
		auto extra0=r.kind==ParticleKind.relativeTwirl?r.angle:r.kind==ParticleKind.decaying?r.scaleRate:0.0f;
		instance.velocityExtra=[r.velocity.x,r.velocity.y,r.velocity.z,extra0];
		bool relative=r.kind==ParticleKind.relative||r.kind==ParticleKind.relativeTwirl;
		// relative particles: index of the base object; standard particles: terrain slot+1 (0: no bounces)
		auto baseIndex=relative?gen.cache.acquireBase(r.baseId):r.kind==ParticleKind.standard?gen.terrainSlot+1:0;
		instance.ints=[gen.birth,r.lifetime,r.frame,B.particleInstanceFlags(cast(int)r.kind,r.kind==ParticleKind.relative&&r.rotate,r.sideFilter,baseIndex)];
		instance.extra=[r.angleIncrement,r.acceleration,float(r.totalLifetime),0.0f];
		gen.cache.generated~=instance;
		gen.maxLifetime=max(gen.maxLifetime,r.lifetime);
	}
	int generate(ref Group group,ref Emitter ce,ref ParticleEmitter!B se,ref EmissionRun sr,int birth,ObjectState!B state){
		generated.length=0;
		Generation gen;
		gen.cache=&this;
		gen.birth=birth;
		gen.terrainSlot=ce.terrainSlot;
		// same context as eachEmitterParticle
		auto frame=birth+se.phase;
		auto rng=ParticleRng(se.seed,sr.serial,birth-sr.birth);
		auto emissionTerrain=EmitterTerrain!B(&se,state.map.edges);
		ParticleContext!B context={state_:state,rng:&rng,frame:frame,terrain:null,data:&gen,sink:&sink,group:se.group};
		if(se.tracksTerrain&&emissionTerrain.set(frame)) context.terrain=&emissionTerrain;
		callParticleFunction!B(se.function_,sr.args,context);
		if(gen.maxLifetime>=group.numCurves){
			auto n=group.numCurves;
			while(n<=gen.maxLifetime) n*=2;
			setCurves(group,particleOfGroup(state,se.group),n);
		}
		return allocate(group,generated.data);
	}

	int allocate(ref Group group,B.ParticleInstance[] instances){
		int id;
		if(group.freeBatches.length){
			id=group.freeBatches.back;
			group.freeBatches.length=group.freeBatches.length-1;
		}else{
			id=cast(int)group.batches.length;
			group.batches.length=id+1;
		}
		auto start=group.instances.length;
		group.instances~=instances;
		group.batches[id]=Batch(cast(int)start,cast(int)instances.length);
		markDirty(group,start,group.instances.length);
		return id;
	}
	// hide: the particles can still be visible, overwrite them on the GPU
	void freeBatch(ref Group group,int id,bool hide){
		auto batch=group.batches[id];
		assert(batch.count>=0);
		foreach(ref instance;group.instances.data[batch.start..batch.start+batch.count]){
			auto kind=instance.ints[3]&3;
			if(kind==ParticleKind.relative||kind==ParticleKind.relativeTwirl)
				releaseBase(instance.ints[3]>>B.ParticleInstanceFlags.baseShift);
			if(hide) instance.ints[1]=-1; // lifetime: never drawn
		}
		if(hide) markDirty(group,batch.start,batch.start+batch.count);
		group.dead+=batch.count;
		group.batches[id].count=-1;
		group.freeBatches~=id;
	}
	static void markDirty(ref Group group,size_t lo,size_t hi){
		if(lo>=hi) return;
		group.dirtyLo=min(group.dirtyLo,lo);
		group.dirtyHi=max(group.dirtyHi,hi);
	}
	// move the live batches together when at least half of the slots are free
	void compact(ref Group group,bool force){
		if(group.dead==0) return;
		if(!force&&group.dead<group.instances.length&&(group.dead<1024||2*group.dead<group.instances.length)) return;
		order.length=0;
		foreach(id,ref batch;group.batches.data) if(batch.count>=0) order~=cast(int)id;
		auto batches=group.batches.data;
		sort!((a,b)=>batches[a].start<batches[b].start)(order.data);
		auto instances=group.instances.data;
		size_t w=0;
		foreach(id;order.data){
			auto batch=&batches[id];
			if(batch.start!=w) foreach(k;0..batch.count) instances[w+k]=instances[batch.start+k];
			batch.start=cast(int)w;
			w+=batch.count;
		}
		order.length=0;
		group.instances.length=w;
		group.dead=0;
		markDirty(group,0,w);
	}

	int allocateTerrainSlot(ref ParticleEmitter!B se){
		int index;
		if(freeTerrainSlots.length){
			index=freeTerrainSlots.back;
			freeTerrainSlots.length=freeTerrainSlots.length-1;
		}else{
			index=cast(int)terrainSlots.length;
			terrainSlots.length=index+1;
		}
		auto slot=&terrainSlots[index];
		slot.used=true;
		slot.i0=se.terrainI; slot.j0=se.terrainJ; slot.width=se.terrainWidth; slot.height=se.terrainHeight;
		slot.runs.length=0;
		return index;
	}
	void freeTerrainSlot(int index){
		auto slot=&terrainSlots[index];
		terrainDead+=slot.runs.length*slot.width*slot.height;
		slot.runs.length=0;
		slot.used=false;
		freeTerrainSlots~=index;
	}
	// the recorded terrains of the emitter, uploading the new ones (a recorded terrain does not change, but after a
	// rewind or a different game state it may be a different one for the same frame, so the data is compared)
	void syncTerrain(ref TerrainSlot slot,ref ParticleEmitter!B se){
		slot.maxGround=se.maxGround;
		auto size=slot.width*slot.height;
		bool same(int offset,int stateOffset){
			auto values=terrainValues.data[4*offset..4*(offset+size)];
			auto displacements=se.terrainDisplacements.data[stateOffset..stateOffset+size];
			auto edges=se.terrainEdges.data[stateOffset..stateOffset+size];
			foreach(k;0..size)
				if(values[4*k]!=displacements[k]||values[4*k+1]!=(edges[k]?1.0f:0.0f)) return false;
			return true;
		}
		terrainRunScratch.length=0;
		size_t c=0;
		foreach(ref sr;se.terrainRuns.data){
			while(c<slot.runs.length&&slot.runs[c].frame<sr.frame){ terrainDead+=size; c++; }
			if(c<slot.runs.length&&slot.runs[c].frame==sr.frame){
				auto cr=slot.runs[c++];
				if(same(cr.offset,sr.offset)){
					terrainRunScratch~=cr;
					continue;
				}
				terrainDead+=size;
			}
			// new recorded terrain
			auto offset=terrainValues.length/4;
			foreach(k;0..size){
				terrainValues~=se.terrainDisplacements[sr.offset+k];
				terrainValues~=se.terrainEdges[sr.offset+k]?1.0f:0.0f;
				terrainValues~=0.0f; terrainValues~=0.0f;
			}
			terrainDirtyLo=min(terrainDirtyLo,offset);
			terrainDirtyHi=max(terrainDirtyHi,offset+size);
			terrainRunScratch~=TerrainRun(sr.frame,cast(int)offset);
		}
		while(c<slot.runs.length){ terrainDead+=size; c++; }
		swap(slot.runs,terrainRunScratch);
		terrainRunScratch.length=0;
	}
	// move the used recorded terrains together when at least half of terrainValues is unused
	void compactTerrain(){
		auto total=terrainValues.length/4;
		if(terrainDead<4096||2*terrainDead<total) return;
		auto values=terrainValues.data;
		// slots in order of their first recorded terrain keep the copies moving towards the front
		size_t w=0;
		order.length=0;
		foreach(index,ref slot;terrainSlots.data) if(slot.used) foreach(k;0..slot.runs.length) order~=cast(int)(index<<10|k);
		sort!((a,b)=>terrainSlots[a>>10].runs[a&1023].offset<terrainSlots[b>>10].runs[b&1023].offset)(order.data);
		foreach(key;order.data){
			auto slot=&terrainSlots[key>>10];
			auto run=&slot.runs[key&1023];
			auto size=slot.width*slot.height;
			if(run.offset!=w) foreach(k;0..4*size) values[4*w+k]=values[4*run.offset+k];
			run.offset=cast(int)w;
			w+=size;
		}
		order.length=0;
		terrainValues.length=4*w;
		terrainDead=0;
		terrainDirtyLo=0; terrainDirtyHi=w;
	}
	// upload the terrain histories and the map for ParticleBounceProgram
	void updateTerrain(ObjectState!B state){
		bounces=false;
		foreach(ref slot;terrainSlots.data) if(slot.used){ bounces=true; break; }
		if(!bounces) return;
		if(!terrainTable){
			terrainTable=B.makeParticleTable();
			slotsTable=B.makeParticleTable();
			runsTable=B.makeParticleTable();
		}
		foreach(ref slot;terrainSlots.data) assert(slot.runs.length<1024);
		compactTerrain();
		if(terrainDirtyLo<terrainDirtyHi){
			if(!terrainValues.length) foreach(k;0..4) terrainValues~=0.0f;
			terrainTable.update(terrainValues.data,terrainDirtyLo,min(terrainDirtyHi,terrainValues.length/4));
			terrainDirtyLo=size_t.max; terrainDirtyHi=0;
		}
		slotValues.length=0;
		runValues.length=0;
		foreach(ref slot;terrainSlots.data){
			slotValues~=slot.i0; slotValues~=slot.j0; slotValues~=slot.width; slotValues~=slot.height;
			slotValues~=slot.used?slot.runs.length:0; slotValues~=max(slot.maxGround,-1e30f);
			slotValues~=runValues.length/4; slotValues~=0.0f;
			if(slot.used) foreach(ref run;slot.runs.data){
				runValues~=run.frame; runValues~=run.offset; runValues~=0.0f; runValues~=0.0f;
			}
		}
		if(!runValues.length) foreach(k;0..4) runValues~=0.0f;
		slotsTable.set(slotValues.data);
		runsTable.set(runValues.data);
		mapTable.update(state.map); // map heights and current edges, as eachEmitterParticle uses them outside of recorded rectangles
	}

	int acquireBase(int id){
		if(id==lastBaseId&&lastBaseIndex>=0&&bases[lastBaseIndex].id==id&&bases[lastBaseIndex].refs>0){
			bases[lastBaseIndex].refs++;
			return lastBaseIndex;
		}
		int index=-1;
		foreach(k,ref base;bases.data) if(base.refs>0&&base.id==id){ index=cast(int)k; break; }
		if(index==-1){
			if(freeBases.length){
				index=freeBases.back;
				freeBases.length=freeBases.length-1;
			}else{
				index=cast(int)bases.length;
				bases.length=index+1;
			}
			bases[index]=Base(id,0);
		}
		bases[index].refs++;
		lastBaseId=id; lastBaseIndex=index;
		return index;
	}
	void releaseBase(int index){
		assert(bases[index].refs>0);
		if(--bases[index].refs==0) freeBases~=index;
	}
	// positions and rotations of the base objects (a missing object counts as position 0 and rotation 0, as before)
	void updateBases(ObjectState!B state){
		if(!basesTable) basesTable=B.makeParticleTable();
		baseValues.length=0;
		foreach(ref base;bases.data){
			Vector3f position=Vector3f(0.0f,0.0f,0.0f);
			float[4] rotation=[0.0f,0.0f,0.0f,0.0f];
			if(base.refs>0){
				auto r=state.movingObjectReadById!((ref objects,i)=>tuple(true,objects.positions[i],objects.rotations[i]),()=>tuple(false,Vector3f.init,Quaternionf.init))(base.id);
				if(r[0]){
					position=r[1];
					rotation=[r[2].x,r[2].y,r[2].z,r[2].w];
				}
			}
			baseValues~=position.x; baseValues~=position.y; baseValues~=position.z; baseValues~=0.0f;
			baseValues~=rotation[0]; baseValues~=rotation[1]; baseValues~=rotation[2]; baseValues~=rotation[3];
		}
		if(!baseValues.length) foreach(k;0..8) baseValues~=0.0f;
		if(baseValues.length/4!=basesTable.length||bases.length) basesTable.set(baseValues.data);
	}
}
