// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import dlib.math, dlib.image.color;
import util;
import mrmm, _3dsm, txtr, saxs, sxsk, widg, data_;
import animations, ntts, nttData, spells, sacspell, bldg, sset;
import referencetexts: referenceNameOf;
static import frameprof;
import stats;
import std.typecons: Tuple, tuple;
import std.stdio, std.conv;
static import std.typecons;
alias Tuple=std.typecons.Tuple;

import dlib.math.portable;
import std.exception, std.algorithm, std.range, std.path;
import state:updateFPS,updateAnimFactor;
import ritualvisuals: ritualStreamerLength,numRitualBoltSegments;
import animatedeadvisuals: animateDeadStreamerLength;

enum animFPS=30;

enum RenderMode{
	opaque,
	transparent,
}

// What a melee attack can hit (original: 0x46a940): everything that touches a line from the center of the attacker forward, on
// whose height (bottom to top) it is. The line starts with the hitbox of the attacker and goes on for a length that depends on the
// purpose. It is as thick as the attacker is big, and it ends at the height of the center of the target.
struct MeleeSweep{
	enum startLength=0.25f; // the attack starts when the target is this close (0x46e15a)
	enum hitLength=1.0f; // when the attack hits, it reaches further (0x455bb0)
	Vector3f position;
	Vector2f direction; // (including the length)
	float width;
	float bottom,top;
	// where the line first touches the hitbox (0: start, 1: end), infinity if it does not
	float contact(Vector3f[2] hitbox)@nogc{
		if(position.z+bottom>hitbox[1].z||position.z+top<hitbox[0].z) return float.infinity;
		auto start=Vector3f(position.x,position.y,position.z+0.5f*(bottom+top));
		auto offset=Vector3f(direction.x,direction.y,0.5f*(hitbox[0].z+hitbox[1].z)-start.z);
		float first=0.0f,last=1.0f;
		foreach(i;0..3){
			auto low=hitbox[0][i]-width-start[i], high=hitbox[1][i]+width-start[i];
			if(offset[i]==0.0f){
				if(low>0.0f||high<0.0f) return float.infinity;
				continue;
			}
			auto enter=low/offset[i], leave=high/offset[i];
			if(enter>leave) swap(enter,leave);
			first=max(first,enter);
			last=min(last,leave);
		}
		return first<=last?first:float.infinity;
	}
	bool hits(Vector3f[2] hitbox)@nogc{ return contact(hitbox)<float.infinity; }
	// contains all points of a hitbox that matter for hits
	Vector3f[2] bounds()@nogc{
		auto low=Vector3f(min(0.0f,direction.x)-width,min(0.0f,direction.y)-width,bottom);
		auto high=Vector3f(max(0.0f,direction.x)+width,max(0.0f,direction.y)+width,top);
		return [position+low,position+high];
	}
}

final class SacObject(B){
	char[4] tag;
	char[4] nttTag;
	string name;
	string referenceName; // (does not depend on the language of the player, see referencetexts.d)
	int[RenderMode.max+1] stateIndex=-1;
	B.Mesh[][] meshes;
	B.Texture[] textures;
	B.Texture icon;
	Vector3f[2][] hitboxes_;
	HitboxRotation[] hitboxRotations_;
	bool isSaxs=false;
	SaxsInstance!B saxsi;
	size_t numParts(){ return isSaxs?saxsi.meshes.length:meshes[0].length; }
	B.Material[] materials;
	B.Material[] transparentMaterials;
	B.Material[] shadowMaterials;
	Animation[] animations;
	SacSpell!B[3] abilities;
	SacSpell!B passiveAbility;
	SacSpell!B passiveAbility2;
	immutable(Cre8)* cre8;
	immutable(CreatureData)* data;
	immutable(Wizd)* wizd;
	immutable(Strc)* strc;

	immutable(Sset)* sset;
	immutable(Sset)* meleeSset;

	@property bool isWizard(){
		return !!wizd;
	}
	private bool isPeasant_;
	@property bool isPeasant(){
		return isPeasant_;
	}
	@property bool hasPeasantFSM(){
		return cre8&&cre8.behaviorFSM=="saep";
	}
	@property uint behaviorFlags(){
		return cre8?cre8.behaviorFlags:wizd?wizd.behaviorFlags:0;
	}
	@property uint manaCost(){
		return cre8?cre8.manaCost:0;
	}
	@property bool isSacDoctor(){
		return nttTag==SpellTag.sacDoctor;
	}
	@property bool isHero(){
		return heroCreatures.canFind(nttTag);
	}
	@property bool isFamiliar(){
		return familiarCreatures.canFind(nttTag);
	}
	@property int creaturePriority(){
		return cre8?cre8.spellOrder:0;
	}
	@property bool mustFly(){
		return cre8&&cre8.creatureType=="ylfo";
	}
	@property bool hasNormAnimationFSM(){
		if(cre8) return cre8.creatureType=="mron";
		if(wizd) return wizd.creatureType=="mron";
		return false;
	}
	@property bool isPacifist(){
		return !cre8||cre8.aggressiveness==0||isSacDoctor||isFamiliar;
	}
	bool isBuilding;
	@property float sightRange(){
		if(cre8) return 1.0f/10.0f*cre8.sightRange;
		if(wizd) return 200.0f;
		if(strc||isBuilding) return 75.0f;
		return 0.0f;
	}
	@property float sightFov(){
		static float fov(ushort sightFov){
			return max(0.1f,min(sqrt(sightFov*(1.0f/1000.0f))*2.0f*pi!float/8.0f,pi!float));
		}
		if(cre8) return fov(cre8.sightFov);
		if(wizd) return fov(2000);
		if(strc||isBuilding) return fov(16000);
		return fov(0);
	}
	@property float guardRange(){
		enum guardDistance=50.0f;
		return guardDistance;
	}
	@property bool canRun(){
		return hasAnimationState(AnimationState.run,false);
	}
	@property bool canDie(){
		return hasAnimationState(AnimationState.death0,false);
	}
	@property bool canFly(){
		return hasAnimationState(AnimationState.fly,false);
	}
	@property bool canFlyBackward(){
		return tag=="zgub";
	}
	@property bool seamlessFlyAndHover(){
		return tag=="zgub";
	}
	@property bool movingAfterTakeoff(){
		return tag=="nmdd";
	}
	@property float takeoffTime(){
		if(!hasAnimationState(AnimationState.takeoff)) return 0.0f;
		return cast(float)animations[AnimationState.takeoff].frames.length/animFPS;
	}
	@property bool canAttack(){
		return hasAnimationState(AnimationState.attack0);
	}
	@property RotateOnGround rotateOnGround(){
		if(!data) return RotateOnGround.no;
		return data.rotateOnGround;
	}

	@property CreatureStats creatureStats(int flags){
		int souls;
		float maxHealth=0.0f,regeneration=0.0f,drain=0.0f,maxMana=0.0f;
		float runningSpeed=0.0f,flyingSpeed=0.0f,rangedAccuracy=0.0f,meleeResistance=0.0f;
		int meleeAccuracy=0,meleeEvasion=0;
		float directSpellResistance=0.0f,splashSpellResistance=0.0f;
		float directRangedResistance=0.0f,splashRangedResistance=0.0f;
		static foreach(name;["cre8","wizd"]){{
			mixin(`alias ntt=`~name~`;`);
			if(ntt){
				maxHealth=ntt.health;
				regeneration=ntt.regeneration/60.0f; // convert from amount per minute to amount per second
				drain=ntt.drain*1e-3f;
				maxMana=ntt.mana;
				runningSpeed=ntt.runningSpeed*1e-2f;
				flyingSpeed=ntt.flyingSpeed*1e-2f;
				rangedAccuracy=cast(short)ntt.rangedAccuracy;
				meleeAccuracy=cast(short)ntt.meleeAccuracy;
				meleeEvasion=cast(short)ntt.meleeEvasion;
				meleeResistance=ntt.meleeResistance*1e-3f;
				splashSpellResistance=ntt.splashSpellResistance*1e-3f;
				directSpellResistance=ntt.directSpellResistance*1e-3f;
				splashRangedResistance=ntt.splashRangedResistance*1e-3f;
				directRangedResistance=ntt.directRangedResistance*1e-3f;
			}
		}}
		auto health=maxHealth;
		auto mana=maxMana;
		if(flags & Flags.corpse) health=0.0f;
		else if(flags & Flags.damaged) health/=10.0f;
		flags&=~Flags.corpse&~Flags.damaged;
		return CreatureStats(flags,health,mana,souls,maxHealth,regeneration,drain,maxMana,
		                     runningSpeed,flyingSpeed,rangedAccuracy,meleeAccuracy,meleeEvasion,meleeResistance,
		                     directSpellResistance,splashSpellResistance,
		                     directRangedResistance,splashRangedResistance);
	}
	@property int numSouls(){
		if(!cre8) return 0;
		return cre8.souls;
	}

	@property Vector3f soulDisplacement(){
		if(!data) return Vector3f(0.0f,0.0f,0.0f);
		return data.soulDisplacement;
	}

	@property float manaGainFactor(){
		if(cre8) return cre8.manaGainFactor*1e-3f;
		if(wizd) return wizd.manaGainFactor*1e-3f;
		return 1.0f;
	}

	@property float meleeStrength(){
		if(cre8) return cre8.meleeStrength;
		return 0.0f;
	}

	@property StunnedBehavior stunnedBehavior(){
		if(!data) return StunnedBehavior.normal;
		return data.stunnedBehavior;
	}

	@property bool continuousRegeneration(){
		if(!data) return false;
		return data.continuousRegeneration;
	}

	@property float xpOnKill(){ // TODO: correct?
		// estimated from XP bar screenshots:
		if(isPeasant) return 250.0f;
		if(isManahoar) return 300.0f;
		if(isSacDoctor) return 500.0f;
		// sac wiki (rafradek):
		if(cre8){
			auto level=cre8.spellOrder/100;
			switch(level){
				case 1: return 1500;
				case 2: return 3000;
				case 3: return 3500;
				case 4: return 5000;
				case 5: return 5000;
				case 6: return 5500;
				case 7: return 6500;
				case 9: return 10000;
				default: break;
			}
		}
		if(isWizard) return 5000.0f;
		return 500; // ?
	}

	@property bool hasKnockdown(bool fasterStandupTimes){
		return hasAnimationState(AnimationState.knocked2Floor,fasterStandupTimes);
	}
	@property bool hasFalling(){
		return hasAnimationState(AnimationState.falling,false);
	}
	@property bool hasHitFloor(bool fasterStandupTimes){
		return hasAnimationState(AnimationState.hitFloor,fasterStandupTimes);
	}
	@property bool hasGetUp(bool fasterStandupTimes){
		return hasAnimationState(AnimationState.getUp,fasterStandupTimes);
	}
	@property bool hasFlyDamage(){
		return hasAnimationState(AnimationState.flyDamage,false);
	}
	@property bool canTumble(){
		return hasAnimationState(AnimationState.tumble,false);
	}

	@property bool isManahoar(){
		return tag=="oham";
	}
	@property Vector3f manahoarManaOffset(AnimationState animationState,int frame)in{
		assert(isManahoar);
	}do{
		return saxsi.saxs.positions[0].offset*animations[animationState].frames[frame].matrices[saxsi.saxs.positions[0].bone];
	}
	// TODO: the following logic is duplicated for buildings
	@property bool isManafount(){
		return manafountTags.canFind(tag);
	}
	@property bool isManalith(){
		return manalithTags.canFind(tag);
	}
	@property bool isShrine(){
		return shrineTags.canFind(tag);
	}
	@property bool isAltar(){
		return altarBaseTags.canFind(tag);
	}
	@property bool isAltarRing(){
		return altarRingTags.canFind(tag);
	}

	@property char[4] loopingSound(){
		// TODO: precompute
		if(isManafount) return "tnof";
		if(isManalith) return "htlm";
		if(isAltar||isShrine) return "rifa";
		return "\0\0\0\0";
	}

	Vector3f[2] smallHitbox(Quaternionf rotation,float scale,AnimationState animationState,int frame)@nogc in{
		assert(isSaxs);
	}do{
		auto transforms=animations[animationState].frames[frame].matrices;
		/+return saxsi.saxs.hitboxBones
			.map!(i=>Vector3f(0,0,0)*transforms[i])
			.map!(v=>rotate(rotation,v)).bbox;+/
		return saxsi.saxs.hitboxBones
			.mapf(closure!((i,transforms)=>Vector3f(0,0,0)*transforms[i])(transforms))
			.mapf(closure!((v,rotation)=>rotate(rotation,v))(rotation)).bbox.scaleBox(scale);
	}

	Vector3f[2] largeHitbox(Quaternionf rotation,float scale,AnimationState animationState,int frame)@nogc in{
		assert(isSaxs);
	}do{
		return boneBounds(saxsi.saxs.hitboxBones,rotation,scale,animationState,frame);
	}
	private Vector3f[2] boneBounds(R)(R bones,Quaternionf rotation,float scale,AnimationState animationState,int frame)@nogc{
		auto transforms=animations[animationState].frames[frame].matrices;
		/+return saxsi.saxs.hitboxBones
			.map!(i=>saxsi.saxs.bones[i].hitbox[].map!(x=>x*transforms[i]))
			.joiner.map!(v=>rotate(rotation,v)).bbox;+/
		// (plain loops: this runs for every creature in every frame, in addToProximity)
		auto small=Vector3f(float.max,float.max,float.max);
		auto large=-small;
		foreach(i;bones){
			foreach(ref x;saxsi.saxs.bones[i].hitbox){
				auto p=rotate(rotation,x*transforms[i]);
				static foreach(k;0..3){
					small[k]=min(small[k],p[k]);
					large[k]=max(large[k],p[k]);
				}
			}
		}
		Vector3f[2] result=[small,large];
		return result.scaleBox(scale);
	}

	Vector3f[2] hitbox(Quaternionf rotation,float scale,AnimationState animationState,int frame)@nogc in{
		assert(isSaxs);
	}do{
		if(!data) return largeHitbox(rotation,scale,animationState,frame);
		final switch(data.hitboxType){
			case HitboxType.small:
				return smallHitbox(rotation,scale,animationState,frame);
			case HitboxType.large:
				return largeHitbox(rotation,scale,animationState,frame);
			case HitboxType.largeZ:
				auto sl=smallHitbox(rotation,scale,animationState,frame);
				auto sll=largeHitbox(rotation,scale,animationState,frame);
				sl[0][2]=sll[0][2];
				sl[1][2]=sll[1][2];
				return sl;
			case HitboxType.largeZbot:
				auto sl=smallHitbox(rotation,scale,animationState,frame);
				auto sll=largeHitbox(rotation,scale,animationState,frame);
				sl[0][2]=sll[0][2];
				return sl;
		}
	}

	Vector3f[2] hitbox2d(AnimationState animationState,int frame,Matrix4f modelViewProjectionMatrix)@nogc in{
		assert(isSaxs);
	}do{
		auto transforms=animations[animationState].frames[frame].matrices;
		/+return iota(saxsi.saxs.bones.length)
			.map!(i=>saxsi.saxs.bones[i].hitbox[].map!(x=>x*transforms[i]))
			.joiner.map!(v=>transform(modelViewProjectionMatrix,v)).bbox;+/
		return iota(saxsi.saxs.bones.length)
			.mapf(closure!((i,saxsi,transforms)=>saxsi.saxs.bones[i].hitbox[].mapf(closure!((x,i,transforms)=>x*transforms[i])(i,transforms)))(saxsi,transforms))
			.joiner.mapf(closure!((v,modelViewProjectionMatrix)=>transform(modelViewProjectionMatrix,v))(modelViewProjectionMatrix)).bbox;
	}

	Vector3f[2] hitbox2d(Quaternionf rotation,Matrix4f modelViewProjectionMatrix)@nogc in{
		assert(!isSaxs);
	}do{
		static Vector3f[2] fix(Vector3f[2] hitbox)@nogc {
			hitbox[0].z=max(0,hitbox[0].z);
			return hitbox;
		}
		/+return hitboxes(rotation).map!fix.map!(hbox=>cartesianProduct(only(0,1),only(0,1),only(0,1)).map!(x=>Vector3f(hbox[x[0]].x,hbox[x[1]].y,hbox[x[2]].z)))
			.joiner.map!(v=>transform(modelViewProjectionMatrix,v)).bbox;+/
			float scale=1.0f;
			return hitboxes(rotation,scale).map!fix.map!(hbox=>cartesianProduct(only(0,1),only(0,1),only(0,1)).mapf(closure!((x,hbox)=>Vector3f(hbox[x[0]].x,hbox[x[1]].y,hbox[x[2]].z))(hbox)))
			.joiner.mapf(closure!((v,modelViewProjectionMatrix)=>transform(modelViewProjectionMatrix,v))(modelViewProjectionMatrix)).bbox;
	}

	Vector3f[2] handsFromAnimation(float scale,AnimationState from,AnimationState animationState,int frame)@nogc{
		Vector3f[2] result;
		foreach(i;0..2){
			auto hand=animations[from].hands[i];
			if(hand.bone==0) continue;
			result[i]=scale*(hand.position*animations[animationState].frames[frame].matrices[hand.bone]);
		}
		return result;
	}

	Vector3f[2] hands(float scale,AnimationState animationState,int frame){
		return handsFromAnimation(scale,animationState,animationState,frame);
	}
	Vector3f[2] needle(float scale,AnimationState animationState,int frame){
		Vector3f[2] result;
		if(!isSacDoctor) return result;
		auto hand=Hand(16,Vector3f(0.0f,0.0f,2.2f));
		result[0]=scale*(hand.position*animations[animationState].frames[frame].matrices[hand.bone]);
		result[1]=scale*(animations[animationState].frames[frame].matrices[hand.bone].rotate(Vector3f(0.0f,0.0f,1.0f)));
		return result;
	}
	struct LoadedArrow{
		Vector3f top;
		Vector3f bottom;
		Vector3f front;
		Vector3f hand;
	}
	LoadedArrow loadedArrow(float scale,AnimationState animationState,int frame){
		LoadedArrow result;
		if(!(nttTag==SpellTag.sylph||nttTag==SpellTag.ranger)) return result;
		auto front=animations[animationState].hands[0];
		if(front.bone==0) return result;
		auto matrices=animations[animationState].frames[frame].matrices;
		auto topBone=16;
		auto bottomBone=17;
		auto handBone=11;
		result.top=scale*(Vector3f(0.0f,0.65f,0.0f)*matrices[topBone]);
		result.bottom=scale*(Vector3f(0.0f,-0.60f,0.0f)*matrices[bottomBone]);
		result.front=scale*((front.position+Vector3f(-0.1f,0.4f,0.0f))*matrices[front.bone]);
		result.hand=scale*(Vector3f(0.0f,0.1f,0.05f)*matrices[handBone]);
		return result;
	}
	Vector3f warmongerFlame(float scale,AnimationState animationState,int frame){
		auto hand=Hand(6,Vector3f(-0.1f,1.35f,0.0f));
		return scale*(hand.position*animations[animationState].frames[frame].matrices[hand.bone]);
	}
	Vector3f styxFlame(float scale,AnimationState animationState,int frame){
		auto hand=Hand(6,Vector3f(0.0f,1.1f,0.0f));
		return scale*(hand.position*animations[animationState].frames[frame].matrices[hand.bone]);
	}
	// Flame of the burning fuse of Warmonger and Styx, seconds: remaining time (original: GunheadFuseRun 0x416c90). It moves
	// along the line of the fuse behind the head: to bone 11 until 0.5 seconds are left, then to bone 10. It starts beyond the
	// end of the fuse, as in the original (the models have no visible fuse).
	Vector3f fuseFlame(float scale,AnimationState animationState,int frame,float seconds){
		enum startBone=10,endBone=11;
		auto matrices=animations[animationState].frames[frame].matrices;
		if(matrices.length<=endBone) return Vector3f(0.0f,0.0f,0.0f);
		auto zero=Vector3f(0.0f,0.0f,0.0f);
		auto end=zero*matrices[endBone];
		Vector3f from,to;
		float factor;
		if(seconds>0.5f){
			from=Vector3f(0.0f,-0.5f,0.5f)*matrices[endBone];
			to=end;
			factor=2.0f*seconds-1.0f;
		}else{
			from=end;
			to=zero*matrices[startBone];
			factor=2.0f*max(0.0f,seconds);
		}
		return scale*(to+factor*(from-to));
	}
	Vector3f shotPosition(float scale,AnimationState animationState,int frame,bool fix=false){
		auto hand=animations[fix?AnimationState.shoot0:animationState].hands[0];
		if(hand.bone<0||hand.bone>=animations[animationState].frames[frame].matrices.length) return Vector3f(0.0f,0.0f,0.0f);
		return scale*(hand.position*animations[animationState].frames[frame].matrices[hand.bone]);
	}
	Vector3f firstShotPosition(float scale,AnimationState animationState){
		return shotPosition(scale,animationState,firstShootTick(animationState));
	}
	int castingTime(AnimationState animationState){
		return max(0,min(numFrames(animationState)-1,animations[animationState].castingTime));
	}

	int numAttackTicks(AnimationState animationState){
		return max(1,animations[animationState].numAttackTicks);
	}
	// Time that one melee hit accounts for (the damage is proportional to it). original: the length of the animation divided by the number
	// of its 'atck' events. It is only stored when there is such an event (0x4554cf) and starts at 1 second (0x458d3a), so it stays at
	// 1 second for creatures whose attack animations have none (Rhinok), which hit once at the end of the animation (FSM state ATTK:err!).
	float attackDuration(AnimationState animationState){
		if(animations[animationState].numAttackTicks==0){
			bool hasAttackTicks=false;
			foreach(attack;[AnimationState.attack0,AnimationState.attack1,AnimationState.attack2])
				if(attack<animations.length&&animations[attack].numAttackTicks!=0) hasAttackTicks=true;
			if(!hasAttackTicks) return 1.0f;
		}
		return float(numFrames(animationState))/(animationFramerate(animationState)*numAttackTicks(animationState));
	}
	int animationFramerate(AnimationState animationState){
		return animations[animationState].framerate;
	}
	int firstAttackTick(AnimationState animationState){
		return max(0,min(numFrames(animationState)-1,animations[animationState].firstAttackTick));
	}

	bool hasAttackTick(AnimationState animationState,int frame){
		if(animations[animationState].numAttackTicks==0) return frame+1==animations[animationState].frames.length;
		return animations[animationState].frames[frame].event==AnimEvent.attack;
	}

	@property bool isRanged(){ return data && data.ranged; }
	@property SacSpell!B rangedAttack(){ return isRanged?abilities[0]:null; }
	@property SacSpell!B passiveOnDamage(){ return abilities[2]; } // TODO: rename (e.g., has phoenix shield)
	@property bool hasGhostAbility(){ return passiveOnDamage&&passiveOnDamage.tag==SpellTag.ghost; }

	bool hasLoadTick(AnimationState animationState,int frame){
		return animations[animationState].frames[frame].event==AnimEvent.load;
	}

	int numShootTicks(AnimationState animationState){
		return max(1,animations[animationState].numShootTicks);
	}
	int firstShootTick(AnimationState animationState){
		return max(0,min(numFrames(animationState)-1,animations[animationState].firstShootTick));
	}

	bool hasShootTick(AnimationState animationState,int frame){
		if(animations[animationState].numShootTicks==0) return frame+1==animations[animationState].frames.length;
		return animations[animationState].frames[frame].event==AnimEvent.shoot;
	}

	@property SacSpell!B ability(){ return isRanged?abilities[1]:abilities[0]; }

	Vector3f[2] defaultMeleeHitbox(Quaternionf rotation,float scale,AnimationState animationState,int frame)in{
		assert(isSaxs);
	}do{
		// TODO: this is a guess. what does the game actually do?
		auto hbox=hitbox(rotation,scale,animationState.stance1,0);
		auto center=0.5f*(hbox[0]+hbox[1]);
		auto width=hbox[1].x-hbox[0].x;
		auto depth=hbox[1].y-hbox[0].y;
		auto height=hbox[1].z-hbox[0].z;
		auto size=0.25f*(width+depth);
		auto hitboxCenter=size*rotate(rotation,Vector3f(0.0f,1.0f,0.0f));
		if(nttTag==SpellTag.netherfiend) hitboxCenter*=3.0f;
		else if(nttTag==SpellTag.boulderdash) hitboxCenter*=2.0f;
		else if(nttTag==SpellTag.phoenix) hitboxCenter*=1.5f;
		else if(nttTag==SpellTag.hellmouth) hitboxCenter*=1.5f;
		else hitboxCenter*=1.3f;
		hitboxCenter+=center;
		auto hitboxDimensions=Vector3f(width,depth,height*1.5f);
		if(nttTag==SpellTag.druid){
			hitboxDimensions.x*=1.3f;
			hitboxDimensions.y*=1.3f;
		}
		if(isPeasant){
			hitboxDimensions.x*=1.6f;
			hitboxDimensions.y*=1.6f;
		}
		if(nttTag==SpellTag.phoenix){
			hitboxCenter.z-=5.0f;
			hitboxDimensions.z*=1.2f;
		}
		return [hitboxCenter-0.5f*hitboxDimensions,hitboxCenter+0.5f*hitboxDimensions];
	}

	Vector3f[2] meleeHitbox(bool isFlying,Quaternionf rotation,float scale,AnimationState animationState,int frame)in{
		assert(isSaxs);
	}do{
		// TODO: do we even want this at all?
		/+auto hbox=hitbox(rotation,animationState.stance1,0);
		if(nttTag!=SpellTag.dragon){
			auto size=0.5f*boxSize(hbox).length;
			Vector3f[6] fistLoc;
			int nFistLoc=0;
			AnimationState[1] currentAnimation=animationState;
			scope const(AnimationState)[] attackAnimations;
			with(AnimationState){
				static immutable attackCandidatesOnGround=[attack0,attack1,attack2];
				static immutable attackCandidatesInAir=[flyAttack];
				immutable const(AnimationState)[] animations;
				if(isFlying) attackAnimations=attackCandidatesInAir;
				else attackAnimations=attackCandidatesOnGround;
			}
			foreach(attackAnimation;attackAnimations)
				if(animationState==attackAnimation)
					attackAnimations=currentAnimation[];
			foreach(attackAnimation;attackAnimations){
				if(!hasAnimationState(attackAnimation)) continue;
				auto hands=hands(attackAnimation,firstAttackTick(attackAnimation));
				foreach(i;0..2){
					fistLoc[nFistLoc++]=hands[i];
					if(!isNaN(fistLoc[nFistLoc-1].x)){
						fistLoc[nFistLoc-1]=rotate(rotation,fistLoc[nFistLoc-1]);
					}else nFistLoc--;
				}
			}
			if(nFistLoc>0){
				Vector3f[2] hitbox=[fistLoc[0],fistLoc[0]];
				foreach(i;1..nFistLoc){
					hitbox[0].x=min(hitbox[0].x,fistLoc[i].x);
					hitbox[0].y=min(hitbox[0].y,fistLoc[i].y);
					hitbox[0].z=min(hitbox[0].z,fistLoc[i].z);
					hitbox[1].x=max(hitbox[1].x,fistLoc[i].x);
					hitbox[1].y=max(hitbox[1].y,fistLoc[i].y);
					hitbox[1].z=max(hitbox[1].z,fistLoc[i].z);
				}
				hitbox[0]-=0.5f*size;
				hitbox[1]+=0.5f*size;
				return hitbox;
			}
		}+/
		return defaultMeleeHitbox(rotation,scale,animationState,frame);
	}

