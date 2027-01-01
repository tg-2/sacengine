// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Visuals of the beacon above highlighted objects (BeaconRun, Sacrifice.exe 0x453b70, "@bec" in SPLS): a beam of light
// that starts in a star of rays (BeaconSourceRun 0x453e90, SPIKERAYS in Game3d.dll 0x16026110) and a light at the top of
// the target. Everything is computed here from the target position, the size and the frame counter of the highlight.
module beaconvisuals;

import dlib.math, dlib.math.portable;
import std.algorithm: min, max;
import animatedeadvisuals: spikeRayPose;
import ritualvisuals: VisualRandom;
import util: facingQuaternion, pitchQuaternion, rotate;
import state: updateFPS;

static assert(updateFPS==60); // (the constants of the original are per tick)

// Beam (CYLINDER, Game3d.dll 0x16024080): an open cone frustum, its local z axis goes from the star to the target. The
// beam leans by 6 degrees, always in the same direction, and turns around its own axis by 90 degrees per second.
enum beaconLength=100.0f;
enum beaconPitch=3.03687f; // 0x40425c15
enum beaconTurnSpeed=0.0261799f;
enum beaconSourceRadius=0.1f; // relative to the radius at the target
enum beaconTargetDepth=1.0f; // the beam ends below the top of the target

Vector3f beaconTarget(Vector3f top){ return top-Vector3f(0.0f,0.0f,beaconTargetDepth); }
Vector3f beaconSource(Vector3f top){
	return beaconTarget(top)-beaconLength*Vector3f(0.0f,-sin(beaconPitch),cos(beaconPitch));
}
Quaternionf beaconRotation(int frame){
	return pitchQuaternion(beaconPitch)*facingQuaternion(fmod(beaconTurnSpeed*frame,2.0f*pi!float));
}
// at the target, diagonal: of the bounding box, seen from above
float beaconRadius(float diagonal){ return max(1.0f,0.35355f*diagonal); }
// The sides of the beam are brightest where they face the camera: the opacity is the fourth power of the cosine of the
// angle between the (horizontal) normal and this direction, which is given in the coordinate system of the beam.
Vector2f beaconFacing(Vector3f source,Quaternionf rotation,Vector3f camera){
	auto eye=rotate(rotation.conj,camera-source).xy;
	auto length=eye.length;
	return length>1e-3f?eye/length:Vector2f(1.0f,0.0f);
}

// light (0x453c17): white, the brightness is the scale of the beacon
enum beaconLightRange=50.0f;

// Star: the lengths of the rays pulsate, the star turns around all three axes with random velocities.
enum numBeaconRays=24;
enum beaconRayMinLength=2.5f, beaconRayMaxLength=15.0f;
enum beaconRayRadius=3.46410f; // diagonal of a box with edge length 2
enum beaconRayWidth=0.5f*beaconRayRadius;
Quaternionf beaconStarRotation(uint seed,int frame){
	auto random=VisualRandom(seed,0x7374);
	auto x=random.uniform(0.010472f,0.02618f), y=random.uniform(0.005236f,0.010472f), z=random.uniform(0.005236f,0.010472f);
	return facingQuaternion(fmod(z*frame,2.0f*pi!float))*pitchQuaternion(fmod(x*frame,2.0f*pi!float))*rotationQuaternion(Axis.y,fmod(y*frame,2.0f*pi!float));
}
// (relative to the center of the star)
void beaconRayPose(ref Matrix4f[3] pose,uint seed,int index,int frame,float scale){
	spikeRayPose(pose,VisualRandom(seed,index,0x7261),frame,0.0f,Vector3f(0.0f,0.0f,0.0f),beaconRayRadius,beaconRayWidth,beaconRayMinLength,beaconRayMaxLength,scale);
}
