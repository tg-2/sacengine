// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// What the players see: the movements of their cameras and mice (--share-view), for observers and in recordings. This is not part of
// the game state: it cannot influence the simulation, and nothing depends on whether a sample arrives.
// The mouse is not stored as a position on the screen but as the place in the world it points at (see ViewAnchor), so it points at
// the same thing from every camera position, e.g. if the observer turns the camera or has another resolution.

module playerview;
import util;
import dlib.math;
import std.algorithm, std.math;

enum viewSampleInterval=3; // (frames) 20 samples per second, interpolated in between
enum viewPacketInterval=6; // (frames) samples are sent together
enum viewInterpolationInterval=4*viewSampleInterval; // (frames) samples can be further apart, e.g. if the frame rate of the player is low
enum viewKeepaliveInterval=60; // (frames) without changes, there is only a sample from time to time
enum viewTimeout=3*viewKeepaliveInterval; // (frames) without any sample, the player does not share the view (anymore)

// what the position of the mouse is relative to
enum ViewAnchor: ubyte{
	none, // no mouse, e.g. a menu is open
	world, // position in the world
	object, // offset from the position of an object (id), which can move
	direction, // direction from the camera (sky)
	minimap, // position in the world, on the minimap
	selectionRoster, // interface: position in units of the HUD scaling, relative to the middle of the left edge of the screen
	spellbook, // interface: same, relative to the bottom left corner
}

struct ViewMouse{
	ViewAnchor anchor;
	int id;
	Vector3f position=Vector3f(0.0f,0.0f,0.0f);
	ubyte cursor; // (sacobject.Cursor)
	ubyte icon; // 0: none, otherwise sacobject.MouseIcon+1
	bool targetValid=true;
	char[4] spell="\0\0\0\0";
}
struct PlayerView{
	float turn=0.0f,pitch=0.0f; // (degrees, as renderer.Camera)
	float zoom=0.0f,minimapZoom=0.0f;
	ubyte spellbookTab;
	ViewMouse mouse;
}

// a view in the network and in recordings (little endian)
align(1) struct ViewSample{
align(1):
	int frame;
	ushort turn,pitch,zoom,minimapZoom;
	int id;
	ubyte[9] position; // three integers of 24 bits
	ubyte anchor,cursor,icon,spellbookTab; // (highest bit of icon: invalid target)
	char[4] spell="\0\0\0\0";

	enum positionScale=128.0f, positionLimit=(1<<23)-1, zoomScale=65535.0f, minimapZoomScale=4096.0f;
	private static ushort encodeAngle(float angle){ return cast(ushort)(cast(long)lround(angle*(65536.0f/360.0f))&0xffff); }
	private static float decodeAngle(ushort angle){ return cast(short)angle*(360.0f/65536.0f); }
	private static ushort encodeFactor(float value,float scale){ return cast(ushort)max(0,min(lround(value*scale),65535)); }

	this(int frame,ref const PlayerView view){
		this.frame=frame;
		turn=encodeAngle(isFinite(view.turn)?view.turn:0.0f);
		pitch=encodeAngle(isFinite(view.pitch)?view.pitch:0.0f);
		zoom=encodeFactor(isFinite(view.zoom)?view.zoom:0.0f,zoomScale);
		minimapZoom=encodeFactor(isFinite(view.minimapZoom)?view.minimapZoom:0.0f,minimapZoomScale);
		spellbookTab=view.spellbookTab;
		anchor=view.mouse.anchor;
		if(anchor==ViewAnchor.none) return;
		id=view.mouse.id;
		foreach(i;0..3){
			auto value=view.mouse.position[i]*positionScale;
			auto x=isFinite(value)?cast(int)lround(max(-float(positionLimit),min(value,float(positionLimit)))):0;
			foreach(k;0..3) position[3*i+k]=cast(ubyte)(x>>8*k);
		}
		cursor=view.mouse.cursor;
		icon=cast(ubyte)(view.mouse.icon&0x7f|(view.mouse.targetValid?0:0x80));
		spell=view.mouse.spell;
	}
	PlayerView view()const{
		PlayerView result;
		result.turn=decodeAngle(turn);
		result.pitch=decodeAngle(pitch);
		result.zoom=zoom/zoomScale;
		result.minimapZoom=minimapZoom/minimapZoomScale;
		result.spellbookTab=spellbookTab;
		if(anchor<=ViewAnchor.max) result.mouse.anchor=cast(ViewAnchor)anchor;
		result.mouse.id=id;
		foreach(i;0..3){
			auto x=position[3*i]|position[3*i+1]<<8|position[3*i+2]<<16;
			result.mouse.position[i]=(x<<8>>8)/positionScale;
		}
		result.mouse.cursor=cursor;
		result.mouse.icon=icon&0x7f;
		result.mouse.targetValid=!(icon&0x80);
		result.mouse.spell=spell;
		return result;
	}
	bool sameView(ref const ViewSample rhs)const{
		ViewSample other=rhs;
		other.frame=frame;
		return this==other;
	}
}
static assert(ViewSample.sizeof==33);

