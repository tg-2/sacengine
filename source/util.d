// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import dlib.math, dlib.math.portable;
import std.typecons, std.algorithm;
import std.exception:enforce;

alias Seq(T...)=T;

enum head=import("HEAD")["ref: ".length..$].strip;
enum commit=import(head).strip;

version(LittleEndian){}else static assert(0,"some reinterpret-casts still assume little-endianness");

uint parseLE(const ubyte[] raw)in{
	assert(raw.length<=4);
}do{
	uint r=0;
	foreach_reverse(x;raw) r=256*r+x;
	return r;
}
uint parseUint(ref ubyte[] data){
	enforce(data.length>=4,"unexpected end of data while reading 4-byte integer");
	uint r=0;
	foreach_reverse(x;data[0..4]) r=256*r+x;
	data=data[4..$];
	return r;
}
short parseShort(ref ubyte[] data){
	enforce(data.length>=2,"unexpected end of data while reading 2-byte integer");
	auto r=cast(short)(256*data[0]+data[1]);
	data=data[2..$];
	return r;
}
inout(ubyte)[] eat(ref inout(ubyte)[] input, size_t n){
	import std.conv: text;
	enforce(n<=input.length,text("unexpected end of data: tried to read ",n," bytes, only ",input.length," left"));
	auto r=input[0..n];
	input=input[n..$];
	return r;
}

Vector3f fromSac(Vector3f v){
	return v;
}
float[3] fromSac(float[3] v){
	return v;
}

Vector3f fromSXMD(Vector3f v){
	return Vector3f(-v.x,-v.z,v.y);
}
float[3] fromSXMD(float[3] v){
	return [-v[0],-v[2],v[1]];
}

// Windows code page of the texts and fonts of the game: the US version uses 1252, the Polish one 1250, and Cyrillic is 1251
// (--code-page=number, by default it is detected from the texts, see text_.detectCodePage)
enum CodePage{
	automatic=0,
	windows1250=1250,
	windows1251=1251,
	windows1252=1252,
}
__gshared CodePage codePage=CodePage.windows1252;
enum referenceCodePage=CodePage.windows1252; // (for sizes in the game state, which do not depend on the language of the player)
private auto withCodePage(alias dg,T...)(CodePage page,T args){
	import std.encoding: Windows1250Char, Windows1251Char, Windows1252Char;
	final switch(page){
		case CodePage.windows1250: return dg!Windows1250Char(args);
		case CodePage.windows1251: return dg!Windows1251Char(args);
		case CodePage.automatic,CodePage.windows1252: return dg!Windows1252Char(args);
	}
}
enum placeholderLetter=cast(ubyte)0x81;
ubyte convertDchar(dchar c,CodePage page=codePage){ // (the letter of a bitmap font)
	if(c<0x80) return cast(ubyte)c;
	static ubyte convert(Char)(dchar c){
		import std.encoding: canEncode, encode;
		if(!canEncode!Char(c)) return placeholderLetter;
		Char[1] result;
		encode(c,result[]);
		return cast(ubyte)result[0];
	}
	return withCodePage!convert(page,c);
}
dchar decodeByte(ubyte b,CodePage page){ // (undefined bytes stay as they are)
	if(b<0x80) return b;
	static dchar convert(Char)(ubyte b){
		import std.encoding: safeDecode, INVALID_SEQUENCE;
		const(Char)[] text=(cast(const(Char)*)&b)[0..1];
		auto c=safeDecode(text);
		return c==INVALID_SEQUENCE||c==0xFFFD?b:c;
	}
	return withCodePage!convert(page,b);
}

