// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Encrypted connections between two programs that know each other by their public keys: a player and a dedicated server (see
// internet.d). The key of the player is its account on the server, there are no passwords.
// The handshake follows the pattern XX of the Noise protocol framework: both sides send a new key, the server and then the
// player send their permanent keys encrypted. Afterwards, everything is sent in records of at most maxRecord bytes.

import monocypher, network, util;
import std.stdio, std.exception, std.algorithm, std.array: appender;
import std.string: format, strip;
import std.conv: text, to;

alias Key=ubyte[32];

void randomBytes(scope ubyte[] data){ // (from the operating system)
	version(Windows){
		enforce(data.length<=uint.max&&SystemFunction036(data.ptr,cast(uint)data.length),"no random numbers available");
	}else version(WebAssembly){
		// WASI has no /dev/urandom; libc's arc4random uses the WASI random_get import (crypto.getRandomValues in web/wasi.js).
		arc4random_buf(data.ptr,data.length);
	}else{
		auto file=File("/dev/urandom","rb");
		file.setvbuf(null,_IONBF);
		enforce(file.rawRead(data).length==data.length,"no random numbers available");
	}
}
version(WebAssembly){
	private extern(C) void arc4random_buf(void* buf,size_t nbytes) @nogc nothrow;
}
version(Windows){
	pragma(lib,"advapi32");
	private extern(Windows) ubyte SystemFunction036(void* buffer,uint length); // (RtlGenRandom)
}

string keyToText(ref const Key key){
	auto result=appender!string;
	foreach(b;key) result~=format("%02x",b);
	return result.data;
}
Key keyFromText(const(char)[] text){
	text=text.strip;
	enforce(text.length==2*Key.length,"a key has 64 hexadecimal digits");
	Key key;
	foreach(i,ref b;key) b=text[2*i..2*i+2].to!ubyte(16);
	return key;
}

struct KeyPair{
	Key secretKey, publicKey;
	static KeyPair fromSecret(ref const Key secretKey){
		KeyPair keys;
		keys.secretKey=secretKey;
		x25519PublicKey(keys.publicKey,secretKey);
		return keys;
	}
	static KeyPair random(){
		Key secretKey;
		randomBytes(secretKey[]);
		scope(exit) wipe(secretKey);
		return fromSecret(secretKey);
	}
	// the file contains the secret key, whoever has it has the account. it is created if it does not exist
	static KeyPair fromFile(string filename){
		import std.file: exists, readText, setAttributes, rename;
		if(exists(filename)){
			Key secretKey;
			try secretKey=keyFromText(readText(filename));
			catch(Exception e) throw new Exception(text("cannot read the key in ",filename,": ",e.msg));
			return fromSecret(secretKey);
		}
		auto keys=random();
		auto temporary=filename~".new";
		{
			auto file=File(temporary,"w");
			version(Posix){version(WebAssembly){}else setAttributes(temporary,384);} // (0600: not readable by others; WASI has no chmod)
			file.writeln(keyToText(keys.secretKey));
		}
		rename(temporary,filename);
		return keys;
	}
}

// A player shows the host of a game that it has the secret key of its public key. The host sends the public key of a new key pair
// (the challenge), both sides know the secret that is shared by these two key pairs, and the player answers with a hash of it.
// This tells who the player is, the connection itself is not encrypted: a host could pass the challenge of another host on to a
// player who joins it at the same time.
Key identityProof(ref const Key secretKey,ref const Key otherPublicKey,ref const Key challenge,ref const Key publicKey){
	Key secret;
	scope(exit) wipe(secret);
	x25519(secret,secretKey,otherPublicKey);
	enforce(secret!=Key.init,"invalid key");
	Key proof;
	auto blake=Blake2b(Key.length);
	blake.update(cast(const(ubyte)[])"SacEngine player identity");
	blake.update(secret[]);
	blake.update(challenge[]);
	blake.update(publicKey[]);
	blake.finish(proof[]);
	return proof;
}

final class SecureConnection: ConnectionImpl{
	ConnectionImpl base;
	private immutable bool isServer;
	private KeyPair keys, ephemeral;
	Key remoteKey; // (known once the connection is established)
	bool delegate(ref const Key serverKey) acceptServer; // (player: decides before it sends its own key, null: every server)
	string error; // (why the connection has failed, if it is known)
	private enum State{ start, waiting, established, failed }
	private State state;
	private Key hash, chainingKey, remoteEphemeral;
	private AeadStream sending, receiving;
	private Array!ubyte incoming, plain, outgoing; // (from the index on: not processed yet)
	private size_t incomingIndex, plainIndex, outgoingIndex;
	private enum maxRecord=16384, recordHeader=2+16; // (size of the text, authentication code)
	private enum maxOutgoing=1<<18;
	private static immutable ubyte[8] magic=['S','a','c','S','r','v','1','\n'];
	private enum helloSize=magic.length+Key.length; // player: new key
	private enum answerSize=Key.length+Key.length+16+16; // server: new key, encrypted: permanent key, proof that it has the key
	private enum finishSize=Key.length+16+16; // player, encrypted: permanent key, proof that it has the key

