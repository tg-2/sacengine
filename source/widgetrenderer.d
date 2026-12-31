// Widgets (decorations on the ground, SacMap.widgets) drawn with instancing: one instance buffer per widget type, one
// draw call per type and mesh. Once per rendered frame, a transform feedback pass (WidgetPlacementProgram in dagon)
// puts each widget on the current terrain (with its displacement) or on the falling land chunk that carries it.
module widgetrenderer;

import dlib.math;
import std.algorithm: min, max;
import std.math: sqrt;
import util;
import state, sacobject, sacmap, meshbatch;
import particlecache: TerrainMapTable;

struct WidgetRenderer(B){
	static struct Group{
		SacObject!B sacObject;
		B.WidgetInstanceBuffer buffer;
		float range; // distance at which they have faded out (with the option fadeWidgets)
	}
	// WIDGETMODEL::Load (game3d.dll 0x1602b5e0): depends on the size of the model
	private static float fadeRange(SacObject!B sacObject){
		auto low=Vector3f(float.infinity,float.infinity,float.infinity),high=-low;
		foreach(mesh;sacObject.meshes[0]) if(mesh) foreach(ref v;mesh.vertices) foreach(k;0..3){
			low[k]=min(low[k],v[k]);
			high[k]=max(high[k],v[k]);
		}
		if(!(low.x<=high.x)) return 30.0f; // (no vertices)
		return max(30.0f,min(50.0f*sqrt((high-low).lengthsqr/3.0f),200.0f));
	}
	SacMap!B map; // of the groups
	Array!Group groups;
	TerrainMapTable!B mapTable;
	B.ParticleTable chunksTable;
	Array!float chunkValues;
	int numChunks=0;
	ulong placedFrame=ulong.max;

	// the widgets of the map on the GPU, their positions on the terrain of the current frame
	void prepare(ObjectState!B state){
		if(B.renderFrame==placedFrame&&state.map is map) return;
		placedFrame=B.renderFrame;
		if(state.map !is map){
			map=state.map;
			groups.length=0; // the buffers of an earlier map are freed with the asset manager
			foreach(ref w;map.widgets) groups~=Group(w.sacObject,B.makeWidgetInstanceBuffer(w.instances),fadeRange(w.sacObject));
		}
		mapTable.update(map);
		// falling land chunks: vertex, presentMask; position; baked heights 0..3, 4..7, 8
		if(!chunksTable) chunksTable=B.makeParticleTable();
		chunkValues.length=0;
		numChunks=0;
		foreach(ref chunk;state.obj.opaqueObjects.effects.fallingLandChunks.data){
			chunkValues~=chunk.vertexI; chunkValues~=chunk.vertexJ; chunkValues~=chunk.presentMask; chunkValues~=0.0f;
			chunkValues~=chunk.position.x; chunkValues~=chunk.position.y; chunkValues~=chunk.position.z; chunkValues~=0.0f;
			foreach(k;0..9) chunkValues~=chunk.heights[k];
			foreach(k;0..3) chunkValues~=0.0f;
			numChunks++;
		}
		if(!chunkValues.length) foreach(k;0..4) chunkValues~=0.0f;
		chunksTable.set(chunkValues.data);
		foreach(ref group;groups.data)
			B.placeWidgets(group.buffer,mapTable.table,mapTable.columns,mapTable.rows,map.n,map.m,chunksTable,numChunks,group.range);
	}
	// the ground under static objects (StaticRenderer), with the terrain of the current frame
	void placeStatics(B.StaticInstanceBuffer buffer,ObjectState!B state){
		prepare(state);
		B.placeStatics(buffer,mapTable.table,mapTable.columns,mapTable.rows,map.n,map.m,chunksTable,numChunks);
	}

	// as other objects: opaque parts in the opaque pass, transparent and additive parts in the transparent pass;
	// in the shadow pass the shadow materials (opaque), none for additive parts
	void draw(RenderMode mode)(ObjectState!B state,B.RenderContext rc){
		prepare(state);
		foreach(ref group;groups.data){
			auto sacObject=group.sacObject;
			enum frame=0;
			auto materials=rc.shadowMode?sacObject.shadowMaterials:sacObject.materials;
			foreach(i,material;materials){
				if(!material) continue;
				auto blending=B.blending(material);
				if((mode==RenderMode.transparent)!=(blending==B.Blending.Additive||blending==B.Blending.Transparent)) continue;
				if(rc.shadowMode&&blending==B.Blending.Additive) continue;
				B.drawWidgets(material,group.buffer,sacObject.meshes[frame][i],rc);
			}
		}
	}
}