import wadmanager;
WadManager wadManager;
bool fileExists(string filename){
	if(!filename.length) return false; // (on WASI std.file.exists("") is true for the working directory)
	filename=fixPath(filename); // (as readFile: the names of files in WADs have backslashes on Windows)
	if(wadManager&&filename in wadManager.files)
		return true;
	import std.file:exists;
	return exists(filename);
}
// the file with this path relative to the working directory, whatever the case of its folders and its name is; null: there is none
string findFileIgnoringCase(string[] path){
	import std.file: dirEntries, SpanMode;
	import std.path: baseName, buildPath;
	import std.uni: icmp;
	auto result=buildPath(path);
	if(fileExists(result)) return result;
	result=null;
	foreach(name;path){
		string next=null;
		try foreach(entry;dirEntries(result.length?result:".",SpanMode.shallow)){
			if(icmp(baseName(entry.name),name)) continue;
			next=result.length?buildPath(result,baseName(entry.name)):baseName(entry.name);
			break;
		}catch(Exception e){}
		if(!next) return null;
		result=next;
	}
	return result;
}
ubyte[] readFile(string filename){
	filename=fixPath(filename);
	if(wadManager&&filename in wadManager.files)
		return wadManager.files[filename];
	ubyte[] data;
	import std.stdio;
	foreach(ubyte[] chunk;chunks(File(filename,"rb"),4096)) data~=chunk;
	return data;
}

// evaluates value, which is made from the file: an error that does not name the file yet gets its name
T inFile(T)(string filename,lazy T value){
	try return value;
	catch(Exception e){
		if(e.msg.canFind(filename)) throw e;
		throw new Exception(filename~": "~e.msg,e);
	}
}
// name of a texture in a model file, which is stored reversed (by bytes: reversing damaged text as characters fails)
string reversedName(const(char)[] name){
	auto result=cast(ubyte[])name.dup;
	reverse(result);
	return cast(string)result;
}

Quaternionf facingQuaternion(float facing){
	return rotationQuaternion(Axis.z,facing);
}
Quaternionf pitchQuaternion(float pitch){
	return rotationQuaternion(Axis.x,pitch);
}

Vector3f rotate(Quaternionf rotation, Vector3f v)@nogc{
	return rotation.rotate(v);
}

Vector3f transform(Matrix4f m, Vector3f v)@nogc{
	auto w=Vector4f(v.x,v.y,v.z,1.0f)*m;
	return w.xyz/w.w;
}

Quaternionf limitRotation(Quaternionf q, float maxAbsAngle){
	import std.algorithm;
	auto len=q.xyz.length;
	auto angle=2*atan2(len,q.w);
	if(angle>pi!float) angle-=2*pi!float;
	else if(angle<-pi!float) angle+=2*pi!float;
	if(angle<-maxAbsAngle) angle=-maxAbsAngle;
	if(angle>maxAbsAngle) angle=maxAbsAngle;
	if(angle==0.0f||len==0.0f) return Quaternionf.identity();
	return rotationQuaternion(q.xyz/len,angle); // dlib's rotationAxis is wrong
}

Vector3f limitLengthInPlane(Vector3f v,float len){
	auto plen=v.xy.length;
	if(plen<=len) return v;
	Vector2f k=v.xy*(len/plen);
	return Vector3f(k.x,k.y,v.z);
}

struct Transformation{
	Quaternionf rotation;
	Vector3f offset;
	this(Quaternionf rotation,Vector3f offset)@nogc{
		this.rotation=rotation;
		this.offset=offset;
	}
	Vector3f rotate(Vector3f v)@nogc{
		return .rotate(rotation,v);
	}
	Vector3f opCall(Vector3f v)@nogc{
		auto rotated=rotate(v);
		return rotated+offset;
	}
	Transformation opBinary(string op:"*")(Transformation rhs)@nogc{
		return Transformation(rotation*rhs.rotation,opCall(rhs.offset));
	}
	Matrix4f getMatrix4f()@nogc{
		auto id=Matrix3f.identity();
		Matrix4f result;
		result.arrayof[0..3]=rotate(Vector3f(id.arrayof[0..3])).arrayof[];
		result.arrayof[3]=0.0f;
		result.arrayof[4..7]=rotate(Vector3f(id.arrayof[3..6])).arrayof[];
		result.arrayof[7]=0.0f;
		result.arrayof[8..11]=rotate(Vector3f(id.arrayof[6..9])).arrayof[];
		result.arrayof[11]=0.0f;
		result.arrayof[12..15]=offset.arrayof[];
		result.arrayof[15]=1.0f;
		return result;
	}
}

Vector3f[2] bbox(R)(R positions){
	auto small=Vector3f(float.max,float.max,float.max);
	auto large=-small;
	foreach(p;positions){
		static assert(is(typeof(p)==Vector3f));
		static foreach(k;0..3){
			small[k]=min(small[k],p[k]);
			large[k]=max(large[k],p[k]);
		}
	}
	return [small,large];
}