	// The hitbox as in the original (SAXSINSTANCE::UpdateBBox, game3d.dll 0x160287c0), before the creature is rotated. It contains six
	// points for each hitbox bone, two on each axis of the bone. The original confuses the rows and columns of the bone matrix here, so
	// the points are not on the box of the bone. On average, the result is a bit smaller than largeHitbox.
	private Vector3f[2] originalBox(float scale,AnimationState animationState,int frame)@nogc{
		auto transforms=animations[animationState].frames[frame].matrices;
		auto small=Vector3f(float.max,float.max,float.max);
		auto large=-small;
		foreach(i;saxsi.saxs.hitboxBones){
			auto box=&saxsi.saxs.bones[i].hitbox;
			auto center=Vector3f(0.0f,0.0f,0.0f)*transforms[i];
			Vector3f[3] rows=[ // (the axes of the coordinate system of the files, see fromSXMD)
				Vector3f(-1.0f,0.0f,0.0f)*transforms[i]-center,
				Vector3f(0.0f,0.0f,1.0f)*transforms[i]-center,
				Vector3f(0.0f,-1.0f,0.0f)*transforms[i]-center,
			];
			float[2][3] distances=[
				[-(*box)[0].x,-(*box)[1].x],
				[(*box)[0].z,(*box)[2].z],
				[-(*box)[6].y,-(*box)[5].y],
			];
			static foreach(axis;0..3){
				foreach(distance;distances[axis]){
					auto p=center+distance*Vector3f(rows[0][axis],rows[1][axis],rows[2][axis]);
					static foreach(k;0..3){
						small[k]=min(small[k],p[k]);
						large[k]=max(large[k],p[k]);
					}
				}
			}
		}
		Vector3f[2] result=[small,large];
		return result.scaleBox(scale);
	}

	// (as in the original, the box around the pose is rotated, not the pose: usually, it is smaller if the creature faces a diagonal)
	Vector3f[2] originalHitbox(Quaternionf rotation,float scale,AnimationState animationState,int frame)@nogc in{
		assert(isSaxs);
	}do{
		return rotateHitbox(rotation,1.0f,originalBox(scale,animationState,frame),HitboxRotation.faceCenters);
	}
	// original: see ObjectState.Settings.originalMelee
	Vector3f[2] hitbox(Quaternionf rotation,float scale,AnimationState animationState,int frame,bool original)@nogc{
		return original?originalHitbox(rotation,scale,animationState,frame):hitbox(rotation,scale,animationState,frame);
	}

	// what a melee attack can hit, relative to the position of the creature. length: see MeleeSweep
	MeleeSweep meleeSweep(Quaternionf rotation,float scale,AnimationState animationState,int frame,float length)@nogc in{
		assert(isSaxs);
	}do{
		auto identity=Quaternionf.identity();
		auto box=originalHitbox(rotation,scale,animationState,frame);
		auto allBones=iota(1,cast(int)saxsi.saxs.bones.length); // (bone 0 is the root, it has no box)
		auto bounds=rotateHitbox(rotation,1.0f,boneBounds(allBones,identity,scale,animationState,frame),HitboxRotation.corners);
		auto facing=rotate(rotation,Vector3f(0.0f,1.0f,0.0f));
		auto reach=length+(facing.x<0.0f?-box[0].x:box[1].x)+(facing.y<0.0f?-box[0].y:box[1].y);
		auto width=0.25f*(box[1].xy-box[0].xy).length;
		return MeleeSweep(Vector3f(0.0f,0.0f,0.0f),reach*facing.xy,width,bounds[0].z,bounds[1].z);
	}

	private static Vector3f[2] rotateHitbox(Quaternionf rotation,float scale,Vector3f[2] hitbox,HitboxRotation hitboxRotation)@nogc{
		if(hitboxRotation==HitboxRotation.none) return [scale*hitbox[0],scale*hitbox[1]];
		auto center=rotate(rotation,0.5f*(hitbox[0]+hitbox[1]));
		auto size=0.5f*(hitbox[1]-hitbox[0]);
		Vector3f[3] axes=[ // from the center of the box to the centers of its faces
			rotate(rotation,Vector3f(size.x,0.0f,0.0f)),
			rotate(rotation,Vector3f(0.0f,size.y,0.0f)),
			rotate(rotation,Vector3f(0.0f,0.0f,size.z)),
		];
		auto extent=Vector3f(0.0f,0.0f,0.0f);
		foreach(ref axis;axes){
			foreach(i;0..3){
				if(hitboxRotation==HitboxRotation.corners) extent[i]+=abs(axis[i]);
				else extent[i]=max(extent[i],abs(axis[i]));
			}
		}
		return [scale*(center-extent),scale*(center+extent)];
	}

	// Axis-aligned hitboxes of the rotated model, relative to its position (original: MODEL::GetCollision, game3d.dll 0x1601b550).
	auto hitboxes(Quaternionf rotation,float scale)/+@nogc+/ in{
		assert(!isSaxs);
	}do{
		return zip(rotation.repeat,scale.repeat,hitboxes_,hitboxRotations_).map!(x=>rotateHitbox(x.expand));
	}

	struct MaterialConfig{
		int sunBeamPart=-1;
		int locustWingPart=-1;
		int transparentShinyParts=0;
		int shinyPart=-1;
	}

	private void updateName(){ name=texts.get(nttTag,""); }
	static void updateNames(){ // (the language was changed)
		foreach(obj;objects) obj.updateName();
		foreach(obj;overrides) obj.updateName();
	}
	private void initializeNTTData(char[4] tag,char[4] nttTag){
		this.tag=tag;
		this.nttTag=nttTag;
		updateName();
		this.referenceName=referenceNameOf(nttTag);
		cre8=nttTag in cre8s;
		wizd=nttTag in wizds;
		strc=nttTag in strcs;
		isBuilding=!!(tag in bldgModls); // TODO: better way to detect this?
		if(cre8){
			sset=cre8.creatureSSET in ssets;
			meleeSset=cre8.meleeSSET in ssets;
		}else if(wizd) sset=wizd.wizardSSET in ssets;
		if(cre8||wizd) data=creatureDataByTag(nttTag);
		enforce((cre8 !is null)+(wizd !is null)+(strc !is null)<=1);
		auto iconTag=cre8?cre8.icon:wizd?wizd.icon:strc?strc.icon:cast(char[4])"\0\0\0\0";
		if(iconTag!="\0\0\0\0"){
			enforce(iconTag in icons,text(iconTag," ",icons));
			icon=B.makeInterfaceTexture(loadTXTR(icons[iconTag]));
		}
		if(cre8){
			static foreach(i;0..3){
				if(mixin(text(`cre8.ability`,i))!="\0\0\0\0")
					abilities[i]=SacSpell!B.get(mixin(text(`cre8.ability`,i)));
			}
			if(cre8.passiveAbility!="\0\0\0\0")
				passiveAbility=SacSpell!B.get(cre8.passiveAbility);
			if(cre8.passiveAbility2!="\0\0\0\0")
				passiveAbility2=SacSpell!B.get(cre8.passiveAbility2);
		}
		MaterialConfig conf;
		// TODO: this is a hack:
		auto kind=tag;
		reverse(kind[]);
		// sunbeams
		if(kind.among("pcsb","casb")) conf.sunBeamPart=0;
		// manaliths
		if(kind.among("mana","cama")) conf.transparentShinyParts=1<<0;
		if(kind.among("jman","stam","pyma")) conf.transparentShinyParts=1<<1;
		// crystals
		if(kind.among("crpt","stc1","stc2","stc3","sfir","stst")) conf.transparentShinyParts=1<<0;
		if(kind.among("sfor")) conf.transparentShinyParts=1<<0;
		if(kind.among("SAW1","SAW2","SAW3","SAW4","SAW5")) conf.transparentShinyParts=1<<0;
		if(kind.among("ST01","ST02","ST03")) conf.transparentShinyParts=1<<0;
		// ethereal altar, ethereal sunbeams
		if(kind.among("ea_b","ea_r","esb1","esb2","esb_","etfn")) conf.sunBeamPart=0;
		// "eis1","eis2", "eis3", "eis4" ?
		if(kind.among("st4a")){
			conf.transparentShinyParts=1<<0;
			conf.sunBeamPart=1;
		}
		// locust wings
		if(kind.among("bugz")) conf.locustWingPart=3;
		if(kind.among("bold")) conf.shinyPart=0;
		// dragon fire
		if(kind.among("dfir")) conf.transparentShinyParts=1<<0|1<<1;
		if(!materials.length) materials=B.createMaterials(this,conf);
		if(!transparentMaterials.length) transparentMaterials=B.createTransparentMaterials(this);
		if(!shadowMaterials.length) shadowMaterials=B.createShadowMaterials(this);
	}
	static SacObject!B[char[4]] overrides;
	void setOverride(){ // (uses GC)
		overrides[tag]=this;
		foreach(obj;objects) if(obj.tag==tag){
			enforce(obj.isSaxs==isSaxs,"unsupported override");
			obj.isSaxs=isSaxs;
			obj.saxsi=saxsi;
			obj.meshes=meshes;
			obj.textures=textures;
			obj.materials=materials;
			obj.transparentMaterials=transparentMaterials;
			obj.shadowMaterials=shadowMaterials;
		}
	}
	private this(T)(char[4] tag,T* hack) if(is(T==Creature)||is(T==Wizard)){
		isSaxs=true;
		auto data=creatureDataByTag(tag);
		enforce(!!data, tag[]);
		static if(is(T==Creature)){
			enforce(!!(tag in cre8s),text("unknown creature tag '",tag,"'"));
			auto dat2=&cre8s[tag];
		}else static if(is(T==Wizard)){
			enforce(!!(tag in wizds),text("unknown wizard tag '",tag,"'"));
			auto dat2=&wizds[tag];
		}
		else static assert(0);
		enforce(dat2.saxsModel in saxsModls,text("unknown SAXS model tag '",dat2.saxsModel,"' for object '",tag,"'"));
		auto model=saxsModls[dat2.saxsModel];
		saxsi=SaxsInstance!B(loadSaxs!B(model));
		auto anims=&dat2.animations;
		auto animIDs=dat2.animations.animations[];
		isPeasant_=peasantTags.canFind(tag);
		animations=new Animation[](animIDs.length+(isPeasant?4:0));
		foreach(i,ref animID;animIDs){
			static immutable string[2][] bad=[["2fwc","oppx"],["pezH","tsZB"],["glsd","tsGB"],["ycrp","tsTS"],
			                                  ["bobs","tsZB"],["guls","tsGB"],["craa","tsGB"],["crpd","tsTS"]];
			if(!(animID=="rezW"||animID[0..2]=="00"||bad.any!(x=>x[0]==tag&&x[1]==animID))){
				auto anim=getSaxsAnim(model,animID);
				if(fileExists(anim)&&(!(&animID !is &dat2.animations.stance1 && animID==dat2.animations.stance1)
				                  ||i==AnimationState.hover)
				){
					auto animation=loadSXSK(anim,saxsi.saxs.scaling);
					auto ok=animation.compile(saxsi.saxs);
					if(!ok) writeln("warning: ",animID," is bad for ",tag);
					animations[i]=animation;
				}
			}
		}
		if(isPeasant){
			with(AnimationState){
				animations[fly]=animations[land]=Animation.init;
				static foreach(i,state;[flyDeath/+pullDown+/,flyDamage/+dig+/,takeoff/+cower+/,flyAttack/+talkCower+/]){
					animations[pullDown+i]=animations[state];
					animations[state]=Animation.init;
				}
			}
		}
		if(tag.among(SpellTag.gremlin,SpellTag.seraph))
			with(AnimationState) swap(animations[shoot0],animations[shoot1]);
		if(dat2.saxsModel in overrides){
			auto sac=overrides[dat2.saxsModel];
			enforce(sac.isSaxs,"unsupported override");
			saxsi=sac.saxsi;
			this.textures=sac.textures;
			this.materials=sac.materials;
			this.transparentMaterials=sac.transparentMaterials;
			this.shadowMaterials=sac.shadowMaterials;
		}else{
			static if(__traits(hasMember,B,"modModelLoaded")) B.modModelLoaded(tag,dat2.saxsModel,saxsi.saxs);
			auto stanceAnim=animations[AnimationState.stance1];
			enforce(stanceAnim.frames.length>0,text("missing or empty stance1 animation for object '",tag,"' (model '",model,"')"));
			saxsi.createMeshes(stanceAnim.frames[0]);
		}
		initializeNTTData(dat2.saxsModel,tag);
		if(isSacDoctor){
			animations[AnimationState.death0]=animations[cast(AnimationState)SacDoctorAnimationState.dance];
		}
		//if(isWizard) printWizardStats(this,false);
	}
	static SacObject!B[char[4]] objects;
	static void resetStateIndex(){
		foreach(tag,obj;objects) obj.stateIndex[]=-1;
	}
	static SacObject!B getSAXS(T)(char[4] tag)if(is(T==Creature)||is(T==Wizard)){ // (uses GC)
		if(auto r=tag in objects) return *r;
		auto timer=frameprof.timeLoad(frameprof.LoadKind.model,tag[]);
		return objects[tag]=new SacObject!B(tag,(T*).init); // hack
	}

	private this(T)(char[4] tag, T* hack) if(is(T==Structure)){
		enforce(!!(tag in bldgModls),text("unknown structure tag '",tag,"'"));
		auto mt=loadMRMM!B(bldgModls[tag],1.0f);
		meshes=mt[0];
		textures=mt[1];
		hitboxes_=mt[2];
		hitboxRotations_=mt[3];
		initializeNTTData(tag,tag);
	}
	static SacObject!B getBLDG(char[4] tag){ // (uses GC)
		if(auto r=tag in objects) return *r;
		auto timer=frameprof.timeLoad(frameprof.LoadKind.model,tag[]);
		return objects[tag]=new SacObject!B(tag,(Structure*).init); // hack
	}

	private this(T)(char[4] tag, T* hack) if(is(T==Widgets)){ // (uses GC)
		enforce(!!(tag in widgModls),text("unknown widget tag '",tag,"'"));
		auto mt=loadWIDG!B(widgModls[tag]);
		meshes=[[mt[0]]];
		textures=[mt[1]];
		initializeNTTData(tag,tag);
	}
	static SacObject!B getWIDG(char[4] tag){ // (uses GC)
		if(auto r=tag in objects) return *r;
		auto timer=frameprof.timeLoad(frameprof.LoadKind.model,tag[]);
		return objects[tag]=new SacObject!B(tag,(Widgets*).init); // hack
	}

	static SacObject!B get(char[4] tag){
		if(auto r=tag in objects) return *r;
		if(tag in wizds) return getSAXS!Wizard(tag);
		if(tag in cre8s) return getSAXS!Creature(tag);
		if(tag in bldgModls) return getBLDG(tag);
		if(tag in widgModls) return getWIDG(tag);
		enforce(0,text("bad tag: ",tag));
		assert(0);
	}

	this(string filename, float zfactorOverride=float.nan,string animation=""){ // (uses GC)
		enforce(filename.endsWith(".MRMM")||filename.endsWith(".3DSM")||filename.endsWith(".WIDG")||filename.endsWith(".SXMD"),filename);
		enforce(filename.length>=9,text("model filename too short to contain a 4-character tag: ",filename));
		char[4] tag=filename[$-9..$-5][0..4];
		reverse(tag[]);
		switch(filename[$-4..$]){
			case "MRMM":
				auto mt=loadMRMM!B(filename, 1.0f);
				meshes=mt[0];
				textures=mt[1];
				hitboxes_=mt[2];
				hitboxRotations_=mt[3];
				break;
			case "3DSM":
				auto mt=load3DSM!B(filename, 1.0f);
				meshes=[mt[0]];
				textures=mt[1];
				break;
			case "WIDG":
				auto mt=loadWIDG!B(filename);
				meshes=[[mt[0]]];
				textures=[mt[1]];
				break;
			case "SXMD":
				isSaxs=true;
				saxsi=SaxsInstance!B(loadSaxs!B(filename));
				if(!isNaN(zfactorOverride)) saxsi.saxs.zfactor=zfactorOverride;
				import std.range, std.array;
				if(animation.length)
					loadAnimation(animation);
				if(!animations.length){
					auto anim=Animation(0,int.max,0,int.max,int.max,(Hand[2]).init,[Pose(Vector3f(0,0,0),AnimEvent.none,facingQuaternion(0).repeat(saxsi.saxs.bones.length).array)]);
					static if(gpuSkinning)
						anim.compile(saxsi.saxs);
					animations=[anim];
				}
				saxsi.createMeshes(animations[0].frames[0]);
				break;
			default:
				assert(0);
		}
		initializeNTTData(tag,tag in tagsFromModel?tagsFromModel[tag]:tag);
	}

	void setMeshes(B.Mesh[] meshes,Pose pose=Pose.init){ // (uses GC)
		if(isSaxs){ // TODO: transfer to BoneMesh using the pose
			/*isSaxs=false;
			enforce(meshes.length<=meshes.length);
			this.meshes=meshes;
			this.textures=saxsi.saxs.bodyParts.map!((ref p)=>p.texture).array[0..meshes.length];*/
			import saxs2obj;
			auto transferred=transferModel!B(meshes,saxsi.saxs,pose);
			if(transferred.length>saxsi.meshes.length){ // TODO: handle
				stderr.writeln("warning: ",transferred.length," body parts given, taking first ",saxsi.meshes.length);
				transferred=transferred[0..saxsi.meshes.length];
			}
			enforce(transferred.length<=saxsi.meshes.length);
			while(transferred.length<saxsi.meshes.length){
				auto emptyMesh=B.makeBoneMesh(1,1);
				B.finalizeBoneMesh(emptyMesh);
				transferred~=emptyMesh;
			}
			saxsi.meshes=transferred;
		}else{
			this.meshes=[meshes];
		}
	}
	void setNormal(B.Texture[] normals){
		foreach(i,t;normals)
			materials[i].normal=t;
	}
	void setDiffuse(B.Texture[] textures){
		this.textures=textures;
		foreach(i,t;textures){
			materials[i].diffuse=t;
			transparentMaterials[i].diffuse=t;
		}
	}

	void loadAnimation(string animation){ // (just for testing) (uses GC)
		enforce(animations.length<=1);
		auto anim=loadSXSK(animation,saxsi.saxs.scaling);
		static if(gpuSkinning)
			anim.compile(saxsi.saxs);
		animations=[anim];
	}

	private bool needsAnimationFix(AnimationState state,bool fasterStandupTimes){
		if(!fasterStandupTimes) return false;
		switch(nttTag)with(WizardTag){
			default: return false;
			case yogo,seerix,acheron,ambassadorButa,charlotte,shakti,marduk:
				switch(state)with(AnimationState){
					default: return false;
					case hitFloor: return true;
				}
			/+case abraxus:
				switch(state)with(AnimationState){
					default: return false;
					case hitFloor,knocked2Floor: return true;
				}+/
		}
	}
	private AnimationState fixAnimation(AnimationState state){
		switch(nttTag)with(WizardTag){
			default: return state;
			case yogo,seerix,acheron,ambassadorButa,charlotte,shakti,marduk:
				switch(state)with(AnimationState){
					default: return state;
					case hitFloor: return knocked2Floor;
				}
			/+case abraxus:
				switch(state)with(AnimationState){
					default: return state;
					case hitFloor,knocked2Floor: return cast(AnimationState)(AnimationState.max+1);
				}+/
		}
	}
	final bool hasAnimationState(AnimationState state)in{
		assert(!needsAnimationFix(state,true));
	}do{
		return state<animations.length&&animations[state].frames.length;
	}
	final bool hasAnimationState(AnimationState state,bool fasterStandupTimes){
		if(!needsAnimationFix(state,fasterStandupTimes)) return state<animations.length&&animations[state].frames.length;
		auto fixed=fixAnimation(state);
		return fixed<animations.length&&animations[fixed].frames.length;
	}
	final int numFrames(AnimationState state)in{
		assert(!needsAnimationFix(state,true));
	}do{
		return isSaxs?cast(int)animations[state].frames.length:0;
	}
	final int numFrames(AnimationState state,bool fasterStandupTimes){
		if(!isSaxs) return 0;
		if(!needsAnimationFix(state,fasterStandupTimes)) return cast(int)animations[state].frames.length;
		return cast(int)animations[fixAnimation(state)].frames.length;
	}

	// the animation whose frames getRenderFrame uses for state
	final AnimationState renderAnimationState(AnimationState state,bool fasterStandupTimes){
		return needsAnimationFix(state,fasterStandupTimes)?fixAnimation(state):state;
	}
	Pose getRenderFrame(AnimationState state,size_t frame,bool fasterStandupTimes)in{
		if(!needsAnimationFix(state,fasterStandupTimes)) assert(frame<numFrames(state,fasterStandupTimes),text(tag," ",state," ",frame," ",numFrames(state)));
		else assert(frame<numFrames(fixAnimation(state),fasterStandupTimes));
	}do{
		// enforce(saxsi.saxs.bodyParts.length==meshes.length); // TODO: why can this fail?
		if(!needsAnimationFix(state,fasterStandupTimes)) return animations[state].frames[frame];
		return animations[fixAnimation(state)].frames[frame];
	}
}

void printWizardStats(B)(SacObject!B wizard,bool fasterStandupTimes){
	import animations;
	writeln(wizard.name);
	writeln("casting:");
	foreach(stationary;[true,false]){
		writeln(stationary?"stationary:":"walking:");
		auto start=wizard.numFrames(stationary?AnimationState.spellcastStart:AnimationState.runSpellcastStart)*updateAnimFactor;
		auto mid=wizard.numFrames(stationary?AnimationState.spellcast:AnimationState.runSpellcast)*updateAnimFactor;
		//auto end=wizard.numFrames(stationary?AnimationState.spellcastEnd:AnimationState.runSpellcastEnd)*updateAnimFactor;
		auto castingTime=wizard.castingTime(stationary?AnimationState.spellcastEnd:AnimationState.runSpellcastEnd)*updateAnimFactor;
		writeln("start: ",start,"\t\tmid: ",mid,"\t\tend: ",castingTime);
	}
	auto d0=wizard.numFrames(AnimationState.death0)*updateAnimFactor;
	auto d1=wizard.numFrames(AnimationState.death1)*updateAnimFactor;
	auto d2=wizard.numFrames(AnimationState.death2)*updateAnimFactor;
	writeln("deaths: ",d0," ",d1," ",d2);
	auto cr=wizard.numFrames(AnimationState.corpseRise)*updateAnimFactor;
	writeln("corpse rise: ",cr);
	writeln("death with rise: ",d0+cr," ",d1+cr," ",d2+cr);
	auto rv=wizard.numFrames(AnimationState.float2Stance)*updateAnimFactor;
	writeln("revive: ",rv);
	writeln("death with rise and revive: ",d0+cr+rv," ",d1+cr+rv," ",d2+cr+rv);
	auto kd=(wizard.hasAnimationState(AnimationState.knocked2Floor,fasterStandupTimes)?wizard.numFrames(AnimationState.knocked2Floor,fasterStandupTimes):0)*updateAnimFactor;
	auto fd=(wizard.hasAnimationState(AnimationState.hitFloor,fasterStandupTimes)?wizard.numFrames(AnimationState.hitFloor,fasterStandupTimes):0)*updateAnimFactor;
	auto gu=(wizard.hasAnimationState(AnimationState.getUp,fasterStandupTimes)?wizard.numFrames(AnimationState.getUp):0)*updateAnimFactor;
	writeln("fall down and get up: ",fd,"+",gu,"=",fd+gu);
	writeln("knockdown and get up: ",kd,"+",gu,"=",kd+gu);
	auto ds=wizard.numFrames(AnimationState.damageBack)*updateAnimFactor;
	writeln("damage stun: ",ds);
	auto hb=wizard.hitbox(Quaternionf.identity(),AnimationState.stance1,0);
	writeln("hitbox: ",boxSize(hb)[].map!text.join("×"));
}

final class SacBuilding(B){
	char[4] tag;
	B.Texture icon;
	string name;
	immutable(Bldg)* bldg;
	@property int flags(){ return bldg.flags; }
	@property int maxHealth(){ return bldg.maxHealth; }
	int regeneration;
	@property immutable(BldgComponent)[] components(){ return bldg.components; }
	@property ref immutable(ubyte[8][8]) ground(){ return bldg.ground; }
	// TODO: some of the following functionality is duplicated in SacObject
	bool isManafount(){
		return bldg.header.numComponents==1&&manafountTags.canFind(bldg.components[0].tag);
	}
	bool isManalith(){
		return bldg.header.numComponents==1&&manalithTags.canFind(bldg.components[0].tag);
	}
	bool isShrine(){
		return bldg.header.numComponents==1&&shrineTags.canFind(bldg.components[0].tag);
	}
	bool isAltar(){
		return bldg.header.numComponents>=1&&altarBaseTags.canFind(bldg.components[0].tag);
	}
	bool isStratosAltar(){
		return bldg.header.numComponents>=1&&bldg.components[0].tag=="tprc";
	}
	bool isEtherealAltar(){
		return bldg.header.numComponents>=1&&bldg.components[0].tag=="b_ae";
	}
	bool isPeasantShelter(){
		return !!(bldg.header.flags&BldgFlags.shelter)||isAltar;
	}
	Vector3f flamePosition(){
		auto offset=bldg.flamePosition;
		return Vector3f(offset[0],offset[1],offset[2]);
	}
	Vector3f victimPosition(){
		auto offset=bldg.victimPosition;
		return Vector3f(offset[0],offset[1],offset[2]);
	}

	bool canBurn(){ return !!(bldg.flags&BldgFlags.burnable); }
	int burnThreshold(){ return cast(int)(bldg.maxHealth*bldg.unknown1[0]); } // original: 0x46520f

	float xpOnDestruction(){ return 5000.0f; } // TODO: ok?

	private void updateName(){
		if(isAltar) name=texts.get("1tla","Altar"); // TODO: ultimate altars
		else if(isManalith) name=null;
		else if(isManafount) name=texts.get("tnof","Mana Fountain");
		else switch(tag){ // TODO: get rid of this
			case pyrodraulicDynamoTag: name=texts.get(tag,"Pyrodraulic Dynamo"); break;
			case pyrosMagnifryerTag: name=texts.get(tag,"Pyro's Magnyfryer"); break;
			default: name=texts.get(tag,null); break; // TODO: ok?
		}
	}
	static void updateNames(){ foreach(building;buildings) building.updateName(); } // (the language was changed)
	static SacBuilding!B[char[4]] buildings;
	static SacBuilding!B get(char[4] tag){ // (uses GC)
		if(auto r=tag in buildings) return *r;
		auto timer=frameprof.timeLoad(frameprof.LoadKind.model,tag[]);
		return buildings[tag]=new SacBuilding!B(tag);
	}
	this(char[4] tag){
		this.tag=tag;
		this.bldg=tag in bldgs;
		enforce(!!bldg,text("bad tag: ",tag));
		if(isAltar){
			icon=B.makeInterfaceTexture(loadTXTR(icons["1tla"])); // SacEngine extension: original has altar icons only for persephone altar
		}else if(isManalith){
			icon=B.makeInterfaceTexture(loadTXTR(icons["anam"])); // SacEngine extension: original does not have manalith icons
		}
		updateName();
		// regeneration
		if(isManalith||isShrine){
			regeneration=75;
		}else{
			regeneration=0;
		}
	}
}

final class SacSky(B){
	enum scaling=4*10.0f*256.0f;
	enum dZ=-0.05, undrZ=-0.25, skyZ=0.25, relCloudLoc=0.7;
	enum numSegs=64, numTextureRepeats=8;
	enum energy=1.7f;

	Vector2f sunSkyRelLoc(Vector3f cameraPos){
		auto sunPos=Vector3f(0,0,skyZ*scaling);
		auto adjCamPos=cameraPos-Vector3f(1280.0f,1280.0f,dZ*scaling+1);
		float zDiff=sunPos.z-adjCamPos.z;
		float tZDiff=scaling*skyZ*(1-relCloudLoc);
		auto intersection=sunPos+(adjCamPos-sunPos)*tZDiff/zDiff;
		return intersection.xy/(scaling/2);
	}

