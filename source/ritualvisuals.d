// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Visuals of convert and desecration rituals at an altar or a shrine. In the original, the altar process (SACStart,
// Sacrifice.exe 0x4484e0) creates a cloud (SACRunCloud 0x448dd0), flaming skulls (0x4490d0) and six streamers
// (SACRunStreamers 0x449330) once the victim has been lifted, and draws a column (RINGEXP) itself; lightning strikes
// from the cloud, the sac doctors hold beams (SACDOCRunBeam 0x4495e0).
// The state only records when things start and end (Ritual); everything else is computed here from the frame counter and
// a seed, without the random number generator of the state. The drawing code of the original is in Game3d.dll.
module ritualvisuals;

import dlib.math, dlib.math.portable;
import std.algorithm: min, max;
import state: updateFPS;

static assert(updateFPS==60); // (the constants of the original are per tick)

// deterministic randomness for visuals: a sequence of numbers for each combination of seeds
struct VisualRandom{
	private uint value=0;
	this(T...)(T seeds){ foreach(seed;seeds) value=mix(value^cast(uint)seed)+0x9E3779B9u; }
	private static uint mix(uint x){
		x^=x>>>16; x*=0x7feb352du;
		x^=x>>>15; x*=0x846ca68bu;
		return x^x>>>16;
	}
	float uniform(float a,float b){
		value+=0x9E3779B9u;
		return a+(b-a)*((mix(value)>>>8)*(1.0f/(1<<24)));
	}
	Vector3f uniform(Vector3f a,Vector3f b){
		auto x=uniform(a.x,b.x), y=uniform(a.y,b.y), z=uniform(a.z,b.z);
		return Vector3f(x,y,z);
	}
}

// Bolts and streamers are lines with three fins around each point (CROSSLINE, Game3d.dll 0x160257f0): one matrix per
// point, the mesh has fins of length 1 around the z axis (makeLineMesh in sacobject.d).
void linePose(Matrix4f[] pose,scope const(Vector3f)[] points,float width,float endWidth){
	linePose(pose,points,(size_t i)=>i==0||i+1==points.length?endWidth:width);
}
void linePose(Matrix4f[] pose,scope const(Vector3f)[] points,scope float delegate(size_t) width){
	auto up=Vector3f(0.0f,0.0f,1.0f);
	foreach(i,ref matrix;pose){
		if(i>=points.length){ matrix=pose[points.length-1]; continue; } // (shorter lines: the last points coincide)
		auto direction=Vector3f(0.0f,0.0f,0.0f);
		if(i>0) direction+=points[i]-points[i-1];
		if(i+1<points.length) direction+=points[i+1]-points[i];
		auto length=direction.length;
		if(length>0.0f){
			direction=direction/length;
			auto side=cross(direction,up);
			auto sideLength=side.length;
			if(sideLength>1e-4f) up=cross(side/sideLength,direction);
			else if(abs(direction.z)>0.5f) up=Vector3f(1.0f,0.0f,0.0f);
		}else direction=Vector3f(0.0f,0.0f,1.0f);
		auto w=width(i);
		auto x=w*cross(direction,up), y=-w*up;
		matrix=Matrix4f.identity;
		matrix.a11=x.x, matrix.a21=x.y, matrix.a31=x.z;
		matrix.a12=y.x, matrix.a22=y.y, matrix.a32=y.z;
		matrix.a13=direction.x, matrix.a23=direction.y, matrix.a33=direction.z;
		matrix.a14=points[i].x, matrix.a24=points[i].y, matrix.a34=points[i].z;
	}
}