bool intervalsIntersect(float[2] a, float[2] b){
	return a[0]<b[1] && b[0]<a[1];
}

bool boxesIntersect(Vector3f[2] a,Vector3f[2] b){
	return intervalsIntersect([a[0].x,a[1].x], [b[0].x,b[1].x])
		&& intervalsIntersect([a[0].y,a[1].y], [b[0].y,b[1].y])
		&& intervalsIntersect([a[0].z,a[1].z], [b[0].z,b[1].z]);
}

Vector!(T,n)[2] moveBox(T,size_t n)(Vector!(T,n)[2] box, Vector!(T,n) offset){
	box[0]+=offset;
	box[1]+=offset;
	return box;
}

Vector!(T,n) boxCenter(T,size_t n)(Vector!(T,n)[2] box){
	return 0.5f*(box[0]+box[1]);
}
Vector!(T,n) boxSize(T,size_t n)(Vector!(T,n)[2] box){
	return box[1]-box[0];
}
Vector!(T,n)[2] scaleBox(T,size_t n)(Vector!(T,n)[2] box, float factor){
	auto size=box[1]-box[0];
	auto center=0.5f*(box[0]+box[1]);
	size*=factor;
	return [center-0.5f*size,center+0.5f*size];
}

Tuple!(Vector!(float,n),float) closestBoxFaceNormalWithProjectionLength(size_t n)(Vector!(float,n)[2] box, Vector!(float,n) position){
	auto bestDist=-float.infinity;
	size_t normalDirection,normalIndex;
	static foreach(j;0..2){
		foreach(i;0..n){
			static if(j==0) auto candDist=box[0][i]-position[i];
			else auto candDist=position[i]-box[1][i];
			if(candDist>bestDist){
				bestDist=candDist;
				normalDirection=j;
				normalIndex=i;
			}
		}
	}
	Vector!(float,n) result;
	result.arrayof[]=0.0f;
	result[normalIndex]=normalDirection?1.0f:-1.0f;
	return tuple(result,cast(float)bestDist);
}
Vector!(float,n) closestBoxFaceNormal(size_t n)(Vector!(float,n)[2] box, Vector!(float,n) position){
	return closestBoxFaceNormalWithProjectionLength(box,position)[0];
}

Vector!(float,n) projectToBox(size_t n)(Vector!(float,n)[2] box,Vector!(float,n) point){
	auto projection=point;
	foreach(i;0..n){
		projection[i]=max(projection[i],box[0][i]);
		projection[i]=min(projection[i],box[1][i]);
	}
	return projection;
}

Vector!(float,n) projectToBoxTowardsCenter(size_t n)(Vector!(float,n)[2] box,Vector!(float,n) point){
	auto center=boxCenter(box);
	auto distance=point-center;
	auto t=1.0f;
	foreach(i;0..n){
		foreach(j;0..2){
			auto cand=(box[j][i]-center[i])/distance[i];
			if(cand>=0.0f) t=min(t,cand);
		}
	}
	return center+t*distance;
}

float boxPointDistanceSqr(size_t n)(Vector!(float,n)[2] box,Vector!(float,n) point){
	return (point-projectToBox(box,point)).lengthsqr;
}
float boxPointDistance(size_t n)(Vector!(float,n)[2] box,Vector!(float,n) point){
	return sqrt(boxPointDistanceSqr(box,point));
}
float boxBoxDistanceSqr(size_t n)(Vector!(float,n)[2] boxa,Vector!(float,n)[2] boxb){
	auto p=projectToBox(boxa,boxb[0]);
	auto q=projectToBox(boxb,p);
	return (p-q).lengthsqr;
}
float boxBoxDistance(size_t n)(Vector!(float,n)[2] boxa,Vector!(float,n)[2] boxb){
	return sqrt(boxBoxDistanceSqr(boxa,boxb));
}

bool isInside(Vector3f point,Vector3f[2] box){
	return box[0].x<=point.x&&point.x<=box[1].x&&
		box[0].y<=point.y&&point.y<=box[1].y&&
		box[0].z<=point.z&&point.z<=box[1].z;
}

