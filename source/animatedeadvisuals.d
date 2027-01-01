// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Visuals of Animate Dead (AnimateDeadRun, Sacrifice.exe 0x42f4f0): a burst of sparks when the corpse starts to rise
// (0x438ff0) and a streamer from the ground below the wizard to the creature every 16 ticks (AnimateDeadStreamerRun
// 0x42f040). Shortly before a creature revived by Animate Dead or Breath of Life is released, rays appear around it
// (ResurrectAuraRun 0x41b650, SPIKERAYS in Game3d.dll 0x16026110).
// Everything except the points of the streamers is computed here from the frame counter and a seed.
module animatedeadvisuals;

import dlib.math, dlib.math.portable;
import std.algorithm: min, max;
import ritualvisuals: VisualRandom, linePose, RitualSprite, ritualSpark;
import state: updateFPS;

static assert(updateFPS==60); // (the constants of the original are per tick)

// motion of the creature (0x41b200): both velocities depend on the progress, which goes from 0 to 1 within two seconds
enum animateDeadLiftFrames=2*updateFPS;
float animateDeadLiftSpeed(int frame){ return 0.03f*sin(pi!float*min(1.0f,float(frame)/animateDeadLiftFrames)); }
float animateDeadTurnSpeed(int frame){ return pi!float/60.0f*min(1.0f,float(frame)/animateDeadLiftFrames); }

// Sparks ("KPSt" and "#PSi" of aded.SPEL)
enum numAnimateDeadSparks=128;
bool animateDeadSpark(uint seed,int index,int age,Vector3f center,Vector3f extent,out RitualSprite spark){
	return ritualSpark(seed,0,index,age,center,extent,spark);
}

// Streamers: the head follows a cubic Bézier curve (basis 0x4caf80) for two seconds, the trail consists of the points of
// the last 20 frames. Once the head has arrived, no points are added and the trail runs out.
enum animateDeadStreamerDelay=3, animateDeadStreamerPeriod=16;
enum animateDeadStreamerFrames=2*updateFPS;
enum animateDeadStreamerLength=20; // points, one per frame
enum animateDeadStreamerWidth=0.5f, animateDeadStreamerEndWidth=0.2f; // new points and points that disappear
// the first three control points, the last one is the center of the creature; deviation is in [-5,5]
Vector3f[3] animateDeadStreamerPoints(Vector3f start,Vector3f end,Vector3f side,float deviation){
	auto offset=deviation*Vector3f(side.x,side.y,0.0f);
	return [start,start+0.1f*(end-start)+1.2f*offset+Vector3f(0.0f,0.0f,10.0f),start+0.8f*(end-start)+offset+Vector3f(0.0f,0.0f,5.0f)];
}
Vector3f animateDeadStreamerPosition(ref const Vector3f[3] points,Vector3f end,float t){
	auto s=1.0f-t;
	return s*s*s*points[0]+3.0f*s*s*t*points[1]+3.0f*s*t*t*points[2]+t*t*t*end;
}
// returns false if there is nothing to draw
bool animateDeadStreamerPose(ref Matrix4f[animateDeadStreamerLength] pose,ref const Vector3f[3] points,Vector3f end,int frame){
	auto first=min(frame,animateDeadStreamerFrames), last=max(0,frame-animateDeadStreamerLength+1);
	auto numPoints=first-last+1;
	if(numPoints<2) return false;
	// The texture always extends over the current trail: point i of n has the texture coordinate i/(n+1) (0x1602591a). The
	// texture coordinates of the mesh are fixed, so its points are moved along the trail instead.
	Vector3f[animateDeadStreamerLength] trail;
	float[animateDeadStreamerLength] widths;
	int numTrail=0;
	foreach(k;0..animateDeadStreamerLength){
		auto i=min(float(k)*(numPoints+1)/(animateDeadStreamerLength-1),float(numPoints-1));
		auto age=frame-(first-i);
		trail[k]=animateDeadStreamerPosition(points,end,(first-i)/animateDeadStreamerFrames);
		widths[k]=animateDeadStreamerWidth+(animateDeadStreamerEndWidth-animateDeadStreamerWidth)*age/animateDeadStreamerLength;
		numTrail=k+1;
		if(i>=numPoints-1) break;
	}
	linePose(pose[],trail[0..numTrail],(size_t i)=>widths[i]);
	return true;
}

// Rays: they start half a second before the creature is released, grow and shrink for 30 frames each and stay for 10
// frames. Their lengths pulsate, all of them turn around the vertical axis. They are dark for Animate Dead and golden
// for Breath of Life.
enum numReviveRays=24;
enum reviveRayLead=30; // frames before the creature is released
enum reviveRayStopFrame=40, reviveRayFadeFrames=30;
enum reviveRayFrames=reviveRayStopFrame+reviveRayFadeFrames;
float reviveRayScale(int frame){
	if(frame<=reviveRayStopFrame) return max(0.0f,min(1.0f,float(frame)/reviveRayFadeFrames));
	return max(0.0f,1.0f-float(frame-reviveRayStopFrame)/reviveRayFadeFrames);
}
// Ray (SPIKERAYS, drawing 0x16026330): three fins (length 1) around the z axis, one matrix at the center, one at the
// distance radius and one at the end. turn: rotation around the vertical axis
void spikeRayPose(ref Matrix4f[3] pose,VisualRandom random,int frame,float turn,Vector3f center,float radius,float width,float minLength,float maxLength,float scale){
	auto phase=random.uniform(0.0f,2.0f*pi!float), speed=random.uniform(0.02618f,0.10472f);
	// (three uniform angles, so there are more rays that point up and down)
	auto a=random.uniform(0.0f,2.0f*pi!float), b=random.uniform(0.0f,2.0f*pi!float)+turn, c=random.uniform(0.0f,2.0f*pi!float);
	auto direction=Vector3f(-sin(b)*cos(a),cos(b)*cos(a),sin(a));
	auto side=Vector3f(cos(b),sin(b),0.0f), up=cross(side,direction);
	width*=scale;
	auto x=width*(cos(c)*side+sin(c)*up), y=width*(cos(c)*up-sin(c)*side);
	auto length=minLength+(maxLength-minLength)*0.5f*(1.0f+sin(phase-speed*frame));
	foreach(i,ref matrix;pose){
		auto position=center+(i==0?0.0f:i==1?scale*radius:scale*length)*direction;
		matrix=Matrix4f.identity;
		matrix.a11=x.x, matrix.a21=x.y, matrix.a31=x.z;
		matrix.a12=y.x, matrix.a22=y.y, matrix.a32=y.z;
		matrix.a13=direction.x, matrix.a23=direction.y, matrix.a33=direction.z;
		matrix.a14=position.x, matrix.a24=position.y, matrix.a34=position.z;
	}
}
bool reviveRayPose(ref Matrix4f[3] pose,uint seed,int index,int frame,Vector3f center,Vector3f size){
	auto scale=reviveRayScale(frame);
	if(scale<=0.0f) return false;
	auto radius=0.3f*size.length;
	auto minLength=radius+max(0.5f,min(0.5f*radius,5.0f)), maxLength=radius+max(1.0f,min(2.0f*radius,10.0f));
	auto turnSpeed=VisualRandom(seed,0x7370).uniform(0.010472f,0.02618f);
	spikeRayPose(pose,VisualRandom(seed,index,0x7261),frame,turnSpeed*frame,center,radius,0.5f*radius,minLength,maxLength,scale);
	return true;
}