// Lightning (LIGHTNING, Game3d.dll 0x16019830 and 0x160199b0): each strand follows a random polyline with 7 segments,
// which is replaced after curveFrames; the points additionally jitter in each frame.
enum numRitualBoltSegments=16;
struct RitualBoltParameters{
	int numStrands;
	float deviation; // maximal distance from the straight line in two directions
	float width;
	int curveFrames;
}
enum victimBoltParameters=RitualBoltParameters(2,1.5f,0.5f,6); // 0x4480a0
enum cloudBoltParameters=RitualBoltParameters(2,1.5f,0.75f,6); // 0x4372a0, called at 0x448fb3
enum globeBoltParameters=RitualBoltParameters(3,3.0f,0.5f,6); // SACWizardTormenterBolt 0x44b210
enum beamParameters=RitualBoltParameters(1,2.0f,0.5f,13); // SACDOCRunBeam 0x4495e0
// the part from α to β of a strand
void ritualBoltPose(ref Matrix4f[numRitualBoltSegments+1] pose,RitualBoltParameters parameters,uint seed,int strand,int frame,Vector3f start,Vector3f end,float α,float β){
	enum numKnots=8;
	Vector3f[numKnots] knots;
	auto curveRandom=VisualRandom(seed,strand,frame/parameters.curveFrames);
	knots[0]=Vector3f(0.0f,0.0f,0.0f);
	knots[$-1]=Vector3f(0.0f,0.0f,1.0f);
	foreach(k;1..numKnots-1){
		knots[k]=curveRandom.uniform(Vector3f(-1.0f,-1.0f,-1.0f),Vector3f(1.0f,1.0f,1.0f));
		knots[k].z=(k+knots[k].z)/(numKnots-1);
	}
	auto along=end-start;
	auto length=along.length;
	auto side1=Vector3f(1.0f,0.0f,0.0f), side2=Vector3f(0.0f,1.0f,0.0f);
	if(length>0.0f){
		auto direction=along/length;
		side1=cross(direction,abs(direction.z)<0.9f?Vector3f(0.0f,0.0f,1.0f):Vector3f(1.0f,0.0f,0.0f)).normalized;
		side2=cross(side1,direction);
	}
	auto jitterRandom=VisualRandom(seed,strand,frame,0x6a69);
	auto jitter=Vector3f(0.0f,0.0f,0.0f);
	auto numSegments=max(2,min(cast(int)(numRitualBoltSegments*(β-α)),numRitualBoltSegments));
	Vector3f[numRitualBoltSegments+1] points;
	foreach(i;0..numSegments+1){
		auto t=(numKnots-1)*(α+(β-α)*i/numSegments);
		auto k=max(0,min(cast(int)t,numKnots-2));
		auto s=t-k;
		auto p=knots[k]+s*(knots[k+1]-knots[k]);
		jitter=0.75f*jitter+jitterRandom.uniform(Vector3f(-0.15f,-0.15f,-0.15f),Vector3f(0.15f,0.15f,0.15f));
		auto scale=min(s,1.0f-s);
		p+=scale*Vector3f(jitter.x,jitter.y,0.125f*jitter.z);
		points[i]=start+parameters.deviation*(p.x*side1+p.y*side2)+p.z*along;
	}
	linePose(pose[],points[0..numSegments+1],parameters.width,0.25f*parameters.width);
}

// Cloud (SACRunCloud): an ellipsoid whose surface is displaced by noise that drifts through it (RitualCloudBackend).
enum ritualCloudHeight=50.0f; // above the victim
enum ritualCloudRadii=Vector3f(70.0f,70.0f,25.0f);
enum ritualCloudFadeFrames=120;
enum ritualCloudBoltFrames=30; // the bolts extend, stay and retract for 0.5 seconds each (0x4372a0)
float ritualCloudAlpha(int frame,int stopFrame){ // frames since the end of the lift, stopFrame: -1 if it goes on
	auto alpha=min(1.0f,float(stopFrame>=0?min(frame,stopFrame):frame)/ritualCloudFadeFrames);
	if(stopFrame>=0) alpha-=float(frame-stopFrame)/ritualCloudFadeFrames;
	return max(0.0f,alpha);
}
Vector3f ritualCloudBoltStart(uint seed,int boltFrame,Vector3f cloudPosition){
	auto random=VisualRandom(seed,boltFrame,0x626f);
	auto angle=random.uniform(0.0f,2.0f*pi!float), radius=random.uniform(0.0f,30.0f);
	return cloudPosition+Vector3f(radius*sin(angle),radius*cos(angle),-10.0f);
}

// Column around the victim (RINGEXP, SACStart 0x448549, 0x448bef): a cylinder that grows to its full radius and shrinks
// at the end.
enum ritualColumnHeight=32.0f;
float ritualColumnRadius(int frame,int stopFrame){
	enum maxRadius=2.0f, growth=0.05f;
	auto radius=min(maxRadius,growth*(stopFrame>=0?min(frame,stopFrame):frame));
	if(stopFrame>=0) radius-=growth*(frame-stopFrame);
	return max(0.0f,radius);
}