float rayBoxIntersect(Vector3f start,Vector3f direction,Vector3f[2] box,float limit=float.infinity){
	if(isInside(start,box)) return 0.0f;
	float result=float.infinity;
	foreach(d;0..3){
		foreach(p;0..2){
			auto t=(box[p][d]-start[d])/direction[d];
			if(0<=t&&t<result&&t<limit){
				auto intersectionPoint=start+t*direction;
				bool ok=true;
				foreach(e;0..3){
					if(e==d) continue;
					if(intersectionPoint[e]<box[0][e]
					   ||intersectionPoint[e]>box[1][e]){
						ok=false;
						break;
					}
				}
				if(ok) result=t;
			}
		}
	}
	return result;
}

T[] rawData(T)(imported!"std.container.array".Array!T data){
	// std.container.array should just provide this functionality...
	auto implPtr=data.tupleof[0]._refCounted.tupleof[0];
	if(!implPtr) return [];
	return implPtr._payload._payload;
}

struct Array(T){
	private T* ptr;
	private size_t _length;
	private size_t _capacity;
	inout(T)[] data()inout pure nothrow @nogc{ return ptr[0.._length]; }
	@property size_t length()const pure nothrow @nogc{ return _length; }
	alias opDollar=length;
	@property size_t length(size_t newLength){
		import std.traits: hasElaborateDestructor;
		if(newLength>_length){
			ensureCapacity(newLength);
			static if(hasElaborateDestructor!T){
				import core.internal.lifetime: emplaceInitializer;
				foreach(i;_length..newLength) emplaceInitializer(ptr[i]);
			}else ptr[_length..newLength]=T.init;
		}else static if(hasElaborateDestructor!T)
			foreach(ref e;ptr[newLength.._length]) destroy(e);
		_length=newLength;
		return newLength;
	}
	@property size_t capacity()const pure nothrow @nogc{ return _capacity; }
	void reserve(size_t n){ if(n>_capacity) growExact(n); }
	private void ensureCapacity(size_t n){
		if(n>_capacity) growExact(_capacity?max(n,2*_capacity):max(n,4));
	}
	private void growExact(size_t newCapacity){
		import std.traits: hasIndirections;
		import core.stdc.stdlib: malloc, realloc, free;
		import core.stdc.string: memcpy;
		import core.memory: GC;
		auto size=newCapacity*T.sizeof;
		static if(hasIndirections!T){
			// cannot realloc: the GC needs to learn about the new location before the old one is freed
			auto newPtr=cast(T*)enforce(malloc(size),"out of memory");
			GC.addRange(newPtr,size);
			memcpy(newPtr,ptr,_length*T.sizeof);
			if(ptr) GC.removeRange(ptr);
			free(ptr);
			ptr=newPtr;
		}else ptr=cast(T*)enforce(realloc(ptr,size),"out of memory");
		_capacity=newCapacity;
	}
	private void freeBuffer(){
		import std.traits: hasIndirections, hasElaborateDestructor;
		import core.stdc.stdlib: free;
		import core.memory: GC;
		static if(hasElaborateDestructor!T)
			foreach(ref e;ptr[0.._length]) destroy(e);
		static if(hasIndirections!T) if(ptr) GC.removeRange(ptr);
		free(ptr);
		ptr=null;
		_length=0;
		_capacity=0;
	}
	~this(){ freeBuffer(); }
	bool empty()const pure nothrow @nogc{ return _length==0; }
	ref inout(T) opIndex(size_t i)inout pure nothrow @nogc{ assert(i<_length); return ptr[i]; }
	ref inout(T) front()inout pure nothrow @nogc{ assert(_length); return ptr[0]; }
	ref inout(T) back()inout pure nothrow @nogc{ assert(_length); return ptr[_length-1]; }
	void opOpAssign(string op:"~")(T elem){
		import core.lifetime: moveEmplace;
		ensureCapacity(_length+1);
		moveEmplace(elem,ptr[_length]);
		_length+=1;
	}
	void opOpAssign(string op:"~")(T[] elems){
		import core.lifetime: copyEmplace;
		auto oldLength=_length;
		ensureCapacity(_length+elems.length);
		foreach(i,e;elems) copyEmplace(e,ptr[oldLength+i]); // do not destroy the stale slots
		_length=oldLength+elems.length;
	}
	size_t insertBack(T elem){ import core.lifetime: move; this~=move(elem); return 1; }
	size_t insertBack(T[] elems){ this~=elems; return elems.length; }
	void removeBack()in{ assert(_length); }do{ length=_length-1; }
	size_t removeBack(size_t howMany){
		auto removed=min(howMany,_length);
		length=_length-removed;
		return removed;
	}
	void clear(){ length=0; }
	bool opEquals()(auto ref Array!T rhs){ return data==rhs.data; }
	this(T[] values){
		import core.lifetime: copyEmplace;
		ensureCapacity(values.length);
		foreach(i,e;values) copyEmplace(e,ptr[i]); // do not destroy the stale slots
		_length=values.length;
	}
	void opAssign(ref Array!T rhs){
		this.length=rhs.length;
		foreach(i;0..length)
			this[i]=rhs[i];
	}
	void opAssign(Array!T rhs){
		import core.lifetime: move;
		move(rhs,this); // destroys the current store, then steals rhs's
	}
	this(this){
		import std.traits: hasIndirections, hasElaborateDestructor, hasElaborateCopyConstructor;
		import core.stdc.stdlib: malloc;
		import core.stdc.string: memcpy;
		import core.memory: GC;
		import core.lifetime: copyEmplace;
		if(!_length){
			ptr=null;
			_capacity=0;
			return;
		}
		auto oldPtr=ptr;
		auto size=_length*T.sizeof;
		ptr=cast(T*)enforce(malloc(size),"out of memory");
		static if(hasIndirections!T) GC.addRange(ptr,size);
		static if(hasElaborateDestructor!T||hasElaborateCopyConstructor!T)
			foreach(i;0.._length) copyEmplace(oldPtr[i],ptr[i]);
		else memcpy(ptr,oldPtr,size);
		_capacity=_length;
	}

