// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module audio;
import derelict.openal.al;
version(SacEngineMPG123) import derelict.mpg123;
version(SacEngineAudioFormats) import audioformats;
import core.stdc.stdio;
import dlib.math;
import std.exception;
import util,samp;
import std.conv: text;
import std.algorithm: min, max;

__gshared ALCdevice* device;
__gshared ALCcontext* context;
bool loadAudio(string deviceName=null){ // (deviceName: OpenAL output device, null: the default one)
	import derelict.util.exception: DerelictException;
	try{
		DerelictAL.load();
		import std.string: toStringz;
		if(deviceName.length){
			device=alcOpenDevice(deviceName.toStringz);
			if(!device){
				import std.stdio;
				stderr.writeln("warning: could not open audio device '",deviceName,"', using the default one");
			}
		}
		if(!device) device=alcOpenDevice(null);
		if(!device) return false;
		context=alcCreateContext(device,null);
		auto ok=alcMakeContextCurrent(context);
		if(!ok) return false;
		listenerPosition=Vector3f(0.0f,0.0f,0.0f);
		listenerVelocity=Vector3f(0.0f,0.0f,0.0f);
		listenerOrientation=Quaternionf.identity();
		// as the original (Sound.dll over Miles, DirectSound3D provider): full volume up to the minimum distance, then
		// minimum distance/distance, no further attenuation beyond the maximum distance (see Source.setDistances)
		alDistanceModel(AL_INVERSE_DISTANCE_CLAMPED);
		version(SacEngineMPG123){
			DerelictMPG123.load();
			mpg123_init();
		}
		return true;
	}catch(DerelictException e){
		import std.stdio;
		stderr.writeln(e.msg);
		return false;
	}
}
void unloadAudio(){
	if(!device) return;
	alcMakeContextCurrent(null);
	alcDestroyContext(context);
	alcCloseDevice(device);
	device=null;
	context=null;
}
// OpenAL output devices (Options, sound: "provider"), empty if OpenAL is not loaded
string[] audioDevices(){
	if(!DerelictAL.isLoaded) return [];
	auto all=alcIsExtensionPresent(null,"ALC_ENUMERATE_ALL_EXT");
	auto list=alcGetString(null,all?ALC_ALL_DEVICES_SPECIFIER:ALC_DEVICE_SPECIFIER);
	string[] result;
	if(!list) return result;
	import core.stdc.string: strlen;
	while(*list){ // (names separated by 0, the list ends with two)
		auto length=strlen(list);
		result~=list[0..length].idup;
		list+=length+1;
	}
	return result;
}
// name of the device in use, null if there is none
string currentAudioDevice(){
	if(!device) return null;
	auto all=alcIsExtensionPresent(device,"ALC_ENUMERATE_ALL_EXT");
	auto name=alcGetString(device,all?ALC_ALL_DEVICES_SPECIFIER:ALC_DEVICE_SPECIFIER);
	if(!name) return null;
	import core.stdc.string: strlen;
	return name[0..strlen(name)].idup;
}
// changes the output device while sounds, buffers and the context are kept (OpenAL Soft: ALC_SOFT_reopen_device),
// returns false if that is not possible (the device stays as it was)
bool reopenAudioDevice(string deviceName){ // (null: the default device)
	if(!device||!alcIsExtensionPresent(device,"ALC_SOFT_reopen_device")) return false;
	alias ReopenDevice=extern(C) ALCboolean function(ALCdevice*,const(ALCchar)*,const(ALCint)*) nothrow @nogc;
	auto reopen=cast(ReopenDevice)alcGetProcAddress(device,"alcReopenDeviceSOFT");
	if(!reopen) return false;
	import std.string: toStringz;
	return !!reopen(device,deviceName.length?deviceName.toStringz:null,null);
}
// gain of everything that is heard (end of the game: the volume fades out together with the screen, Sacrifice.exe 0x407d00)
void setListenerGain(float gain){
	listenerGain=gain;
	updateListenerGain();
}
// nothing is heard, but sounds and music go on (--mute-when-inactive)
void setListenerMuted(bool muted){
	if(listenerMuted==muted) return;
	listenerMuted=muted;
	updateListenerGain();
}
private float listenerGain=1.0f;
private bool listenerMuted=false;
private void updateListenerGain(){
	if(!device) return;
	alListenerf(AL_GAIN,listenerMuted?0.0f:listenerGain);
}
private{
	@property void listenerPosition(Vector3f position){
		alListenerfv(AL_POSITION,position.arrayof.ptr);
	}
	@property void listenerVelocity(Vector3f velocity){
		alListenerfv(AL_VELOCITY,velocity.arrayof.ptr);
	}
	@property void listenerOrientation(Quaternionf orientation){
		Vector3f[2] atUp=[rotate(orientation,Vector3f(0.0f,0.0f,-1.0f)),rotate(orientation,Vector3f(0.0f,1.0f,0.0f))];
		alListenerfv(AL_ORIENTATION,atUp[0].arrayof.ptr);
	}
}

