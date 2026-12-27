// Effects drawn with instancing: the effect loops add their meshes with the model matrix they used to set for a
// single draw (same functions as setTransformation, setTransformationScaled, setSpriteTransformation...), and the
// batch draws each mesh once with all its instances (dagon MeshInstanceBuffer).
module meshbatch;

import dlib.math;
import dlib.math.transformation;
import util;

// model matrices, as GenericMaterialBackend computes them for a single draw
Matrix4f modelTransformation(Vector3f position,Quaternionf rotation){
	return translationMatrix(position)*rotation.toMatrix4x4;
}
Matrix4f modelTransformationScaled(Vector3f position,Quaternionf rotation,Vector3f scaling){
	return translationMatrix(position)*rotation.toMatrix4x4*scaleMatrix(scaling);
}
Matrix4f modelSpriteTransformation(RC)(Vector3f position,RC rc){
	return translationMatrix(position)*rc.invViewRotationMatrix;
}
Matrix4f modelSpriteTransformationScaled(RC)(Vector3f position,float scaling,RC rc){
	return translationMatrix(position)*rc.invViewRotationMatrix*scaleMatrix(Vector3f(scaling,scaling,scaling));
}
Matrix4f modelSpriteTransformationScaled(RC)(Vector3f position,Vector3f scaling,RC rc){
	return translationMatrix(position)*rc.invViewRotationMatrix*scaleMatrix(scaling);
}

struct MeshBatch(B){
	static struct Group{
		B.Mesh mesh;
		Array!(B.MeshInstance) instances;
	}
	Array!Group groups;
	// groups[0..numGroups] are in use; the others keep their instance arrays (and memory) for the next frames, as
	// shrinking groups would destroy them
	size_t numGroups=0;
	HashMap!(B.Mesh,uint) groupIndex; // the group of each mesh, so adding is O(1)

	// alpha, energy, information: NaN to keep those of the material
	void add(B.Mesh mesh,Matrix4f model,float alpha=float.nan,float energy=float.nan,Vector4f information=Vector4f(float.nan,0.0f,0.0f,0.0f)){
		auto instance=B.MeshInstance(model);
		int flags=0;
		if(alpha==alpha){ instance.alpha=alpha; flags|=B.MeshInstanceFlags.alpha; }
		if(energy==energy){ instance.energy=energy; flags|=B.MeshInstanceFlags.energy; }
		if(information.x==information.x){ instance.information=information; flags|=B.MeshInstanceFlags.information; }
		instance.flags=flags;
		if(auto index=mesh in groupIndex){
			groups[*index].instances~=instance;
			return;
		}
		groupIndex[mesh]=cast(uint)numGroups;
		if(numGroups==groups.length) groups~=Group.init;
		auto group=&groups[numGroups++];
		group.mesh=mesh;
		group.instances.length=0;
		group.instances~=instance;
	}

	// draw what was added with the material, one draw call per mesh (culling: false to draw without face culling,
	// as the loops that called B.disableCulling after binding the material)
	void flush(B.Material material,B.RenderContext rc,bool culling=true){
		foreach(ref group;groups.data[0..numGroups]){
			B.drawMeshInstances(material,group.mesh,group.instances.data,rc,culling);
			group.instances.length=0;
		}
		numGroups=0;
		groupIndex.clear();
	}
}

// Morphing effects (as mesh1.morph(mesh2) with the morph backends): one instanced draw per pair of meshes, with the
// progress (and optionally alpha, energy, information) of each instance.
struct MorphBatch(B){
	static struct MeshPair{ B.Mesh mesh1,mesh2; }
	static struct Group{
		B.Mesh mesh1,mesh2;
		Array!(B.MeshInstance) instances;
	}
	Array!Group groups;
	// groups[0..numGroups] are in use; the others keep their instance arrays (and memory) for the next frames, as
	// shrinking groups would destroy them
	size_t numGroups=0;
	HashMap!(MeshPair,uint) groupIndex; // the group of each pair of meshes, so adding is O(1)

