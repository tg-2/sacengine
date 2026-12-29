// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import util;
import dlib.math;
import std.stdio, std.exception, std.algorithm, std.array;
import skel;
import std.conv: text;

enum maxNumBones=32;
enum gpuSkinning=true;

struct Pose{
	Vector3f displacement;
	AnimEvent event;
	Quaternionf[] rotations;
	Matrix4f[] matrices;
	Vector3f decodedDisplacement=Vector3f(0.0f,0.0f,0.0f);
}
private struct FrameHeader{
	short unknown;
	short[3] disp;
	uint offset;
}
static assert(FrameHeader.sizeof==12);

enum AnimEvent{
	none,
	sound,
	attack,
	load,
	shoot,
	cast_,
	death,
	grab,
	foot,
}

struct Hand{
	int bone;
	Vector3f position;
}
struct Animation{
	int numAttackTicks=0;
	int firstAttackTick=int.max;
	int numShootTicks=0;
	int firstShootTick=int.max;
	int castingTime=int.max;
	Hand[2] hands;
	Pose[] frames;
	float referenceHeight=1.0f;
	int framerate=30;
}

Animation parseSXSK(ubyte[] data,float scaling,string source="SXSK"){
	enforce(data.length>=12,text(source,": SXSK header too small (",data.length," bytes, expected at least 12)"));
	auto numFrames=*cast(ushort*)data[2..4].ptr;
	float referenceHeight=*cast(float*)data[4..8].ptr;
	auto numBones=*cast(ushort*)data[8..10].ptr;
	enforce(numBones<=maxNumBones,text(source,": SXSK declares ",numBones," bones, maximum supported is ",maxNumBones));
	size_t headerBytes=cast(size_t)numFrames*FrameHeader.sizeof;
	enforce(headerBytes<=data.length-12,text(source,": SXSK frame header table (",numFrames," frames) exceeds file size ",data.length));
	auto frameHeaders=cast(FrameHeader[])data[12..12+headerBytes];
	Pose[] frames;
	foreach(i,ref frameHeader;frameHeaders){
		size_t offset=frameHeader.offset, boneBytes=cast(size_t)numBones*(short[4]).sizeof;
		enforce(offset<=data.length&&boneBytes<=data.length-offset,
			text(source,": SXSK frame ",i," bone data at offset ",offset," (",boneBytes," bytes) extends past end of file (",data.length," bytes)"));
		auto anim=cast(short[4][])data[offset..offset+boneBytes];
		auto displacement=fromSXMD(Vector3f(frameHeader.disp[0],frameHeader.disp[1],frameHeader.disp[2]))*scaling;
		auto rotations=anim.map!(x=>Quaternionf(Vector3f(fromSXMD([x[0],x[1],x[2]])),x[3]).normalized()).array;
		frames~=Pose(displacement,AnimEvent.none,rotations);
		foreach(c;0..3) frames[$-1].decodedDisplacement[c]=frameHeader.disp[c]*0.1f;
	}
	return Animation(0,int.max,0,int.max,int.max,(Hand[2]).init,frames,referenceHeight);
}

AnimEvent translateAnimEvent(char[4] tag,string filename){
	switch(tag){
		case "\0\0\0\0": return AnimEvent.none;
		case "!xfs": return AnimEvent.sound;
		case "kcta": return AnimEvent.attack;
		case "liba": return AnimEvent.load;
		case "lrba": return AnimEvent.shoot;
		case "tsac": return AnimEvent.cast_;
		case "hted": return AnimEvent.death;
		case "barg": return AnimEvent.grab;
		case "toof": return AnimEvent.foot;
		default:
			enforce(0,text("unknown skel event '",tag[],"' for '",filename,"'"));
			assert(0);
	}
}

void setAnimEvents(ref Animation anim, Skel skel, string filename){
	enforce(anim.frames.length>0||!skel.numEvents,text("animation '",filename,"' has events, but no frames"));
	foreach(i,ref event;skel.events[0..skel.numEvents]){
		auto frame=min(event.frame,cast(int)anim.frames.length-1);
		auto aevent=translateAnimEvent(event.tag,filename); // TODO: what about SkelEvent.parameter?
		// TODO: some wizards have two attack events in the same frame. was this supposed to duplicate the damage tick?
		enforce(anim.frames[frame].event.among(AnimEvent.none,aevent),
			text("skeleton event #",i," for '",filename,"' conflicts with an earlier event at frame ",frame));
		anim.frames[frame].event=aevent;
		if(aevent==AnimEvent.attack){
			++anim.numAttackTicks;
			anim.firstAttackTick=min(anim.firstAttackTick,frame);
		}
		if(aevent==AnimEvent.shoot){
			++anim.numShootTicks;
			anim.firstShootTick=min(anim.firstShootTick,frame);
		}
		if(aevent==AnimEvent.cast_)
			anim.castingTime=min(anim.castingTime,frame);
	}
}

Animation loadSXSK(string filename,float scaling){
	enforce(filename.endsWith(".SXSK"), filename);
	auto anim=parseSXSK(readFile(filename),scaling,filename);
	auto skel=loadSkel(filename[0..$-5]~".SKEL");
	anim.framerate=cast(int)skel.framerate;
	anim.setAnimEvents(skel,filename);
	foreach(i;0..2){
		anim.hands[i]=Hand(skel.hands[i].bone,Vector3f(skel.hands[i].offset));
		if(anim.hands[i].position.y==275.0f) anim.hands[i].position.y*=1e-3; // fix yogo walking casting animation
	}
	return anim;
}

import saxs;
Vector3f frameOffset(Vector3f decoded,float modelHeight,float animationHeight,float modelScale){
	float ratio=modelHeight/animationHeight;
	auto motion=decoded*ratio;
	return 10.0f*modelScale*fromSXMD(motion);
}
bool compile(B)(ref Animation anim, ref Saxs!B saxs){
	enforce(saxs.bones.length<=maxNumBones);
	bool ok=true;
	foreach(ref frame;anim.frames){
		ok&=frame.rotations.length==saxs.bones.length; // (missing bones are not rotated: every frame needs its matrices)
		Transformation[maxNumBones] transform;
		transform[0]=Transformation(Quaternionf.identity,Vector3f(0,0,0));
		foreach(j,ref bone;saxs.bones)
			transform[j]=transform[bone.parent]*Transformation(j<frame.rotations.length?frame.rotations[j]:Quaternionf.identity,bone.position);
		auto displacement=frameOffset(frame.decodedDisplacement,saxs.zfactor,anim.referenceHeight,saxs.scaling);
		foreach(j;0..saxs.bones.length)
			transform[j].offset+=displacement;
		auto matrices=new Matrix4f[](saxs.bones.length);
		foreach(j;0..saxs.bones.length)
			matrices[j]=transform[j].getMatrix4f();
		frame.matrices=matrices;
	}
	return ok;
}
