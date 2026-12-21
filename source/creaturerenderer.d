// Creatures drawn with instancing: the poses of all animation frames of a model are uploaded once into a pose table
// (dagon PoseTable); once per rendered frame the creatures of each model are collected into an instance buffer
// (transformation, frame index, information, bulk, petrified, slimed, alpha and energy of transparent creatures);
// one draw call per model and part in each pass. Vined creatures get a second instance where they were before the
// teleport. Only creatures changed by a mod (CreatureOverride) are left to the renderer.
// In a shadow cascade, a model none of whose creatures can cast a shadow into the cascade is not drawn.
module creaturerenderer;

import std.math: isNaN, sqrt, abs;
import dlib.math;
import std.algorithm: max;
import util;
import state, sacobject;

struct CreatureRenderer(B){
	static struct Instances{ // creatures of a model in opaque or transparent mode
		B.BoneInstanceBuffer buffer;
		ulong preparedFrame=ulong.max;
		Array!(B.BoneInstance) instances;
		Array!bool instanced; // per index in the MovingObjects: drawn instanced (or hidden)
		int numRemaining; // creatures left to the renderer
	}
	static struct Model{
		SacObject!B sacObject;
		bool supported; // all materials have backends with an instanced version
		B.PoseTable poses;
		Array!int animationOffsets; // first pose of each animation in the pose table
		Instances[2] sets; // by RenderMode of the MovingObjects
		Instances speedUpShadows;
		float radius=float.infinity; // contains the model in all poses (scale 1, bulk 1), see boundingRadius
	}
	Array!(Model*) models;
	HashMap!(SacObject!B,uint) modelIndex; // index in models
	Array!(Model*) speedUpShadowModels; // models with speed-up shadows added since the last drawSpeedUpShadows
	HashMap!(int,uint) vinesByCreature; // index of the (first) Grasping Vines holding each creature, for vinesFrame
	ulong vinesFrame=ulong.max;

	// the Grasping Vines holding the creature (as the first match of a search through all of them), or null
	GraspingVines!B* vinesOf(ObjectState!B state,int id){
		auto viness=&state.obj.opaqueObjects.effects.graspingViness;
		if(vinesFrame!=B.renderFrame){
			vinesFrame=B.renderFrame;
			vinesByCreature.clear();
			foreach(k,ref vines;viness.data) if(vines.creature !in vinesByCreature) vinesByCreature[vines.creature]=cast(uint)k;
		}
		if(auto index=id in vinesByCreature) return &viness.data[*index];
		return null;
	}

	private Model* model(SacObject!B sacObject){
		if(auto index=sacObject in modelIndex) return models[*index];
		auto m=new Model; // (uses GC once per model)
		m.sacObject=sacObject;
		m.supported=B.supportsInstancedCreatures(sacObject);
		if(m.supported){
			// all frames of all animations, in order; numBones matrices per frame (identity for missing bones)
			int numBones=0;
			foreach(ref animation;sacObject.animations) foreach(ref pose;animation.frames)
				numBones=max(numBones,cast(int)pose.matrices.length);
			numBones=max(numBones,1);
			Array!float values;
			int numPoses=0;
			foreach(ref animation;sacObject.animations){
				m.animationOffsets~=numPoses;
				foreach(ref pose;animation.frames){
					foreach(b;0..numBones){
						auto matrix=b<pose.matrices.length?pose.matrices[b]:Matrix4f.identity;
						foreach(x;matrix.arrayof) values~=x; // columns
					}
					numPoses++;
				}
			}
			if(!values.length) foreach(k;0..16) values~=Matrix4f.identity.arrayof[k];
			m.poses=B.makePoseTable(values.data,numBones);
			m.radius=boundingRadius(sacObject);
			foreach(ref set;m.sets) set.buffer=B.makeBoneInstanceBuffer();
			m.speedUpShadows.buffer=B.makeBoneInstanceBuffer();
		}
		modelIndex[sacObject]=cast(uint)models.length;
		models~=m;
		return m;
	}

