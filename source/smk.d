// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// decoder for Smacker films (version 2, pictures only), as used for the gods that speak (data/anims)
// written from the description of the format at https://wiki.multimedia.cx/index.php/Smacker
module smk;

import std.algorithm: max, min, swap;
import std.bitmanip: littleEndianToNative;
import util;

// reads bits from the lowest bit of the first byte; behind the end of the data all bits are zero
private struct SmkBits{
	const(ubyte)[] data;
	size_t position=0; // (in bits)
	bool overrun()const pure nothrow @nogc{ return position>8*data.length; }
	ulong next()const pure nothrow @nogc{ // (at least the next 57 bits)
		auto index=position>>3;
		ulong result=0;
		if(data.length>=8&&index<=data.length-8){
			ubyte[8] bytes=data[index..index+8];
			result=littleEndianToNative!ulong(bytes);
		}else if(index<data.length) foreach(i,value;data[index..$]) result|=cast(ulong)value<<8*i;
		return result>>(position&7);
	}
	uint bits(int n)pure nothrow @nogc{
		auto result=cast(uint)(next()&(1uL<<n)-1);
		position+=n;
		return result;
	}
	uint bit()pure nothrow @nogc{ return bits(1); }
}

// A tree is stored depth first, so the branch for bit 0 directly follows its node: the entry of a node only has the index
// of the branch for bit 1. (No recursion: the shape of the tree is up to the file.)
private enum smkNode=0x8000_0000u;
private bool readSmkTree(alias readLeaf)(ref SmkBits bits,ref Array!uint entries,size_t maxEntries){
	entries.length=0;
	Array!uint pending; // nodes whose second branch has not been read yet
	for(;;){
		if(bits.overrun||entries.length>=maxEntries) return false;
		if(bits.bit()){
			pending~=cast(uint)entries.length;
			entries~=smkNode;
			continue;
		}
		entries~=readLeaf(bits);
		if(!pending.length) break;
		entries[pending.back]|=cast(uint)entries.length;
		pending.removeBack();
	}
	return !bits.overrun;
}
private uint decodeSmkTree(const(uint)[] entries,ref SmkBits bits)pure nothrow @nogc{
	size_t i=0;
	auto next=bits.next();
	int used=0;
	while(entries[i]&smkNode){
		if(used==56){ // (longer codes only occur in damaged files)
			bits.position+=used;
			next=bits.next();
			used=0;
		}
		i=next>>used&1?entries[i]&~smkNode:i+1;
		used++;
	}
	bits.position+=used;
	return entries[i];
}

// tree with 16-bit values: three of its leaves stand for the values that were decoded last
private struct SmkValueTree{
	Array!uint entries;
	ushort[3] recent;
	private enum recentShift=16; // (leaf: value, or 1+index in recent in the upper bits)

	bool read(ref SmkBits bits){
		if(!bits.bit()){ // no tree: all values are zero
			entries.length=0;
			entries~=0;
			return true;
		}
		Array!uint[2] bytes;
		foreach(ref tree;bytes){
			if(!bits.bit()){
				tree~=0;
				continue;
			}
			if(!readSmkTree!((ref bits)=>bits.bits(8))(bits,tree,511)) return false;
			bits.bit();
		}
		ushort[3] markers;
		foreach(ref marker;markers) marker=cast(ushort)bits.bits(16);
		uint readLeaf(ref SmkBits bits){
			uint value=decodeSmkTree(bytes[0].data,bits);
			value|=decodeSmkTree(bytes[1].data,bits)<<8;
			foreach(uint i,marker;markers) if(value==marker) return i+1<<recentShift;
			return value;
		}
		if(!readSmkTree!readLeaf(bits,entries,smkNode)) return false;
		bits.bit();
		return true;
	}
	uint decode(ref SmkBits bits)pure nothrow @nogc{
		uint value=decodeSmkTree(entries.data,bits);
		if(value>>recentShift) value=recent[(value>>recentShift)-1];
		if(value!=recent[0]){
			recent[2]=recent[1];
			recent[1]=recent[0];
			recent[0]=cast(ushort)value;
		}
		return value;
	}
}

// Reads a file into memory once (load); after that decodeNext decodes one frame after the other without allocations.
struct SmkFilm{
	enum maxSize=1024, maxFrames=1<<16;
	int width=0,height=0;
	int numFrames=0;
	int frameTime=0; // in 1/100000 s

	int frame=-1; // that is in indices and palette (-1: none)
	Array!ubyte indices;
	ubyte[3][256] palette;

	private{
		static struct Frame{
			uint offset,length;
			ubyte type; // bit 0: has a palette, bits 1 to 7: have sound
		}
		Array!ubyte data;
		Array!Frame frames;
		SmkValueTree maps,colors,full,types;
	}
	@disable this(this);