	union{
		B.Mesh[5] meshes;
		struct{
			B.Mesh skyb;
			B.Mesh skyt;
			B.Mesh sun;
			B.Mesh sky;
			B.Mesh undr;
		}
	}

	this(){
		skyb=B.makeMesh(2*(numSegs+1),2*numSegs);
		foreach(i;0..numSegs+1){
			auto angle=2*pi!float*i/numSegs, ca=cos(angle), sa=sin(angle);
			skyb.vertices[2*i]=Vector3f(0.5*ca*0.8,0.5*sa*0.8,undrZ)*scaling;
			skyb.vertices[2*i+1]=Vector3f(0.5*ca,0.5*sa,0)*scaling;
			auto txc=cast(float)i*numTextureRepeats/numSegs;
			skyb.texcoords[2*i]=Vector2f(txc,0);
			skyb.texcoords[2*i+1]=Vector2f(txc,1);
		}
		foreach(i;0..numSegs){
			skyb.indices[2*i]=[2*i,2*i+1,2*(i+1)];
			skyb.indices[2*i+1]=[2*(i+1),2*i+1,2*(i+1)+1];
		}
		skyb.generateNormals();
		B.finalizeMesh(skyb);

		skyt=B.makeMesh(2*(numSegs+1),2*numSegs);
		foreach(i;0..numSegs+1){
			auto angle=2*pi!float*i/numSegs, ca=cos(angle), sa=sin(angle);
			skyt.vertices[2*i]=Vector3f(0.5*ca,0.5*sa,0)*scaling;
			skyt.vertices[2*i+1]=Vector3f(0.5*ca,0.5*sa,skyZ)*scaling;
			auto txc=cast(float)i*numTextureRepeats/numSegs;
			skyt.texcoords[2*i]=Vector2f(txc,1);
			skyt.texcoords[2*i+1]=Vector2f(txc,0);
		}
		foreach(i;0..numSegs){
			skyt.indices[2*i]=[2*i,2*i+1,2*(i+1)];
			skyt.indices[2*i+1]=[2*(i+1),2*i+1,2*(i+1)+1];
		}
		skyt.generateNormals();
		B.finalizeMesh(skyt);

		sun=B.makeMesh(4,2);
		copy(iota(4).map!(i=>Vector3f((-0.5+(i==1||i==2))*0.25,(-0.5+(i==2||i==3))*0.25,skyZ)*scaling),sun.vertices);
		copy(iota(4).map!(i=>Vector2f((i==1||i==2),(i==2||i==3))),sun.texcoords);
		sun.indices[0]=[0,2,1];
		sun.indices[1]=[0,3,2];
		sun.generateNormals();
		B.finalizeMesh(sun);

		sky=B.makeMesh(4,2);
		copy(iota(4).map!(i=>Vector3f(-0.5+(i==1||i==2),-0.5+(i==2||i==3),skyZ*relCloudLoc)*scaling),sky.vertices);
		copy(iota(4).map!(i=>Vector2f(4*(i==1||i==2),4*(i==2||i==3))),sky.texcoords);
		sky.indices[0]=[0,2,1];
		sky.indices[1]=[0,3,2];
		sky.generateNormals();
		B.finalizeMesh(sky);

		undr=B.makeMesh(4,2);
		copy(iota(4).map!(i=>Vector3f((-0.5+(i==1||i==2)),(-0.5+(i==2||i==3)),undrZ)*scaling),undr.vertices);
		copy(iota(4).map!(i=>Vector2f((i==1||i==2),(i==2||i==3))),undr.texcoords);
		undr.indices[0]=[0,1,2];
		undr.indices[1]=[0,2,3];
		undr.generateNormals();
		B.finalizeMesh(undr);
	}
}

enum SoulColor{
	blue,
	red,
	green,
}

B.Mesh[] makeSpriteMeshes(B,bool doubleSided=false,bool reverseOrder=false)(int nU,int nV,float width,float height,float texWidth=1.0f,float texHeight=1.0f){ // TODO: replace with shader
	auto meshes=new B.Mesh[](nU*nV);
	foreach(i,ref mesh;meshes){
		mesh=B.makeMesh(4,doubleSided?4:2);
		static if(reverseOrder) int u=cast(int)(meshes.length-1-i)%nU,v=cast(int)(meshes.length-1-i)/nU;
		else int u=cast(int)i%nU,v=cast(int)i/nU;
		foreach(k;0..4) mesh.vertices[k]=Vector3f(-0.5f*width+width*(k==1||k==2),-0.5f*height+height*(k==2||k==3),0.0f);
		foreach(k;0..4) mesh.texcoords[k]=Vector2f(texWidth/nU*(u+(k==1||k==2)),texHeight/nV*(v+(k==0||k==1)));
		static if(doubleSided) static immutable uint[3][] indices=[[0,1,2],[2,3,0],[0,2,1],[2,0,3]];
		else static immutable uint[3][] indices=[[0,1,2],[2,3,0]];
		mesh.indices[]=indices[];
		mesh.generateNormals();
		B.finalizeMesh(mesh);
	}
	return meshes;
}

B.SubQuad[] makeSpriteMeshes2d(B)(int nU,int nV,float width,float height,float texWidth=1.0f,float texHeight=1.0f){ // TODO: replace with shader
	auto meshes=new B.SubQuad[](nU*nV);
	foreach(i,ref mesh;meshes){
		int u=cast(int)i%nU,v=cast(int)i/nU;
		mesh=B.makeSubQuad(texWidth/nU*u,texHeight/nV*v,texWidth/nU*(u+1),texHeight/nV*(v+1));
	}
	return meshes;
}

Color4f[3] soulFrameColor=[
	SoulColor.blue: Color4f(0,182.0f/255.0f,1.0f),
	SoulColor.red: Color4f(1.0f,0.0f,0.0f),
	SoulColor.green: Color4f(0,1.0f,182.0f/255.0f),
];

Color4f[3] soulMinimapColor=[
	SoulColor.blue: Color4f(0,165.0f/255.0f,1.0f),
	SoulColor.red: Color4f(1.0f,0.0f,0.0f),
	SoulColor.green: Color4f(0.0f,1.0f,165.0f/255.0f),
];

auto healthColor=Color4f(192.0f/255.0f,0.0f,0.0f);
auto manaColor=Color4f(0.0f,96.0f/255.0f,192.0f);

// "Dancing" soul: the original draws free souls as a waving FLAG grid, not a flat sprite.
// Per tick update 0x475ee0 (SacrificeModern soul_actor.cpp / scene.cpp soul_mesh): the two wave phases start at
// rand()/16384 and advance 0.015 and 0.01 rad per tick; FLAG::Draw bends the grid with the formula below.
// Souls in a bundle add their orbit angle to both phases, so they wave out of step.
enum soulWavePhaseSpeedX=0.015f, soulWavePhaseSpeedY=0.01f;
float[2] soulWavePhases(int id,int frame,float angleOffset=0.0f){
	import std.math: fmod, PI;
	// deterministic per-soul start in [0,2), like rand()/16384, without touching the game rng
	uint h=cast(uint)id*2654435761u;
	h^=h>>15; h*=0x2c1b3c6du; h^=h>>12;
	auto startX=((h>>1)&0x7fff)/16384.0, startY=((h>>17)&0x7fff)/16384.0;
	auto px=fmod(startX+soulWavePhaseSpeedX*cast(double)frame,2*PI)+angleOffset;
	auto py=fmod(startY+soulWavePhaseSpeedY*cast(double)frame,2*PI)+angleOffset;
	return [cast(float)px,cast(float)py];
}

// soul flags (FLAG::Draw close-up grid, up to 8 cells per side): one grid mesh whose vertices are
// (column/columns, row/rows, 0), waved in the vertex shader (dagon InstancedSoulBackend), one instance per soul
enum soulFlagRows=8, soulFlagColumns=6;
B.Mesh makeSoulFlagGrid(B)(){
	enum rows=soulFlagRows, columns=soulFlagColumns, stride=columns+1;
	auto mesh=B.makeMesh(stride*(rows+1),2*rows*columns);
	foreach(r;0..rows) foreach(c;0..columns){
		uint q=r*stride+c;
		// counter-clockwise as seen by the viewer (rows run from the top down)
		mesh.indices[2*(r*columns+c)]=[q,q+stride,q+1];
		mesh.indices[2*(r*columns+c)+1]=[q+1,q+stride,q+stride+1];
	}
	foreach(r;0..rows+1) foreach(c;0..columns+1)
		mesh.vertices[r*stride+c]=Vector3f(cast(float)c/columns,cast(float)r/rows,0.0f);
	mesh.normals[]=Vector3f(0.0f,0.0f,1.0f);
	mesh.texcoords[]=Vector2f(0.0f,0.0f);
	B.finalizeMesh(mesh);
	return mesh;
}
// position: center of the flag; information: as setInformation for a single draw
B.MeshInstance soulFlagInstance(B)(int atlasIndex,int atlasColumns,int atlasRows,float width,float height,float phaseX,float phaseY,Vector3f position,float scaling,Vector4f information){
	B.MeshInstance instance;
	float su=1.0f/atlasColumns, sv=1.0f/atlasRows;
	float u0=su*(atlasIndex%atlasColumns), v0=sv*(atlasIndex/atlasColumns);
	instance.rows[0]=Vector4f(position.x,position.y,position.z,scaling);
	instance.rows[1]=Vector4f(phaseX,phaseY,u0,v0);
	instance.rows[2]=Vector4f(width,height,su,sv);
	instance.information=information;
	instance.flags=B.MeshInstanceFlags.information;
	return instance;
}

final class SacSoul(B){
	B.Mesh[] meshes;
	B.Texture texture;
	B.Material material;
	B.Mesh flagGrid;

	enum soulWidth=1.0f;
	enum soulHeight=1.6f*soulWidth;
	enum soulRadius=0.3f;

	this(){
		// TODO: extract soul meshes at all different frames from original game
		meshes=makeSpriteMeshes!B(4,4,soulWidth,soulHeight);
		texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/spir.TXTR"));
		material=B.createMaterial(this);
		flagGrid=makeSoulFlagGrid!B();
	}
	enum numFrames=16;
	int atlasIndex(SoulColor color,int frame){
		return (color==SoulColor.blue?0:8)+frame/2;
	}
	B.Mesh getMesh(SoulColor color,int frame){
		return meshes[atlasIndex(color,frame)];
	}
	B.MeshInstance flagInstance(SoulColor color,int frame,float phaseX,float phaseY,Vector3f position,float scaling,Vector4f information){
		return soulFlagInstance!B(atlasIndex(color,frame),4,4,soulWidth,soulHeight,phaseX,phaseY,position,scaling,information);
	}
}

final class SacGreenSoul(B){
	B.Mesh[] meshes;
	B.Texture texture;
	B.Material material;

	enum soulWidth=1.0f;
	enum soulHeight=1.6f*soulWidth;
	enum soulRadius=0.3f;

	this(){
		// TODO: extract soul meshes at all different frames from original game
		meshes=makeSpriteMeshes!B(4,4,soulWidth,soulHeight);
		auto img=loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/spir.TXTR");
		auto data=img.data;
		auto channels=img.channels;
		enforce(channels==4);
		foreach(i;0..data.length/channels)
			swap(data[channels*i],data[channels*i+1]);
		texture=B.makeTexture(img);
		material=B.createMaterial(this);
		flagGrid=makeSoulFlagGrid!B();
	}
	B.Mesh flagGrid;
	enum numFrames=16;
	int atlasIndex(SoulColor color,int frame){
		return (color==SoulColor.green?8:0)+frame/2;
	}
	B.Mesh getMesh(SoulColor color,int frame){
		return meshes[atlasIndex(color,frame)];
	}
	B.MeshInstance flagInstance(SoulColor color,int frame,float phaseX,float phaseY,Vector3f position,float scaling,Vector4f information){
		return soulFlagInstance!B(atlasIndex(color,frame),4,4,soulWidth,soulHeight,phaseX,phaseY,position,scaling,information);
	}
}

enum ParticleType{
	manafount,
	manalith,
	shrine,
	manahoar,
	firy,
	fire,
	fireball,
	firewall,
	cold,
	explosion,
	explosion2,
	speedUp,
	heal,
	scarabHit,
	relativeHeal,
	ghostTransition,
	ghost,
	lightningCasting,
	chainLightningCasting,
	needle,
	freeze,
	redVortexDroplet,
	blueVortexDroplet,
	spark,
	etherealFormSpark,
	styxSpark,
	rend,
	shard,
	snowballShard,
	flurryShard,
	castPersephone,
	castPersephone2,
	castPyro,
	castPyro2,
	castJames,
	castJames2,
	castStratos,
	castCharnel,
	castCharnel2,
	breathOfLife,
	wrathCasting,
	wrathExplosion1,
	wrathExplosion2,
	wrathParticle,
	rainbowParticle,
	rainOfFrogsCasting,
	frogExplosion,
	gnomeHit,
	warmongerHit,
	ashParticle,
	volcanoAsh,
	dirt,
	dust,
	slowDust,
	splat,
	rock,
	bombardmentCasting,
	webDebris,
	oil,
	steam,
	smoke,
	poison,
	relativePoison,
	swarmHit,
	slime,
	hoverBlood,
	blood,
	locustBlood,
	locustDebris,
	heart,
	bouncingHeart,
	tornadoDirt,
	tornadoCasting,
	bloodDrop,
	gibCloud,
	corpseFire,
	darkSmoke,
	buildingFire,
	darkFire,
	dustCloud,
	poisonCloud,
	steamCloud,
	boonPersephone,
	boonPyro,
	boonJames,
	boonStratos,
	boonCharnel,
	boonTransform,
	boonHealing,
}

enum ParticleKind{
	standard,
	relative,
	relativeTwirl,
	decaying, // shrink, fade out and animate once over the lifetime (original PARTICLESYSTEM style)
}

// black, with the alpha that darkens the background (blended in linear color space) as subtracting the glow in the
// original does (in display color space)
import dlib.image: SuperImage;
SuperImage darkeningImage(SuperImage glow){
	import dlib.image: image;
	auto result=image(glow.width,glow.height,4);
	auto n=glow.channels;
	foreach(i;0..glow.width*glow.height){
		result.data[4*i..4*i+3]=0;
		result.data[4*i+3]=cast(ubyte)(255.0f*(1.0f-(1.0f-glow.data[n*i]/255.0f)^^2.2f)+0.5f);
	}
	return result;
}

// the same for a colored glow, to be drawn with darkening=true (BoneBatch.flush) and energy 1: the background is
// multiplied by one minus the (linear) color
SuperImage darkeningImage(SuperImage glow,ubyte[3] color){
	import dlib.image: image;
	auto result=image(glow.width,glow.height,4);
	auto n=glow.channels;
	foreach(i;0..glow.width*glow.height){
		foreach(c;0..3){
			auto source=glow.data[n*i+c]/255.0f*color[c]/255.0f;
			result.data[4*i+c]=cast(ubyte)(255.0f*(1.0f-(1.0f-source)^^2.2f)^^(1.0f/2.2f)+0.5f);
		}
		result.data[4*i+3]=0; // (keeps the alpha channel of the background)
	}
	return result;
}

// (texture times vertex color in the original)
SuperImage coloredImage(SuperImage source,ubyte[3] color){
	import dlib.image: image;
	auto result=image(source.width,source.height,3);
	auto n=source.channels;
	foreach(i;0..source.width*source.height)
		foreach(c;0..3) result.data[3*i+c]=cast(ubyte)(source.data[n*i+c]*color[c]/255);
	return result;
}