	// radius of a sphere around the origin of the model that contains it in all poses: a vertex is a weighted sum of
	// bone matrices applied to its offsets (boneInstanced.d), each of which is at most as far from the origin as the
	// translation of the bone plus the norm of its matrix times the offset (bulk scales the offsets)
	private static float boundingRadius(SacObject!B sacObject){
		auto saxs=&sacObject.saxsi.saxs;
		float[] maxOffset; // per bone (uses GC once per model)
		foreach(ref position;saxs.positions){
			if(position.bone<0) return float.infinity;
			while(maxOffset.length<=position.bone) maxOffset~=0.0f;
			maxOffset[position.bone]=max(maxOffset[position.bone],position.offset.length);
		}
		float maxWeight=1.0f; // (sum of the weights of a vertex)
		foreach(ref bodyPart;saxs.bodyParts) foreach(ref vertex;bodyPart.vertices){
			float weight=0.0f;
			foreach(index;vertex.indices) weight+=abs(saxs.positions[index].weight);
			maxWeight=max(maxWeight,weight);
		}
		float radius=0.0f;
		foreach(ref animation;sacObject.animations) foreach(ref pose;animation.frames){
			foreach(b,offset;maxOffset){
				if(b>=pose.matrices.length){ radius=max(radius,offset); continue; } // (identity)
				auto a=pose.matrices[b].arrayof;
				auto translation=sqrt(a[12]*a[12]+a[13]*a[13]+a[14]*a[14]);
				float norm=0.0f; // (Frobenius norm of the linear part, at least the operator norm)
				foreach(k;[0,1,2,4,5,6,8,9,10]) norm+=a[k]*a[k];
				radius=max(radius,translation+sqrt(norm)*offset);
			}
		}
		return maxWeight*radius;
	}

	// instances of the creatures of objects for the current frame (the same in all passes of the frame)
	private void prepare(RenderMode objectMode)(ref MovingObjects!(B,objectMode) objects,Model* m,ref Instances set,bool changedModel,HashMap!(int,uint)* overriddenIds,bool slimeTexture,ObjectState!B state,int renderSide){
		if(set.preparedFrame==B.renderFrame) return;
		set.preparedFrame=B.renderFrame;
		set.instances.length=0;
		set.instanced.length=objects.length;
		set.numRemaining=0;
		bool fasterStandupTimes=state.fasterStandupTimes;
		auto sacObject=objects.sacObject;
		foreach(j;0..objects.length){
			auto id=objects.ids[j];
			bool changed=changedModel&&id in *overriddenIds;
			if(changed){ set.instanced[j]=false; set.numRemaining++; continue; }
			set.instanced[j]=true;
			auto effects=&objects.creatureStatss[j].effects;
			auto side=objects.sides[j];
			auto mode=objects.creatureStates[j].mode;
			if(renderSide!=side&&mode.isGhost) continue;
			if(state.fogOfWar3d&&renderSide!=side&&!state.positionVisibleToSide(renderSide,objects.positions[j])) continue;
			B.BoneInstance instance;
			instance.position=objects.positions[j];
			instance.scale=objects.scales[j];
			instance.rotation=objects.rotations[j];
			if(renderSide!=side&&(!mode.isVisibleToOtherSides||effects.stealth)&&mode!=CreatureMode.dead) // (as before)
				instance.information=Vector4f(0.0f,0.0f,0.0f,0.0f);
			else instance.information=Vector4f(2.0f,id>>16,id&((1<<16)-1),1.0f);
			auto animation=sacObject.renderAnimationState(objects.animationStates[j],fasterStandupTimes);
			auto frame=objects.frames[j]/updateAnimFactor;
			instance.poseIndex=(m.animationOffsets[animation]+frame)*m.poses.numBones;
			instance.bulk=effects.bulk;
			instance.castsShadow=effects.stealth?0.0f:1.0f;
			static if(objectMode==RenderMode.opaque){
				instance.petrified=effects.stoneEffect?1.0f:0.0f;
				instance.slimed=effects.slimed&&slimeTexture?1.0f:0.0f;
			}else{ // (as before: no petrified or slimed look)
				instance.alpha=objects.alphas[j];
				instance.energy=objects.energies[j];
				instance.hasAlphaEnergy=1.0f;
			}
			set.instances~=instance;
			if(effects.vined){ // drawn a second time where it was before the teleport (as before)
				if(auto vines=vinesOf(state,id)) if(!isNaN(vines.preTeleportPosition.x)){
					auto preTeleportPosition=vines.preTeleportPosition;
					auto position=objects.positions[j];
					auto z=state.getHeight(preTeleportPosition)+position.z-state.getHeight(position);
					instance.position=preTeleportPosition+Vector3f(0.0f,0.0f,z);
					set.instances~=instance;
				}
			}
		}
		B.setBoneInstances(set.buffer,set.instances.data);
	}