// the view at some time: between two samples, mouse and nextMouse have to be interpolated in the world (see SacScene.updatePlayerCursor)
struct InterpolatedView{
	PlayerView view; // (interpolated, except for the mouse)
	ViewMouse nextMouse;
	float fraction=0.0f;
}

// the samples of all players (by slot), sorted by frame
final class PlayerViews{
	private Array!(Array!ViewSample) slots;
	size_t numSlots()const{ return slots.length; }
	const(ViewSample)[] samples(int slot)const{ return 0<=slot&&slot<slots.length?slots.data[slot].data:[]; }

	// (index of the first sample from this frame on)
	private static size_t firstFrom(scope const(ViewSample)[] samples,float frame){
		size_t l=0,r=samples.length;
		while(l<r){
			auto m=l+(r-l)/2;
			if(samples[m].frame<frame) l=m+1;
			else r=m;
		}
		return l;
	}
	const(ViewSample)[] samples(int slot,int start,int end)const{
		auto all=samples(slot);
		auto l=firstFrom(all,start);
		return all[l..max(l,firstFrom(all,end))];
	}
	// returns whether the sample is needed: something has changed, or a keepalive is due
	bool add(int slot,ViewSample sample)in{
		assert(slot>=0);
	}do{
		if(slot>=slots.length) slots.length=slot+1;
		auto samples=&slots[slot];
		// (the game can go back to an earlier frame, e.g. when it is resynchronized)
		if(samples.length&&(*samples)[$-1].frame>=sample.frame) samples.length=firstFrom(samples.data,sample.frame);
		if(samples.length&&(*samples)[$-1].sameView(sample)&&sample.frame<(*samples)[$-1].frame+viewKeepaliveInterval) return false;
		*samples~=sample;
		return true;
	}
	void truncate(int frame){ // (removes everything from this frame on)
		foreach(ref samples;slots.data) samples.length=firstFrom(samples.data,frame);
	}
	bool get(int slot,float frame,out InterpolatedView result)const{
		auto all=samples(slot);
		auto next=firstFrom(all,frame);
		if(next<all.length&&all[next].frame==frame) next++;
		if(next==0) return false;
		auto last=&all[next-1];
		if(frame-last.frame>viewTimeout) return false;
		result.view=last.view;
		result.nextMouse=result.view.mouse;
		if(next==all.length||all[next].frame-last.frame>viewTimeout) return true;
		// (after a longer time without samples: the view did not change until one interval before the next sample)
		int gap=all[next].frame-last.frame;
		if(gap>viewInterpolationInterval) gap=viewSampleInterval;
		auto fraction=(frame-(all[next].frame-gap))/gap;
		if(fraction<=0.0f) return true;
		auto view=all[next].view;
		static float lerp(float a,float b,float t){ return a+t*(b-a); }
		static float lerpAngle(float a,float b,float t){ return a+t*remainder(b-a,360.0f); }
		result.view.turn=lerpAngle(result.view.turn,view.turn,fraction);
		result.view.pitch=lerpAngle(result.view.pitch,view.pitch,fraction);
		result.view.zoom=lerp(result.view.zoom,view.zoom,fraction);
		result.view.minimapZoom=lerp(result.view.minimapZoom,view.minimapZoom,fraction);
		result.nextMouse=view.mouse;
		result.fraction=fraction;
		return true;
	}

	// samples from start until before end, format: number of slots, for each slot number of samples and samples
	void write(scope void delegate(scope ubyte[]) sink,int start=0,int end=int.max)const{
		void putUint(size_t value){
			auto x=cast(uint)value;
			sink((*cast(ubyte[4]*)&x)[]);
		}
		putUint(slots.length);
		foreach(slot;0..cast(int)slots.length){
			auto part=samples(slot,start,end);
			putUint(part.length);
			if(part.length) sink((cast(ubyte*)part.ptr)[0..part.length*ViewSample.sizeof]);
		}
	}
	// adds what was written, data starts after it afterwards
	enum maxSlots=256;
	void read(ref ubyte[] data){
		auto count=parseUint(data);
		enforce(count<=maxSlots,"bad player views");
		foreach(slot;0..cast(int)count){
			auto length=parseUint(data);
			enforce(length<=data.length/ViewSample.sizeof,"not enough data");
			foreach(i;0..length){
				add(slot,*cast(ViewSample*)data.ptr);
				data=data[ViewSample.sizeof..$];
			}
			if(slot>=slots.length) slots.length=slot+1;
		}
	}
	private import std.exception: enforce;
}

// Observers see the views a bit later than the game, so that the next sample has usually arrived and the movements are smooth.
// The delay follows the latency of the player.
struct ViewDelay{
	enum maxDelay=60.0f; // (frames)
	float delay=2*viewPacketInterval;
	void received(int frame,int newestSample){
		auto needed=max(0.0f,min(float(frame-newestSample)+viewPacketInterval+1,maxDelay));
		delay+=max(-0.05f,min(needed-delay,2.0f));
	}
}