	this(ConnectionImpl base,ref const KeyPair keys,bool isServer){
		this.base=base;
		this.keys=keys;
		this.isServer=isServer;
		base.detectClose=true;
		ephemeral=KeyPair.random();
		mixInto(hash,cast(const(ubyte)[])"SacEngine server connection");
		chainingKey=hash;
	}
	bool established(){ return state==State.established; }

	private static void mixInto(ref Key hash,scope const(ubyte)[] data){
		auto blake=Blake2b(Key.length);
		blake.update(hash[]);
		blake.update(data);
		blake.finish(hash[]);
	}
	// the following messages can only be read by someone who also knows this shared secret. false: invalid key
	private bool mixSecret(ref const Key secretKey,ref const Key publicKey,ref AeadStream stream){
		Key secret;
		scope(exit) wipe(secret);
		x25519(secret,secretKey,publicKey);
		if(secret==Key.init) return false;
		ubyte[64] derived;
		scope(exit) wipe(derived);
		auto blake=Blake2b(derived.length,chainingKey[]);
		blake.update(secret[]);
		blake.update(hash[]);
		blake.finish(derived[]);
		chainingKey=derived[0..32];
		stream=AeadStream(*cast(Key*)&derived[32]);
		return true;
	}
	private void sealInto(ref AeadStream stream,scope ubyte[] text,scope ubyte[] mac){
		ubyte[16] code;
		stream.write(text,code,hash[]);
		mac[]=code[];
		mixInto(hash,text);
		mixInto(hash,mac);
	}
	private bool open(ref AeadStream stream,scope ubyte[] text,scope const(ubyte)[] mac){
		Key next=hash;
		mixInto(next,text);
		mixInto(next,mac);
		ubyte[16] code=mac[0..16];
		if(!stream.read(text,code,hash[])) return false;
		hash=next;
		return true;
	}
	private void establish(){
		ubyte[64] derived;
		scope(exit) wipe(derived);
		auto blake=Blake2b(derived.length,chainingKey[]);
		blake.finish(derived[]);
		auto fromPlayer=AeadStream(*cast(Key*)&derived[0]), fromServer=AeadStream(*cast(Key*)&derived[32]);
		sending=isServer?fromServer:fromPlayer;
		receiving=isServer?fromPlayer:fromServer;
		wipe(chainingKey);
		wipe(ephemeral);
		wipe(keys);
		state=State.established;
	}
	private void fail(string error){
		this.error=error;
		state=State.failed;
		if(base.alive) base.close();
	}