// Static objects (buildings) drawn with instancing: one instance buffer per model, one draw call per model and mesh.
// Each instance keeps its height above the ground; the ground under it is computed on the GPU once per rendered frame
// (as for widgets), so the instances are only uploaded again when objects appear, disappear, change visibility or are
// moved, turned or scaled by the game (e.g. the ring of a destroyed altar, the gun of a Magnifryer); a non-hovering
// object following the terrain (only its z changes) is not uploaded again.
// Not used for objects being summoned (transparent) or with a mod's scenery backend (drawn one by one as before).
// In a shadow cascade, a model none of whose objects can cast a shadow into the cascade is not drawn.
struct StaticRenderer(B){
	static struct Group{
		SacObject!B sacObject;
		B.StaticInstanceBuffer buffer;
		Array!int ids;          // the objects of the buffer and whether they are drawn (fog of war)
		Array!bool visible;
		Array!Vector3f positions; // as uploaded
		Array!Quaternionf rotations;
		Array!float scales;
		ulong placedFrame=ulong.max;
		float radius=float.infinity; // contains the meshes of the model (scale 1)
	}
	SacMap!B map; // of the groups
	Array!Group groups;
	HashMap!(SacObject!B,uint) groupIndex; // index in groups
	Array!(B.StaticInstance) instances; // (scratch space)
	Array!bool visible;                 // (scratch space)

	private Group* group(SacObject!B sacObject,SacMap!B map){
		if(map !is this.map){
			this.map=map;
			groups.length=0; // the buffers of an earlier map are freed with the asset manager
			groupIndex.clear();
		}
		if(auto index=sacObject in groupIndex) return &groups[*index];
		groupIndex[sacObject]=cast(uint)groups.length;
		groups~=Group(sacObject,B.makeStaticInstanceBuffer());
		float radius=0.0f;
		foreach(mesh;sacObject.meshes[0]) if(mesh) foreach(ref v;mesh.vertices) radius=max(radius,v.length);
		groups[$-1].radius=radius;
		return &groups[$-1];
	}

	// whether object j was moved, turned or scaled since its instance was uploaded; the z of an object on the ground
	// follows the terrain on the CPU (updateStructure) and on the GPU, so it only counts for hovering objects
	private static bool moved(T)(ref Group group,ref T objects,int j){
		auto p=objects.positions[j],q=group.positions[j];
		if(p.x!=q.x||p.y!=q.y) return true;
		if((objects.flagss[j]&StaticObjectFlags.hovering)&&p.z!=q.z) return true;
		if(objects.rotations[j].vectorof.arrayof!=group.rotations[j].vectorof.arrayof) return true;
		return objects.scales[j]!=group.scales[j];
	}

	MorphBatch!B morphBatch;
	// models with several frames (e.g. the megalith of Marduk), each object in its own pose (componentPose)
	void drawMorphing(RenderMode mode,T)(ref T objects,ObjectState!B state,int renderSide,B.RenderContext rc){
		auto sacObject=objects.sacObject;
		foreach(i,material;rc.shadowMode?sacObject.shadowMaterials:sacObject.materials){
			if(!material) continue;
			auto blending=B.blending(material);
			if((mode==RenderMode.transparent)!=(blending==B.Blending.Additive||blending==B.Blending.Transparent)) continue;
			if(rc.shadowMode&&blending==B.Blending.Additive) continue;
			foreach(j;0..objects.length){
				auto position=objects.positions[j];
				if(state.fogOfWar3d){
					auto fogSide=state.buildingById!((ref b)=>b.side,()=>-1)(objects.buildingIds[j]);
					if(fogSide!=renderSide&&!state.positionExploredBySide(renderSide,position)) continue;
				}
				auto id=objects.ids[j];
				auto pose=componentPose(id,state);
				auto last=cast(int)sacObject.meshes.length-1;
				auto mesh1=sacObject.meshes[min(pose.frame1,last)][i],mesh2=sacObject.meshes[min(pose.frame2,last)][i];
				morphBatch.add(mesh1,mesh2,pose.progress,modelTransformationScaled(position,objects.rotations[j],objects.scales[j]*Vector3f(1.0f,1.0f,1.0f)),float.nan,float.nan,Vector4f(2.0f,id>>16,id&((1<<16)-1),1.0f));
			}
			morphBatch.flush(material,rc,false);
		}
	}

