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

struct MeshBatch(B){
	static struct Group{
		B.Mesh mesh;
		Array!(B.MeshInstance) instances;
	}
	Array!Group groups;
	size_t numGroups=0;

	// alpha, energy: NaN to keep those of the material
	void add(B.Mesh mesh,Matrix4f model,float alpha=float.nan,float energy=float.nan){
		auto instance=B.MeshInstance(model);
		int flags=0;
		if(alpha==alpha){ instance.alpha=alpha; flags|=B.MeshInstanceFlags.alpha; }
		if(energy==energy){ instance.energy=energy; flags|=B.MeshInstanceFlags.energy; }
		instance.flags=flags;
		foreach(ref group;groups.data[0..numGroups]){
			if(group.mesh is mesh){
				group.instances~=instance;
				return;
			}
		}
		if(numGroups==groups.length) groups~=Group.init;
		auto group=&groups[numGroups++];
		group.mesh=mesh;
		group.instances.length=0;
		group.instances~=instance;
	}

	// draw what was added with the material, one draw call per mesh
	void flush(B.Material material,B.RenderContext rc){
		foreach(ref group;groups.data[0..numGroups]){
			B.drawMeshInstances(material,group.mesh,group.instances.data,rc);
			group.instances.length=0;
		}
		numGroups=0;
	}
}