enum minSoundDistance=20.0f, maxSoundDistance=200.0f; // (multiplied by the distance scale of the sample)

struct Buffer{
	ALuint id=-1;
	void release(){ if(device&&alIsBuffer(id)){ alDeleteBuffers(1,&id); id=-1; } } // TODO: do this better?
}

Buffer makeBuffer(Samp samp){
	Buffer buffer;
	if(!device) return buffer;
	enforce(samp.header.channels==1||samp.header.channels==2,text("sound sample has invalid channel count ",samp.header.channels));
	auto format=samp.header.channels==1?AL_FORMAT_MONO16:AL_FORMAT_STEREO16;
	alGetError(); // (clears an earlier error)
	alGenBuffers(1,&buffer.id);
	if(alGetError()!=AL_NO_ERROR) return Buffer.init;
	alBufferData(buffer.id,format,samp.data.ptr,cast(int)samp.data.length,samp.header.sampleRate);
	if(alGetError()!=AL_NO_ERROR) buffer.release();
	return buffer;
}

// backwards (samples of all channels at the same time stay together)
private void reverseFrames(Sample)(scope Sample[] data,int channels){
	import std.algorithm: swap;
	auto numFrames=data.length/channels;
	foreach(i;0..numFrames/2) foreach(c;0..channels)
		swap(data[i*channels+c],data[(numFrames-1-i)*channels+c]);
}
Samp reversedSamp(Samp samp){
	auto data=(cast(short[])samp.data[0..$-$%(samp.header.channels*short.sizeof)]).dup;
	reverseFrames(data,samp.header.channels);
	return Samp(samp.header,cast(ubyte[])data);
}

struct Source{
	ALuint id=-1;
	@property bool valid()const{ return id!=0&&id!=ALuint.max; } // (makeSource failed, e.g. no free sources, or released)
	@property ALenum state(){
		ALenum result;
		alGetSourcei(id,AL_SOURCE_STATE,&result);
		return result;
	}
	@property bool isPlaying(){ return state==AL_PLAYING; }
	@property bool isInitial(){ return state==AL_INITIAL; }
	@property void pitch(float p){ alSourcef(id,AL_PITCH,p); } // (at most maxPitch)
	// position in the buffer (in the queue) in seconds. if it is set before the source is played, it starts there
	@property float offset(){
		float result=0.0f;
		alGetSourcef(id,AL_SEC_OFFSET,&result);
		return result;
	}
	@property void offset(float seconds){ alSourcef(id,AL_SEC_OFFSET,seconds); }
	@property void gain(float g){ alSourcef(id,AL_GAIN,g); }
	// Some OpenAL implementations (the wrap_oal.dll of Creative that comes with the Windows builds) do not check for positions
	// that are not a number or infinite: everything is silent while such a source plays, and the source stays like this even
	// if its position is valid again. So such positions are never set (the source stays where it was).
	static bool validPosition(Vector3f pos){
		foreach(x;pos.arrayof) if(!(-float.max<=x&&x<=float.max)) return false;
		return true;
	}
	@property void position(Vector3f pos){
		if(!validPosition(pos)) return;
		alSourcefv(id,AL_POSITION,pos.arrayof.ptr);
	}
	@property void velocity(Vector3f vel){ alSourcefv(id,AL_VELOCITY,vel.arrayof.ptr); }
	@property void looping(bool lp){ alSourcei(id,AL_LOOPING,lp?AL_TRUE:AL_FALSE); }
	// distances of a 3D sound as in the original (Sound.dll 0x120042b0, 0x12002bd0): minimum 20·scale, maximum 200·scale,
	// scale from the SAMP header (SampHeader.distanceScale)
	void setDistances(float scale){
		alSourcef(id,AL_REFERENCE_DISTANCE,minSoundDistance*scale);
		alSourcef(id,AL_MAX_DISTANCE,maxSoundDistance*scale);
		alSourcef(id,AL_ROLLOFF_FACTOR,1.0f);
	}
	@property Buffer buffer(){ ALint bid; alGetSourcei(id,AL_BUFFER,&bid); return Buffer(bid); }
	@property void buffer(Buffer buffer){ alSourcei(id,AL_BUFFER,buffer.id); }
	void play(){ alSourcePlay(id); }
	void pause(){ alSourcePause(id); }
	void stop(){ alSourceStop(id); }
	void release(){ if(device&&alIsSource(id)){ alDeleteSources(1,&id); id=-1; } } // TODO: do this better?
}