	string toString()(){ import std.conv; return text(data); }
}

// Open-addressing hash map on top of Array: no GC allocations.
// clear() is O(1) and keeps the storage, for maps that are rebuilt every frame.
// Class references (also inside structs without their own toHash/opEquals) are hashed and compared by identity:
// Object.toHash/opEquals are virtual and neither @nogc nor nothrow.
private size_t hashMapKeyHash(T)(ref T key)nothrow @nogc @trusted{
	static if(is(T==class)||is(T==interface)) return cast(size_t)cast(void*)key;
	else static if(is(T==struct)&&!__traits(hasMember,T,"toHash")&&!__traits(hasMember,T,"opEquals")){
		ulong h=0;
		foreach(ref part;key.tupleof) h=(h^hashMapKeyHash(part))*0x100000001B3UL;
		return cast(size_t)h;
	}else return hashOf(key);
}
private bool hashMapKeyEquals(T)(ref T a,ref T b)nothrow @nogc @trusted{
	static if(is(T==class)||is(T==interface)) return a is b;
	else static if(is(T==struct)&&!__traits(hasMember,T,"toHash")&&!__traits(hasMember,T,"opEquals")){
		foreach(i,ref part;a.tupleof) if(!hashMapKeyEquals(part,b.tupleof[i])) return false;
		return true;
	}else return a==b;
}

struct HashMap(K,V){
	private static struct Slot{ K key; V value; uint gen; } // occupied iff gen==this.gen
	private Array!Slot slots; // length is zero or a power of two
	private size_t _length;
	private uint gen=1;
	@property size_t length()const pure nothrow @nogc{ return _length; }
	private size_t start(ref K key)nothrow @nogc{
		import core.bitop: bsr;
		ulong h=hashMapKeyHash(key)*0x9E3779B97F4A7C15UL; // Fibonacci hashing: use the high bits
		return cast(size_t)(h>>(64-bsr(slots.length)));
	}
	private Slot* find(K key)nothrow @nogc{
		if(!slots.length) return null;
		auto mask=slots.length-1;
		for(auto i=start(key);;i=(i+1)&mask){
			auto slot=&slots.data[i];
			if(slot.gen!=gen) return null;
			if(hashMapKeyEquals(slot.key,key)) return slot;
		}
	}
	V* opBinaryRight(string op:"in")(K key)nothrow @nogc{
		auto slot=find(key);
		return slot?&slot.value:null;
	}
	ref V opIndexAssign(V value,K key){
		if(auto slot=find(key)) return slot.value=value;
		if(2*(_length+1)>slots.length) grow();
		auto mask=slots.length-1;
		auto i=start(key);
		while(slots.data[i].gen==gen) i=(i+1)&mask;
		slots.data[i]=Slot(key,value,gen);
		++_length;
		return slots.data[i].value;
	}
	private void grow(){
		import core.lifetime: move;
		auto old=move(slots);
		auto oldGen=gen;
		slots.length=old.length?2*old.length:16;
		gen=1;
		_length=0;
		foreach(ref slot;old.data) if(slot.gen==oldGen) this[slot.key]=slot.value;
	}
	void clear()nothrow @nogc{
		_length=0;
		if(++gen==0){ // wrapped around: invalidate all slots explicitly
			foreach(ref slot;slots.data) slot.gen=0;
			gen=1;
		}
	}
}

