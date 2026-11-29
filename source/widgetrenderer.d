// Widgets (decorations on the ground, SacMap.widgets) drawn with instancing: one instance buffer per widget type, one
// draw call per type and mesh. Once per rendered frame, a transform feedback pass (WidgetPlacementProgram in dagon)
// puts each widget on the current terrain (with its displacement) or on the falling land chunk that carries it.
module widgetrenderer;

import dlib.math;
import util;
import state, sacobject, sacmap;
import particlecache: TerrainMapTable;

struct WidgetRenderer(B){
	static struct Group{
		SacObject!B sacObject;
		B.WidgetInstanceBuffer buffer;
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
			foreach(ref w;map.widgets) groups~=Group(w.sacObject,B.makeWidgetInstanceBuffer(w.instances));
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
			B.placeWidgets(group.buffer,mapTable.table,mapTable.columns,mapTable.rows,map.n,map.m,chunksTable,numChunks);
	}

	// as other objects: opaque parts in the opaque pass (and shadows), transparent and additive parts in the
	// transparent pass (no shadows)
	void draw(RenderMode mode)(ObjectState!B state,B.RenderContext rc){
		prepare(state);
		foreach(ref group;groups.data){
			auto sacObject=group.sacObject;
			enum frame=0;
			foreach(i,material;sacObject.materials){
				if(!material) continue;
				auto blending=B.blending(material);
				bool transparentPart=blending==B.Blending.Additive||blending==B.Blending.Transparent;
				if((mode==RenderMode.transparent)!=transparentPart) continue;
				if(rc.shadowMode){
					if(transparentPart||i>=sacObject.shadowMaterials.length) continue;
					material=sacObject.shadowMaterials[i];
					if(!material) continue;
				}
				B.drawWidgets(material,group.buffer,sacObject.meshes[frame][i],rc);
			}
		}
	}
}