	bool loaded()const{ return numFrames>0; }
	size_t memory()const{
		return data.length+frames.length*Frame.sizeof+indices.length+uint.sizeof*(maps.entries.length+colors.entries.length+full.entries.length+types.entries.length);
	}

	// returns null, or what is wrong with the file (the film is not loaded then)
	string load(ref Array!ubyte file){
		numFrames=0;
		swap(data,file);
		auto error=parse();
		if(error) numFrames=0;
		return error;
	}
	private string parse(){
		auto bytes=data.data;
		enum headerSize=104;
		uint field(size_t offset){ return bytes[offset]|bytes[offset+1]<<8|bytes[offset+2]<<16|bytes[offset+3]<<24; }
		if(bytes.length<headerSize||bytes.length>=1u<<31) return "bad file size";
		if(bytes[0..4]!=cast(const(ubyte)[])"SMK2") return "not a Smacker film of version 2";
		if(field(4)-1>=maxSize||field(8)-1>=maxSize||field(4)%4||field(8)%4) return "bad picture size";
		if(field(12)-1>=maxFrames) return "bad number of frames";
		width=field(4), height=field(8);
		auto count=field(12), rate=cast(int)field(16), flags=field(20), treesSize=field(52);
		if(flags&~1u) return "lines are doubled";
		frameTime=rate>0&&rate<int.max/100?100*rate:rate<0&&rate>int.min?-rate:10000;
		auto numStored=count+(flags&1); // (one more frame that continues to the second one when the film repeats: not used here)
		size_t offset=headerSize+5*cast(size_t)numStored;
		if(offset>bytes.length||treesSize>bytes.length-offset) return "file is too short";
		auto bits=SmkBits(bytes[offset..offset+treesSize]);
		if(!maps.read(bits)||!colors.read(bits)||!full.read(bits)||!types.read(bits)) return "bad trees";
		offset+=treesSize;
		frames.length=0;
		frames.reserve(count);
		foreach(i;0..count){
			auto length=field(headerSize+4*i)&~3u; // (bit 0: frame does not depend on previous ones, bit 1: unknown)
			if(length>bytes.length-offset) return "file is too short";
			frames~=Frame(cast(uint)offset,length,bytes[headerSize+4*numStored+i]);
			offset+=length;
		}
		indices.length=width*height;
		numFrames=count;
		rewind();
		return null;
	}

	void rewind(){
		frame=-1;
		indices.data[]=0;
		palette[]=[0,0,0];
	}

	// decodes the frame after the current one, after the last one the first one follows; false: the frame is damaged
	bool decodeNext()in{ assert(loaded); }do{
		if(frame+1>=numFrames) rewind();
		frame++;
		auto info=frames[frame];
		const(ubyte)[] bytes=data.data[info.offset..info.offset+info.length];
		if(info.type&1){
			if(!bytes.length||4*bytes[0]>bytes.length||!bytes[0]) return false;
			if(!decodePalette(bytes[1..4*bytes[0]])) return false;
			bytes=bytes[4*bytes[0]..$];
		}
		foreach(track;1..8){
			if(!(info.type&1<<track)) continue;
			if(bytes.length<4) return false;
			auto length=bytes[0]|bytes[1]<<8|bytes[2]<<16|cast(uint)bytes[3]<<24;
			if(length<4||length>bytes.length) return false;
			bytes=bytes[length..$];
		}
		return decodePicture(bytes);
	}

	private bool decodePalette(const(ubyte)[] bytes){
		auto previous=palette;
		for(size_t i=0,k=0;i<256&&k<bytes.length;){
			auto code=bytes[k++];
			if(code&0x80){ // unchanged colors
				i+=(code&0x7f)+1;
			}else if(code&0x40){ // colors from another position
				if(k>=bytes.length) return false;
				size_t from=bytes[k++], count=(code&0x3f)+1;
				if(from+count>256||i+count>256) return false;
				palette[i..i+count]=previous[from..from+count];
				i+=count;
			}else{
				if(k+2>bytes.length) return false;
				static ubyte component(uint c){ return cast(ubyte)((c&0x3f)<<2|(c&0x3f)>>4); }
				palette[i++]=[component(code),component(bytes[k]),component(bytes[k+1])];
				k+=2;
			}
		}
		return true;
	}