final class SacParticle(B){
	int stateIndex=-1;
	B.Mesh[] meshes;
	B.Texture texture;
	B.Material material;
	ParticleType type;
	int side=-1;
	Color4f color;
	float energy=20.0f;
	float width,height;
	@property bool gravity(){
		final switch(type) with(ParticleType){
			case manafount,spark,styxSpark,rend:
				return true;
			case manalith,shrine,manahoar,firy,fire,fireball,firewall,cold,explosion,explosion2,speedUp,ghost,heal:
				return false;
			case scarabHit:
				return true;
			case relativeHeal,lightningCasting,chainLightningCasting:
				return false;
			case ghostTransition:
				return true;
			case needle,etherealFormSpark,shard,snowballShard:
				return true;
			case flurryShard:
				return false;
			case freeze:
				return false;
			case redVortexDroplet,blueVortexDroplet:
				return true;
			case castPersephone,castPersephone2,castPyro,castPyro2,castJames,castJames2,castStratos,castCharnel,castCharnel2:
				return false;
			case breathOfLife,wrathCasting,wrathExplosion1,wrathExplosion2,rainOfFrogsCasting,steam:
				return false;
			case wrathParticle,rainbowParticle,frogExplosion,gnomeHit,warmongerHit,ashParticle,volcanoAsh:
				return true;
			case smoke,dirt,dust,slowDust,splat:
				return false;
			case rock:
				return true;
			case bombardmentCasting:
				return false;
			case webDebris,oil:
				return true;
			case poison,relativePoison:
				return false;
			case swarmHit,slime:
				return true;
			case hoverBlood:
				return false;
			case blood:
				return true;
			case bloodDrop,gibCloud,corpseFire,dustCloud,poisonCloud,steamCloud,darkSmoke,buildingFire,darkFire:
				return false; // has its own motion, see updateParticles
			case boonPersephone,boonPyro,boonJames,boonStratos,boonCharnel,boonTransform,boonHealing:
				return true;
			case locustBlood,locustDebris:
				return false;
			case heart:
				return false;
			case bouncingHeart:
				return true;
			case tornadoDirt,tornadoCasting:
				return false;
		}
	}
	@property float fallAcceleration(){
		if(!gravity) return 0.0f;
		return ParticleType.boonPersephone<=type&&type<=ParticleType.boonHealing?9.81f:15.0f;
	}
	@property ParticleKind kind(){
		final switch(type) with(ParticleType){
			case manafount,manalith,shrine,manahoar,firy,fire,fireball,firewall,cold,explosion,explosion2,speedUp,ghost,heal,scarabHit,ghostTransition,spark,styxSpark,rend:
				return ParticleKind.standard;
			case relativeHeal,lightningCasting:
				return ParticleKind.relative;
			case chainLightningCasting:
				return ParticleKind.standard;
			case needle,etherealFormSpark,shard,snowballShard,flurryShard:
				return ParticleKind.standard;
			case freeze:
				return ParticleKind.relative;
			case redVortexDroplet,blueVortexDroplet:
				return ParticleKind.standard;
			case castPersephone,castPersephone2,castPyro,castPyro2,castJames,castJames2,castStratos,castCharnel,castCharnel2:
				return ParticleKind.standard;
			case breathOfLife,wrathCasting,wrathExplosion1,wrathExplosion2,wrathParticle,rainbowParticle,rainOfFrogsCasting,frogExplosion,gnomeHit,warmongerHit,ashParticle,volcanoAsh,steam,smoke,dirt,dust,slowDust,splat,rock,bombardmentCasting,webDebris,oil,poison,swarmHit,slime:
				return ParticleKind.standard;
			case relativePoison:
				return ParticleKind.relative;
			case hoverBlood,blood,locustBlood,locustDebris:
				return ParticleKind.standard;
			case bloodDrop,gibCloud,corpseFire,dustCloud,poisonCloud,steamCloud,darkSmoke,buildingFire,darkFire:
				return ParticleKind.decaying;
			case boonPersephone,boonPyro,boonJames,boonStratos,boonCharnel,boonTransform,boonHealing:
				return ParticleKind.standard;
			case heart,bouncingHeart:
				return ParticleKind.standard;
			case tornadoDirt:
				return ParticleKind.standard;
			case tornadoCasting:
				return ParticleKind.relativeTwirl;
		}
	}
	@property bool bumpOffGround(){ return bumpsOffGround(type); }
	static bool bumpsOffGround(ParticleType type){
		switch(type) with(ParticleType){
			case scarabHit,ghostTransition,wrathParticle,rainbowParticle,gnomeHit,warmongerHit,ashParticle,volcanoAsh,rock,webDebris,oil,swarmHit,slime,needle,redVortexDroplet,blueVortexDroplet,spark,styxSpark,rend,bouncingHeart: return true;
			default: return false;
		}
	}
	this(ParticleType type,Color4f color=Color4f(1.0f,1.0f,1.0f,1.0f),float energy=20.0f,int side=-1){
		this.type=type;
		this.side=side;
		this.color=color;
		this.energy=energy;
		// TODO: extract soul meshes at all different frames from original game
		final switch(type) with(ParticleType){
			case manafount:
				width=height=6.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/elec.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case manalith:
				width=height=12.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/fb_g.TXTR"));
				meshes=makeSpriteMeshes!B(3,3,width,height);
				break;
			case shrine:
				width=height=4.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/fb_g.TXTR"));
				meshes=makeSpriteMeshes!B(3,3,width,height);
				break;
			case manahoar:
				width=height=1.2f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/fb_g.TXTR"));
				meshes=makeSpriteMeshes!B(3,3,width,height);
				break;
			case firy:
				width=height=0.5f;
				this.energy=8.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/firy.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case fire:
				width=height=1.0f;
				this.energy=8.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/firy.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case fireball:
				width=height=0.5f;
				this.energy=8.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/fbal.TXTR"));
				meshes=makeSpriteMeshes!B(3,3,width,height);
				break;
			case firewall:
				width=height=1.0f;
				this.energy=8.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/fwpt.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case cold:
				width=height=1.0f;
				this.energy=8.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/cold.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case explosion:
				width=height=3.0f;
				this.energy=8.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/xplo.TXTR"));
				meshes=makeSpriteMeshes!B(5,5,width,height,239.5f/256.0f,239.5f/256.0f);
				break;
			case explosion2:
				width=height=3.0f;
				this.energy=8.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/exp2.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case speedUp:
				width=height=1.0f;
				this.energy=4.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/spd6.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case heal,scarabHit,relativeHeal,ghostTransition,ghost: // TODO: load texture only once
				width=height=1.0f;
				this.energy=4.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/glo2.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case lightningCasting:
				width=height=1.0f;
				this.energy=3.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/cst0.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case chainLightningCasting:
				width=height=1.0f;
				this.energy=3.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/cst0.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case needle,etherealFormSpark,freeze:
				width=height=1.0f;
				this.energy=3.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/cst0.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case shard:
				width=height=1.0f;
				this.energy=3.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/shrd.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case snowballShard:
				width=height=1.0f;
				this.energy=3.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/shrd.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case flurryShard:
				width=height=1.0f;
				this.energy=3.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/shrd.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case redVortexDroplet:
				width=height=1.0f;
				this.energy=3.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/vtx2.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case blueVortexDroplet:
				width=height=1.0f;
				this.energy=3.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/cst0.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case spark:
				width=height=2.0f;
				this.energy=15.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/sprk.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case styxSpark:
				width=height=1.0f;
				this.energy=15.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Char.FLDR/tex_ZERO_.FLDR/styx.TXTR"));
				meshes=makeSpriteMeshes!B(1,1,width,height);
				break;
			case rend:
				width=height=2.0f;
				this.energy=15.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Char.FLDR/tex_ZERO_.FLDR/rend.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case castPersephone:
				width=height=1.0f;
				this.energy=5.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/cstl.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case castPersephone2:
				width=height=1.0f;
				this.energy=5.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/cst1.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case castPyro:
				width=height=1.0f;
				this.energy=15.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/cstp.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case castPyro2:
				width=height=1.0f;
				this.energy=15.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/swrl.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case castJames:
				width=height=1.0f;
				this.energy=2.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Jame.FLDR/tex_ZERO_.FLDR/cstj.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case castJames2:
				width=height=1.0f;
				this.energy=1.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/dirt.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case castStratos:
				width=height=1.0f;
				this.energy=2.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/csts.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case castCharnel:
				width=height=0.5f;
				this.energy=-0.5f;
				//texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Char.FLDR/tex_ZERO_.FLDR/cstc.TXTR"));
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/firy.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case castCharnel2:
				width=height=1.0f;
				this.energy=5.0f;
				texture=B.makeTexture(loadTXTR("extracted/Daniel/DanC.WAD!/char.FLDR/cfx1.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case breathOfLife:
				width=height=3.0f;
				this.energy=7.5f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/brth.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case wrathCasting,wrathExplosion1:
				width=height=1.0f;
				this.energy=7.5f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/flao.TXTR"));
				meshes=makeSpriteMeshes!B(3,3,width,height,252.5f/256.0f,252.5f/256.0f);
				break;
			case wrathExplosion2:
				width=height=1.0f;
				this.energy=20.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/wrth.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case wrathParticle:
				width=height=0.3f;
				this.energy=5.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/prth.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case rainbowParticle:
				width=height=1.0f;
				this.energy=5.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/prbw.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case rainOfFrogsCasting:
				width=height=1.0f;
				this.energy=7.5f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/frgl.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case frogExplosion:
				width=height=1.0f;
				this.energy=5.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/brst.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case gnomeHit:
				width=height=0.5f;
				this.energy=5.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/gsqb.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case warmongerHit:
				width=height=0.5f;
				this.energy=5.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/wsqb.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case steam:
				width=height=2.0f;
				this.energy=0.25f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/stem.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case ashParticle,volcanoAsh:
				width=height=0.3f;
				this.energy=10.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/frck.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case smoke:
				width=height=1.5f;
				this.energy=1.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/smok.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case dirt:
				width=height=1.0f;
				this.energy=1.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/dirt.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case dust:
				width=height=1.0f;
				this.energy=1.0f;
				texture=B.makeTexture(loadTXTR("extracted/shawn/shwn.WAD!/jams.FLDR/text.FLDR/dust.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case slowDust:
				width=height=1.0f;
				this.energy=1.0f;
				texture=B.makeTexture(loadTXTR("extracted/shawn/shwn.WAD!/jams.FLDR/text.FLDR/dust.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case splat:
				width=height=1.0f;
				this.energy=1.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/splt.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case rock:
				width=height=1.0f;
				this.energy=1.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/rock.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case bombardmentCasting:
				width=height=1.5f;
				this.energy=1.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/rock.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case webDebris:
				width=height=1.0f;
				this.energy=1.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/gend.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case oil:
				width=height=1.0f;
				this.energy=1.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/oile.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case poison,relativePoison:
				width=height=1.0f;
				this.energy=1.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/pois.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case swarmHit:
				width=height=5.0f;
				this.energy=1.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Char.FLDR/tex_ZERO_.FLDR/puss.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case slime:
				width=height=1.0f;
				this.energy=1.0f;
				texture=B.makeTexture(loadTXTR("extracted/Daniel/DanC.WAD!/char.FLDR/lth2.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case hoverBlood,blood:
				width=height=0.75f;
				this.energy=8.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/blud.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case locustBlood:
				width=height=0.4f;
				this.energy=8.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/blud.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case corpseFire:
				width=height=1.0f;
				this.energy=6.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Misc.FLDR/txtr.FLDR/pkup.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case buildingFire:
				width=height=1.0f; // particle scale is the full width of the sprite
				this.energy=8.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/firy.TXTR"));
				auto flames=makeSpriteMeshes!B(4,4,width,height);
				foreach(i;0..4) meshes~=flames; // (animates four times over the lifetime)
				break;
			case darkFire: // the same flames, but they darken what is behind them (material flags 0x1a010401, as castCharnel)
				width=height=1.0f; // particle scale is the full width of the sprite
				this.energy=-0.5f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/firy.TXTR"));
				auto darkFlames=makeSpriteMeshes!B(4,4,width,height);
				foreach(i;0..4) meshes~=darkFlames; // (animates four times over the lifetime)
				break;
			case darkSmoke:
				// original: material flags 0x1a010401. The renderer DLL is missing, but the colors of these particles fade to
				// black instead of fading out, so the glow darkens what is behind it (zero, one minus source color).
				width=height=1.0f; // particle scale is the full width of the sprite
				this.energy=1.0f;
				texture=B.makeTexture(darkeningImage(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/fb_g.TXTR")));
				auto frames=makeSpriteMeshes!B(3,3,width,height,255.0f/256.0f,255.0f/256.0f);
				foreach(i;0..4) meshes~=frames; // (animates four times over the lifetime)
				break;
			// clouds and sparks of spells cast by triggers
			case dustCloud,poisonCloud,steamCloud:
				width=height=1.0f; // particle scale is the full width of the sprite
				this.energy=1.0f;
				texture=B.makeTexture(loadTXTR(type==dustCloud?"extracted/main/MAIN.WAD!/bits.FLDR/dirt.TXTR":type==poisonCloud?"extracted/main/MAIN.WAD!/bits.FLDR/pois.TXTR":"extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/stem.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case boonPersephone,boonPyro,boonJames,boonStratos,boonCharnel,boonTransform,boonHealing:
				width=height=1.0f; // particle scale is the full width of the sprite
				string file;
				switch(type){
					case boonPersephone: this.energy=5.0f; file="extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/cstl.TXTR"; break;
					case boonPyro: this.energy=15.0f; file="extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/cstp.TXTR"; break;
					case boonJames: this.energy=2.0f; file="extracted/charlie/Bloo.WAD!/Jame.FLDR/tex_ZERO_.FLDR/cstj.TXTR"; break;
					case boonStratos: this.energy=2.0f; file="extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/csts.TXTR"; break;
					case boonCharnel: this.energy=-0.5f; file="extracted/main/MAIN.WAD!/bits.FLDR/firy.TXTR"; break; // (as castCharnel)
					case boonTransform: this.energy=-0.5f; file="extracted/charlie/Bloo.WAD!/Misc.FLDR/txtr.FLDR/xfrm.TXTR"; break;
					default: this.energy=5.0f; file="extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/prbw.TXTR"; break;
				}
				texture=B.makeTexture(loadTXTR(file));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case bloodDrop,gibCloud:
				width=height=1.0f; // particle scale is the full width of the sprite
				this.energy=8.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/blud.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case locustDebris:
				width=height=0.4f;
				this.energy=20.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/firy.TXTR"));
				meshes=makeSpriteMeshes!(B,false,true)(4,4,width,height);
				break;
			case heart,bouncingHeart:
				width=height=1.0f;
				this.energy=20.0f;
				texture=B.makeTexture(loadTXTR("extracted/shawn/shwn.WAD!/pers.FLDR/text.FLDR/hrot.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case tornadoDirt:
				width=height=2.0f;
				this.energy=1.0f;
				texture=B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/tdst.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
			case tornadoCasting:
				width=height=2.0f;
				this.energy=3.0f;
				texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/cst0.TXTR"));
				meshes=makeSpriteMeshes!B(4,4,width,height);
				break;
		}
		material=B.createMaterial(this);
	}
	static SacParticle!B[ParticleType.max+1] particles;
	static void resetStateIndex(){
		foreach(tag,obj;particles) if(obj) obj.stateIndex=-1;
	}
	static SacParticle!B get(ParticleType type){
		if(!particles[type]){
			auto timer=frameprof.timeLoad(frameprof.LoadKind.particle);
			particles[type]=new SacParticle!B(type);
		}
		return particles[type];
	}
	@property int delay(){
		switch(type) with(ParticleType){
			case firewall: return 2;
			case ghostTransition,ghost: return 2;
			case speedUp: return 2;
			case chainLightningCasting: return 2;
			case redVortexDroplet: return 2;
			case spark: return 2;
			case etherealFormSpark: return 2;
			case styxSpark: return 2;
			case rend: return 2;
			case snowballShard: return 2;
			case flurryShard: return 2;
			case breathOfLife: return 2;
			case rainbowParticle: return 2;
			case gnomeHit: return 2;
			case warmongerHit: return 1;
			case ashParticle: return 3;
			case volcanoAsh: return 1;
			case smoke: return 4;
			case fire: return 2;
			case cold: return 2;
			case dirt: return 2;
			case slowDust: return 4;
			case splat: return 2;
			case poison, relativePoison: return 2;
			case scarabHit: return 2;
			case swarmHit: return 2;
			case slime: return 2;
			case hoverBlood: return 2;
			case blood: return 4;
			case locustBlood, locustDebris: return 1;
			case heart,bouncingHeart: return 2;
			case tornadoDirt,tornadoCasting: return 2;
			default: return 1;
		}
	}
	@property int numFrames(){
		return cast(int)meshes.length*updateAnimFactor*delay;
	}
	B.Mesh getMesh(int frame){
		return meshes[frame/(updateAnimFactor*delay)];
	}
	float getAlpha(int lifetime){
		final switch(type) with(ParticleType){
			case manafount:
				return min(1.0f,(lifetime/(3.0f*numFrames))^^2);
			case manalith,shrine,manahoar:
				return min(0.07f,(lifetime/(4.0f*numFrames))^^2);
			case firy,fireball,firewall,cold,explosion,explosion2,wrathExplosion1,wrathExplosion2:
				return 1.0f;
			case fire:
				return min(1.0f,(float(lifetime)/numFrames)^^2);
			case speedUp,ghost,wrathParticle,rainbowParticle,frogExplosion,gnomeHit,warmongerHit:
				return min(1.0f,(lifetime/(0.5f*numFrames))^^2);
			case ashParticle:
				return 1.0f;
			case volcanoAsh:
				return 1.0f;
			case heal,relativeHeal,ghostTransition:
				return min(1.0f,(lifetime/(0.75f*numFrames))^^2);
			case lightningCasting:
				return 1.0;
			case chainLightningCasting,needle,freeze,etherealFormSpark,spark,styxSpark,rend:
				return min(1.0f,(lifetime/(0.5f*numFrames))^^2);
			case shard,snowballShard:
				return 1.0f;
			case flurryShard:
				return 0.5f;
			case redVortexDroplet,blueVortexDroplet:
				return min(1.0f,(lifetime/(0.75f*numFrames))^^2);
			case castPersephone,castPersephone2,castPyro,castPyro2,castJames,castJames2,castStratos,castCharnel,castCharnel2:
				return 1.0f;
			case breathOfLife:
				return min(1.0f,lifetime/(1.5f*numFrames));
			case wrathCasting:
				return min(1.0f,lifetime/(1.5f*numFrames));
			case rainOfFrogsCasting:
				return min(1.0f,lifetime/(1.5f*numFrames));
			case steam:
				return 1.0f;
			case smoke:
				enum delay=64;
				return 0.75f*(lifetime>=numFrames-(delay-1)?(numFrames-lifetime)/float(delay):(lifetime/float(numFrames-delay)))^^2;
			case rock,bombardmentCasting:
				return min(1.0f,(lifetime/(1.5f*numFrames)));
			case webDebris:
				return min(1.0f,(lifetime/(1.5f*numFrames)));
			case oil:
				return 1.0f;
			case dirt,splat:
				return min(1.0f,(lifetime/(0.25f*numFrames)));
			case dust,slowDust:
				return 1.0f;
			case poison:
				return min(1.0f,(lifetime/(0.5f*numFrames)));
			case relativePoison:
				return 0.5f*min(1.0f,(lifetime/(0.5f*numFrames)));
			case swarmHit,scarabHit,slime:
				return min(1.0f,(lifetime/(0.75f*numFrames)));
			case hoverBlood,blood:
				return 1.0f;
			case locustBlood,locustDebris:
				return min(1.0f,(lifetime/(0.5f*numFrames)));
			case boonPersephone,boonPyro,boonJames,boonStratos,boonCharnel,boonTransform,boonHealing:
				return 1.0f;
			case bloodDrop,gibCloud,corpseFire,dustCloud,poisonCloud,steamCloud,darkSmoke,buildingFire,darkFire:
				return 1.0f; // decaying particles fade with their lifetime, see renderer
			case heart,bouncingHeart:
				return min(1.0f,(lifetime/(0.5f*numFrames))^^2);
			case tornadoDirt,tornadoCasting:
				return min(1.0f,lifetime/(1.125f*updateFPS));
		}
	}
	float getScale(int lifetime){
		final switch(type) with(ParticleType){
			case manafount:
				return 1.0f;
			case manalith,manahoar:
				return min(1.0f,lifetime/(4.0f*numFrames));
			case shrine:
				return min(1.0f,lifetime/(3.0f*numFrames));
			case firy,fire,fireball,firewall,cold,explosion,explosion2,wrathExplosion1,wrathExplosion2:
				return 1.0f;
			case speedUp:
				return 1.0f;
			case heal,relativeHeal,ghostTransition,ghost:
				return 1.0f;
			case lightningCasting:
				return 1.0f;
			case chainLightningCasting,needle,freeze,etherealFormSpark,spark,styxSpark,rend:
				return min(1.0f,lifetime/(0.5f*numFrames));
			case shard,snowballShard,flurryShard:
				return 1.0f;
			case redVortexDroplet,blueVortexDroplet:
				return min(1.0f,(lifetime/(0.75f*numFrames)));
			case castPersephone,castPersephone2,castPyro,castPyro2,castJames,castJames2,castStratos,castCharnel,castCharnel2:
				return 1.0f;
			case breathOfLife:
				return min(1.0f,0.4f+0.6f*lifetime/(1.5f*numFrames));
			case wrathCasting:
				return min(1.0f,0.4f+0.6f*lifetime/(1.5f*numFrames));
			case wrathParticle,rainbowParticle,frogExplosion,gnomeHit,warmongerHit:
				return min(1.0f,lifetime/(0.5f*numFrames));
			case rainOfFrogsCasting:
				return min(1.0f,0.4f+0.6f*lifetime/(1.5f*numFrames));
			case steam:
				return 1.0f;
			case ashParticle:
				return 1.0f;
			case volcanoAsh:
				return min(1.0f,0.4f+0.6f*lifetime/(1.5f*numFrames));
			case smoke:
				return 1.0f/(lifetime/float(numFrames)+0.2f);
			case rock,bombardmentCasting:
				return min(1.0f,lifetime/(3.0f*numFrames));
			case webDebris:
				return min(1.0f,lifetime/(3.0f*numFrames));
			case oil:
				return min(1.0f,lifetime/(3.0f*numFrames));
			case dirt,dust,slowDust,splat:
				return 1.0f;
			case poison,relativePoison:
				return 1.0f;
			case swarmHit,scarabHit,slime:
				return min(1.0f,(lifetime/(0.75f*numFrames)));
			case boonPersephone,boonPyro,boonJames,boonStratos,boonCharnel,boonTransform,boonHealing: // (each one shrinks linearly to 0.25 to 0.5 of its size)
				return 0.375f+0.625f*min(1.0f,lifetime/(1.5f*updateFPS));
			case hoverBlood,blood,locustBlood,locustDebris,bloodDrop,gibCloud,corpseFire,dustCloud,poisonCloud,steamCloud,darkSmoke,buildingFire,darkFire:
				return 1.0f;
			case heart,bouncingHeart:
				return min(1.0f,(lifetime/(0.75f*numFrames)));
			case tornadoDirt,tornadoCasting:
				return 0.375f+0.625f*min(1.0f,lifetime/(1.125f*updateFPS));
		}
	}
}

enum Cursor{
	normal,
	friendlyUnit,
	neutralUnit,
	rescuableUnit,
	talkingUnit,
	enemyUnit,
	friendlyBuilding,
	neutralBuilding,
	enemyBuilding,
	blueSoul,
	rectangleSelect,
	drag,
	slide,

	iconFriendly,
	iconNeutral,
	iconEnemy,
	iconNone,
}
enum MouseIcon{
	attack,
	guard,
	move,
	spell,
	ability,
}

final class SacCursor(B){
	B.Texture[Cursor.max+1] textures;
	B.Material[] materials;
	B.Texture[MouseIcon.move+1] iconTextures;
	B.Material[] iconMaterials;
	B.Texture invalidTargetIconTexture;
	B.Material invalidTargetIconMaterial;
	B.Texture sparkleTexture;
	B.Material sparkleMaterial;
	B.Mesh[] sparkleMeshes;
	enum numSparkleFrames=updateAnimFactor*4*4;
	B.Mesh getSparkleMesh(int frame){
		return sparkleMeshes[frame/updateAnimFactor];
	}
	this(){
		textures[Cursor.normal]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Cnor.ICON"));
		textures[Cursor.friendlyUnit]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Cfun.ICON"));
		textures[Cursor.neutralUnit]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Cnun.ICON"));
		textures[Cursor.rescuableUnit]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Crun.ICON"));
		textures[Cursor.talkingUnit]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Ctlk.ICON"));
		textures[Cursor.enemyUnit]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Ceun.ICON"));
		textures[Cursor.friendlyBuilding]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Cfbg.ICON"));
		textures[Cursor.neutralBuilding]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Cnbg.ICON"));
		textures[Cursor.enemyBuilding]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Cebg.ICON"));
		textures[Cursor.blueSoul]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Cspr.ICON"));
		textures[Cursor.rectangleSelect]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Cdbx.ICON"));
		textures[Cursor.drag]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Cdrg.ICON"));
		textures[Cursor.slide]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Csld.ICON"));

		textures[Cursor.iconFriendly]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Tfrn.ICON"));
		textures[Cursor.iconNeutral]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Tntr.ICON"));
		textures[Cursor.iconEnemy]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Tnme.ICON"));
		textures[Cursor.iconNone]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Tnon.ICON"));
		assert(textures[].all!(t=>t!is null));

		iconTextures[MouseIcon.attack]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/icon.FLDR/Matt.ICON"));
		iconTextures[MouseIcon.guard]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/icon.FLDR/Mgua.ICON"));
		iconTextures[MouseIcon.move]=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/icon.FLDR/Mgot.ICON"));
		assert(iconTextures[].all!(t=>t!is null));

		invalidTargetIconTexture=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/icon.FLDR/ncst.ICON"));
		sparkleTexture=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/curs.FLDR/Ctrl.TXTR"));

		auto materialsIconMaterials=B.createMaterials(this);
		materials=materialsIconMaterials[0], iconMaterials=materialsIconMaterials[1];
		invalidTargetIconMaterial=materialsIconMaterials[2];
		sparkleMaterial=materialsIconMaterials[3];
		sparkleMeshes=makeSpriteMeshes!B(4,4,1.0f,1.0f);
	}
}

class SacXmenu(B){
	import xmnu;
	static struct Entry{
		Xmnu xmnu;
		string name;
		B.Texture icon;
		int[4] next=-1;
	}
	Array!Entry entries;
	private int load(char[4] tag){
		foreach(i,ref entry;entries.data)
			if(entry.xmnu.tag==tag)
				return to!int(i);
		char[4] rev=tag;
		reverse(rev[]);
		auto xmnu=loadXmnu(text("extracted/xmenu/XMNU.WAD!/",rev[],".XMNU"));
		auto name=texts.get(xmnu.name,null);
		auto icon=B.makeInterfaceTexture(loadTXTR(icons[xmnu.icon]));
		entries~=Entry(xmnu,name,icon);
		return to!int(entries.length)-1;
	}
	void updateNames(){ foreach(ref entry;entries.data) entry.name=texts.get(entry.xmnu.name,null); } // (the language was changed)
	ref Entry get(char[4] tag){ return entries[load(tag)]; }
	static immutable centerTags=[imported!"std.traits".EnumMembers!XmnuCenterTag];
	B.Texture sparkleTexture;
	B.SubQuad[] sparkleMeshes; // TODO: do in shader instead
	this(){
		auto xmnl=loadXmnl("extracted/xmenu/XMNU.WAD!/lnk1.XMNL");
		int center=load(XmnuTag.center);
		foreach(ref entry;xmnl.entries){
			auto parent=load(entry.entries[0]);
			auto child=load(entry.entries[1]);
			enforce(entries[parent].next[entry.dir]==-1);
			enforce(entries[child].next[entry.dir^1]==-1);
			entries[parent].next[entry.dir]=child;
			entries[child].next[entry.dir^1]=parent;
		}
		foreach(i,e;centerTags){
			int entry=load(e);
			entries[entry].next=entries[center].next;
		}
		sparkleTexture=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/iglo.TXTR"));
		sparkleMeshes=makeSpriteMeshes2d!B(3,3,1.0f,1.0f,120.0f/128.0f,120.0f/128.0f);
	}
}


final class SacHud(B){
	union{
		B.Texture[12] textures;
		struct{
			B.Texture frames;
			B.Texture pages;
			B.Texture arrows;
			B.Texture tabs;
			B.Texture spirit;
			B.Texture spellReady;
			B.Texture[3] mana;
			B.Texture[3] health;
		}
	}
	enum spellReadyIndex=5;
	B.Texture statusArrows;
	B.Mesh[] statusArrowMeshes; // 1x1, one per sarr frame (arrow drawn 1.25 wide); also the health and mana bars, untextured
	B.Texture minimapIcons;
	B.Material[] materials;
	@property B.Material frameMaterial(){ return materials[0]; }
	@property B.Material tabsMaterial(){ return materials[3]; }
	@property B.Material spellReadyMaterial(){ return materials[5]; }
	@property B.Material manaTopMaterial(){ return materials[6]; }
	@property B.Material manaMaterial(){ return materials[7]; }
	@property B.Material manaBottomMaterial(){ return materials[8]; }
	@property B.Material healthTopMaterial(){ return materials[9]; }
	@property B.Material healthMaterial(){ return materials[10]; }
	@property B.Material healthBottomMaterial(){ return materials[11]; }
	B.Mesh[] spellReadyMeshes;
	B.Mesh getSpellReadyMesh(int i){
		return spellReadyMeshes[i/updateAnimFactor];
	}
	this(){
		frames=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/huds.FLDR/fram.TXTR"));
		pages=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/huds.FLDR/page.TXTR"));
		arrows=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/huds.FLDR/sarr.TXTR"));
		tabs=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/huds.FLDR/tabs.TXTR"));
		spirit=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/spi2.TXTR"));
		spellReady=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/icon.FLDR/Ifls.TXTR"));
		spellReadyMeshes=makeSpriteMeshes!B(4,4,1.0f,1.0f);
		import dlib.image;
		static immutable ubyte[] manaTopData=[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 46, 70, 22, 0, 42, 66, 43, 0, 42, 66, 43, 0, 42, 66, 43, 0, 42, 66, 43, 0, 42, 66, 43, 0, 64, 68, 64, 0, 86, 67, 85, 0, 86, 67, 85, 0, 86, 67, 85, 0, 86, 67, 85, 0, 84, 67, 85, 0, 64, 68, 64, 0, 42, 66, 43, 0, 42, 66, 43, 0, 42, 66, 43, 0, 42, 66, 43, 0, 42, 69, 43, 0, 36, 67, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 64, 105, 22, 0, 65, 101, 43, 0, 64, 100, 64, 0, 64, 100, 64, 0, 64, 100, 64, 0, 62, 100, 64, 0, 85, 101, 86, 0, 107, 101, 107, 0, 128, 100, 128, 0, 128, 100, 128, 0, 128, 100, 128, 0, 128, 101, 127, 0, 106, 100, 106, 0, 84, 100, 85, 0, 64, 100, 64, 0, 64, 100, 64, 0, 64, 100, 64, 0, 64, 100, 64, 0, 62, 101, 43, 0, 61, 98, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 81, 134, 22, 0, 83, 137, 43, 0, 84, 134, 64, 0, 83, 134, 86, 0, 83, 134, 86, 0, 83, 134, 86, 0, 105, 134, 107, 0, 128, 134, 128, 0, 149, 134, 149, 0, 170, 134, 170, 0, 170, 134, 170, 0, 170, 134, 170, 0, 149, 134, 149, 0, 127, 134, 128, 0, 105, 134, 107, 0, 83, 134, 86, 0, 83, 134, 86, 0, 84, 134, 85, 0, 84, 134, 64, 0, 83, 134, 43, 0, 85, 134, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 104, 169, 22, 0, 107, 167, 43, 0, 104, 168, 64, 0, 104, 167, 86, 0, 105, 167, 107, 0, 105, 167, 107, 0, 127, 168, 128, 0, 148, 167, 149, 0, 170, 168, 171, 0, 191, 168, 192, 0, 213, 167, 213, 0, 213, 168, 212, 0, 191, 167, 191, 0, 170, 167, 170, 0, 147, 168, 149, 0, 126, 168, 128, 0, 105, 167, 107, 0, 105, 168, 106, 0, 105, 169, 85, 0, 104, 168, 64, 0, 104, 167, 43, 0, 103, 171, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
		mana[0]=B.makeInterfaceTexture(imageFromData(manaTopData,32,4,4));
		static immutable ubyte[] manaData=[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 128, 198, 22, 0, 125, 202, 43, 0, 124, 200, 64, 0, 125, 201, 86, 0, 125, 201, 107, 0, 126, 201, 128, 0, 147, 201, 149, 0, 169, 201, 170, 0, 190, 200, 192, 0, 212, 200, 213, 0, 233, 201, 234, 0, 255, 201, 255, 0, 233, 200, 234, 0, 212, 201, 212, 0, 190, 201, 191, 0, 168, 200, 170, 0, 147, 201, 149, 0, 126, 200, 128, 0, 125, 201, 106, 0, 126, 202, 85, 0, 124, 200, 64, 0, 125, 199, 43, 0, 121, 201, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
		mana[1]=B.makeInterfaceTexture(imageFromData(manaData,32,1,4));
		static immutable ubyte[] manaBottomData=[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 128, 198, 22, 0, 125, 202, 43, 0, 124, 200, 64, 0, 125, 199, 86, 0, 124, 201, 107, 0, 126, 200, 128, 0, 147, 201, 149, 0, 168, 200, 170, 0, 190, 200, 191, 0, 212, 200, 213, 0, 233, 200, 234, 0, 254, 200, 255, 0, 233, 200, 233, 0, 212, 200, 212, 0, 190, 201, 191, 0, 168, 200, 170, 0, 146, 200, 149, 0, 125, 200, 128, 0, 125, 200, 106, 0, 126, 202, 85, 0, 124, 200, 64, 0, 124, 201, 42, 0, 121, 195, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 104, 169, 22, 0, 104, 167, 43, 0, 104, 168, 64, 0, 104, 167, 86, 0, 103, 166, 106, 0, 105, 167, 107, 0, 126, 167, 128, 0, 147, 167, 149, 0, 170, 167, 170, 0, 191, 167, 191, 0, 212, 166, 212, 0, 212, 166, 212, 0, 190, 167, 191, 0, 169, 167, 170, 0, 147, 167, 148, 0, 125, 167, 127, 0, 103, 166, 106, 0, 103, 166, 106, 0, 105, 166, 85, 0, 104, 168, 64, 0, 103, 167, 42, 0, 109, 171, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 87, 134, 22, 0, 83, 134, 43, 0, 84, 132, 64, 0, 84, 133, 85, 0, 84, 133, 85, 0, 84, 134, 85, 0, 105, 134, 106, 0, 127, 134, 128, 0, 149, 134, 149, 0, 170, 134, 170, 0, 170, 134, 170, 0, 170, 133, 169, 0, 148, 133, 148, 0, 126, 133, 127, 0, 103, 133, 106, 0, 84, 133, 85, 0, 84, 133, 85, 0, 84, 133, 85, 0, 84, 134, 64, 0, 82, 134, 42, 0, 85, 134, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 64, 99, 22, 0, 62, 101, 43, 0, 64, 100, 64, 0, 64, 100, 64, 0, 64, 100, 64, 0, 64, 100, 64, 0, 84, 100, 85, 0, 106, 100, 106, 0, 126, 101, 127, 0, 126, 101, 127, 0, 126, 101, 127, 0, 126, 101, 127, 0, 106, 100, 106, 0, 84, 100, 85, 0, 64, 100, 64, 0, 64, 100, 64, 0, 64, 100, 64, 0, 64, 100, 64, 0, 61, 101, 42, 0, 61, 98, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 41, 70, 22, 0, 42, 69, 43, 0, 42, 69, 43, 0, 42, 69, 43, 0, 42, 69, 43, 0, 42, 66, 43, 0, 64, 68, 64, 0, 84, 67, 85, 0, 84, 67, 85, 0, 84, 67, 85, 0, 84, 67, 85, 0, 84, 68, 85, 0, 63, 65, 63, 0, 42, 69, 43, 0, 42, 69, 43, 0, 42, 69, 43, 0, 42, 69, 43, 0, 43, 67, 42, 0, 36, 61, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 24, 37, 21, 0, 24, 37, 21, 0, 24, 37, 21, 0, 24, 37, 21, 0, 24, 37, 21, 0, 18, 31, 21, 0, 43, 31, 42, 0, 43, 31, 42, 0, 43, 31, 42, 0, 43, 31, 42, 0, 43, 31, 42, 0, 43, 31, 42, 0, 24, 37, 21, 0, 24, 37, 21, 0, 24, 37, 21, 0, 24, 37, 21, 0, 24, 37, 21, 0, 24, 37, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
		mana[2]=B.makeInterfaceTexture(imageFromData(manaBottomData,32,6,4));
		static immutable ubyte[] healthTopData=[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 23, 0, 1, 22, 42, 0, 1, 43, 42, 0, 1, 43, 42, 0, 1, 43, 42, 0, 1, 43, 42, 0, 1, 43, 64, 20, 20, 64, 86, 43, 43, 86, 86, 43, 43, 86, 86, 43, 43, 86, 86, 43, 43, 86, 84, 42, 43, 85, 64, 20, 20, 64, 42, 0, 1, 43, 42, 0, 1, 43, 42, 0, 1, 43, 42, 0, 1, 43, 43, 0, 0, 42, 24, 0, 1, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 23, 0, 1, 22, 42, 0, 1, 43, 64, 0, 1, 64, 64, 0, 1, 64, 64, 0, 1, 64, 64, 0, 1, 64, 86, 22, 23, 86, 107, 43, 43, 107, 128, 64, 64, 128, 128, 64, 64, 128, 128, 64, 64, 128, 128, 64, 64, 128, 106, 42, 43, 106, 84, 21, 22, 85, 64, 0, 1, 64, 64, 0, 1, 64, 64, 0, 1, 64, 64, 0, 1, 64, 43, 0, 0, 42, 24, 0, 1, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 23, 0, 1, 22, 42, 0, 1, 43, 64, 0, 1, 64, 86, 0, 1, 86, 86, 0, 1, 86, 86, 0, 1, 86, 107, 21, 22, 107, 128, 43, 43, 128, 149, 64, 65, 149, 170, 86, 86, 171, 170, 86, 86, 171, 170, 86, 86, 170, 149, 63, 64, 149, 128, 43, 43, 128, 106, 20, 21, 106, 86, 0, 1, 86, 86, 0, 1, 86, 84, 0, 1, 85, 64, 0, 1, 64, 43, 0, 0, 42, 24, 0, 1, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 23, 0, 1, 22, 42, 0, 1, 43, 64, 0, 1, 64, 86, 0, 1, 86, 107, 0, 1, 107, 107, 0, 1, 107, 128, 23, 23, 129, 150, 43, 44, 150, 171, 64, 64, 170, 191, 86, 86, 192, 213, 107, 107, 213, 213, 106, 107, 212, 191, 86, 86, 192, 170, 64, 65, 171, 149, 43, 43, 149, 128, 22, 22, 128, 107, 0, 1, 107, 106, 0, 1, 106, 84, 0, 1, 85, 64, 0, 1, 64, 43, 0, 0, 42, 24, 0, 1, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
		health[0]=B.makeInterfaceTexture(imageFromData(healthTopData,32,4,4));
		static immutable ubyte[] healthData=[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 23, 0, 1, 22, 42, 0, 1, 43, 64, 0, 1, 64, 86, 0, 1, 86, 107, 0, 1, 107, 128, 0, 1, 128, 149, 21, 22, 149, 171, 43, 43, 170, 191, 64, 65, 192, 213, 86, 86, 213, 234, 107, 107, 234, 255, 128, 129, 255, 233, 107, 107, 234, 213, 85, 85, 212, 191, 64, 65, 192, 170, 43, 43, 171, 149, 21, 21, 149, 128, 0, 1, 128, 106, 0, 1, 106, 84, 0, 1, 85, 64, 0, 1, 64, 43, 0, 0, 42, 24, 0, 1, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
		health[1]=B.makeInterfaceTexture(imageFromData(healthData,32,1,4));
		static immutable ubyte[] healthBottomData=[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 23, 0, 1, 22, 42, 0, 1, 43, 64, 0, 1, 64, 86, 0, 1, 86, 107, 0, 1, 107, 128, 0, 1, 128, 149, 21, 22, 149, 171, 43, 43, 170, 191, 64, 65, 192, 213, 85, 86, 212, 234, 107, 107, 234, 255, 128, 129, 254, 233, 106, 107, 234, 213, 85, 86, 212, 191, 64, 65, 191, 170, 42, 43, 170, 149, 21, 22, 149, 128, 0, 1, 128, 106, 0, 1, 106, 84, 0, 1, 85, 64, 0, 1, 64, 43, 0, 1, 42, 24, 0, 1, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 23, 0, 1, 22, 42, 0, 1, 43, 64, 0, 1, 64, 86, 0, 1, 86, 107, 1, 2, 107, 129, 0, 1, 107, 149, 22, 22, 128, 171, 43, 43, 149, 192, 65, 65, 170, 213, 86, 86, 192, 235, 107, 108, 212, 255, 128, 128, 212, 234, 107, 107, 191, 213, 85, 86, 169, 191, 64, 64, 148, 171, 42, 43, 127, 149, 20, 21, 106, 128, 0, 1, 106, 105, 0, 1, 85, 85, 0, 0, 63, 65, 3, 3, 43, 36, 0, 1, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 23, 0, 1, 22, 42, 0, 1, 43, 64, 0, 1, 64, 86, 1, 2, 86, 108, 0, 1, 85, 129, 0, 1, 85, 149, 20, 21, 106, 171, 42, 43, 127, 192, 64, 65, 149, 213, 86, 86, 170, 234, 107, 107, 170, 255, 128, 128, 169, 234, 107, 107, 148, 213, 84, 85, 127, 192, 65, 65, 106, 171, 42, 43, 85, 150, 21, 22, 85, 129, 0, 1, 85, 108, 0, 1, 64, 85, 0, 1, 42, 61, 0, 1, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 23, 0, 1, 22, 42, 0, 1, 43, 64, 0, 1, 64, 85, 0, 0, 63, 108, 0, 1, 64, 128, 0, 1, 64, 150, 21, 22, 85, 171, 43, 44, 106, 191, 65, 65, 128, 213, 85, 86, 127, 235, 106, 107, 127, 255, 129, 129, 127, 233, 106, 106, 106, 213, 86, 86, 85, 191, 64, 64, 64, 171, 44, 44, 64, 147, 20, 20, 64, 128, 0, 1, 64, 107, 3, 3, 43, 85, 0, 1, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 23, 0, 1, 22, 43, 0, 0, 42, 65, 0, 1, 43, 85, 0, 0, 42, 107, 0, 1, 43, 128, 0, 0, 42, 150, 20, 21, 63, 171, 44, 44, 85, 192, 65, 65, 85, 213, 86, 86, 85, 234, 107, 107, 85, 255, 128, 128, 84, 235, 105, 106, 63, 213, 85, 86, 42, 190, 65, 66, 43, 170, 43, 43, 42, 148, 24, 24, 43, 128, 0, 1, 42, 109, 0, 1, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 24, 0, 1, 21, 46, 6, 6, 22, 61, 0, 1, 21, 85, 0, 1, 21, 109, 0, 1, 21, 128, 6, 6, 22, 152, 21, 22, 42, 170, 43, 43, 42, 194, 64, 64, 42, 213, 85, 86, 42, 237, 106, 107, 42, 255, 128, 128, 42, 231, 109, 110, 21, 209, 87, 87, 22, 194, 61, 61, 21, 170, 43, 43, 21, 146, 24, 25, 21, 134, 0, 1, 21, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
		health[2]=B.makeInterfaceTexture(imageFromData(healthBottomData,32,6,4));
		statusArrows=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/huds.FLDR/sarr.TXTR"));
		statusArrowMeshes=makeSpriteMeshes!B(2,2,1.0f,1.0f);
		minimapIcons=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/icon.FLDR/mmic.TXTR"));
		materials=B.createMaterials(this);
	}
}

struct SacExplosion(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/exeg.TXTR"));
	}
	B.Material material;
	enum numFrames=16;
	B.Mesh[numFrames] frames;
	auto getFrame(int i){ return frames[i/updateAnimFactor]; }
	static B.Mesh[numFrames] createMeshes(){
		enum nU=4,nV=4;
		return makeSphereMeshes!B(24,25,nU,nV,1.0f)[0..16];
	}
}

struct SacBlueRing(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/brng.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum ringAnimationDelay=4;
	enum numFrames=16*ringAnimationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(ringAnimationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!B(4,4,28,28);
	}
}

struct SacLevelUpRing(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Misc.FLDR/txtr.FLDR/lvlp.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum ringAnimationDelay=4;
	enum numFrames=16*ringAnimationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(ringAnimationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!B(4,4,28,28);
	}
}
struct SacLevelDownRing(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Misc.FLDR/txtr.FLDR/lvld.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum ringAnimationDelay=4;
	enum numFrames=16*ringAnimationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(ringAnimationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!B(4,4,28,28);
	}
}

B.BoneMesh makeLineMesh(B)(int numSegments,float length,float size,bool pointy,bool flip=true,bool repeat=true,int nU=1,int nV=1,int u=0,int v=0){
	auto mesh=B.makeBoneMesh(3*4*numSegments,3*2*numSegments);
	enum sqrt34=sqrt(0.75f);
	immutable Vector3f[3] offsets=[size*Vector3f(0.0f,-1.0f,0.0f),size*Vector3f(sqrt34,0.5f,0.0f),size*Vector3f(-sqrt34,0.5f,0.0f)];
	int numFaces=0;
	void addFace(uint[3] face...){
		mesh.indices[numFaces++]=face;
	}
	foreach(i;0..numSegments){
		Vector3f getCenter(int i){
			return Vector3f(0.0f,0.0f,length*float(i)/numSegments);
		}
		foreach(j;0..3){
			foreach(k;0..4){
				int vertex=3*4*i+4*j+k;
				auto center=((k==1||k==2)?i+1:i);
				auto position=getCenter(center)+((k==2||k==3)&&(!pointy||center!=0&&center!=numSegments)?offsets[j]:Vector3f(0.0f,0.0f,0.0f));
				foreach(l;0..3){
					mesh.vertices[l][vertex]=position;
					mesh.boneIndices[vertex][l]=center;
				}
				mesh.weights[vertex]=Vector3f(1.0f,0.0f,0.0f);
				if(repeat){
					mesh.texcoords[vertex]=Vector2f(1.0f/nU*(u+((flip?i&1:0)^(k==1||k==2)?1.0f-0.5f/(256/nU):0.5f/(256/nU))),1.0f/nV*(v+((k==0||k==1)?1.0f-0.5f/(256/nV):0.5f/(256/nV))));
				}else{
					auto progress=float(i+((k==1)||(k==2)))/numSegments;
					mesh.texcoords[vertex]=Vector2f(1.0f/nU*(u+(progress*(1.0f-0.5f/(256/nU))+(1.0f-progress)*(0.5f/(256/nU)))),1.0f/nV*(v+((k==0||k==1)?1.0f-0.5f/(256/nV):0.5f/(256/nV))));
				}
			}
			int b=3*4*i+4*j;
			addFace([b+0,b+1,b+2]);
			addFace([b+2,b+3,b+0]);
		}
	}
	assert(numFaces==2*3*numSegments);
	mesh.normals[]=Vector3f(0.0f, 0.0f, 0.0f);
	B.finalizeBoneMesh(mesh);
	return mesh;
}

B.BoneMesh[] makeLineMeshes(B)(int numSegments,int nU,int nV,float length,float size,bool pointy,bool flip=true,bool repeat=true){
	auto meshes=new B.BoneMesh[](nU*nV);
	foreach(t,ref mesh;meshes){
		int u=cast(int)t%nU,v=cast(int)t/nU;
		mesh=makeLineMesh!B(numSegments,length,size,pointy,flip,repeat,nU,nV,u,v);
	}
	return meshes;
}

B.BoneMesh makeBeamMesh(B)(int numSegments,float length,float size,bool flip=true,int nU=1,int nV=1,int u=0,int v=0){
	auto mesh=B.makeBoneMesh(4*(numSegments+1),3*2*numSegments);
	enum sqrt34=sqrt(0.75f);
	immutable Vector3f[3] offsets=[size*Vector3f(0.0f,-1.0f,0.0f),size*Vector3f(-sqrt34,0.5f,0.0f),size*Vector3f(sqrt34,0.5f,0.0f)];
	int numFaces=0;
	void addFace(uint[3] face...){
		mesh.indices[numFaces++]=face;
	}
	foreach(i;0..numSegments+1){
		auto center=Vector3f(0.0f,0.0f,length*float(i)/numSegments);
		foreach(k;0..4){
			int vertex=4*i+k;
			auto position=k==0?center:center+offsets[k-1];
			foreach(l;0..3){
				mesh.vertices[l][vertex]=position;
				mesh.boneIndices[vertex][l]=i;
			}
			mesh.weights[vertex]=Vector3f(1.0f,0.0f,0.0f);
			mesh.texcoords[vertex]=Vector2f(1.0f/nU*(u+((flip?i&1:0)?1.0f-0.5f/(256/nU):0.5f/(256/nU))),1.0f/nV*(v+(k==0?1.0f-0.5f/(256/nV):0.5f/(256/nV))));
		}
	}
	foreach(i;0..numSegments){
		foreach(j;0..3){
			int c0=4*i,r0=c0+j+1,c1=4*(i+1),r1=c1+j+1;
			addFace([c0,r0,c1]);
			addFace([r0,r1,c1]);
		}
	}
	assert(numFaces==2*3*numSegments);
	mesh.normals[]=Vector3f(0.0f, 0.0f, 0.0f);
	B.finalizeBoneMesh(mesh);
	return mesh;
}

B.BoneMesh[] makeBeamMeshes(B)(int numSegments,int nU,int nV,float length,float size,bool flip=true){
	auto meshes=new B.BoneMesh[](nU*nV);
	foreach(t,ref mesh;meshes){
		int u=cast(int)t%nU,v=cast(int)t/nU;
		mesh=makeBeamMesh!B(numSegments,length,size,flip,nU,nV,u,v);
	}
	return meshes;
}

struct SacLightning(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/ltn2.TXTR"));
	}
	B.BoneMesh[] frames;
	enum numFrames=16*updateAnimFactor;
	auto getFrame(int i){ return frames[i/updateAnimFactor]; }
	static B.BoneMesh[] createMeshes(){
		enum numSegments=10;
		enum nU=4,nV=4;
		return makeLineMeshes!B(numSegments,nU,nV,0.0f,0.3f,true);
	}
}

struct SacWrath(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/forb.TXTR"));
	}
	B.Mesh[] frames;
	enum numFrames=16*2*updateAnimFactor;
	enum maxScale=30.0f;
	enum maxOffset=4.0f;
	auto getFrame(int i){ return frames[i/(2*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		enum nU=4,nV=4;
		auto meshes=new B.Mesh[](nU*nV);
		foreach(t,ref mesh;meshes){
			enum resolution=32;
			enum numSegments=16*resolution;
			enum textureMultiplier=1.0f/resolution;
			auto numVertices=3*numSegments,numFaces=2*2*numSegments;
			mesh=B.makeMesh(numVertices,numFaces);
			int u=cast(int)t%nU,v=cast(int)t/nU;
			int curNumFaces=0;
			void addFace(uint[3] face...){
				mesh.indices[curNumFaces++]=face;
			}
			enum height=0.4f, depth=0.1f;
			foreach(i;0..numSegments){
				auto top=3*i,outer=3*i+1,bottom=3*i+2;
				auto alpha=2*pi!float*i/numSegments;
				auto direction=Vector2f(cos(alpha),sin(alpha));
				mesh.vertices[top]=Vector3f((1.0f-depth)*direction.x,(1.0f-depth)*direction.y,0.5f*height);
				mesh.vertices[bottom]=mesh.vertices[top];
				mesh.vertices[bottom].z*=-1.0f;
				mesh.vertices[outer]=Vector3f(direction.x,direction.y,0.0f);
				float zigzag(float x,float a,float b){
					auto α=fmod(x,1);
					if(cast(int)x&1) α=1-α;
					return (1-α)*a+α*b;
				}
				enum offset=1.0f/64.0f;
				auto x=zigzag(i*textureMultiplier,1.0f/nU*(u+offset),1.0f/nU*(u+1.0f-offset));
				mesh.texcoords[top]=Vector2f(x,1.0f/nV*(v+offset));
				mesh.texcoords[bottom]=mesh.texcoords[top];
				mesh.texcoords[outer]=Vector2f(x,1.0f/nV*(v+1.0f-offset));
				int next(int id){ return (id+3)%numVertices; }
				addFace(top,outer,next(top));
				addFace(next(top),outer,next(outer));
				addFace(bottom,next(bottom),outer);
				addFace(next(bottom),next(outer),outer);
			}
			assert(numFaces==2*2*numSegments);
			mesh.normals[]=Vector3f(0.0f, 0.0f, 0.0f);
			B.finalizeMesh(mesh);
		}
		return meshes;
	}
}

struct SacBug(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Char.FLDR/tex_ZERO_.FLDR/bugs.TXTR"));
	}
	B.Mesh mesh;
	static B.Mesh createMesh(){ // TODO: use particle shader instead
		enum width=0.5f,height=0.5f;
		enum texWidth=1.0f,texHeight=1.0f;
		enum nU=1,nV=1;
		enum u=0,v=0;
		auto mesh=B.makeMesh(4,2);
		foreach(k;0..4) mesh.vertices[k]=Vector3f(-0.5f*width+width*(k==1||k==2),-0.5f*height+height*(k==2||k==3),0.0f);
		foreach(k;0..4) mesh.texcoords[k]=Vector2f(texWidth/nU*(u+(k==1||k==2)),texHeight/nV*(v+(k==0||k==1)));
		static immutable uint[3][] indices=[[0,1,2],[2,3,0]];
		mesh.indices[]=indices[];
		mesh.generateNormals();
		B.finalizeMesh(mesh);
		return mesh;
	}
}

struct SacProtectiveBug(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Char.FLDR/tex_ZERO_.FLDR/pswm.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=2;
	enum numFrames=16*animationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!(B,true)(4,4,0.5f,0.5f);
	}
}

B.Mesh makeSphereMesh(B)(int numU,int numV,float radius,float u1=0.0f,float v1=0.0f,float u2=1.0f,float v2=1.0f){
	auto mesh=B.makeMesh(2+numU*numV,2*numU*numV);
	int numFaces=0;
	void addFace(uint[3] face...){
		mesh.indices[numFaces++]=face;
	}
	mesh.vertices[0]=Vector3f(0.0f,0.0f,radius);
	mesh.texcoords[0]=Vector2f(0.5f*(u1+u2),0.5f*(v1+v2));
	mesh.vertices[$-1]=Vector3f(0.0f,0.0f,-radius);
	mesh.texcoords[$-1]=Vector2f(0.5f*(u1+u2),0.5f*(v1+v2));
	int idx(int i,int j){
		if(i==-1) return 0;
		if(i==numU) return 1+numU*numV;
		return 1+numV*i+j%numV;
	}
	foreach(i;0..numU){
		foreach(j;0..numV){
			auto θ=pi!float*(1+i)/(numU+1);
			auto φ=2.0f*pi!float*j/numV;
			mesh.vertices[idx(i,j)]=radius*Vector3f(cos(φ)*sin(θ),sin(φ)*sin(θ),cos(θ));
			auto texRadius=2*i<=numU?2.0f*i/numU:2.0f-2.0f*i/numU;
			mesh.texcoords[idx(i,j)]=Vector3f(u1+(u2-u1)*0.5f*(1.0f+cos(φ)*texRadius),v1+(v2-v1)*0.5f*(1.0f+sin(φ)*texRadius));
			if(i!=0){
				addFace([idx(i,j),idx(i,j+1),idx(i-1,j)]);
				addFace([idx(i,j+1),idx(i-1,j+1),idx(i-1,j)]);
				if(i+1==numU) addFace([idx(i,j),idx(i+1,j),idx(i,j+1)]);
			}else addFace([idx(i,j),idx(i,j+1),idx(-1,j)]);
		}
	}
	assert(numFaces==2*numU*numV);
	mesh.generateNormals();
	B.finalizeMesh(mesh);
	return mesh;
}

B.Mesh[] makeSphereMeshes(B)(int numU,int numV,int nU,int nV,float radius,float texWidth=1.0f,float texHeight=1.0f){
	auto meshes=new B.Mesh[](nU*nV);
	foreach(t,ref mesh;meshes){
		int u=cast(int)t%nU,v=cast(int)t/nU;
		mesh=B.makeMesh(2+numU*numV,2*numU*numV); // TODO: reuse makeSphereMesh here
		int numFaces=0;
		void addFace(uint[3] face...){
			mesh.indices[numFaces++]=face;
		}
		mesh.vertices[0]=Vector3f(0.0f,0.0f,radius);
		mesh.texcoords[0]=Vector2f(texWidth/nU*(u+0.5f),texHeight/nV*(v+0.5f));
		mesh.vertices[$-1]=Vector3f(0.0f,0.0f,-radius);
		mesh.texcoords[$-1]=Vector2f(texWidth/nU*(u+0.5f),texHeight/nV*(v+0.5f));
		int idx(int i,int j){
			if(i==-1) return 0;
			if(i==numU) return 1+numU*numV;
			return 1+numV*i+j;
		}
		foreach(i;0..numU){
			foreach(j;0..numV){
				auto θ=pi!float*(1+i)/(numU+1);
				auto φ=2.0f*pi!float*j/numV;
				mesh.vertices[idx(i,j)]=radius*Vector3f(cos(φ)*sin(θ),sin(φ)*sin(θ),cos(θ));
				auto texRadius=2*i<=numU?2.0f*i/numU:2.0f-2.0f*i/numU;
				mesh.texcoords[idx(i,j)]=Vector3f(texWidth/nU*(u+0.5f*(1.0f+cos(φ)*texRadius)),texHeight/nV*(v+0.5f*(1.0f+sin(φ)*texRadius)));
				if(i!=0){
					addFace([idx(i,j),idx(i,j+1),idx(i-1,j)]);
					addFace([idx(i,j+1),idx(i-1,j+1),idx(i-1,j)]);
					if(i+1==numU) addFace([idx(i,j),idx(i+1,j),idx(i,j+1)]);
				}else addFace([idx(i,j),idx(i,j+1),idx(-1,j)]);
			}
		}
		assert(numFaces==2*numU*numV);
		mesh.generateNormals();
		B.finalizeMesh(mesh);
	}
	return meshes;
}

B.Mesh[][] makeNoisySphereMeshes(B)(int numU,int numV,int nU,int nV,float radius,float noiseRadius,int numOffsets,float texWidth=1.0f,float texHeight=1.0f){ // (uses GC)
	auto meshes=new B.Mesh[][](numOffsets,nU*nV);
	import std.random;
	Mt19937 gen;
	foreach(offset;0..numOffsets){
		auto offsets=iota(2+numU*numV).map!(_=>Vector3f(uniform(-1.0f,1.0f,gen),uniform(-1.0f,1.0f,gen),uniform(-1.0f,1.0f,gen))).array;
		foreach(t,ref mesh;meshes[offset]){
			int u=cast(int)t%nU,v=cast(int)t/nV;
			mesh=B.makeMesh(2+numU*numV,2*numU*numV); // TODO: reuse makeSphereMesh here
			int numFaces=0;
			void addFace(uint[3] face...){
				mesh.indices[numFaces++]=face;
			}
			mesh.vertices[0]=Vector3f(0.0f,0.0f,radius)+noiseRadius*offsets[0];
			mesh.texcoords[0]=Vector2f(texWidth/nU*(u+0.5f),texHeight/nV*(v+0.5f));
			mesh.vertices[$-1]=Vector3f(0.0f,0.0f,-radius)+noiseRadius*offsets[$-1];
			mesh.texcoords[$-1]=Vector2f(texWidth/nU*(u+0.5f),texHeight/nV*(v+0.5f));
			int idx(int i,int j){
				if(i<0) return 0;
				if(i>=numU) return 1+numU*numV;
				return 1+numV*i+j;
			}
			foreach(i;0..numU){
				foreach(j;0..numV){
					auto θ=pi!float*(1+i)/(numU+1);
					auto φ=2.0f*pi!float*j/numV;
					auto noise=0.5f*offsets[idx(i,j)];
					foreach(k;0..4) noise+=1.0f/8*offsets[idx(i-(k==0)+(k==1),j-(k==2)+(k==3))];
					mesh.vertices[idx(i,j)]=radius*Vector3f(cos(φ)*sin(θ),sin(φ)*sin(θ),cos(θ))+noiseRadius*noise;
					auto texRadius=2*i<=numU?2.0f*i/numU:2.0f-2.0f*i/numU;
					mesh.texcoords[idx(i,j)]=Vector3f(texWidth/nU*(u+0.5f*(1.0f+cos(φ)*texRadius)),texHeight/nV*(v+0.5f*(1.0f+sin(φ)*texRadius)));
					if(i!=0){
						addFace([idx(i,j),idx(i,j+1),idx(i-1,j)]);
						addFace([idx(i,j+1),idx(i-1,j+1),idx(i-1,j)]);
						if(i+1==numU) addFace([idx(i,j),idx(i+1,j),idx(i,j+1)]);
					}else addFace([idx(i,j),idx(i,j+1),idx(-1,j)]);
				}
			}
			assert(numFaces==2*numU*numV);
			mesh.generateNormals();
			B.finalizeMesh(mesh);
		}
	}
	return meshes;
}

struct SacAirShield(B){
	enum alpha=0.075f; // at full size
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/shld.TXTR"));
	}
	B.Material material;
	B.Mesh[][] meshes;
	static B.Mesh[][] createMeshes(){
		return makeNoisySphereMeshes!B(24,25,nU,nV,0.5f,0.12f,numDistortions);
	}
	enum animationDelay=4;
	enum nU=4,nV=2;
	enum numTextureFrames=nU*nV*updateAnimFactor*animationDelay;
	enum numDistortions=16;
	enum numFrames=updateFPS*numDistortions/2;
	Tuple!(B.Mesh,B.Mesh,float) getFrame(int frame,int texture){
		auto textureFrame=(texture/(animationDelay*updateAnimFactor))%(nU*nV);
		auto indices=iota(0,meshes.length);
		auto numIndices=indices.length;
		auto i=frame*numIndices/numFrames, j=i+1;
		float progress=float(frame*numIndices%numFrames)/numFrames;
		auto all=cycle(indices);
		return tuple(meshes[all[i]][textureFrame],meshes[all[j]][textureFrame],progress);
	}
}

struct SacAirShieldEffect(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/pash.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=1;
	enum numFrames=16*animationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!(B,true)(4,4,0.75f,0.75f);
	}
}

B.Mesh makeBoxMesh(B)(float width,float depth,float height){
	static Vector3f[8] box=[Vector3f(-0.5f,-0.5f,-0.5f),Vector3f(0.5f,-0.5f,-0.5f),
	                        Vector3f(0.5f,0.5f,-0.5f),Vector3f(-0.5f,0.5f,-0.5f),
	                        Vector3f(-0.5f,-0.5f,0.5f),Vector3f(0.5f,-0.5f,0.5f),
	                        Vector3f(0.5f,0.5f,0.5f),Vector3f(-0.5f,0.5f,0.5f)];
	auto mesh=B.makeMesh(24,6*2);
	mesh.vertices[0..8]=box[];
	foreach(ref p;mesh.vertices[0..8]){
		p.x*=width;
		p.y*=depth;
		p.z*=height;
	}
	mesh.vertices[8..16]=mesh.vertices[0..8];
	mesh.vertices[16..24]=mesh.vertices[0..8];
	//foreach(ref x;mesh.vertices) x*=10;
	int curFace=0;
	int offset=0;
	void face(int[] ccw...){
		ccw[]+=offset;
		mesh.indices[curFace++]=[ccw[0],ccw[1],ccw[3]];
		mesh.indices[curFace++]=[ccw[1],ccw[2],ccw[3]];
		foreach(i;0..4) mesh.texcoords[ccw[i]]=Vector3f(0.0f+(i==1||i==2),0.0f+!(i==2||i==3));
	}
	face(0,3,2,1);
	face(4,5,6,7);
	offset+=8;
	face(0,1,5,4);
	face(2,3,7,6);
	offset+=8;
	face(1,2,6,5);
	face(3,0,4,7);
	mesh.generateNormals();
	B.finalizeMesh(mesh);
	return mesh;
}

struct SacFreeze(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/frez.TXTR"));
	}
	B.Material material;
	B.Mesh mesh;
	static B.Mesh createMesh(){
		return makeBoxMesh!B(1.0f,1.0f,1.0f);
	}
}

struct SacSlime(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/Daniel/DanC.WAD!/char.FLDR/lthg.TXTR"),false);
	}
	B.Material material;
	B.Mesh mesh;
	static B.Mesh createMesh(){
		return makeSphereMesh!B(24,25,0.5f);
	}
}

B.BoneMesh makeVineMesh(B)(int numSegments,int numVertices,float length,float size){
	auto mesh=B.makeBoneMesh(numVertices*(numSegments+1),2*(numVertices-1)*numSegments);
	int numFaces=0;
	void addFace(uint[3] face...){
		mesh.indices[numFaces++]=face;
	}
	foreach(i;0..numSegments+1){
		auto center=Vector3f(0.0f,0.0f,length*float(i)/numSegments);
		float sizeFactor=float(numSegments-i)/numSegments;
		foreach(j;0..numVertices){
			auto φ=2.0f*pi!float*j/(numVertices-1);
			auto position=center+size*sizeFactor*Vector3f(cos(φ),sin(φ),0.0f);
			int vertex=numVertices*i+j;
			foreach(l;0..3){
				mesh.vertices[l][vertex]=position;
				mesh.boneIndices[vertex][l]=i;
			}
			mesh.weights[vertex]=Vector3f(1.0f,0.0f,0.0f);
			mesh.texcoords[vertex]=Vector2f(float(j)/(numVertices-1),1.0f-float(numSegments-i)/numSegments);
			if(i&&j){
				int du=1, dv=numVertices;
				addFace([vertex-du-dv,vertex-dv,vertex]);
				addFace([vertex,vertex-du,vertex-du-dv]);
			}
		}
	}
	assert(numFaces==2*(numVertices-1)*numSegments);
	Matrix4x4f[32] pose=Matrix4f.identity();
	mesh.generateNormals(pose); // TODO: this will create a seam at the texture boundary
	B.finalizeBoneMesh(mesh);
	return mesh;
}

struct SacVine(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/vine.TXTR"));
	}
	B.BoneMesh mesh;
	enum numSegments=19;
	static B.BoneMesh createMesh(){
		enum numVertices=25;
		return makeVineMesh!B(numSegments,numVertices,0.0f,0.1f);
	}
}

struct SacRainbow(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/rnbw.TXTR"));
	}
	B.BoneMesh mesh;
	enum numSegments=31;
	static B.BoneMesh createMesh(){
		return makeLineMesh!B(numSegments,0.0f,0.7f,false);
	}
}

struct SacAnimateDead(B){ // (see animatedeadvisuals.d)
	// streamers: 8 frames, 15 per second, the texture extends over the whole streamer
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/Daniel/DanC.WAD!/char.FLDR/and2.TXTR"));
	}
	B.BoneMesh[] frames;
	auto getFrame(int frame){ return frames[frame/4%$]; }
	static B.BoneMesh[] createMeshes(){
		return makeLineMeshes!B(animateDeadStreamerLength-1,1,8,0.0f,1.0f,false,true,false);
	}
	// sparks
	B.Texture sparkTexture;
	B.Material sparkMaterial;
	static B.Texture loadSparkTexture(){
		return B.makeTexture(loadTXTR("extracted/Daniel/DanC.WAD!/char.FLDR/cfx1.TXTR"));
	}
	B.Mesh[] sparks;
	static B.Mesh[] createSparks(){ return makeSpriteMeshes!B(4,4,1.0f,1.0f); }
}

struct SacReviveRays(B){ // (see animatedeadvisuals.d)
	// Animate Dead: "iadd" is 0 in aded.SPEL, so the material flags are 0x1a010401 (zero, one minus source color). The color
	// is not given ("deri", "nrgi", "ulbi"), with the default values at 0x41b42c, the rays remove red and green light.
	B.Texture darkTexture;
	B.Material darkMaterial;
	// Breath of Life: material flags 0x1a012009 (additive), the color is given in blif.SPEL
	B.Texture goldenTexture;
	B.Material goldenMaterial;
	static SuperImage loadImage(){ return loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/rayz.TXTR"); }
	static B.Texture loadDarkTexture(){ return B.makeTexture(darkeningImage(loadImage(),[255,207,63])); }
	static B.Texture loadGoldenTexture(){ return B.makeTexture(coloredImage(loadImage(),[255,224,63])); }
	B.BoneMesh ray;
	static B.BoneMesh createRay(){
		enum uSize=0.25f, inset=0.5f/128; // (first of four frames)
		auto mesh=B.makeBoneMesh(3*4,3*2*2);
		enum sqrt34=sqrt(0.75f);
		immutable Vector3f[4] offsets=[Vector3f(0.0f,0.0f,0.0f),Vector3f(0.0f,1.0f,0.0f),Vector3f(sqrt34,-0.5f,0.0f),Vector3f(-sqrt34,-0.5f,0.0f)];
		static immutable float[3] vs=[inset,0.25f,1.0f-inset];
		foreach(i;0..3) foreach(k;0..4){
			int vertex=4*i+k;
			foreach(l;0..3){
				mesh.vertices[l][vertex]=offsets[k];
				mesh.boneIndices[vertex][l]=i;
			}
			mesh.weights[vertex]=Vector3f(1.0f,0.0f,0.0f);
			mesh.texcoords[vertex]=Vector2f(k==0?inset:uSize-inset,vs[i]);
		}
		int numFaces=0;
		foreach(i;0..2) foreach(k;1..4){
			uint c=4*i, r=c+k;
			mesh.indices[numFaces++]=[c,r,c+4];
			mesh.indices[numFaces++]=[r,r+4,c+4];
		}
		mesh.normals[]=Vector3f(0.0f,0.0f,0.0f);
		B.finalizeBoneMesh(mesh);
		return mesh;
	}
}

struct SacDragonfire(B){
	SacObject!B obj;
	static SacObject!B create(){
		auto dragonfire=new SacObject!B("extracted/models/MODL.WAD!/dfir.MRMC/dfir.MRMM");
		swap(dragonfire.meshes[$-2],dragonfire.meshes[$-1]);
		return dragonfire;
	}
	enum numFrames=3*updateFPS/2;
	Tuple!(B.Mesh[],B.Mesh[],float) getFrame(int frame)in{
		assert(frame<numFrames);
	}do{
		auto meshes=obj.meshes;
		auto indices=chain(iota(0,meshes.length),retro(iota(1,meshes.length-1)));
		auto numIndices=indices.length;
		auto i=frame*numIndices/numFrames, j=i+1;
		float progress=float(frame*numIndices%numFrames)/numFrames;
		auto all=cycle(indices);
		return tuple(obj.meshes[all[i]],obj.meshes[all[j]],progress);
	}
}

struct SacSoulWind(B){
	B.Texture[2] textures;
	Vector2f uvScale;
	static B.Texture[2] loadTextures(out Vector2f uvScale){
		auto path="extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/swnd.TXTR";
		int numFrames,frameWidth,frameHeight;
		auto image=loadTXTR(path,numFrames,frameWidth,frameHeight);
		uvScale=Vector2f(max(1.0f,float(frameWidth))/max(1.0f,float(image.width)),max(1.0f,float(frameHeight))/max(1.0f,float(image.height)));
		auto texture=B.makeTexture(image,false);
		return [texture,texture];
	}
	B.Material[2] materials;
	B.Mesh[2] meshes;
	enum columns=16;
	enum surfaceRows=32;
	// static grids (va_Vertex = (column, row, 0)); the vertex shader (dagon SoulWindBackend) computes the positions
	static B.Mesh[2] createMeshes(Vector2f uvScale){
		B.Mesh[2] result;
		foreach(layer;0..2){
			result[layer]=B.makeColorMesh(surfaceRows*(columns+1),2*(surfaceRows-1)*columns);
			auto rows=surfaceRows;
			auto mesh=result[layer];
			foreach(row;0..rows-1){
				foreach(column;0..columns){
					auto a=row*(columns+1)+column;
					auto b=a+columns+1;
					auto face=row*columns+column;
					mesh.indices[2*face]=[a,b,a+1];
					mesh.indices[2*face+1]=[a+1,b,b+1];
				}
			}
			foreach(row;0..rows){
				auto t=float(row)/(rows-1);
				auto fade=layer==0?1.0f:1.0f-t*t*(3.0f-2.0f*t);
				foreach(column;0..columns+1){
					auto u=float(column)/columns;
					auto idx=row*(columns+1)+column;
					mesh.vertices[idx]=Vector3f(column,row,0.0f);
					mesh.texcoords[idx]=Vector2f(u*uvScale.x,t*uvScale.y);
					mesh.colors[idx]=Color4f(0.73f,0.74f,0.75f,0.90f*fade);
				}
			}
			B.finalizeMesh(mesh);
		}
		return result;
	}

	// (the material of the layer is bound)
	void setParameters(int layer,int frame){
		B.setSoulWind(layer,frame*0.045f,columns,surfaceRows);
	}
}

struct SacExplosionEffect(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/exeg.TXTR"));
	}
	B.Material material;
	B.Mesh[][] meshes;
	static B.Mesh[][] createMeshes(){
		return makeNoisySphereMeshes!B(24,25,nU,nV,1.0f,0.24f,numDistortions,2.0f,2.0f);
	}
	enum animationDelay=1;
	enum nU=4,nV=4;
	enum numTextureFrames=nU*nV*updateAnimFactor*animationDelay;
	enum numDistortions=16;
	enum numFrames=updateFPS*numDistortions/2;
	enum numLayers=3;
	enum alpha=1.0f/numLayers; // the original draws a single additive sphere at full alpha
	Tuple!(B.Mesh,B.Mesh,float) getFrame(int frame,int texture){
		auto textureFrame=(texture/(animationDelay*updateAnimFactor))%(nU*nV);
		auto indices=iota(0,meshes.length);
		auto numIndices=indices.length;
		auto i=frame*numIndices/numFrames, j=i+1;
		float progress=float(frame*numIndices%numFrames)/numFrames;
		auto all=cycle(indices);
		return tuple(meshes[all[i]][textureFrame],meshes[all[j]][textureFrame],progress);
	}
}

struct SacCloud(B){
	B.Material material;
	B.Mesh[] meshes;
	static B.Mesh[] createMeshes(){
		return makeNoisySphereMeshes!B(24,25,1,1,1.0f/1.48f,0.48f/1.48f,numDistortions,2.0f,2.0f).map!(m=>m[0]).array;
	}
	enum numDistortions=20;
	enum numFrames=8*updateFPS*numDistortions;
	Tuple!(B.Mesh,B.Mesh,float) getFrame(int frame){
		auto indices=iota(0,meshes.length);
		auto numIndices=indices.length;
		auto i=frame*numIndices/numFrames, j=i+1;
		float progress=float(frame*numIndices%numFrames)/numFrames;
		auto all=cycle(indices);
		return tuple(meshes[all[i]],meshes[all[j]],progress);
	}
}

struct SacCloud2(B){
	B.Material blueMaterial;
	static B.Texture loadBlueTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/clou.TXTR"));
	}
	B.Mesh[][] meshes;
	static B.Mesh[][] createMeshes(){
		return makeNoisySphereMeshes!B(24,25,nU,nV,1.0f/1.48f,0.48f/1.48f,numDistortions,2.0f,2.0f);
	}
	enum animationDelay=4;
	enum nU=4,nV=4;
	enum numTextureFrames=nU*nV*updateAnimFactor*animationDelay;
	enum numDistortions=20;
	enum numFrames=8*updateFPS*numDistortions;
	Tuple!(B.Mesh,B.Mesh,float) getFrame(int frame,int texture){
		auto textureFrame=(texture/(animationDelay*updateAnimFactor))%(nU*nV);
		auto indices=iota(0,meshes.length);
		auto numIndices=indices.length;
		auto i=frame*numIndices/numFrames, j=i+1;
		float progress=float(frame*numIndices%numFrames)/numFrames;
		auto all=cycle(indices);
		return tuple(meshes[all[i]][textureFrame],meshes[all[j]][textureFrame],progress);
	}
}

struct SacRainFrog(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/fhop.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=1;
	enum numFrames=16*animationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	enum size=0.75f;
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!B(4,4,size,size);
	}
}

struct SacDemonicRiftSpirit(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/Daniel/DanC.WAD!/char.FLDR/rift.TXTR"));
	}
	B.BoneMesh[] frames;
	enum numSegments=31;
	enum animationDelay=2;
	enum numFrames=8*animationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.BoneMesh[] createMeshes(){
		return makeLineMeshes!B(numSegments,1,8,0.0f,0.6f,false,true,false);
	}
}

struct SacDemonicRiftBorder(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/Daniel/DanC.WAD!/char.FLDR/rif2.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames; // TODO: do in shader instead
	enum animationDelay=2;
	enum numFrames=8*animationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	enum numFaces=128;
	enum radius=1.0f;
	enum height=0.5f;
	enum texrep=1.0f;
	static B.Mesh[] createMeshes(){
		auto meshes=new B.Mesh[](numFrames);
		foreach(frame,ref mesh;meshes){
			mesh=B.makeMesh(2*(numFaces+1),4*numFaces);
			foreach(i;0..2){
				foreach(j;0..numFaces+1){
					auto φ=2.0f*pi!float*j/numFaces;
					mesh.vertices[i*(numFaces+1)+j]=Vector3f(radius*cos(φ),radius*sin(φ),height*i);
					mesh.texcoords[i*(numFaces+1)+j]=Vector2f(texrep*float(j)/numFaces,1.0f/8.0f*(frame+1-i));
				}
			}
			foreach(j;0..numFaces){
				mesh.indices[2*(numFaces+j)]=[j,(numFaces+1)+j+1,(numFaces+1)+j];
				mesh.indices[2*(numFaces+j)+1]=[j,j+1,(numFaces+1)+j+1];
			}
			mesh.generateNormals(); // (doesn't actually need normals)
			B.finalizeMesh(mesh);
		}
		return meshes;
	}
}

struct SacDemonicRiftEffect(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/Daniel/DanC.WAD!/char.FLDR/rif3.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum ringAnimationDelay=4;
	enum numFrames=16*ringAnimationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(ringAnimationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!(B,true)(4,4,2.5f,2.5f);
	}
}

struct SacHealingAura(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/haur.TXTR"));
	}
	B.Material material;
	B.Mesh[][] meshes;
	static B.Mesh[][] createMeshes(){
		return makeNoisySphereMeshes!B(24,25,nU,nV,0.5f,0.06f,numDistortions);
	}
	enum animationDelay=2;
	enum nU=4,nV=4;
	enum numTextureFrames=nU*nV*updateAnimFactor*animationDelay;
	enum numDistortions=16;
	enum numFrames=updateFPS*numDistortions/2;
	Tuple!(B.Mesh,B.Mesh,float) getFrame(int frame,int texture){
		auto textureFrame=(texture/(animationDelay*updateAnimFactor))%(nU*nV);
		auto indices=iota(0,meshes.length);
		auto numIndices=indices.length;
		auto i=frame*numIndices/numFrames, j=i+1;
		float progress=float(frame*numIndices%numFrames)/numFrames;
		auto all=cycle(indices);
		return tuple(meshes[all[i]][textureFrame],meshes[all[j]][textureFrame],progress);
	}
}

struct SacFrozenGround(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/icec.TXTR"));
	}
	B.Material material;
	B.Mesh mesh;
	enum numSegmentsU=32;
	enum numSegmentsV=32;
	enum numRepetitionsU=12;
	enum numRepetitionsV=6;
	enum floatHeight=0.5f;
	// static grid of rings (va_Vertex = (segment j, ring i, 0)); the vertex shader (dagon FrozenGroundBackend) puts
	// it on the terrain
	static B.Mesh createMesh(){
		enum u=numSegmentsU,v=numSegmentsV;
		auto mesh=B.makeMesh((u+1)*(v+1),2*u*v);
		foreach(i;0..v){
			foreach(j;0..u){
				mesh.indices[2*(i*u+j)]=[i*(u+1)+j,(i+1)*(u+1)+j,(i+1)*(u+1)+j+1];
				mesh.indices[2*(i*u+j)+1]=[i*(u+1)+j,(i+1)*(u+1)+j+1,i*(u+1)+j+1];
			}
		}
		foreach(i;0..v+1){
			foreach(j;0..u+1){
				mesh.vertices[i*(u+1)+j]=Vector3f(j,i,0.0f);
				mesh.normals[i*(u+1)+j]=Vector3f(0.0f,0.0f,1.0f);
				mesh.texcoords[i*(u+1)+j]=Vector2f(float(numRepetitionsU)*j/u,0.0f);
			}
		}
		B.finalizeMesh(mesh);
		return mesh;
	}
	// (the material is bound) one frozen ground
	void setParameters(Vector3f center,float minRadius,float curRadius,float maxRadius){
		B.setFrozenGround(center,minRadius,curRadius,maxRadius,floatHeight,numSegmentsU,numSegmentsV,numRepetitionsV);
	}
}

B.Mesh makeSpikeMesh(B)(int numV,float texBase,float base,float baseRadius,float topRadius){
	enum numU=2;
	auto mesh=B.makeMesh((numU+1)*numV,2*numU*numV);
	int numFaces=0;
	void addFace(uint[3] face...){
		mesh.indices[numFaces++]=face;
	}
	int idx(int i,int j){
		return numV*i+j%numV;
	}
	foreach(j;0..numV){
		mesh.vertices[idx(numU,j)]=Vector3f(0.0f,0.0f,1.0f);
		mesh.texcoords[idx(numU,j)]=Vector2f(0.5f,0.5f);
	}
	foreach(i;0..numU){
		foreach(j;0..numV){
			auto θ=pi!float*(1+i)/(numU+1);
			auto φ=2.0f*pi!float*j/numV;
			auto radius=i?topRadius:baseRadius;
			mesh.vertices[idx(i,j)]=Vector3f(radius*cos(φ),radius*sin(φ),i*base/(numU-1));
			auto texDir=Vector2f(cos(φ),sin(φ));
			texDir/=max(abs(texDir.x),abs(texDir.y));
			auto texRadius=0.5f*(1.0f-texBase*i/(numU-1));
			auto texCoord=Vector2f(0.5f,0.5f)+texDir*texRadius;
			mesh.texcoords[idx(i,j)]=texCoord;
			if(i!=0){
				addFace([idx(i,j),idx(i-1,j),idx(i,j+1)]);
				addFace([idx(i,j+1),idx(i-1,j),idx(i-1,j+1)]);
			}
			if(i+1==numU) addFace([idx(i,j),idx(i,j+1),idx(i+1,j)]);
		}
	}
	assert(numFaces==2*(numU-1)*numV+numV);
	mesh.generateNormals();
	B.finalizeMesh(mesh);
	return mesh;
}

struct SacSpike(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/shawn/shwn.WAD!/jams.FLDR/text.FLDR/jspk.TXTR"));
	}
	B.Material material;
	B.Mesh mesh;
	static B.Mesh createMesh(){
		return makeSpikeMesh!B(32,0.6f,0.75f,0.3f,0.25f);
	}
}

B.BoneMesh makeWallMesh(B)(int numSegments,bool flip=false,int nU=1,int nV=1,int u=0,int v=0){
	enum segmentLength=1.0f;
	enum size=0.5f;
	auto mesh=B.makeBoneMesh(2*3*2*numSegments,2*2*2*numSegments);
	immutable Vector3f[3][2] offsets=[
		[Vector3f(-size,0.0f,0.0f),Vector3f(-0.4f*size,0.0f,0.4f),Vector3f(0.0f,0.0f,1.0f)],
		[Vector3f( size,0.0f,0.0f),Vector3f( 0.4f*size,0.0f,0.4f),Vector3f(0.0f,0.0f,1.0f)],
	];
	int numFaces=0;
	void addFace(bool swap,uint[3] face...){
		mesh.indices[numFaces++]=face;
		if(swap) .swap(mesh.indices[numFaces-1][1],mesh.indices[numFaces-1][2]);
	}
	void addQuad(bool swap,uint[4] face...){
		addFace(swap,face[0],face[1],face[2]);
		addFace(swap,face[0],face[2],face[3]);
	}
	foreach(i;0..numSegments){
		foreach(s;0..2){
			foreach(j;0..3){
				foreach(k;0..2){
					int vertex=2*3*2*i+3*2*s+2*j+k;
					auto center=i+k;
					auto position=offsets[s][j];
					foreach(l;0..3){
						mesh.vertices[l][vertex]=position;
						mesh.boneIndices[vertex][l]=center;
					}
					mesh.weights[vertex]=Vector3f(1.0f,0.0f,0.0f);
					float[3] texOffsets=[1.0f-0.5f/(256/nV),0.6f,0.5f/(256/nV)];
					mesh.texcoords[vertex]=Vector2f(1.0f/nU*(u+((flip?i&1:0)^k?1.0f-0.5f/(256/nU):0.5f/(256/nU))),
					                                1.0f/nV*(v+texOffsets[j]));
				}
			}
			int b=2*3*2*i+3*2*s;
			foreach(j;0..2) addQuad(!!s,[b+2*j,b+2*(j+1),b+2*(j+1)+1,b+2*j+1]);
		}
	}
	assert(numFaces==2*2*2*numSegments);
	mesh.normals[]=Vector3f(0.0f, 0.0f, 0.0f);
	B.finalizeBoneMesh(mesh);
	return mesh;
}

B.BoneMesh[] makeWallMeshes(B)(int numSegments,int nU,int nV,bool flip=false){
	auto meshes=new B.BoneMesh[](nU*nV);
	foreach(t,ref mesh;meshes){
		int u=cast(int)t%nU,v=cast(int)t/nU;
		mesh=makeWallMesh!B(numSegments,flip,nU,nV,u,v);
	}
	return meshes;
}

struct SacFirewall(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/fwal.TXTR"));
	}
	B.BoneMesh[] frames;
	enum numFrames=16*2*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(2*updateAnimFactor)]; }
	enum numSegments=16;
	static B.BoneMesh[] createMeshes(){
		enum nU=4,nV=4;
		return makeWallMeshes!B(numSegments,nU,nV,true);
	}
}

struct SacWailingWallSpirit(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Char.FLDR/tex_ZERO_.FLDR/wlsp.TXTR"));
	}
	B.BoneMesh[] frames;
	enum numSegments=31;
	enum animationDelay=2;
	enum numFrames=8*animationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.BoneMesh[] createMeshes(){
		return makeLineMeshes!B(numSegments,1,8,0.0f,0.6f,false,true,false);
	}
}