struct HashSet(K){
	private HashMap!(K,void[0]) map;
	@property size_t length()const pure nothrow @nogc{ return map.length; }
	bool opBinaryRight(string op:"in")(K key)nothrow @nogc{ return !!(key in map); }
	void insert(K key){ map[key]=[]; }
	void clear()nothrow @nogc{ map.clear(); }
}

mixin template Assign(){
	void opAssign(ref typeof(this) rhs){
		foreach(i,ref x;this.tupleof)
			x=rhs.tupleof[i];
	}
	void opAssign(typeof(this) rhs){
		foreach(i,ref x;this.tupleof)
			x=move(rhs.tupleof[i]);
	}
}

import dlib.image;
auto imageFromData(const(ubyte)[] data,int width,int height,int channels)in{
	assert(data.length==width*height*channels);
}do{
	auto img=image(width,height,channels);
	img.data[]=data[];
	return img;
}

auto makeOnePixelImage(Color4f color){
	import dagon;
	auto img = New!UnmanagedImageRGBA8(8, 8);
	img.fillColor(color);
	return img;
}

// useful for getting naming conventions right in string mixins:
string lowerf(string s){
	if('A'<=s[0]&&s[0]<='Z') return cast(char)(s[0]+('a'-'A'))~s[1..$];
	return s;
}

string upperf(string s){
	if('a'<=s[0]&&s[0]<='z') return cast(char)(s[0]+('A'-'a'))~s[1..$];
	return s;
}

string flagText(E)(E arg)if(is(E==enum)){
	string r;
	import std.traits: EnumMembers;
	import std.conv: text;
	foreach(e;EnumMembers!E)
		if(arg&e) r~=text(r.length?"|":"",e);
	return r;
}

int enumIndex(E)(E arg)if(is(E==enum)){
	final switch(arg){
		static foreach(i,e;EnumMembers!E)
		case e: return i;
	}
}
E enumFromIndex(E)(int index)if(is(E==enum)){
	static immutable es=[EnumMembers!E];
	return es[index];
}


struct Queue(T){
	Array!T payload;
	size_t first=0,last=0;
	void push(T val){
		// TODO: this has a bad amortized worst case
		if(payload.length==last-first){
			if(payload.length>1){
				import std.algorithm: bringToFront;
				bringToFront(payload.data[0..first%$],payload.data[first%$..$]);
			}
			last=last-first;
			first=0;
			payload~=val;
			last+=1;
		}else payload[last++%$]=val;
	}
	void pushFront(T val){
		// TODO: faster implementation?
		push(val);
		foreach_reverse(i;first..last){
			if(i+1==last) continue;
			swap(payload[i%$],payload[(i+1)%$]);
		}
	}
	ref T front()in{
		assert(!empty);
	}do{
		return payload[first%$];
	}
	void popFront()in{
		assert(!empty);
	}do{
		++first;
	}
	T removeFront()in{
		assert(!empty);
	}do{
		return payload[first++%$];
	}
	ref T back()in{
		assert(!empty);
	}do{
		return payload[(last+$-1)%$];
	}
	void popBack()in{
		assert(!empty);
	}do{
		--last;
	}
	T removeBack()in{
		assert(!empty);
	}do{
		return payload[--last%$];
	}
	bool empty(){ return first==last; }
	this(this){ compactify(); }
	void opAssign(ref Queue!T rhs){
		if(&this is &rhs) return;
		first=0;
		payload.length=last=rhs.last-rhs.first;
		foreach(i;rhs.first..rhs.last){
			payload[i-rhs.first]=rhs.payload[i%$];
		}
	}
	void opAssign(Queue!T rhs){ this.tupleof=move(rhs).tupleof; }
	void clear(){ payload.length=first=last=0; }
	void compactify(){
		if(!payload.length) return;
		bringToFront(payload.data[0..first%$],payload.data[first%$..$]);
		last-=first;
		first=0;
		payload.length=last;
	}
}