	private void step(){
		if(state==State.failed) return;
		if(state==State.start){
			if(!isServer){
				outgoing~=magic.dup;
				outgoing~=ephemeral.publicKey[];
				mixInto(hash,ephemeral.publicKey[]);
			}
			state=State.waiting;
		}
		flush();
		receiveIncoming();
		while(state==State.waiting&&handshake()){}
		while(state==State.established&&readRecord()){}
		flush();
	}
	private static void compact(ref Array!ubyte buffer,ref size_t index){
		if(index==buffer.length){
			buffer.length=0;
			index=0;
		}else if(index>=65536&&2*index>=buffer.length){
			foreach(i;index..buffer.length) buffer[i-index]=buffer[i];
			buffer.length=buffer.length-index;
			index=0;
		}
	}
	private void flush(){
		while(outgoingIndex<outgoing.length&&base.alive){
			auto sent=base.trySend(outgoing.data[outgoingIndex..$]);
			if(sent<=0) break;
			outgoingIndex+=sent;
		}
		compact(outgoing,outgoingIndex);
	}
	private void receiveIncoming(){
		ubyte[maxRecord+recordHeader] buffer=void;
		while(incoming.length-incomingIndex<2*buffer.length&&plain.length-plainIndex<4*maxRecord){
			auto amount=base.alive?base.tryReceive(buffer[]):0;
			if(amount<=0) break;
			incoming~=buffer[0..cast(size_t)amount];
		}
	}
	private bool take(size_t amount,scope ubyte[] data){
		if(incoming.length-incomingIndex<amount) return false;
		data[]=incoming.data[incomingIndex..incomingIndex+amount];
		incomingIndex+=amount;
		compact(incoming,incomingIndex);
		return true;
	}
	private bool handshake(){ // returns whether there was a message
		AeadStream stream;
		scope(exit) wipe(stream);
		if(isServer&&remoteEphemeral==Key.init){
			auto present=min(incoming.length-incomingIndex,magic.length);
			if(incoming.data[incomingIndex..incomingIndex+present]!=magic[0..present]){
				fail("not a player of this version of the protocol");
				return false;
			}
			ubyte[helloSize] hello;
			if(!take(hello.length,hello[])) return false;
			remoteEphemeral=hello[magic.length..$];
			mixInto(hash,remoteEphemeral[]);
			ubyte[answerSize] answer;
			answer[0..32]=ephemeral.publicKey[];
			mixInto(hash,answer[0..32]);
			if(!mixSecret(ephemeral.secretKey,remoteEphemeral,stream)){ fail("invalid key"); return false; }
			answer[32..64]=keys.publicKey[];
			sealInto(stream,answer[32..64],answer[64..80]);
			if(!mixSecret(keys.secretKey,remoteEphemeral,stream)){ fail("invalid key"); return false; }
			sealInto(stream,null,answer[80..96]);
			outgoing~=answer[];
			receiving=stream; // (continues in the next message)
			return true;
		}
		if(isServer){
			ubyte[finishSize] finish;
			if(!take(finish.length,finish[])) return false;
			if(!open(receiving,finish[0..32],finish[32..48])){ fail("bad handshake"); return false; }
			remoteKey=finish[0..32];
			if(!mixSecret(ephemeral.secretKey,remoteKey,stream)||!open(stream,null,finish[48..64])){
				fail("bad handshake");
				return false;
			}
			establish();
			return true;
		}
		ubyte[answerSize] answer;
		if(!take(answer.length,answer[])) return false;
		remoteEphemeral=answer[0..32];
		mixInto(hash,remoteEphemeral[]);
		if(!mixSecret(ephemeral.secretKey,remoteEphemeral,stream)||!open(stream,answer[32..64],answer[64..80])){
			fail("bad handshake");
			return false;
		}
		remoteKey=answer[32..64];
		if(!mixSecret(ephemeral.secretKey,remoteKey,stream)||!open(stream,null,answer[80..96])){
			fail("bad handshake");
			return false;
		}
		if(acceptServer&&!acceptServer(remoteKey)){
			fail("this server has another key than before");
			return false;
		}
		ubyte[finishSize] finish;
		finish[0..32]=keys.publicKey[];
		sealInto(stream,finish[0..32],finish[32..48]);
		if(!mixSecret(keys.secretKey,remoteEphemeral,stream)){ fail("invalid key"); return false; }
		sealInto(stream,null,finish[48..64]);
		outgoing~=finish[];
		establish();
		return true;
	}
	private bool readRecord(){ // returns whether there was a record
		if(incoming.length-incomingIndex<recordHeader) return false;
		auto header=incoming.data[incomingIndex..incomingIndex+recordHeader];
		size_t size=header[0]|header[1]<<8;
		if(size>maxRecord){ fail("bad record"); return false; }
		if(incoming.length-incomingIndex<recordHeader+size) return false;
		ubyte[16] mac=header[2..18];
		auto text=incoming.data[incomingIndex+recordHeader..incomingIndex+recordHeader+size];
		if(!receiving.read(text,mac,header[0..2])){ fail("bad record"); return false; }
		plain~=text;
		incomingIndex+=recordHeader+size;
		compact(incoming,incomingIndex);
		return true;
	}

	override bool checkAlive(){
		if(plainIndex<plain.length) return true; // (what was sent before the connection was closed is still read)
		return state!=State.failed&&base.alive;
	}
	override protected long tryReceive(scope ubyte[] data){
		if(plainIndex==plain.length) step();
		auto amount=min(data.length,plain.length-plainIndex);
		data[0..amount]=plain.data[plainIndex..plainIndex+amount];
		plainIndex+=amount;
		compact(plain,plainIndex);
		return amount;
	}
	override protected long trySend(scope ubyte[] data){
		step();
		if(state!=State.established) return 0; // (sent once it is, see sendRemaining)
		long sent=0;
		while(data.length&&outgoing.length-outgoingIndex<maxOutgoing){
			auto size=min(data.length,maxRecord);
			ubyte[recordHeader] header;
			header[0]=cast(ubyte)size;
			header[1]=cast(ubyte)(size>>8);
			auto start=outgoing.length;
			outgoing~=header[];
			outgoing~=data[0..size];
			ubyte[16] mac;
			sending.write(outgoing.data[start+recordHeader..$],mac,header[0..2]);
			outgoing.data[start+2..start+recordHeader]=mac[];
			data=data[size..$];
			sent+=size;
			flush();
		}
		return sent;
	}
	override protected void closeImpl(){
		if(state==State.failed) return;
		flush();
		state=State.failed;
		if(base.alive) base.close();
	}
}