struct SacWailingWall(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/wwal.TXTR"));
	}
	B.BoneMesh[] frames;
	enum numFrames=16*2*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(2*updateAnimFactor)]; }
	enum numSegments=16;
	static B.BoneMesh[] createMeshes(){
		enum nU=4,nV=4;
		return makeWallMeshes!B(numSegments,nU,nV,true);
	}
}

struct SacFence(B){
	B.Texture[2] textures; // [bubble, sparks]
	static B.Texture[2] loadTextures(){
		return [B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/scri.TXTR")),
		        B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/cst0.TXTR"))];
	}
	B.Material[2] materials;
	B.Mesh[] frames;
	enum animationDelay=2;
	enum numFrames=16*updateAnimFactor*animationDelay;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	enum size=3.0f;
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!B(4,4,1.0f,1.0f); // To be scaled by `size`
	}
}

struct SacIntestinalVaporization(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Char.FLDR/tex_ZERO_.FLDR/gut1.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=2;
	enum numFrames=16*updateAnimFactor*animationDelay;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!B(4,4,1.75f,1.75f);
	}
}
struct SacIntestinalVaporizationEffect(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Char.FLDR/tex_ZERO_.FLDR/gut2.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=2;
	enum numFrames=16*updateAnimFactor*animationDelay;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!B(4,4,1.25f,1.25f);
	}
}