	// speed-up shadows: as before, the transparent materials of the creature with alpha 0.3 and energy 10, its bulk,
	// petrified and slimed look; returns false if the model cannot be drawn instanced (the renderer draws it)
	bool addSpeedUpShadow(SacObject!B sacObject,ref SpeedUpShadow!B shadow,bool petrified,bool slimed,float bulk,Vector4f information,bool fasterStandupTimes){
		auto m=model(sacObject);
		if(!m.supported) return false;
		if(!m.speedUpShadows.instances.length) speedUpShadowModels~=m;
		B.BoneInstance instance;
		instance.position=shadow.position;
		instance.scale=shadow.scale;
		instance.rotation=shadow.rotation;
		instance.information=information;
		auto animation=sacObject.renderAnimationState(shadow.animationState,fasterStandupTimes);
		instance.poseIndex=(m.animationOffsets[animation]+shadow.frame/updateAnimFactor)*m.poses.numBones;
		instance.bulk=bulk;
		instance.petrified=petrified?1.0f:0.0f;
		instance.alpha=0.3f;
		instance.energy=10.0f;
		instance.hasAlphaEnergy=1.0f;
		instance.slimed=slimed?1.0f:0.0f;
		m.speedUpShadows.instances~=instance;
		return true;
	}
	void drawSpeedUpShadows(B.Texture slimeTexture,B.RenderContext rc){
		foreach(m;speedUpShadowModels.data){
			auto set=&m.speedUpShadows;
			B.setBoneInstances(set.buffer,set.instances.data);
			auto sacObject=m.sacObject;
			foreach(i,material;sacObject.transparentMaterials) // (all parts, as before)
				if(material) B.drawCreatures(material,m.poses,set.buffer,sacObject.saxsi.meshes[i],slimeTexture,rc);
			set.instances.length=0;
		}
		speedUpShadowModels.length=0;
	}

	// draws the creatures of objects that can be drawn instanced; returns for each index whether it was handled
	// (null: none), and how many creatures are left to the renderer
	bool[] draw(RenderMode mode,RenderMode objectMode)(ref MovingObjects!(B,objectMode) objects,bool changedModel,HashMap!(int,uint)* overriddenIds,B.Texture slimeTexture,ObjectState!B state,int renderSide,B.RenderContext rc,out int numRemaining){
		auto m=model(objects.sacObject);
		if(!m.supported){ numRemaining=objects.length; return null; }
		auto set=&m.sets[objectMode];
		prepare(objects,m,*set,changedModel,overriddenIds,!!slimeTexture,state,renderSide);
		numRemaining=set.numRemaining;
		if(rc.shadowMode&&set.instances.length){ // (not drawn into a shadow cascade none of them reaches)
			auto cascade=ShadowCascadeBounds(rc.projectionMatrix*rc.viewMatrix);
			bool reaches=false;
			foreach(ref instance;set.instances.data){
				if(cascade.intersects(instance.position,m.radius*instance.scale*max(1.0f,instance.bulk))){ reaches=true; break; }
			}
			if(!reaches) return set.instanced.data;
		}
		if(set.instances.length){
			auto sacObject=objects.sacObject;
			// (as the renderer selects the parts)
			static if(objectMode==RenderMode.opaque) auto materials=rc.shadowMode?sacObject.shadowMaterials:sacObject.materials;
			else auto materials=rc.shadowMode?sacObject.shadowMaterials:sacObject.transparentMaterials;
			foreach(i,material;materials){
				if(!material) continue;
				auto blending=B.blending(material);
				if((mode==RenderMode.transparent)!=(blending==B.Blending.Additive||blending==B.Blending.Transparent)) continue;
				if(rc.shadowMode&&blending==B.Blending.Additive) continue;
				B.drawCreatures(material,m.poses,set.buffer,sacObject.saxsi.meshes[i],slimeTexture,rc);
			}
		}
		return set.instanced.data;
	}
}