	// draws the objects (StaticObjects!(B,RenderMode.opaque)) as the per-object loop in renderNTTs would;
	// false: not drawn, a material has no instanced backend
	bool draw(RenderMode mode,T)(ref T objects,ObjectState!B state,int renderSide,B.RenderContext rc,ref WidgetRenderer!B widgets){
		auto sacObject=objects.sacObject;
		auto materials=rc.shadowMode?sacObject.shadowMaterials:sacObject.materials;
		static bool drawn(B.Material material,B.RenderContext rc){
			if(!material) return false;
			auto blending=B.blending(material);
			if((mode==RenderMode.transparent)!=(blending==B.Blending.Additive||blending==B.Blending.Transparent)) return false;
			if(rc.shadowMode&&blending==B.Blending.Additive) return false;
			return true;
		}
		foreach(material;materials) if(drawn(material,rc)&&!B.canDrawStatics(material,rc)) return false;
		auto group=group(sacObject,state.map);
		auto n=objects.length;
		visible.length=n;
		bool changed=group.ids.length!=n;
		foreach(j;0..n){
			bool v=true;
			if(state.fogOfWar3d){
				auto fogSide=state.buildingById!((ref b)=>b.side,()=>-1)(objects.buildingIds[j]);
				v=fogSide==renderSide||state.positionExploredBySide(renderSide,objects.positions[j]);
			}
			visible[j]=v;
			if(!changed&&(group.ids[j]!=objects.ids[j]||group.visible[j]!=v||moved(*group,objects,j))) changed=true;
		}
		if(changed){
			group.ids.length=n;
			group.visible.length=n;
			group.positions.length=n;
			group.rotations.length=n;
			group.scales.length=n;
			instances.length=0;
			foreach(j;0..n){
				group.ids[j]=objects.ids[j];
				group.visible[j]=visible[j];
				group.positions[j]=objects.positions[j];
				group.rotations[j]=objects.rotations[j];
				group.scales[j]=objects.scales[j];
				if(!visible[j]) continue;
				auto position=objects.positions[j];
				B.StaticInstance instance;
				if(state.isOnGround(position)) instance.position=Vector4f(position.x,position.y,position.z-state.getGroundHeight(position),0.0f);
				else instance.position=Vector4f(position.x,position.y,position.z,1.0f); // (absolute)
				instance.rotation=objects.rotations[j];
				instance.scale=Vector4f(objects.scales[j],0.0f,0.0f,0.0f);
				auto id=objects.ids[j];
				instance.information=Vector4f(2.0f,id>>16,id&((1<<16)-1),1.0f);
				instances~=instance;
			}
			B.setStaticInstances(group.buffer,instances.data);
			group.placedFrame=ulong.max;
		}
		if(group.placedFrame!=B.renderFrame){
			widgets.placeStatics(group.buffer,state);
			group.placedFrame=B.renderFrame;
		}
		if(rc.shadowMode){ // (not drawn into a shadow cascade none of them reaches)
			enum displacementMargin=5.0f; // (the ground under the objects is computed on the GPU, with the terrain displacement)
			auto cascade=ShadowCascadeBounds(rc.projectionMatrix*rc.viewMatrix);
			bool reaches=false;
			foreach(j;0..n){
				if(visible[j]&&cascade.intersects(objects.positions[j],group.radius*objects.scales[j]+displacementMargin)){ reaches=true; break; }
			}
			if(!reaches) return true;
		}
		enum frame=0;
		foreach(i,material;materials)
			if(drawn(material,rc)) B.drawStatics(material,group.buffer,sacObject.meshes[frame][i],rc);
		return true;
	}
}