struct SacBlindRage(B){
	SacObject!B obj;
	static SacObject!B create(){
		auto rage=new SacObject!B("extracted/models/MODL.WAD!/rage.MRMC/rage.MRMM");
		assert(rage.meshes.length==12);
		return rage;
	}
	enum numTransitionFrames=10*updateFPS/46;
	enum numFrames=12*numTransitionFrames;
	int castFrame(int frame){
		auto castingAnimationFrames=6*numTransitionFrames;
		auto cframe=frame%castingAnimationFrames;
		if(cframe<castingAnimationFrames/2) return cframe;
		return castingAnimationFrames-cframe;
	}
	int flyFrame(int frame){
		return 3*numTransitionFrames+min(frame,4*numTransitionFrames);
	}
	int fistFrame(int frame){
		return 7*numTransitionFrames+min(frame,4*numTransitionFrames);
	}
	Tuple!(B.Mesh[],B.Mesh[],float) getFrame(int frame){
		auto meshes=obj.meshes;
		auto indices=iota(0,meshes.length);
		auto numIndices=indices.length;
		auto i=min(frame*numIndices/numFrames,numIndices-1), j=min(i+1,numIndices-1);
		float progress=float(frame*numIndices%numFrames)/numFrames;
		return tuple(obj.meshes[i],obj.meshes[j],progress);
	}
}

struct SacBlindRageExplosion(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/per2.TXTR"));
	}
	B.Mesh[] frames;
	enum numFrames=16*4*updateAnimFactor;
	enum maxScale=30.0f;
	enum maxOffset=4.0f;
	auto getFrame(int i){ return frames[i/(4*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		enum nU=4,nV=4;
		auto meshes=new B.Mesh[](nU*nV);
		foreach(t,ref mesh;meshes){
			enum resolution=32;
			enum numSegments=16*resolution;
			enum textureMultiplier=1.0f/resolution;
			auto numVertices=3*numSegments,numFaces=2*2*numSegments;
			mesh=B.makeMesh(numVertices,numFaces);
			int u=cast(int)t%nU,v=cast(int)t/nU;
			int curNumFaces=0;
			void addFace(uint[3] face...){
				mesh.indices[curNumFaces++]=face;
			}
			enum height=0.4f, depth=0.4f;
			foreach(i;0..numSegments){
				auto top=3*i,outer=3*i+1,bottom=3*i+2;
				auto alpha=2*pi!float*i/numSegments;
				auto direction=Vector2f(cos(alpha),sin(alpha));
				mesh.vertices[top]=Vector3f((1.0f-depth)*direction.x,(1.0f-depth)*direction.y,0.5f*height);
				mesh.vertices[bottom]=mesh.vertices[top];
				mesh.vertices[bottom].z*=-1.0f;
				mesh.vertices[outer]=Vector3f(direction.x,direction.y,0.0f);
				float zigzag(float x,float a,float b){
					auto α=fmod(x,1);
					if(cast(int)x&1) α=1-α;
					return (1-α)*a+α*b;
				}
				enum offset=1.0f/64.0f;
				auto x=zigzag(i*textureMultiplier,1.0f/nU*(u+offset),1.0f/nU*(u+1.0f-offset));
				mesh.texcoords[top]=Vector2f(x,1.0f/nV*(v+offset));
				mesh.texcoords[bottom]=mesh.texcoords[top];
				mesh.texcoords[outer]=Vector2f(x,1.0f/nV*(v+1.0f-offset));
				int next(int id){ return (id+3)%numVertices; }
				addFace(top,outer,next(top));
				addFace(next(top),outer,next(outer));
				addFace(bottom,next(bottom),outer);
				addFace(next(bottom),next(outer),outer);
			}
			assert(numFaces==2*2*numSegments);
			mesh.normals[]=Vector3f(0.0f, 0.0f, 0.0f);
			B.finalizeMesh(mesh);
		}
		return meshes;
	}
}

struct SacCow(B){
	SacObject!B obj;
	static SacObject!B create(){
		auto cow=new SacObject!B("extracted/models/MODL.WAD!/bovi.MRMC/bovi.MRMM");
		assert(cow.meshes.length==65);
		return cow;
	}
	enum numTransitionFrames=updateFPS/10;
	enum numInitialRepetitions=4;
	enum saltoStart=43,saltoEnd=51;
	enum numSaltos=3;
	Tuple!(B.Mesh[],B.Mesh[],float) getFrame(int frame){
		enum saltoStartFrame=(numInitialRepetitions*10+(saltoStart-10))*numTransitionFrames;
		if(frame>=saltoStartFrame) frame+=min(frame-saltoStartFrame,numSaltos*(saltoEnd-saltoStart)*numTransitionFrames);
		auto meshes=obj.meshes;
		auto indices=chain(
			iota(10).cycle.take(numInitialRepetitions*10),
			iota(10,saltoStart),
			iota(saltoStart,saltoEnd).cycle.take(numSaltos*(saltoEnd-saltoStart)),
			iota(saltoEnd,meshes.length-10),
			iota(meshes.length-10,meshes.length).cycle
		);
		auto i=indices[frame/numTransitionFrames],j=indices[frame/numTransitionFrames+1];
		float progress=float(frame%numTransitionFrames)/numTransitionFrames;
		return tuple(obj.meshes[i],obj.meshes[j],progress);
	}
}

struct SacCharmHeart(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/shawn/shwn.WAD!/pers.FLDR/text.FLDR/hart.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=4;
	enum numFrames=16*updateAnimFactor*animationDelay;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!B(4,4,1.0f,1.0f);
	}
}

struct SacDeath(B){
	SacObject!B obj;
	static SacObject!B create(){
		auto death=new SacObject!B("extracted/charlie/Bloo.WAD!/Char.FLDR/modl.FLDR/deth.MRMC/deth.MRMM");
		assert(death.meshes.length==27);
		return death;
	}
	enum numTransitionFrames=updateFPS/5;
	enum spawnStart=0,spawnEnd=5;
	enum walkStart=5,walkEnd=10;
	enum attackStart=10,attackEnd=27;
	enum numFrames=((spawnEnd-spawnStart)+2*(walkEnd-walkStart)+(attackEnd-attackStart)+(walkEnd-walkStart)+(spawnEnd-spawnStart))*numTransitionFrames;

	int emergingFrame(int frame){ return 0; }
	int spawningFrame(int frame){ return frame; }
	int walkingFrame(int frame){ return walkStart*numTransitionFrames+frame%((walkEnd-walkStart)*numTransitionFrames); }
	int attackingFrame(int frame){ return ((spawnEnd-spawnStart)+2*(walkEnd-walkStart))*numTransitionFrames+frame%((attackEnd-attackStart)*numTransitionFrames); }
	int despawningFrame(int frame){ return ((spawnEnd-spawnStart)+2*(walkEnd-walkStart)+(attackEnd-attackStart)+(walkEnd-walkStart))*numTransitionFrames+frame; }