	// alpha, energy, information: NaN to keep those of the material
	void add(B.Mesh mesh1,B.Mesh mesh2,float progress,Matrix4f model,float alpha=float.nan,float energy=float.nan,Vector4f information=Vector4f(float.nan,0.0f,0.0f,0.0f)){
		auto instance=B.MeshInstance(model);
		int flags=0;
		if(alpha==alpha){ instance.alpha=alpha; flags|=B.MeshInstanceFlags.alpha; }
		if(energy==energy){ instance.energy=energy; flags|=B.MeshInstanceFlags.energy; }
		if(information.x==information.x){ instance.information=information; flags|=B.MeshInstanceFlags.information; }
		instance.flags=flags;
		instance.morphProgress=progress;
		if(auto index=MeshPair(mesh1,mesh2) in groupIndex){
			groups[*index].instances~=instance;
			return;
		}
		groupIndex[MeshPair(mesh1,mesh2)]=cast(uint)numGroups;
		if(numGroups==groups.length) groups~=Group.init;
		auto group=&groups[numGroups++];
		group.mesh1=mesh1;
		group.mesh2=mesh2;
		group.instances.length=0;
		group.instances~=instance;
	}

	// draw what was added: shadeless (ShadelessMorphBackend) or lit (MorphBackend) with the material; afterBind sets
	// the state the loops used to set after binding the backend (e.g. B.enableTransparency)
	void flush(B.Material material,B.RenderContext rc,bool shadeless,scope void delegate() afterBind=null){
		foreach(ref group;groups.data[0..numGroups]){
			B.drawMorphInstances(material,group.mesh1,group.mesh2,group.instances.data,rc,shadeless,afterBind);
			group.instances.length=0;
		}
		numGroups=0;
		groupIndex.clear();
	}
}

// Effects with bone meshes whose pose is computed per object (lightning, vines, tethers, spirits, walls, ...): each
// object adds its pose, multiplied by the model matrix it used to set for a single draw, to a pose table; the batch
// draws each mesh once with all its objects, with the instanced creature backends.
struct BoneBatch(B){
	static struct Group{
		B.BoneMesh mesh;
		Array!(B.BoneInstance) instances;
		B.BoneInstanceBuffer buffer;
	}
	Array!Group groups;
	// groups[0..numGroups] are in use; the others keep their instance arrays (and memory) for the next frames, as
	// shrinking groups would destroy them
	size_t numGroups=0;
	HashMap!(B.BoneMesh,uint) groupIndex; // the group of each mesh, so adding is O(1)
	Array!float poseValues; // 4 columns per matrix
	int numMatrices=0;
	B.PoseTable poses;

	// model*pose[b] for each bone; alpha, energy: NaN to keep those of the material (if one of them is given, the
	// other one is the one of the material, as the backend binds it)
	void add(B.BoneMesh mesh,Matrix4f model,Matrix4f[] pose,Vector4f information,float alpha=float.nan,float energy=float.nan){
		B.BoneInstance instance;
		instance.position=Vector3f(0.0f,0.0f,0.0f);
		instance.scale=1.0f;
		instance.rotation=Quaternionf.identity();
		instance.information=information;
		instance.poseIndex=numMatrices;
		if(alpha==alpha||energy==energy){
			instance.alpha=alpha;
			instance.energy=energy;
			instance.hasAlphaEnergy=1.0f;
		}
		foreach(ref matrix;pose){
			auto m=model*matrix;
			foreach(x;m.arrayof) poseValues~=x;
			numMatrices++;
		}
		if(auto index=mesh in groupIndex){
			groups[*index].instances~=instance;
			return;
		}
		groupIndex[mesh]=cast(uint)numGroups;
		if(numGroups==groups.length) groups~=Group.init;
		auto group=&groups[numGroups++];
		group.mesh=mesh;
		group.instances.length=0;
		group.instances~=instance;
	}

	// draw what was added with the material, one draw call per mesh (culling: false to draw without face culling,
	// darkening: true to multiply the background by one minus the color instead of the blending of the material)
	void flush(B.Material material,B.RenderContext rc,bool culling=true,bool darkening=false){
		if(!numGroups) return;
		if(!poses) poses=B.makePoseTable(poseValues.data,1);
		else B.setPoseTableValues(poses,poseValues.data);
		auto materialAlpha=B.materialAlpha(material), materialEnergy=B.materialEnergy(material);
		foreach(ref group;groups.data[0..numGroups]){
			foreach(ref instance;group.instances.data){
				if(instance.alpha!=instance.alpha) instance.alpha=materialAlpha;
				if(instance.energy!=instance.energy) instance.energy=materialEnergy;
			}
			if(!group.buffer) group.buffer=B.makeBoneInstanceBuffer();
			B.setBoneInstances(group.buffer,group.instances.data);
			B.drawCreatures(material,poses,group.buffer,group.mesh,null,rc,culling,darkening);
			group.instances.length=0;
		}
		numGroups=0;
		groupIndex.clear();
		poseValues.length=0;
		numMatrices=0;
	}
}