struct Heap(T,size_t N=4){
	private Array!T payload;
	void clear(){ payload.length=0; }
	bool empty(){ return payload.length==0; }
	void push(T value){
		payload~=move(value);
		for(size_t i=payload.length-1;i;i=(i-1)/N){
			if(payload[i].less(payload[(i-1)/N]))
				swap(payload[i],payload[(i-1)/N]);
			else break;
		}
	}
	T pop(){
		swap(payload[0],payload[$-1]);
		auto result=move(payload[$-1]);
		payload.removeBack(1);
		for(size_t i=0;N*i+1<payload.length;){
			auto j=N*i+1;
			foreach(k;N*i+2..min(N*i+N+1,payload.length))
				if(payload[k].less(payload[j]))
					j=k;
			if(payload[j].less(payload[i])){
				swap(payload[i],payload[j]);
				i=j;
			}else break;
		}
		return result;
	}
}

struct Stack(T){
	private T[] data;
	bool empty(){
		return data.length==0;
	}
	ref T top(){
		return data[$-1];
	}
	void push(T t){
		data~=t;
	}
	void pop(){
		data=data[0..$-1];
		data.assumeSafeAppend();
	}
}

import std.string,std.path,std.algorithm,std.range;
// .scp map files, whatever the case of the extension (the original's tutorials and campaign maps are .SCP)
bool isScpFilename(string filename){
	import std.uni: sicmp;
	return filename.length>=4&&sicmp(filename[$-4..$],".scp")==0;
}
string fixPath(string path){ static if(dirSeparator=="/") return path; else return path.replace("/",dirSeparator); }
string[] fixPaths(string[] paths){ static if(dirSeparator=="/") return paths; else return paths.map!fixPath.array; }

string[2][] symbolReplacements=[
	["/","_SLASH_"],
	["\\","_BSLASH_"],
	["`","_TICK_"],
	["\0","_ZERO_"],
	["^","_HAT_"],
	["/","_SLASH_"],
	["?","_QUESTIONMARK_"],
];

string normalizeFilename(string name){
	foreach(x;symbolReplacements) name=name.replace(x[0],x[1]);
	return name;
}
string unnormalizeFilename(string name){
	foreach(x;symbolReplacements) name=name.replace(x[1],x[0]);
	return name;
}

struct SmallArray(T,size_t n){
	@property size_t length(){ return _length; }
	alias opDollar=length;
	@property void length(size_t l){
		if(l<n) rest.length=0;
		else rest.length=l-n;
		_length=l;
	}
	private size_t _length;
	T[n] elements;
	Array!T rest;
	void opOpAssign(string op:"~")(T elem){
		if(_length<n){
			elements[_length++]=elem;
		}else{
			_length+=1;
			rest~=elem;
		}
	}
	ref T opIndex(size_t i){
		if(i<n) return elements[i];
		return rest[i-n];
	}
	auto opSlice()return{
		return chain(elements[0..min($,_length)],rest.data[]);
	}
}

T satAdd(T)(T a,T b)in{
	assert(a>=0&&b>=0);
}do{
	import core.checkedint:adds;
	bool overflow=false;
	auto r=adds(a,b,overflow);
	if(overflow) return T.max;
	return r;
}

Vector3f[2] cintp2(Vector3f[2][2] locations,float t){
	auto p0=locations[0][0], m0=locations[0][1];
	auto p1=locations[1][0], m1=locations[1][1];
	auto p=(2*t^^3-3*t^^2+1)*p0+(t^^3-2*t^^2+t)*m0+(-2*t^^3+3*t^^2)*p1+(t^^3-t^^2)*m1;
	auto m=(6*t^^2-6*t)*p0+(3*t^^2-4*t+1)*m0+(-6*t^^2+6*t)*p1+(3*t^^2-2*t)*m1;
	return [p,m];
}