	// original: the disappearance (0x4cb7a8) starts by morphing from the current pose to the last spawning mesh
	Tuple!(B.Mesh[],B.Mesh[],float) getDespawningFrame(int frame,int lastFrame){
		if(frame>=numTransitionFrames) return getFrame(despawningFrame(frame-numTransitionFrames)%numFrames);
		auto last=getFrame(lastFrame%numFrames);
		return tuple(last[2]<0.5f?last[0]:last[1],obj.meshes[spawnEnd-1],float(frame)/numTransitionFrames);
	}

	Tuple!(B.Mesh[],B.Mesh[],float) getFrame(int frame){
		auto meshes=obj.meshes;
		auto indices=chain(
			iota(spawnStart,spawnEnd),
			iota(walkStart,walkEnd),iota(walkStart,walkEnd),
			iota(attackStart,attackEnd),
			iota(walkStart,walkEnd),
			retro(iota(spawnStart,spawnEnd)),
		).cycle;
		auto i=indices[frame/numTransitionFrames],j=indices[frame/numTransitionFrames+1];
		float progress=float(frame%numTransitionFrames)/numTransitionFrames;
		return tuple(obj.meshes[i],obj.meshes[j],progress);
	}
}

struct SacDeathAura(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		auto img=loadTXTR("extracted/Daniel/DanC.WAD!/char.FLDR/dth2.TXTR");
		foreach(i;0..img.data.length/4){
			img.data[4*i..4*i+3]=ubyte.max-img.data[4*i..4*i+3];
		}
		return B.makeTexture(img);
	}
	B.Material material;
	B.Mesh[][] meshes;
	static B.Mesh[][] createMeshes(){
		return makeNoisySphereMeshes!B(24,25,nU,nV,0.5f,0.06f,numDistortions);
	}
	enum animationDelay=2;
	enum nU=4,nV=4;
	enum numTextureFrames=nU*nV*updateAnimFactor*animationDelay;
	enum numDistortions=16;
	enum numFrames=updateFPS*numDistortions/2;
	Tuple!(B.Mesh,B.Mesh,float) getFrame(int frame,int texture){
		auto textureFrame=(texture/(animationDelay*updateAnimFactor))%(nU*nV);
		auto indices=iota(0,meshes.length);
		auto numIndices=indices.length;
		auto i=frame*numIndices/numFrames, j=i+1;
		float progress=float(frame*numIndices%numFrames)/numFrames;
		auto all=cycle(indices);
		return tuple(meshes[all[i]][textureFrame],meshes[all[j]][textureFrame],progress);
	}
}

struct SacVolcano(B){
	static ubyte[33][33] volc_;
	static bool volcInitialized=false;
	@property static ref const(ubyte[33][33]) volc(){
		if(!volcInitialized){
			auto data=loadDATA("extracted/xmenu/XMNU.WAD!/volc.DATA");
			(*cast(ubyte[33*33]*)&volc_)[]=data[];
		}
		return volc_;
	}
}

// grid of numRings+1 rings: vertices (segment j, ring i, 0), texcoords (u, i/numRings) in [0,1]; u is mirrored in
// every other one of the uRepeat repetitions
B.Mesh makeTubeGrid(B)(int uRepeat,int numRings,int numSegments){
	auto mirrorPeriod=numSegments/uRepeat;
	auto mesh=B.makeMesh((numRings+1)*(numSegments+1),2*numRings*numSegments);
	int numFaces=0;
	int idx(int i,int j){ return (numSegments+1)*i+j; }
	foreach(i;0..numRings+1){
		foreach(j;0..numSegments+1){
			auto repetition=j/mirrorPeriod;
			auto m=j%mirrorPeriod;
			if((repetition&1)!=0) m=mirrorPeriod-m;
			mesh.vertices[idx(i,j)]=Vector3f(j,i,0.0f);
			mesh.normals[idx(i,j)]=Vector3f(0.0f,0.0f,1.0f);
			mesh.texcoords[idx(i,j)]=Vector2f(cast(float)m/mirrorPeriod,cast(float)i/numRings);
			if(i!=0&&j!=numSegments){
				mesh.indices[numFaces++]=[idx(i,j),idx(i,j+1),idx(i-1,j)];
				mesh.indices[numFaces++]=[idx(i,j+1),idx(i-1,j+1),idx(i-1,j)];
			}
		}
	}
	assert(numFaces==2*numRings*numSegments);
	return mesh;
}

// the lava, the smoke and the spatter of Volcano are surfaces of revolution; the meshes are static grids, the vertex
// shader (dagon VolcanoBackend) computes the positions from Bezier curves of the height and the radius
B.Mesh makeVolcanoMesh(B)(int uRepeat,int numRings,int numSegments){
	auto mesh=makeTubeGrid!B(uRepeat,numRings,numSegments);
	B.finalizeMesh(mesh);
	return mesh;
}
Vector4f volcanoTextureFrame(int frame,int nU,int nV){ // offset, size
	auto uTexel=0.5f/(256.0f/nU), vTexel=0.5f/(256.0f/nV);
	auto u0=cast(float)(frame%nU)/nU+uTexel, v0=cast(float)(frame/nU)/nV+vTexel;
	auto u1=cast(float)(frame%nU+1)/nU-uTexel, v1=cast(float)(frame/nU+1)/nV-vTexel;
	return Vector4f(u0,v0,u1-u0,v1-v0);
}

struct SacVolcanoLava(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/sprt.TXTR"));
	}
	B.Material material;
	B.Mesh mesh;
	static immutable Vector2f[4] knots=[Vector2f(310.0f,140.0f),Vector2f(262.0f,2.0f),
	                                    Vector2f(265.0f,20.0f),Vector2f(-5.0f,10.0f)]; // height, radius
	enum extendFrames=updateFPS;
	enum nU=4,nV=2;
	enum uRepeat=2;
	enum numRings=48;
	enum numSegments=64;
	static assert(numSegments%uRepeat==0);
	enum numTextureFrames=nU*nV;
	enum textureFrameDelay=4;
	static B.Mesh createMesh(){ return makeVolcanoMesh!B(uRepeat,numRings,numSegments); }
	// (the material is bound)
	void setParameters(Vector3f position,int eruptFrame,float remaining){
		auto extension=min(1.0f,max(0.0f,min(eruptFrame,remaining)/extendFrames)); // (at the end it retracts)
		auto textureFrame=(eruptFrame/textureFrameDelay)%numTextureFrames;
		B.setVolcano(position,knots,1.0f-extension,false,numSegments,numRings,volcanoTextureFrame(textureFrame,nU,nV));
	}
}

struct SacVolcanoCloud(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/vsmk.TXTR"));
	}
	B.Material material;
	B.Mesh mesh;
	static immutable Vector2f[4] knots=[Vector2f(318.0f,246.0f),Vector2f(293.0f,190.0f),
	                                    Vector2f(325.0f,137.0f),Vector2f(268.0f,52.0f)]; // height, radius
	enum nU=4,nV=4;
	enum uRepeat=4;
	enum numRings=24;
	enum numSegments=64;
	static assert(numSegments%uRepeat==0);
	enum numTextureFrames=nU*nV;
	enum textureCycleTicks=120;
	enum fadeFrames=16;
	static B.Mesh createMesh(){ return makeVolcanoMesh!B(uRepeat,numRings,numSegments); }
	// (the material is bound)
	void setParameters(Vector3f position,int frame){
		auto m=frame%textureCycleTicks;
		auto textureFrame=cast(int)(m*(2.0f/15.0f));
		B.setVolcano(position,knots,0.0f,false,numSegments,numRings,volcanoTextureFrame(textureFrame,nU,nV));
	}
}

struct SacVolcanoSpatter(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/sptr.TXTR"));
	}
	B.Material material;
	B.Mesh mesh;
	enum numRings=23;
	enum numSegments=64;
	enum uRepeat=8;
	static assert(numSegments%uRepeat==0);
	enum pulseTicks=90;
	enum nU=4,nV=4;
	enum numTextureFrames=nU*nV;
	static float bezier(float t,float c0,float c1,float c2,float c3){
		auto u=1.0f-t;
		return u*u*u*c0+3.0f*u*u*t*c1+3.0f*u*t*t*c2+t*t*t*c3;
	}
	static float time(float p){
		return bezier(p,0.0f,0.6f,1.0f,1.0f);
	}
	static float knotRadius(int knot,float q){
		switch(knot){
			case 0: return bezier(q,9.0f,9.0f,9.0f,9.0f);
			case 1: return bezier(q,10.0f,13.0f,17.0f,14.0f);
			case 2: return bezier(q,12.0f,14.0f,18.0f,18.0f);
			case 3: return bezier(q,13.0f,17.0f,20.0f,23.0f);
			default: return 0.0f;
		}
	}
	static float knotLift(int knot,float q){
		switch(knot){
			case 0: return bezier(q,0.0f,0.0f,0.0f,0.0f);
			case 1: return bezier(q,4.0f,0.0f,0.0f,0.0f);
			case 2: return bezier(q,4.0f,10.0f,6.0f,0.0f);
			case 3: return bezier(q,0.0f,0.0f,0.0f,0.0f);
			default: return 0.0f;
		}
	}
	static int textureFrame(int eruptFrame){
		auto p=cast(float)(eruptFrame%pulseTicks)/pulseTicks;
		return min(numTextureFrames-1,cast(int)(numTextureFrames*p));
	}
	static B.Mesh createMesh(){ return makeVolcanoMesh!B(uRepeat,numRings,numSegments); }
	// (the material is bound, with the terrain)
	void setParameters(Vector3f position,int eruptFrame){
		auto q=time(cast(float)(eruptFrame%pulseTicks)/pulseTicks);
		Vector2f[4] knots; // height above the terrain, radius
		foreach(knot;0..4) knots[knot]=Vector2f(knotLift(knot,q)*1.1f+0.25f,knotRadius(knot,q)*1.1f);
		auto frame=volcanoTextureFrame(textureFrame(eruptFrame),nU,nV);
		frame.y+=frame.w; frame.w=-frame.w; // (upside down)
		B.setVolcano(position,knots,0.0f,true,numSegments,numRings,frame);
	}
}


B.BoneMesh makeMeanstalkMesh(B)(int numSegments,int numVertices){
	static float cubicBezier(float p0,float p1,float p2,float p3,float u){
		auto v=1.0f-u;
		return v*v*v*p0+3.0f*v*v*u*p1+3.0f*v*u*u*p2+u*u*u*p3;
	}
	static float radius(float t){
		if(t<=0.5f) return cubicBezier(2.0f,2.0f,2.0f,1.8f,2.0f*t);
		return cubicBezier(1.8f,1.6f,1.0f,0.0f,2.0f*t-1.0f);
	}
	auto mesh=B.makeBoneMesh(numVertices*(numSegments+1),2*(numVertices-1)*numSegments);
	int numFaces=0;
	void addFace(uint[3] face...){
		mesh.indices[numFaces++]=face;
	}
	foreach(i;0..numSegments+1){
		float r=radius(float(i)/numSegments);
		foreach(j;0..numVertices){
			auto φ=2.0f*pi!float*j/(numVertices-1);
			auto position=r*Vector3f(cos(φ),sin(φ),0.0f);
			int vertex=numVertices*i+j;
			foreach(l;0..3){
				mesh.vertices[l][vertex]=position;
				mesh.boneIndices[vertex][l]=i;
			}
			mesh.weights[vertex]=Vector3f(1.0f,0.0f,0.0f);
			mesh.texcoords[vertex]=Vector2f(float(j)/(numVertices-1),1.0f-float(numSegments-i)/numSegments);
			if(i&&j){
				int du=1, dv=numVertices;
				addFace([vertex-du-dv,vertex-dv,vertex]);
				addFace([vertex,vertex-du,vertex-du-dv]);
			}
		}
	}
	assert(numFaces==2*(numVertices-1)*numSegments);
	Matrix4x4f[32] pose=Matrix4f.identity();
	mesh.generateNormals(pose); // TODO: this will create a seam at the texture boundary
	B.finalizeBoneMesh(mesh);
	return mesh;
}

struct SacMeanstalk(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/vine.TXTR"));
	}
	B.BoneMesh mesh;
	enum numSegments=31; // TODO: handle more segments in bone material backend?
	static B.BoneMesh createMeanstalkMesh(){
		enum numVertices=64;
		return makeMeanstalkMesh!B(numSegments,numVertices);
	}
}


struct SacTornado(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/trn1.TXTR"));
	}
	B.Texture texture2;
	static B.Texture loadTexture2(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/trn2.TXTR"));
	}
	B.Texture texture3;
	static B.Texture loadTexture3(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/edge.TXTR"));
	}
	B.Material material, material2, material3;
	B.Mesh mesh, mesh2, mesh3;
	int numSegments=0, numRings=0;
	// static grids, the vertex shader (dagon TornadoBackend) computes the positions: va_Vertex = (segment, ring, 0)
	// for the surfaces, (ring, corner, 0) for the edge strip
	void ensureMeshes(int newNumSegments,int newNumRings){
		if(newNumSegments==numSegments&&newNumRings==numRings) return;
		numSegments=newNumSegments;
		numRings=newNumRings;
		mesh=B.makeColorMesh(numRings*numSegments,2*(numRings-1)*(numSegments-1));
		mesh2=B.makeColorMesh(numRings*numSegments,2*(numRings-1)*(numSegments-1));
		mesh3=B.makeColorMesh(4*(numRings-2),4*(numRings-3));
		int idx(int r,int k){ return numSegments*r+k; }
		int numFaces=0;
		foreach(r;0..numRings-1){
			foreach(k;0..numSegments-1){
				mesh.indices[numFaces]=[idx(r+1,k),idx(r,k),idx(r+1,k+1)];
				mesh.indices[numFaces+1]=[idx(r,k),idx(r+1,k+1),idx(r,k+1)];
				mesh2.indices[numFaces]=mesh.indices[numFaces];
				mesh2.indices[numFaces+1]=mesh.indices[numFaces+1];
				numFaces+=2;
			}
		}
		numFaces=0;
		foreach(i;0..numRings-3){
			auto a=4*i;
			mesh3.indices[numFaces++]=[a,a+1,a+4];
			mesh3.indices[numFaces++]=[a+1,a+5,a+4];
			mesh3.indices[numFaces++]=[a+2,a+3,a+6];
			mesh3.indices[numFaces++]=[a+3,a+7,a+6];
		}
		foreach(r;0..numRings){
			auto t=cast(float)r/(numRings-1);
			auto alpha=t*(3.0f-t)^^2/4.0f;
			foreach(k;0..numSegments){
				auto u=cast(float)k/(numSegments-1);
				mesh.vertices[idx(r,k)]=Vector3f(k,r,0.0f);
				mesh2.vertices[idx(r,k)]=Vector3f(k,r,0.0f);
				mesh.texcoords[idx(r,k)]=Vector2f(u,t);
				mesh2.texcoords[idx(r,k)]=Vector2f(u,1.0f-t);
				mesh.colors[idx(r,k)]=Color4f(1.0f,1.0f,1.0f,alpha);
				mesh2.colors[idx(r,k)]=Color4f(1.0f,1.0f,1.0f,1.0f);
			}
		}
		foreach(i;0..numRings-2){
			auto color=Color4f(1.0f,1.0f,1.0f,i==0?0.0f:1.0f);
			foreach(corner;0..4){
				mesh3.vertices[4*i+corner]=Vector3f(i,corner,0.0f);
				mesh3.texcoords[4*i+corner]=Vector2f(0.0f,0.0f); // (computed in the shader)
				mesh3.colors[4*i+corner]=color;
			}
		}
		B.finalizeMesh(mesh);
		B.finalizeMesh(mesh2);
		B.finalizeMesh(mesh3);
	}
	// (the material of the part is bound) part: 0 mesh (outer surface), 1 mesh2 (inner surface), 2 mesh3 (edge strip)
	void setParameters(int part,ref Vector3f[7] axisPoints,ref float[7] radii,float spinPhase,int edgeFrame,Vector3f cameraPosition,Vector2f cameraRight){
		auto u0=(edgeFrame+0.5f/64.0f)/4.0f, u1=(edgeFrame+1.0f-0.5f/64.0f)/4.0f;
		B.setTornado(part,axisPoints,radii,spinPhase,numSegments,numRings,cameraPosition,cameraRight.normalized,Vector2f(u0,u1));
	}
}


struct SacBrainiacEffect(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/mind.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=1;
	enum numFrames=16*animationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!(B,true)(4,4,0.9f,0.9f);
	}
}

struct SacShrikeEffect(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/sonc.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=1;
	enum numFrames=64*animationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!(B,true)(8,8,1.75f,1.75f);
	}
}

struct SacArrow(B){
	B.Texture sylphTexture;
	B.Material sylphMaterial;
	static B.Texture loadSylphTexture(){
		return B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/ltn2.TXTR"));
	}
	B.Texture rangerTexture;
	B.Material rangerMaterial;
	static B.Texture loadRangerTexture(){
		return B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/wzrg.TXTR"));
	}
	B.Mesh[] frames;
	enum numFrames=16*updateAnimFactor;
	auto getFrame(int i){ return frames[i/updateAnimFactor]; }
	static B.Mesh[] createMeshes(){
		enum nU=4,nV=4;
		auto meshes=new B.Mesh[](nU*nV);
		foreach(t,ref mesh;meshes){
			mesh=B.makeMesh(3*4,3*2);
			int u=cast(int)t%nU,v=cast(int)t/nU;
			enum length=1.0f;
			enum size=0.1f;
			enum sqrt34=sqrt(0.75f);
			static immutable Vector3f[3] offsets=[size*Vector3f(0.0f,-1.0f,0.0f),size*Vector3f(sqrt34,0.5f,0.0f),size*Vector3f(-sqrt34,0.5f,0.0f)];
			int numFaces=0;
			void addFace(uint[3] face...){
				mesh.indices[numFaces++]=face;
			}
			static Vector3f getCenter(int i){
				return Vector3f(0.0f,0.0f,length*i);
			}
			foreach(j;0..3){
				foreach(k;0..4){
					int vertex=4*j+k;
					auto center=((k==1||k==2)?1:0);
					auto position=getCenter(center)+((k==2||k==3)&&center!=1?offsets[j]:Vector3f(0.0f,0.0f,0.0f));
					mesh.vertices[vertex]=position;
					mesh.texcoords[vertex]=Vector2f(1.0f/nU*(u+((k==1||k==2)?1.0f-0.5f/64:0.5f/64)),1.0f/nV*(v+((k==0||k==1)?1.0f-0.5f/64:0.5f/64)));
				}
				int b=4*j;
				addFace([b+0,b+1,b+2]);
				addFace([b+2,b+3,b+0]);
			}
			assert(numFaces==2*3);
			mesh.normals[]=Vector3f(0.0f,0.0f,0.0f);
			B.finalizeMesh(mesh);
		}
		return meshes;
	}
}

struct SacBasiliskEffect(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Jame.FLDR/tex_ZERO_.FLDR/gaze.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=1;
	enum numFrames=16*animationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!(B,true)(4,4,0.6f,0.6f);
	}
}

struct SacLifeShield(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/ent1.TXTR"));
	}
	B.Material material;
	B.Mesh[16] frames;
	enum animationDelay=2;
	enum numFrames=16*updateAnimFactor*animationDelay;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[16] createMeshes(){
		enum nU=4,nV=4;
		return makeSphereMeshes!B(24,25,nU,nV,0.5f)[0..16];
	}
}

struct SacDivineSight(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/scri.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=4;
	enum numFrames=16*updateAnimFactor*animationDelay;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!B(4,4,2.5f,2.25f);
	}
}

struct SacBlightMite(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Char.FLDR/tex_ZERO_.FLDR/mite.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=2;
	enum numFrames=16*animationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!B(4,4,1.0f,1.0f);
	}
}

struct SacCord(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/cord.TXTR"));
	}
	B.Material material;
	B.Mesh mesh;
	static B.Mesh createMesh(){
		auto mesh=B.makeMesh(3*4,3*2);
		enum length=1.0f;
		enum size=1.0f;
		enum sqrt34=sqrt(0.75f);
		static immutable Vector3f[3] offsets=[size*Vector3f(0.0f,-1.0f,0.0f),size*Vector3f(sqrt34,0.5f,0.0f),size*Vector3f(-sqrt34,0.5f,0.0f)];
		int numFaces=0;
		void addFace(uint[3] face...){
			mesh.indices[numFaces++]=face;
		}
		static Vector3f getCenter(int i){
			return Vector3f(0.0f,0.0f,length*i);
		}
		foreach(j;0..3){
			foreach(k;0..4){
				int vertex=4*j+k;
				auto center=((k==1||k==2)?1:0);
				auto position=getCenter(center)+((k==2||k==3)?offsets[j]:Vector3f(0.0f,0.0f,0.0f));
				mesh.vertices[vertex]=position;
				mesh.texcoords[vertex]=Vector2f((k==1||k==2)?1.0f-0.5f/32:0.5f/32,(k==0||k==1)?1.0f-0.5f/32:0.5f/32);
			}
			int b=4*j;
			addFace([b+0,b+1,b+2]);
			addFace([b+2,b+3,b+0]);
		}
		assert(numFaces==2*3);
		mesh.normals[]=Vector3f(0.0f,0.0f,0.0f);
		B.finalizeMesh(mesh);
		return mesh;
	}
}

struct SacWeb(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/webc.TXTR"));
	}
	B.Material material;
	B.Mesh mesh;
	static B.Mesh createMesh(){
		return makeSphereMesh!B(24,25,0.5f);
	}
}

struct SacCage(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/eweb.TXTR"));
	}
	B.Material material;
	B.Mesh[8] frames;
	enum animationDelay=2;
	enum numFrames=8*updateAnimFactor*animationDelay;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[8] createMeshes(){
		enum nU=4,nV=2;
		return makeSphereMeshes!B(24,25,nU,nV,0.5f)[0..8];
	}
}

struct SacStickyBomb(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Jame.FLDR/tex_ZERO_.FLDR/stky.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=2;
	enum numFrames=16*animationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!B(4,4,0.5f,0.5f);
	}
}

struct SacOil(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/oile.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=2;
	enum numFrames=16*animationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!B(4,4,2.0f,2.0f);
	}
}

struct SacLaser(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/wzrg.TXTR"));
	}
	B.BoneMesh[] frames;
	enum numFrames=16*updateAnimFactor;
	auto getFrame(int i){ return frames[i/updateAnimFactor]; }
	enum numSegments=3;
	static B.BoneMesh[] createMeshes(){
		enum nU=4,nV=4;
		return makeLineMeshes!B(numSegments,nU,nV,1.0f,1.0f,true);
	}
}

struct SacBeam(B){
	B.Texture texture;
	B.Material material;
	B.BoneMesh[] frames;
	int numFrames;
	auto getFrame(int i){ return frames[i/updateAnimFactor]; }
	enum numSegments=16;
	static B.Texture loadTexture(out int nU,out int nV){
		int nf,fw,fh;
		auto img=loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/vtx1.TXTR",nf,fw,fh);
		nU=nf>1&&fw>0?cast(int)(img.width/fw):4;
		nV=nf>1&&fh>0?cast(int)(img.height/fh):4;
		return B.makeTexture(img);
	}
	static B.BoneMesh[] createMeshes(int nU,int nV){
		return makeBeamMeshes!B(numSegments,nU,nV,1.0f,1.0f);
	}
}

struct SacTube(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/tube.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=1;
	enum numFrames=16*animationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!(B,true)(4,4,1.0f,1.0f);
	}
}

struct SacVortexEffect(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/cst0.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=4;
	enum numFrames=16*updateAnimFactor*animationDelay;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	//auto getFrame(int i){ return frames[9]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!B(4,4,1.0f,1.0f);
	}
}


struct SacVortex(B){
	B.Texture redRim,redCenter;
	B.Texture blueRim,blueCenter;
	B.Material redRimMat,redCenterMat;
	B.Material blueRimMat,blueCenterMat;
	void loadTextures(){
		redRim=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/vtx1.TXTR"));
		redCenter=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/vtx2.TXTR"));
		blueRim=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/ltn2.TXTR"));
		blueCenter=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/vtx3.TXTR"));
	}
	// three rings of 12 points in the plane facing the camera (SACPRIM, Game3d.dll 0x1600ee50), one bone per ring; the
	// center is a disk within the second ring
	enum numSegments=12;
	B.BoneMesh[] rimMeshes;
	static B.BoneMesh[] createRimMeshes(){
		enum nU=4,nV=4;
		auto meshes=new B.BoneMesh[](nU*nV);
		foreach(t,ref mesh;meshes){
			mesh=B.makeBoneMesh(3*numSegments,2*2*numSegments);
			auto u=t%nU, v=t/nU;
			enum inset=0.5f/64.0f;
			foreach(i;0..numSegments){
				auto φ=2.0f*pi!float*i/numSegments;
				foreach(ring;0..3){
					setVertex(mesh,3*i+ring,Vector3f(sin(φ),cos(φ),0.0f),ring,Vector2f((u+(i&1?1.0f-inset:inset))/nU,(v+(ring==1?1.0f-inset:inset))/nV));
				}
				foreach(ring;0..2){
					uint a=3*i+ring, b=3*((i+1)%numSegments)+ring;
					mesh.indices[4*i+2*ring]=[a,a+1,b];
					mesh.indices[4*i+2*ring+1]=[b,a+1,b+1];
				}
			}
			mesh.normals[]=Vector3f(0.0f,0.0f,0.0f);
			B.finalizeBoneMesh(mesh);
		}
		return meshes;
	}
	private static void setVertex(B.BoneMesh mesh,uint index,Vector3f position,uint bone,Vector2f texcoord){
		foreach(l;0..3){
			mesh.vertices[l][index]=position;
			mesh.boneIndices[index][l]=bone;
		}
		mesh.weights[index]=Vector3f(1.0f,0.0f,0.0f);
		mesh.texcoords[index]=texcoord;
	}
	B.BoneMesh getRimFrame(int i){ return rimMeshes[i/5%$]; } // 0.2 frames per tick
	B.BoneMesh[] centerMeshes;
	static B.BoneMesh[] createCenterMeshes(){
		enum nU=4,nV=4;
		auto meshes=new B.BoneMesh[](nU*nV);
		foreach(t,ref mesh;meshes){
			mesh=B.makeBoneMesh(numSegments+1,numSegments);
			auto center=Vector2f((t%nU+0.5f)/nU,(t/nU+0.5f)/nV);
			foreach(i;0..numSegments){
				auto φ=2.0f*pi!float*i/numSegments;
				setVertex(mesh,i,Vector3f(sin(φ),cos(φ),0.0f),0,center+Vector2f(0.5f/nU*sin(φ),0.5f/nV*cos(φ)));
				mesh.indices[i]=[numSegments,(i+1)%numSegments,i];
			}
			setVertex(mesh,numSegments,Vector3f(0.0f,0.0f,0.0f),0,center);
			mesh.normals[]=Vector3f(0.0f,0.0f,0.0f);
			B.finalizeBoneMesh(mesh);
		}
		return meshes;
	}
	B.BoneMesh getCenterFrame(int i){ return centerMeshes[3*i/10%$]; } // 0.3 frames per tick
}

struct SacBuildingPortal(B){ // PortalRun 0x43ef50, drawn by BuildingPortalBackend
	B.Texture texture;
	B.Material material;
	B.Mesh mesh;
	enum numRings=24,numSegments=32;
	// default parameters of the tube (0x4cbaa8), from the mouth to the far end, for radius 1
	enum radii=Vector4f(1.0f,0.5f,0.25f,0.05f);
	enum opacities=Vector4f(1.0f,1.0f,1.0f,0.0f);
	enum depth=1.5f; // PortalRun scales radii and XY offsets, but not Z.