// Streamers (SACRunStreamers): trails of points that follow a Catmull-Rom spline (basis 0x4caf40) through random points
// in a box around the victim, one segment per 0.5 seconds.
enum numRitualStreamers=6;
enum ritualStreamerLength=45; // frames
enum ritualStreamerWidth=1.5f;
Vector3f ritualStreamerOffset(uint seed,int index,int frame){
	enum segmentFrames=30;
	Vector3f knot(int k){
		auto random=VisualRandom(seed,index,k,0x7374);
		return random.uniform(Vector3f(-15.0f,-15.0f,-10.0f),Vector3f(15.0f,15.0f,10.0f));
	}
	auto k=frame/segmentFrames;
	auto t=float(frame%segmentFrames)/segmentFrames;
	auto a=knot(k), b=knot(k+1), c=knot(k+2), d=knot(k+3);
	return b+0.5f*t*((c-a)+t*((2.0f*a-5.0f*b+4.0f*c-d)+t*(3.0f*(b-c)+d-a)));
}
// returns false if nothing is left of the streamer
bool ritualStreamerPose(ref Matrix4f[ritualStreamerLength] pose,uint seed,int index,int frame,int stopFrame,Vector3f position){
	auto first=stopFrame>=0?min(frame,stopFrame):frame, last=max(0,frame-ritualStreamerLength+1);
	if(first-last<1) return false;
	Vector3f[ritualStreamerLength] points;
	auto numPoints=first-last+1;
	foreach(i;0..numPoints) points[i]=position+ritualStreamerOffset(seed,index,first-i);
	linePose(pose[],points[0..numPoints],ritualStreamerWidth,ritualStreamerWidth);
	return true;
}

// Flaming skulls (0x4490d0): one per frame on a ring around the victim, the whole ring turns back and forth.
struct RitualSprite{
	Vector3f position;
	float size; // (full width)
	int frame; // of 16
}
enum ritualSkullLifetime=90;
float ritualSkullRotation(int frame){ // the angular velocity goes from 0 to 0.6, to -0.6 and back to 0 radians per second
	enum quarter=120;
	enum acceleration=0.01047198f/quarter;
	auto t=frame%(4*quarter);
	if(t<quarter) return 0.5f*acceleration*t^^2;
	if(t<3*quarter) return acceleration*(quarter^^2-0.5f*(2*quarter-t)^^2);
	return 0.5f*acceleration*(4*quarter-t)^^2;
}
// skull emitted at frame-age, returns false if it is gone
bool ritualSkull(uint seed,int frame,int age,Vector3f center,out RitualSprite skull){
	auto random=VisualRandom(seed,frame-age,0x736b);
	auto lifetime=60.0f*random.uniform(0.75f,1.5f);
	if(age>=lifetime) return false;
	auto angle=random.uniform(-pi!float,pi!float);
	auto offset=random.uniform(Vector3f(-2.5f,-2.5f,-7.5f),Vector3f(2.5f,2.5f,7.5f));
	auto a=random.uniform(0.0f,2.0f*pi!float), b=random.uniform(0.0f,2.0f*pi!float);
	offset=Vector3f(sin(a)*sin(b)*offset.x,cos(a)*sin(b)*offset.y,cos(b)*offset.z);
	offset+=Vector3f(15.0f*sin(angle)-2.5f,15.0f*cos(angle)-2.5f,-2.5f);
	auto φ=ritualSkullRotation(frame);
	offset=Vector3f(cos(φ)*offset.x-sin(φ)*offset.y,sin(φ)*offset.x+cos(φ)*offset.y,offset.z);
	auto size=2.0f*random.uniform(1.4f,2.8f), endSize=random.uniform(0.25f,0.5f);
	auto progress=age/lifetime;
	skull=RitualSprite(center+offset,size*(1.0f+(endSize-1.0f)*progress),cast(int)(16*progress));
	return true;
}

// Sparks where a bolt from the cloud hits the victim (0x438ff0, particle preset 140): a burst from its bounding box.
enum numRitualSparks=64, ritualSparkLifetime=90;
bool ritualSpark(uint seed,int boltFrame,int index,int age,Vector3f center,Vector3f extent,out RitualSprite spark){
	auto random=VisualRandom(seed,boltFrame,index,0x7370);
	auto lifetime=60.0f*random.uniform(0.75f,1.5f);
	if(age<0||age>=lifetime) return false;
	auto a=random.uniform(0.0f,2.0f*pi!float), b=random.uniform(0.0f,2.0f*pi!float);
	auto position=center-Vector3f(sin(a)*sin(b)*extent.x,cos(a)*sin(b)*extent.y,cos(b)*extent.z);
	enum speed=5.0f/90.0f;
	auto velocity=random.uniform(Vector3f(-speed,-speed,0.6f*speed),Vector3f(speed,speed,2.0f*speed));
	position+=age*velocity-Vector3f(0.0f,0.0f,0.5f*0.002725f*age^^2);
	auto base=0.7f*max(0.4f,min(0.0883875f*2.0f*extent.length,1.0f));
	auto size=2.0f*random.uniform(base,2.0f*base), endSize=random.uniform(0.25f,0.5f);
	auto progress=age/lifetime;
	spark=RitualSprite(position,size*(1.0f+(endSize-1.0f)*progress),cast(int)(16*progress));
	return true;
}