// Highest pitch that the OpenAL implementation supports, at least 2 (OpenAL 1.1 requires no more, and the wrap_oal.dll of Creative
// refuses more), not more than what is needed for replays.
float maxPitch(){
	static float result=0.0f;
	if(result) return result;
	auto source=makeSource();
	if(!source.valid) return 2.0f;
	scope(exit) source.release();
	foreach(pitch;[8.0f,4.0f]){
		alGetError();
		source.pitch=pitch;
		if(alGetError()==AL_NO_ERROR) return result=pitch;
	}
	return result=2.0f;
}

Source makeSource(){
	Source source;
	if(!device) return source;
	alGetError(); // (clears an earlier error)
	alGenSources(1,&source.id);
	if(alGetError()!=AL_NO_ERROR) return Source.init;
	source.pitch=1.0f;
	source.gain=1.0f;
	source.position=Vector3f(0.0f,0.0f,0.0f);
	source.velocity=Vector3f(0.0f,0.0f,0.0f);
	source.looping=false;
	source.setDistances(1.0f);
	return source;
}

// Music: the file is decoded in chunks of one second while it plays. It can also be played backwards (replays), then the chunks are
// read from the end to the start. Decoders have length (in frames, <= 0: not known), seek and decode (which returns the number of
// frames that were read, 0 at the end).
private mixin template Streaming(Sample,ALenum format){
	ALuint[4] buffer;
	enum channels=2;
	enum sampleRate=44100;
	enum chunkFrames=sampleRate; // one second of playback
	enum frameSize=channels*Sample.sizeof;
	Source source;
	private bool reversed=false;
	private long position=0; // where the next chunk starts (backwards: ends)
	private static struct Chunk{ long position; int frames; } // (position as above)
	private Chunk[buffer.length+1] queued; // oldest first
	private int numQueued=0;

	private void create(){
		alGenBuffers(buffer.length,buffer.ptr);
		source=makeSource();
	}
	private bool read(ALuint buffer,bool finish){
		Sample[chunkFrames*channels] data=void;
		int frames=0;
		bool finished=false;
		if(reversed&&position<=0){
			if(finish) finished=true;
			else position=length;
		}
		auto start=position;
		if(!reversed){
			frames=decode(data[]);
			position+=frames;
			if(!frames){
				if(finish) finished=true;
				else{
					seek(0);
					position=0;
				}
			}
		}else if(!finished){
			position=max(0L,start-chunkFrames);
			int decodeUpTo(int needed){
				int result=0;
				while(result<needed){
					auto n=decode(data[result*channels..needed*channels]);
					if(!n) break;
					result+=n;
				}
				return result;
			}
			// (a part of an MP3 file can need data of the ones before it: without them, each chunk could begin with an error)
			auto leadIn=cast(int)min(position,10*1152L);
			seek(position-leadIn);
			decodeUpTo(leadIn);
			frames=decodeUpTo(cast(int)(start-position));
			reverseFrames(data[0..frames*channels],channels);
		}
		queued[numQueued++]=Chunk(start,frames);
		alBufferData(buffer,format,data.ptr,cast(int)(frames*frameSize),sampleRate);
		return finished;
	}
	private void initialize(){
		numQueued=0;
		foreach(i;0..buffer.length) read(buffer[i],false);
		alSourceQueueBuffers(source.id,buffer.length,buffer.ptr);
	}
	private void unqueueAll(){ // (the source is stopped)
		ALint numBuffers;
		alGetSourcei(source.id,AL_BUFFERS_QUEUED,&numBuffers);
		for(ALuint dummy;numBuffers>0;numBuffers--)
			alSourceUnqueueBuffers(source.id,1,&dummy);
		numQueued=0;
	}
	bool feed(bool finish=false){
		if(!loaded) return true; // no file loaded: behave as if finished
		ALint processed;
		alGetSourcei(source.id,AL_BUFFERS_PROCESSED,&processed);
		foreach(_;0..processed){
			ALuint current;
			alSourceUnqueueBuffers(source.id,1,&current);
			foreach(i;1..numQueued) queued[i-1]=queued[i];
			if(numQueued) numQueued--;
			auto finished=read(current,finish);
			alSourceQueueBuffers(source.id,1,&current);
			if(finished) return true;
		}
		return false;
	}
	void play(){
		source.play();
	}
	void pause(){
		source.pause();
	}
	void stop(){
		source.stop();
		rewind();
	}
	void rewind(){ // (backwards: to the end)
		if(!loaded) return; // no file loaded
		unqueueAll();
		position=reversed?length:0;
		if(!reversed) seek(0);
		initialize();
	}
	// changes the direction, the music goes on from where it is
	void setReversed(bool reversed){
		if(this.reversed==reversed||!loaded||reversed&&length<=0) return;
		if(!source.isPlaying){
			this.reversed=reversed;
			rewind();
			return;
		}
		auto offset=cast(long)(source.offset*sampleRate), current=0L;
		foreach(ref chunk;queued[0..numQueued]){
			if(!chunk.frames) continue;
			auto played=min(offset,cast(long)chunk.frames);
			current=this.reversed?chunk.position-played:chunk.position+played;
			if(offset<chunk.frames) break;
			offset-=chunk.frames;
		}
		source.stop();
		unqueueAll();
		this.reversed=reversed;
		position=max(0L,min(current,length));
		if(!reversed) seek(position);
		initialize();
		source.play();
	}
}