	static B.Texture loadTexture(){
		enum filename="extracted/main/MAIN.WAD!/bits.FLDR/spud.TXTR";
		enum fallback="extracted/main/MAIN.WAD!/bits.FLDR/vtx1.TXTR";
		// arch.SPEL supplies spud to PortalRun. Do not fail on incomplete asset extractions.
		return B.makeTexture(loadTXTR(fileExists(filename)?filename:fallback));
	}
	static B.Mesh createMesh(){
		auto mesh=makeTubeGrid!B(1,numRings,numSegments);
		enum texel=0.5f/256.0f;
		foreach(ref texcoord;mesh.texcoords) // (the texture surrounds the tube without a visible seam, but its far end is
			texcoord.y=texel+(1.0f-2.0f*texel)*texcoord.y; // bright and its other end is dark)
		B.finalizeMesh(mesh);
		return mesh;
	}
	// The tube rotates once every two seconds. Its far end sways: in the original, the four phases start at random and
	// change at a random rate between -pi and pi per second. Here, both are given by the building.
	enum rotationRate=pi!float; // 0x3d567744 per update
	static float[4] swayPhases(int building,int frame){
		static double random(uint n){ // [0,1)
			n*=0x9E3779B1u;
			n^=n>>15; n*=0x85EBCA77u;
			n^=n>>13; n*=0xC2B2AE3Du;
			n^=n>>16;
			return (n>>8)/16777216.0;
		}
		float[4] phases;
		foreach(uint i,ref phase;phases){
			auto seed=8u*building+2u*i;
			auto turns=random(seed)+(random(seed+1u)-0.5)*frame/updateFPS;
			phase=cast(float)(2.0*pi!double*(turns-floor(turns)));
		}
		return phases;
	}
	static void setParameters(int building,float radius,int frame){ // (the material is bound)
		auto phases=swayPhases(building,frame);
		Vector2f[4] centers=[Vector2f(0.0f,0.0f),
		                     0.25f*radius*Vector2f(sin(phases[2]),sin(phases[3])),
		                     0.5f*radius*Vector2f(sin(phases[0]),sin(phases[1])),
		                     0.75f*radius*Vector2f(cos(phases[2]+phases[1]),cos(phases[0]+phases[3]))];
		B.setBuildingPortal(centers,radius*radii,opacities,depth,rotationRate*(frame%(2*updateFPS))/updateFPS);
	}
}

struct SacSquallEffect(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/sqll.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=2;
	enum numFrames=16*animationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!(B,true)(4,4,2.5f,2.5f);
	}
}

struct SacPyromaniacRocket(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/rckt.TXTR"));
	}
	B.Mesh[] frames;
	enum animationDelay=2;
	enum numFrames=4*animationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(updateAnimFactor*animationDelay)]; }
	static B.Mesh[] createMeshes(){
		enum nU=1,nV=4;
		auto meshes=new B.Mesh[](nU*nV);
		foreach(t,ref mesh;meshes){
			mesh=B.makeMesh(3*4,3*2);
			int u=cast(int)t%nU,v=cast(int)t/nU;
			enum length=2.0f;
			enum size=0.4f;
			enum sqrt34=sqrt(0.75f);
			static immutable Vector3f[3] offsets=[size*Vector3f(0.0f,-1.0f,0.0f),size*Vector3f(sqrt34,0.5f,0.0f),size*Vector3f(-sqrt34,0.5f,0.0f)];
			int numFaces=0;
			void addFace(uint[3] face...){
				mesh.indices[numFaces++]=face;
			}
			static Vector3f getCenter(int i){
				return Vector3f(0.0f,0.0f,length*(i-1));
			}
			foreach(j;0..3){
				foreach(k;0..4){
					int vertex=4*j+k;
					int center=(k==1||k==2);
					auto position=getCenter(center)+((k==2||k==3)?offsets[j]:Vector3f(0.0f,0.0f,0.0f));
					mesh.vertices[vertex]=position;
					mesh.texcoords[vertex]=Vector2f(1.0f/nU*(u+((k==1||k==2)?1.0f-0.5f/256:0.5f/256)),1.0f/nV*(v+((k==0||k==1)?1.0f-0.5f/64:0.5f/64)));
				}
				int b=4*j;
				addFace([b+0,b+1,b+2]);
				addFace([b+2,b+3,b+0]);
			}
			assert(numFaces==2*3);
			mesh.normals[]=Vector3f(0.0f,0.0f,0.0f);
			B.finalizeMesh(mesh);
		}
		return meshes;
	}
}

struct SacPoisonDart(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Char.FLDR/tex_ZERO_.FLDR/hypo.TXTR"));
	}
	B.Mesh mesh;
	static B.Mesh createMesh(){
		enum nU=1,nV=1;
		enum t=0;
		auto mesh=B.makeMesh(3*4,3*2);
		int u=cast(int)t%nU,v=cast(int)t/nU;
		enum length=2.0f;
		enum size=0.8f;
		enum sqrt34=sqrt(0.75f);
		static immutable Vector3f[3] offsets=[size*Vector3f(0.0f,-1.0f,0.0f),size*Vector3f(sqrt34,0.5f,0.0f),size*Vector3f(-sqrt34,0.5f,0.0f)];
		int numFaces=0;
		void addFace(uint[3] face...){
			mesh.indices[numFaces++]=face;
		}
		static Vector3f getCenter(int i){
			return Vector3f(0.0f,0.0f,length*(i-1));
		}
		foreach(j;0..3){
			foreach(k;0..4){
				int vertex=4*j+k;
				int center=(k==1||k==2);
				auto position=getCenter(center)+((k==2||k==3)?offsets[j]:Vector3f(0.0f,0.0f,0.0f));
				mesh.vertices[vertex]=position;
				mesh.texcoords[vertex]=Vector2f(1.0f/nU*(u+((k==1||k==2)?1.0f-0.5f/256:0.5f/256)),1.0f/nV*(v+((k==0||k==1)?1.0f-0.5f/256:0.5f/256)));
			}
			int b=4*j;
			addFace([b+0,b+1,b+2]);
			addFace([b+2,b+3,b+0]);
		}
		assert(numFaces==2*3);
		mesh.normals[]=Vector3f(0.0f,0.0f,0.0f);
		B.finalizeMesh(mesh);
		return mesh;
	}
}

B.Mesh[] createGunFlameMeshes(B)(int nU,int nV,float length,float size){
	auto meshes=new B.Mesh[](nU*nV);
	foreach(t,ref mesh;meshes){
		mesh=B.makeMesh(3*4*2+4*4,3*2*2+4*2);
		int u=cast(int)t%nU,v=cast(int)t/nU;
		enum sqrt34=sqrt(0.75f);
		immutable Vector3f[3] offsets=[size*Vector3f(0.0f,-1.0f,0.0f),size*Vector3f(sqrt34,0.5f,0.0f),size*Vector3f(-sqrt34,0.5f,0.0f)];
		int numFaces=0;
		void addFace(uint[3] face...){
			mesh.indices[numFaces++]=face;
		}
		foreach(i;0..2){
			Vector3f getCenter(int i){
				return Vector3f(0.0f,0.0f,i==0?0.0f:i==1?0.25f:length);
			}
			foreach(j;0..3){
				foreach(k;0..4){
					int vertex=3*4*i+4*j+k;
					int center=((k==1||k==2)?i+1:i);
					auto position=getCenter(center)+((k==2||k==3)?offsets[j]:Vector3f(0.0f,0.0f,0.0f));
					mesh.vertices[vertex]=position;
					mesh.texcoords[vertex]=Vector2f(1.0f/nU*(u+((!(i&1))^(k==1||k==2)?1.0f-0.5f/64:0.5f/64)),1.0f/nV*(v+((k==0||k==1)?0.5f/64:1.0f-0.5f/64)));
				}
				int b=3*4*i+4*j;
				addFace([b+0,b+1,b+2]);
				addFace([b+2,b+3,b+0]);
			}
		}
		assert(numFaces==2*3*2);
		foreach(i;0..2){
			foreach(j;0..2){
				Vector3f getPos(int i,int j){
					return Vector3f(size*(i-1),size*(j-1),0.25f);
				}
				foreach(k;0..4){
					int vertex=3*4*2+2*4*i+4*j+k;
					int ci=((k==1||k==2)?i+1:i),cj=((k==0||k==1)?j:j+1);
					auto position=getPos(ci,cj);
					mesh.vertices[vertex]=position;
					mesh.texcoords[vertex]=Vector2f(1.0f/nU*(u+((!(i&1))^(k==1||k==2)?1.0f-0.5f/64:0.5f/64)),1.0f/nV*(v+((!(j&1))^(k==0||k==1)?0.5f/64:1.0f-0.5f/64)));
				}
				int b=3*4*2+2*4*i+4*j;
				addFace([b+0,b+1,b+2]);
				addFace([b+2,b+3,b+0]);
			}
		}
		assert(numFaces==2*3*2+4*2);
		mesh.normals[]=Vector3f(0.0f,0.0f,0.0f);
		B.finalizeMesh(mesh);
	}
	return meshes;
}

struct SacGnomeEffect(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/gmfl.TXTR"));
	}
	B.Mesh[] frames;
	enum animationDelay=2;
	enum numFrames=4*animationDelay*updateAnimFactor;
	auto getFrame(int i){ return frames[i/(updateAnimFactor*animationDelay)]; }
	static B.Mesh[] createMeshes(){
		enum nU=2,nV=2;
		enum length=1.7f;
		enum size=0.7f;
		return createGunFlameMeshes!B(nU,nV,length,size);
	}
}

struct SacMutantProjectile(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pers.FLDR/tex_ZERO_.FLDR/mbry.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=2;
	enum numFrames=16*updateAnimFactor*animationDelay;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!B(4,4,2.25f,2.25f);
	}
}

struct SacAbominationProjectile(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Char.FLDR/tex_ZERO_.FLDR/guts.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=2;
	enum numFrames=16*updateAnimFactor*animationDelay;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!B(4,4,1.75f,1.75f);
	}
}

struct SacBombardProjectile(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/bbrd.TXTR"));
	}
	B.Material material;
	B.Mesh[] frames;
	enum animationDelay=2;
	enum numFrames=16*updateAnimFactor*animationDelay;
	auto getFrame(int i){ return frames[i/(animationDelay*updateAnimFactor)]; }
	static B.Mesh[] createMeshes(){
		return makeSpriteMeshes!B(4,4,2.75f,2.75f);
	}
}

B.Mesh makeCrystalMesh(B)(int numSpikes, float spikeWidth, float spikeLength, int numVariants=1, bool randomizeLengths=false){
	auto mesh=B.makeMesh(3*4*numSpikes, 3*2*numSpikes);
	enum sqrt34=sqrt(0.75f);
	immutable Vector3f[3] offsets=[spikeWidth*Vector3f(0.0f,-1.0f,0.0f),spikeWidth*Vector3f(sqrt34,0.5f,0.0f),spikeWidth*Vector3f(-sqrt34,0.5f,0.0f)];
	int numFaces=0;
	void addFace(uint[3] face...){
		mesh.indices[numFaces++]=face;
	}
	float curSpikeLength=spikeLength;
	Vector3f getCenter(int i){
		return Vector3f(0.0f,0.0f,curSpikeLength*i);
	}
	import std.random: MinstdRand0;
	auto rng=MinstdRand0(1);
	T normal(T=float)(){
		enum n=10;
		T r=0;
		enum T sqrt3n=sqrt(3.0f)/n;
		import std.random: uniform;
		foreach(i;0..n) r+=uniform(T(-sqrt3n),T(sqrt3n),rng);
		return r;
	}
	Vector3f randomDirection(){
		return Vector3f(normal(),normal(),normal()).normalized;
	}
	foreach(i;0..numSpikes){
		auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),randomDirection());
		int variant=0;
		if(randomizeLengths){
			import std.random: uniform;
			curSpikeLength=spikeLength*uniform(0.75f,1.25f,rng);
		}
		foreach(j;0..3){
			if(numVariants!=1){
				import std.random: uniform;
				variant=uniform!"[)"(0,numVariants,rng);
			}
			foreach(k;0..4){
				int vertex=3*4*i+4*j+k;
				auto center=((k==1||k==2)?1:0);
				auto position=rotate(rotation, getCenter(center)+((k==2||k==3)?offsets[j]:Vector3f(0.0f,0.0f,0.0f)));
				mesh.vertices[vertex]=position;
				if(numVariants==1){
					mesh.texcoords[vertex]=Vector2f((!(k==0||k==1)?1.0f-0.5f/64:0.5f/64),((k==1||k==2)?1.0f-0.5f/64:0.5f/64.0f));
				}else{
					float minU=float(variant)/numVariants+0.5f/128;
					float maxU=float(variant+1)/numVariants-0.5f/128;
					mesh.texcoords[vertex]=Vector2f((!(k==0||k==1)?maxU:minU),((k==1||k==2)?1.0f-0.5f/128:0.5f/128.0f));
				}
			}
			int b=3*4*i+4*j;
			addFace([b+0,b+1,b+2]);
			addFace([b+2,b+3,b+0]);
		}
	}
	assert(numFaces==2*3*numSpikes);
	mesh.normals[]=Vector3f(0.0f, 0.0f, 0.0f);
	B.finalizeMesh(mesh);
	return mesh;
}

struct SacFlurryProjectile(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/iplt.TXTR"));
	}
	B.Material material;
	B.Mesh mesh;
	static B.Mesh createMesh(){
		return makeCrystalMesh!B(64, 0.175f, 1.75f);
	}
}
struct SacFlurryImplosion(B){
	B.Texture texture;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Stra.FLDR/txtr.FLDR/icec.TXTR"));
	}
	B.Material material;
	B.Mesh mesh;
	static B.Mesh createMesh(){
		return makeSphereMesh!B(24,25,1.0f);
	}
}

struct SacWarmongerEffect(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/wmfl.TXTR"));
	}
	B.Mesh[] frames;
	enum animationDelay=1;
	enum numFrames=4*animationDelay*updateAnimFactor/2;
	auto getFrame(int i){ return frames[i/(updateAnimFactor*animationDelay)]; }
	static B.Mesh[] createMeshes(){
		enum nU=2,nV=2;
		enum length=3.6f;
		enum size=0.5f;
		return createGunFlameMeshes!B(nU,nV,length,size);
	}
}

struct SacHellmouthProjectile(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Char.FLDR/tex_ZERO_.FLDR/mssg.TXTR"));
	}
	B.BoneMesh mesh;
	enum numSegments=31;
	static B.BoneMesh createMesh(){
		return makeLineMesh!B(numSegments,0.0f,0.85f,false,false,false);
	}
}

struct SacTether(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/ltn2.TXTR"));
	}
	B.BoneMesh[] frames;
	enum numFrames=16*updateAnimFactor;
	auto getFrame(int i){ return frames[i/updateAnimFactor]; }
	enum numSegments=19;
	static B.BoneMesh[] createMeshes(){
		enum nU=4,nV=4;
		return makeLineMeshes!B(numSegments,nU,nV,0.0f,0.3f,true);
	}
}

// Convert and desecration rituals (see ritualvisuals.d). The textures depend only on the spell: tags "lyct" (column),
// "dlct" (cloud), "xtSt" (streamers), "ntlt" (bolts) and "KPSt" (sparks) of sacc.SPEL and sacu.SPEL.
struct SacRitual(B){
	enum numTypes=2; // RitualType: convert, desecrate
	static struct Materials{ B.Material[numTypes] column,cloud,streamer,bolt,spark; B.Material skull,lightning,beam; }
	Materials materials;
	static B.Texture loadTexture(string name){
		static immutable main=["skul","ltn2"];
		if(main.canFind(name)) return B.makeTexture(loadTXTR(text("extracted/main/MAIN.WAD!/bits.FLDR/",name,".TXTR")));
		return B.makeTexture(loadTXTR(text("extracted/charlie/Bloo.WAD!/",name=="ltng"?"Stra":"Misc",".FLDR/txtr.FLDR/",name,".TXTR")));
	}

	// cylinder (RINGEXP, Game3d.dll 0x16023330) with radius 1 and height 1, 16 texture frames
	B.Mesh[] columns;
	B.Mesh getColumn(int frame){ return columns[frame/2%$]; }
	static B.Mesh[] createColumns(){
		enum nU=4,nV=4,numSegments=16,numRows=5;
		auto meshes=new B.Mesh[](nU*nV);
		foreach(t,ref mesh;meshes){
			auto u=t%nU, v=t/nU;
			mesh=B.makeMesh(numRows*(numSegments+1),2*(numRows-1)*numSegments);
			foreach(i;0..numRows){
				static immutable float[numRows] textureV=[0.0f,0.5f,1.0f,0.5f,0.0f];
				foreach(j;0..numSegments+1){
					auto φ=2.0f*pi!float*j/numSegments;
					auto vertex=i*(numSegments+1)+j;
					mesh.vertices[vertex]=Vector3f(-sin(φ),cos(φ),float(i)/(numRows-1)-0.5f);
					mesh.texcoords[vertex]=Vector2f((u+atlasInset(j&1,64))/nU,(v+atlasInset(textureV[i],64))/nV);
				}
			}
			gridFaces(mesh.indices,0,numRows-1,numSegments);
			mesh.normals[]=Vector3f(0.0f,0.0f,0.0f);
			B.finalizeMesh(mesh);
		}
		return meshes;
	}

	// unit sphere for the cloud (CLOUDPRIM, Game3d.dll 0x1600fff0, GenerateSphereUV 0x16022590)
	B.Mesh cloud;
	static B.Mesh createCloud(){
		enum numColumns=40,numRings=17;
		auto mesh=B.makeMesh(numRings*numColumns+2,2*numRings*(numColumns-1));
		foreach(i;0..numRings){
			auto progress=(i+1.0f)/(numRings+1), θ=pi!float*progress, r=min(progress,1.0f-progress);
			foreach(j;0..numColumns){
				auto φ=2.0f*pi!float*j/(numColumns-1);
				mesh.vertices[i*numColumns+j]=Vector3f(-sin(θ)*sin(φ),sin(θ)*cos(φ),cos(θ));
				mesh.texcoords[i*numColumns+j]=r*Vector2f(-sin(φ),cos(φ));
			}
		}
		auto top=numRings*numColumns, bottom=top+1;
		mesh.vertices[top]=Vector3f(0.0f,0.0f,1.0f);
		mesh.vertices[bottom]=Vector3f(0.0f,0.0f,-1.0f);
		mesh.texcoords[top]=Vector2f(0.0f,0.0f);
		mesh.texcoords[bottom]=Vector2f(0.0f,0.0f);
		gridFaces(mesh.indices,0,numRings-1,numColumns-1);
		auto faces=mesh.indices[2*(numRings-1)*(numColumns-1)..$];
		foreach(j;0..numColumns-1){
			faces[2*j]=[top,j,j+1];
			faces[2*j+1]=[bottom,(numRings-1)*numColumns+j+1,(numRings-1)*numColumns+j];
		}
		mesh.normals[]=Vector3f(0.0f,0.0f,0.0f);
		B.finalizeMesh(mesh);
		return mesh;
	}
	// texture frame (center, size) of the cloud: 25 frames of 51 texels, 15 per second
	static Vector4f cloudTextureFrame(int frame){
		auto f=frame/4%25;
		return Vector4f((f%5+0.5f)*51.0f/256.0f,(f/5+0.5f)*51.0f/256.0f,50.0f/256.0f,50.0f/256.0f);
	}
	static void gridFaces(uint[3][] faces,uint start,int numRows,int numColumns){
		foreach(i;0..numRows){
			foreach(j;0..numColumns){
				auto a=start+i*(numColumns+1)+j, b=a+numColumns+1;
				faces[2*(i*numColumns+j)]=[a,b,a+1];
				faces[2*(i*numColumns+j)+1]=[a+1,b,b+1];
			}
		}
	}
	// texture coordinate within a frame, half a texel away from its border
	static float atlasInset(float x,int size){ return (0.5f+x*(size-1))/size; }

	// streamers: 8 frames, 15 per second, the texture extends over the whole streamer
	B.BoneMesh[] streamers;
	B.BoneMesh getStreamer(int frame){ return streamers[frame/4%$]; }
	static B.BoneMesh[] createStreamers(){ return makeLineMeshes!B(ritualStreamerLength-1,1,8,0.0f,1.0f,false,true,false); }
	// bolts and beams: 16 frames, 30 per second
	B.BoneMesh[] bolts;
	B.BoneMesh getBolt(int frame){ return bolts[frame/2%$]; }
	static B.BoneMesh[] createBolts(){ return makeLineMeshes!B(numRitualBoltSegments,4,4,0.0f,1.0f,false); }
	// skulls and sparks
	B.Mesh[] sprites;
	static B.Mesh[] createSprites(){ return makeSpriteMeshes!B(4,4,1.0f,1.0f); }
}

struct SacGuardianTether(B){
	B.Texture texture;
	B.Material material;
	static B.Texture loadTexture(){
		return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Misc.FLDR/txtr.FLDR/grdn.TXTR"));
	}
	B.BoneMesh[] frames;
	enum numFrames=16*updateAnimFactor;
	auto getFrame(int i){ return frames[i/updateAnimFactor]; }
	enum numSegments=19;
	static B.BoneMesh[] createMeshes(){
		enum nU=4,nV=4;
		return makeLineMeshes!B(numSegments,nU,nV,1.5f,1.0f,true);
	}
}

enum CommandConeColor{
	white,
	red,
	blue,
}
final class SacCommandCone(B){
	B.Mesh mesh;
	B.Texture texture;
	B.Material material;
	enum numFaces=8;
	enum height=10.0f;
	enum radius=0.7f;
	enum lifetime=0.5f;
	static immutable colors=[Color4f(1.0f,1.0f,1.0f),Color4f(1.0f,0.05f,0.05f),Color4f(0.05f,0.05f,1.0f)];
	this(){
		mesh=B.makeMesh(numFaces+1,numFaces);
		foreach(i;0..numFaces){
			auto φ=2.0f*pi!float*i/numFaces;
			mesh.vertices[i]=Vector3f(0.01f,0.0f,0.0f)+Vector3f(radius*cos(φ),radius*sin(φ),height);
			mesh.texcoords[i]=Vector2f(0.5f,0.5f)+0.5f*Vector2f(cos(φ),sin(φ));
		}
		mesh.vertices[numFaces]=Vector3f(0,0,0);
		mesh.texcoords[numFaces]=Vector2f(0.5f,0.5f);
		foreach(i;0..numFaces) mesh.indices[i]=[i,numFaces,(i+1)%numFaces];
		mesh.generateNormals(); // (doesn't actually need normals)
		B.finalizeMesh(mesh);
		texture=B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/aura.TXTR"));
		material=B.createMaterial(this);
	}

	float getAlpha(float lifetimeFraction){
		return 1.0f-lifetimeFraction;
	}
}

struct SacBeacon(B){ // (see beaconvisuals.d)
	B.Material beamMaterial,rayMaterial; // additive ("ttex" and "tray" of "@bec"); the rays are drawn with SacReviveRays.ray
	static B.Texture loadBeamTexture(){ return B.makeTexture(loadTXTR("extracted/charlie/Bloo.WAD!/Misc.FLDR/txtr.FLDR/beac.TXTR")); }
	static B.Texture loadRayTexture(){ return B.makeTexture(loadTXTR("extracted/main/MAIN.WAD!/bits.FLDR/rayz.TXTR")); }
	B.Mesh beam;
	static B.Mesh createBeam(){ // (see BeaconBeamBackend)
		enum numSegments=32, inset=0.5f/64;
		auto mesh=B.makeMesh(2*(numSegments+1),2*numSegments);
		foreach(i;0..2) foreach(j;0..numSegments+1){
			auto φ=2.0f*pi!float*j/numSegments;
			auto vertex=i*(numSegments+1)+j;
			mesh.vertices[vertex]=Vector3f(-sin(φ),cos(φ),float(i));
			mesh.texcoords[vertex]=Vector2f(float(j)/numSegments,i?inset:1.0f-inset);
		}
		SacRitual!B.gridFaces(mesh.indices,0,1,numSegments);
		mesh.normals[]=Vector3f(0.0f,0.0f,0.0f);
		B.finalizeMesh(mesh);
		return mesh;
	}
}

auto convertModel(B,Model)(string dir, Model model, float scaling){ // (uses GC)
	enforce(model.faces.length>0,"model has no faces");
	int[string] names;
	int cur=0;
	foreach(f;model.faces){
		if(f.textureName!in names) names[f.textureName]=cur++;
	}
	auto meshes=new B.Mesh[](names.length);
	auto textures=new B.Texture[](names.length);
	auto namesRev=new string[](names.length);
	foreach(k,v;names){
		namesRev[v]=k;
		if(k[0]==0) continue;
		auto name=buildPath(dir, k~".TXTR");
		textures[v]=B.makeTexture(loadTXTR(name),false);
	}

	static if(is(typeof(model.faces[0].lod))){
		auto maxLod=model.faces.map!(f=>f.lod).reduce!max;
		auto faces=model.faces.filter!(f=>f.lod==maxLod);
	}else{
		auto faces=model.faces;
	}
	int[] sizes=new int[](names.length);
	foreach(ref face;faces){
		++sizes[names[face.textureName]];
	}
	static if(is(typeof(model.vertices))){
		void setVertices(B.Mesh mesh,size_t frame){
			foreach(i,ref vertex;model.vertices[frame]){
				mesh.vertices[i] = fromSac(Vector3f(vertex.pos))*scaling;
			}
			foreach(i,ref vertex;model.vertices[frame]){
				mesh.texcoords[i] = Vector2f(vertex.uv);
			}
			foreach(i,ref vertex;model.vertices[frame]){
				mesh.normals[i] = fromSac(Vector3f(vertex.normal));
			}
		}
		enforce(model.vertices.length>=1,"model has no vertex frames");
		enforce(model.vertices[0].length>0,"model has an empty vertex frame");
		foreach(k,ref mesh;meshes){
			auto nvertices=model.vertices[0].length;
			mesh=B.makeMesh(nvertices,sizes[k]);
			setVertices(mesh,0);
		}
	}else{
		foreach(k,ref mesh;meshes){
			auto nvertices=model.positions.length;
			mesh=B.makeMesh(nvertices,sizes[k]);
			foreach(i;0..mesh.vertices.length){
				mesh.vertices[i]=Vector3f(fromSac(model.positions[i]))*scaling;
			}
			foreach(i;0..mesh.texcoords.length){
				mesh.texcoords[i]=Vector2f(model.uv[i]);
			}
			foreach(i;0..mesh.normals.length){
				mesh.normals[i]=Vector3f(fromSac(model.normals[i]));
			}
		}
	}
	auto curs=new int[](meshes.length);
	foreach(ref face;faces){
		auto k=names[face.textureName];
		meshes[k].indices[curs[k]++]=face.vertices;
	}
	foreach(mesh;meshes) B.finalizeMesh(mesh);
	assert(curs==sizes);
	static if(is(typeof(model.vertices))){
		void setFaces(B.Mesh mesh,size_t k){
			mesh.indices[]=meshes[k].indices[];
		}
		auto frames=new B.Mesh[][](model.vertices.length);
		frames[0]=meshes;
		foreach(i;1..frames.length){
			frames[i]=new B.Mesh[](meshes.length);
			foreach(k;0..meshes.length){
				auto nvertices=model.vertices[i].length;
				frames[i][k]=B.makeMesh(nvertices,sizes[k]);
				setVertices(frames[i][k],i);
				setFaces(frames[i][k],k);
				B.finalizeMesh(frames[i][k]);
			}
		}
		return tuple(frames, textures);
	}else{
		return tuple(meshes, textures);
	}
}