	private bool decodePicture(const(ubyte)[] bytes){
		auto bits=SmkBits(bytes);
		maps.recent[]=0; colors.recent[]=0; full.recent[]=0; types.recent[]=0;
		auto blocksPerRow=width/4, numBlocks=blocksPerRow*(height/4);
		auto pixels=indices.data;
		for(int block=0;block<numBlocks;){
			if(bits.overrun) return false;
			auto type=types.decode(bits);
			auto lengthIndex=type>>2&0x3f;
			auto length=lengthIndex<59?lengthIndex+1:128<<lengthIndex-59;
			auto end=min(block+length,numBlocks);
			if((type&3)==2){ // unchanged
				block=end;
				continue;
			}
			for(;block<end;block++){
				auto start=(block/blocksPerRow*width+block%blocksPerRow)*4;
				final switch(type&3){
					case 0: // two colors
						auto pair=colors.decode(bits), map=maps.decode(bits);
						foreach(y;0..4) foreach(x;0..4)
							pixels[start+y*width+x]=cast(ubyte)(map>>4*y+x&1?pair>>8:pair);
						break;
					case 1: // each pixel, the right half of a line first
						foreach(y;0..4) foreach_reverse(half;0..2){
							auto pair=full.decode(bits);
							pixels[start+y*width+2*half]=cast(ubyte)pair;
							pixels[start+y*width+2*half+1]=cast(ubyte)(pair>>8);
						}
						break;
					case 3: // one color
						foreach(y;0..4) pixels[start+y*width..start+y*width+4]=cast(ubyte)(type>>8);
						break;
				}
			}
		}
		return !bits.overrun;
	}
}

// The current picture of one of several films, as pixels with alpha. The position only depends on the caller, so the film may jump:
// backwards it continues from a snapshot, and long distances are decoded over several calls, while the film visibly runs faster.
struct SmkPlayer{
	enum maxFramesPerCall=16; // (about 3 ms; one is enough for normal playing at 30 pictures per second)
	enum maxHold=8; // so many frames back the picture just waits (e.g. after a rollback)
	enum maxSnapshots=8, minSnapshotDistance=128;
	private{
		SmkFilm* film;
		int position; // (the film repeats: position%film.numFrames is the frame)
		int snapshotDistance,numSnapshots,snapshotSize;
		Array!ubyte snapshots;
	}
	@disable this(this);

	// allocates the memory for playing the film, so that show does not
	void prepare(ref SmkFilm film){
		snapshots.length=max(snapshots.length,numSnapshotsOf(film)*sizeOf(film));
	}
	private static int distanceOf(ref SmkFilm film){ return max(minSnapshotDistance,(film.numFrames+maxSnapshots-1)/maxSnapshots); }
	private static int numSnapshotsOf(ref SmkFilm film){ return (film.numFrames-1)/distanceOf(film)+1; }
	private static int sizeOf(ref SmkFilm film){ return film.width*film.height+cast(int)film.palette.sizeof; }

	void reset(){
		film=null;
		snapshots=Array!ubyte.init;
	}

	enum Result{ unchanged, changed, damaged }
	// decodes towards the frame at position>=0 of film
	Result show(ref SmkFilm film,int position)in{ assert(film.loaded&&position>=0); }do{
		if(this.film !is &film){
			this.film=&film;
			snapshotDistance=distanceOf(film);
			numSnapshots=0;
			snapshotSize=sizeOf(film);
			film.rewind();
		}else if(film.frame!=-1&&position<this.position&&this.position-position<=maxHold) return Result.unchanged;
		this.position=position;
		auto target=position%film.numFrames;
		if(film.frame==target) return Result.unchanged;
		if(numSnapshots){
			auto snapshot=min(target/snapshotDistance,numSnapshots-1);
			if(target<film.frame||film.frame<snapshot*snapshotDistance){
				auto data=snapshots.data[snapshot*snapshotSize..(snapshot+1)*snapshotSize];
				film.frame=snapshot*snapshotDistance;
				film.indices.data[]=data[0..film.indices.length];
				(cast(ubyte[])film.palette[])[]=data[film.indices.length..$];
			}
		}
		foreach(i;0..maxFramesPerCall){
			if(film.frame==target) break;
			if(!film.decodeNext()) return Result.damaged;
			if(film.frame==numSnapshots*snapshotDistance&&(numSnapshots+1)*snapshotSize<=snapshots.length){
				auto data=snapshots.data[numSnapshots*snapshotSize..(numSnapshots+1)*snapshotSize];
				data[0..film.indices.length]=film.indices.data[];
				data[film.indices.length..$]=cast(ubyte[])film.palette[];
				numSnapshots++;
			}
		}
		return Result.changed;
	}

	// red, green, blue, alpha; the first color is transparent if transparentBackground is set
	void copyTo(scope ubyte[] pixels,bool transparentBackground)in{ assert(film&&pixels.length==4*film.indices.length); }do{
		foreach(i,index;film.indices.data){
			pixels[4*i..4*i+3]=film.palette[index];
			pixels[4*i+3]=transparentBackground&&!index?0:255;
		}
	}
}