version(SacEngineMPG123){
struct MP3{
	mixin Streaming!(short,AL_FORMAT_STEREO16);
	mpg123_handle* handle;
	private @property bool loaded(){ return !!handle; }
	this(string filename){
		create();
		int err;
		handle=mpg123_new(null,&err);
		if(!handle) return;
		mpg123_format_none(handle);
		mpg123_format(handle,sampleRate,channels,mpg123_enc_enum.MPG123_ENC_SIGNED_16);
		import std.string:toStringz;
		if(mpg123_open(handle,filename.toStringz)!=MPG123_OK){ // e.g. missing file
			mpg123_delete(handle);
			handle=null;
			return;
		}
		initialize();
	}
	private long length_=-1;
	private @property long length(){
		if(length_==-1){
			auto current=mpg123_seek(handle,0,SEEK_CUR);
			length_=max(0L,cast(long)mpg123_seek(handle,0,SEEK_END));
			mpg123_seek(handle,current,SEEK_SET);
		}
		return length_;
	}
	private void seek(long frame){ mpg123_seek(handle,cast(typeof(mpg123_seek(handle,0,0)))frame,SEEK_SET); }
	private int decode(scope short[] data){
		size_t done;
		enum newFormat=-11; // MPG123_NEW_FORMAT (the first call, without any data)
		while(mpg123_read(handle,cast(ubyte*)data.ptr,data.length*short.sizeof,&done)==newFormat&&!done){}
		return cast(int)(done/frameSize);
	}
	void release(){
		if(!handle) return;
		alDeleteBuffers(buffer.length,buffer.ptr);
		source.release();
		mpg123_close(handle);
		mpg123_delete(handle);
		handle=null;
	}
	~this(){ release(); }
}
}else version(SacEngineAudioFormats){
struct MP3{
	mixin Streaming!(float,AL_FORMAT_STEREO_FLOAT32);
	AudioStream stream;
	private bool loaded=false;
	this(string filename){
		create();
		stream.openFromFile(filename);
		if(stream.isError||stream.getNumChannels()!=channels){ // e.g. missing file
			import std.stdio: stderr;
			stderr.writeln("warning: cannot play the music file '",filename,"'");
			return;
		}
		initialize();
		loaded=true;
	}
	private @property long length(){ return stream.getLengthInFrames(); }
	private void seek(long frame){ stream.seekPosition(cast(int)frame); }
	private int decode(scope float[] data){ return cast(int)stream.readSamplesFloat(data); }
	void release(){
		if(!loaded) return;
		alDeleteBuffers(buffer.length,buffer.ptr);
		source.release();
		destroy(stream);
		loaded=false;
	}
	~this(){ release(); }
}
}else static assert(0,"no mp3 library selected");


void testAudio(){
	auto sample=loadSAMP("extracted/sounds/SFX_.WAD!/ambi.FLDR/afir.SAMP");
	auto buffer=makeBuffer(sample);
	auto source=makeSource();
	source.looping=true;
	source.buffer=buffer;
	source.play();
	scope(exit){
		source.release();
		buffer.release();
	}
	auto mp3=MP3("extracted/music/stratos_normal.mp3");
	mp3.play();
	while(true){
		import core.thread;
		mp3.feed();
		Thread.sleep(dur!"msecs"(500));
	}
}