Vector3f[2] cintp(R)(R locations,float t){
	auto n=locations.length;
	auto i=max(0,min(cast(int)floor(t*(n-1)),n-2));
	auto u=max(0.0f,min(t*(n-1)-i,1.0f));
	auto p0=locations[i], p1=locations[i+1];
	auto m0=locations[min(i+1,cast(int)$-1)]-locations[max(0,cast(int)i-1)];
	auto m1=locations[min(i+2,cast(int)$-1)]-locations[i];
	//auto p=(1.0f-u)*locations[i]+u*locations[i+1], m=locations[i+1]-locations[i]; // linear interpolation
	auto p=(2*u^^3-3*u^^2+1)*p0+(u^^3-2*u^^2+u)*m0+(-2*u^^3+3*u^^2)*p1+(u^^3-u^^2)*m1;
	auto m=(6*u^^2-6*u)*p0+(3*u^^2-4*u+1)*m0+(-6*u^^2+6*u)*p1+(3*u^^2-2*u)*m1;
	return [p,m];
}

Vector3f[2] lintp(Vector3f[] locations,float t){
	auto n=locations.length;
	auto i=max(0,min(cast(int)floor(t*(n-1)),n-2));
	auto u=max(0.0f,min(t*(n-1)-i,1.0f));
	auto p0=locations[i], p1=locations[i+1];
	auto p=(1.0f-u)*p0+u*p1;
	auto m=p1-p0;
	return [p,m];
}

@nogc:
import core.lifetime:forward;
struct Closure(alias f,T...){
	T data;
	auto ref opCall(S...)(auto ref S args){
		return f(forward!args,data);
	}
}
auto closure(alias f,T...)(T data){
	Closure!(f,T) r;
	r.data=data;
	return r;
}

auto mapf(R,F)(R r,F f){
	static struct Map{
		R r;
		F f;
		@nogc:
		bool empty(){ return r.empty; }
		auto ref front(){ return f(r.front); }
		void popFront(){ r.popFront(); }
	}
	return Map(r,f);
}

auto filterf(R,F)(R r,F f){
	static struct Filter{
		R r;
		F f;
		@nogc:
		private void run(){ while(!r.empty&&!f(r.front)) r.popFront(); }
		bool empty(){ run(); return r.empty; }
		auto front(){ run(); return r.front; }
		void popFront(){ r.popFront(); }
	}
	return Filter(r,f);
}

auto anyf(R,F)(R r,F f){
	foreach(x;r) if(f(x)) return true;
	return false;
}
auto allf(R,F)(R r,F f){
	foreach(x;r) if(!f(x)) return false;
	return true;
}

auto sortf(R,T)(R range,T f){
	static T ff; ff=f; // TODO: ugly hack
	return range.sort!ff;
}
auto uniqf(R,T)(R range,T f){
	static T ff; ff=f; // TODO: ugly hack
	return range.uniq!ff;
}

// The region of a shadow cascade (orthographic projection along the light, rc.projectionMatrix*rc.viewMatrix in the
// shadow pass): whether a sphere can cast a shadow into its shadow map, i.e. whether it overlaps the cascade in the
// two directions across the light (along the light the cascade reaches far enough for all casters).
struct ShadowCascadeBounds{
	private float[4] rowX,rowY; // the first two rows of the projection, column-major input
	private float scaleX,scaleY; // clip space units per world unit
	this(Matrix4f viewProjection)@nogc{
		auto a=viewProjection.arrayof;
		rowX=[a[0],a[4],a[8],a[12]];
		rowY=[a[1],a[5],a[9],a[13]];
		scaleX=sqrt(a[0]*a[0]+a[4]*a[4]+a[8]*a[8]);
		scaleY=sqrt(a[1]*a[1]+a[5]*a[5]+a[9]*a[9]);
	}
	bool intersects(Vector3f center,float radius)const @nogc{
		auto x=rowX[0]*center.x+rowX[1]*center.y+rowX[2]*center.z+rowX[3];
		auto y=rowY[0]*center.x+rowY[1]*center.y+rowY[2]*center.z+rowY[3];
		return !(abs(x)>1.0f+radius*scaleX)&&!(abs(y)>1.0f+radius*scaleY); // (NaN: intersects)
	}
}
