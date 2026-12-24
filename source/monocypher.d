// The parts of Monocypher (https://monocypher.org) that encrypted connections need (see secure.d), translated to D:
// X25519, ChaCha20, Poly1305, BLAKE2b and the authenticated stream made of them.
//
// This file is dual-licensed, as the original: BSD-2-Clause or CC0-1.0.
// SPDX-License-Identifier: BSD-2-Clause OR CC0-1.0
//
// Copyright (c) 2017-2020, Loup Vaillant
// All rights reserved.
//
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are
// met:
//
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
//
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the
//    distribution.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
// "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
// LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
// A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
//

module monocypher;
import core.volatile: volatileLoad,volatileStore;
import std.algorithm: min;

@nogc nothrow:

private uint load32(scope const(ubyte)* s){ return s[0]|s[1]<<8|s[2]<<16|uint(s[3])<<24; }
private uint load24(scope const(ubyte)* s){ return s[0]|s[1]<<8|s[2]<<16; }
private ulong load64(scope const(ubyte)* s){ return load32(s)|ulong(load32(s+4))<<32; }
private void store32(scope ubyte* s,uint x){ foreach(i;0..4) s[i]=cast(ubyte)(x>>8*i); }
private void store64(scope ubyte* s,ulong x){ foreach(i;0..8) s[i]=cast(ubyte)(x>>8*i); }

// erase secrets (not removed by the optimizer)
void wipe(T)(ref T secret){
	auto bytes=cast(ubyte*)&secret;
	foreach(i;0..T.sizeof) volatileStore(bytes+i,cast(ubyte)0);
}

// comparison in constant time
bool equalSecret(size_t n)(ref const ubyte[n] a,ref const ubyte[n] b){
	uint difference=0;
	foreach(i;0..n) difference|=a[i]^b[i];
	return volatileLoad(&difference)==0;
}

// ChaCha20

private uint rotl(uint x,uint n){ return x<<n|x>>32-n; }
private void quarterRound(ref uint a,ref uint b,ref uint c,ref uint d){
	pragma(inline,true);
	a+=b; d=rotl(d^a,16);
	c+=d; b=rotl(b^c,12);
	a+=b; d=rotl(d^a,8);
	c+=d; b=rotl(b^c,7);
}
private void chachaRounds(ref uint[16] block){
	uint[16] t=block;
	foreach(i;0..10){ // 20 rounds, 2 rounds per loop.
		quarterRound(t[0],t[4],t[8],t[12]); // columns
		quarterRound(t[1],t[5],t[9],t[13]);
		quarterRound(t[2],t[6],t[10],t[14]);
		quarterRound(t[3],t[7],t[11],t[15]);
		quarterRound(t[0],t[5],t[10],t[15]); // diagonals
		quarterRound(t[1],t[6],t[11],t[12]);
		quarterRound(t[2],t[7],t[8],t[13]);
		quarterRound(t[3],t[4],t[9],t[14]);
	}
	block=t;
	wipe(t);
}
private void chachaInput(ref uint[16] input,ref const ubyte[32] key){
	static immutable uint[4] constant=[0x61707865,0x3320646e,0x79622d32,0x6b206574]; // "expand 32-byte k"
	input[0..4]=constant[];
	foreach(i;0..8) input[4+i]=load32(&key[4*i]);
}
// encrypts or decrypts data in place, returns the next counter
ulong chacha20(scope ubyte[] data,ref const ubyte[32] key,ref const ubyte[8] nonce,ulong counter){
	uint[16] input;
	chachaInput(input,key);
	input[14]=load32(&nonce[0]);
	input[15]=load32(&nonce[4]);
	uint[16] block;
	while(data.length){
		input[12]=cast(uint)counter;
		input[13]=cast(uint)(counter>>32);
		block=input;
		chachaRounds(block);
		foreach(i;0..16) block[i]+=input[i];
		if(data.length>=64){
			foreach(i;0..16) store32(&data[4*i],load32(&data[4*i])^block[i]);
			data=data[64..$];
		}else{
			foreach(i,ref b;data) b^=cast(ubyte)(block[i/4]>>8*(i%4));
			data=null;
		}
		counter++;
	}
	wipe(block);
	wipe(input);
	return counter;
}

// Poly1305

private struct Poly1305{
	@nogc nothrow:
	ubyte[16] c; // (incomplete block)
	size_t numC=0;
	uint[4] r, pad;
	uint[5] h;
	this(ref const ubyte[32] key){
		foreach(i;0..4){
			r[i]=load32(&key[4*i])&(i?0x0ffffffc:0x0fffffff);
			pad[i]=load32(&key[16+4*i]);
		}
	}
	// h=(h+block)*r
	private void block(scope const(ubyte)* data,uint end){
		immutable uint r0=r[0], r1=r[1], r2=r[2], r3=r[3];
		immutable uint rr0=(r0>>2)*5; // lose 2 bits...
		immutable uint rr1=(r1>>2)+r1, rr2=(r2>>2)+r2, rr3=(r3>>2)+r3; // (r>>2)*5
		immutable uint rr4=r0&3; // ...recover 2 bits
		// h + c, without carry propagation
		immutable ulong s0=ulong(h[0])+load32(data), s1=ulong(h[1])+load32(data+4);
		immutable ulong s2=ulong(h[2])+load32(data+8), s3=ulong(h[3])+load32(data+12);
		immutable uint s4=h[4]+end;
		// (h + c) * r, without carry propagation
		immutable ulong x0=s0*r0+s1*rr3+s2*rr2+s3*rr1+s4*rr0;
		immutable ulong x1=s0*r1+s1*r0+s2*rr3+s3*rr2+s4*rr1;
		immutable ulong x2=s0*r2+s1*r1+s2*r0+s3*rr3+s4*rr2;
		immutable ulong x3=s0*r3+s1*r2+s2*r1+s3*r0+s4*rr3;
		immutable uint x4=s4*rr4;
		// partial reduction modulo 2^130 - 5
		immutable uint u5=cast(uint)(x3>>32)+x4;
		immutable ulong u0=cast(uint)(u5>>2)*5+(x0&0xffffffff);
		immutable ulong u1=cast(uint)(u0>>32)+(x1&0xffffffff)+(x0>>32);
		immutable ulong u2=cast(uint)(u1>>32)+(x2&0xffffffff)+(x1>>32);
		immutable ulong u3=cast(uint)(u2>>32)+(x3&0xffffffff)+(x2>>32);
		h[0]=cast(uint)u0;
		h[1]=cast(uint)u1;
		h[2]=cast(uint)u2;
		h[3]=cast(uint)u3;
		h[4]=cast(uint)(u3>>32)+(u5&3);
	}
	void update(scope const(ubyte)[] data){
		while(data.length&&numC){
			c[numC++]=data[0];
			data=data[1..$];
			if(numC==16){
				block(c.ptr,1);
				numC=0;
			}
		}
		for(;data.length>=16;data=data[16..$]) block(data.ptr,1);
		foreach(b;data) c[numC++]=b;
	}
	void padBlock(){ // (with zeros)
		if(!numC) return;
		c[numC..$]=0;
		block(c.ptr,1);
		numC=0;
	}
	void finish(ref ubyte[16] mac){
		if(numC){
			c[numC]=1;
			c[numC+1..$]=0;
			block(c.ptr,0);
		}
		// Check if we should subtract 2^130-5 by performing the corresponding carry propagation.
		ulong carry=5;
		foreach(i;0..4){
			carry+=h[i];
			carry>>=32;
		}
		carry+=h[4];
		carry=(carry>>2)*5;
		foreach(i;0..4){
			carry+=ulong(h[i])+pad[i];
			store32(&mac[4*i],cast(uint)carry);
			carry>>=32;
		}
		wipe(this);
	}
}
void poly1305(ref ubyte[16] mac,scope const(ubyte)[] data,ref const ubyte[32] key){
	auto poly=Poly1305(key);
	poly.update(data);
	poly.finish(mac);
}

// BLAKE2b

private static immutable ulong[8] blakeIv=[
	0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1,
	0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179,
];
private static immutable ubyte[16][12] sigma=[
	[ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,11,12,13,14,15],
	[14,10, 4, 8, 9,15,13, 6, 1,12, 0, 2,11, 7, 5, 3],
	[11, 8,12, 0, 5, 2,15,13,10,14, 3, 6, 7, 1, 9, 4],
	[ 7, 9, 3, 1,13,12,11,14, 2, 6, 5,10, 4, 0,15, 8],
	[ 9, 0, 5, 7, 2, 4,10,15,14, 1,11,12, 6, 8, 3,13],
	[ 2,12, 6,10, 0,11, 8, 3, 4,13, 7, 5,15,14, 1, 9],
	[12, 5, 1,15,14,13, 4,10, 0, 7, 6, 3, 9, 2, 8,11],
	[13,11, 7,14,12, 1, 3, 9, 5, 0,15, 4, 8, 6, 2,10],
	[ 6,15,14, 9,11, 3, 0, 8,12, 2,13, 7, 1, 4,10, 5],
	[10, 2, 8, 4, 7, 6, 1, 5,15,11, 9,14, 3,12,13, 0],
	[ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,11,12,13,14,15],
	[14,10, 4, 8, 9,15,13, 6, 1,12, 0, 2,11, 7, 5, 3],
];
struct Blake2b{
	@nogc nothrow:
	private ulong[8] hash;
	private ulong offset=0; // (hashes less than 2^64 bytes)
	private ubyte[128] input;
	private size_t numInput=0, hashSize;
	this(size_t hashSize,scope const(ubyte)[] key=null)in{
		assert(0<hashSize&&hashSize<=64&&key.length<=64);
	}do{
		this.hashSize=hashSize;
		hash=blakeIv;
		hash[0]^=0x01010000^key.length<<8^hashSize;
		if(key.length){
			input[0..key.length]=key[];
			numInput=128;
		}
	}
	private void compress(bool last){
		static ulong rotr(ulong x,uint n){ return x>>n|x<<64-n; }
		offset+=numInput;
		ulong[16] m=void, v=void;
		foreach(i;0..16) m[i]=load64(&input[8*i]);
		v[0..8]=hash[];
		v[8..16]=blakeIv[];
		v[12]^=offset;
		if(last) v[14]=~v[14];
		void g(size_t a,size_t b,size_t c,size_t d,ulong x,ulong y){
			v[a]+=v[b]+x; v[d]=rotr(v[d]^v[a],32);
			v[c]+=v[d]; v[b]=rotr(v[b]^v[c],24);
			v[a]+=v[b]+y; v[d]=rotr(v[d]^v[a],16);
			v[c]+=v[d]; v[b]=rotr(v[b]^v[c],63);
		}
		foreach(ref s;sigma){
			g(0,4,8,12,m[s[0]],m[s[1]]);
			g(1,5,9,13,m[s[2]],m[s[3]]);
			g(2,6,10,14,m[s[4]],m[s[5]]);
			g(3,7,11,15,m[s[6]],m[s[7]]);
			g(0,5,10,15,m[s[8]],m[s[9]]);
			g(1,6,11,12,m[s[10]],m[s[11]]);
			g(2,7,8,13,m[s[12]],m[s[13]]);
			g(3,4,9,14,m[s[14]],m[s[15]]);
		}
		foreach(i;0..8) hash[i]^=v[i]^v[8+i];
		wipe(m);
		wipe(v);
	}
	void update(scope const(ubyte)[] data){
		while(data.length){
			if(numInput==128){ // (the last block is compressed in finish)
				compress(false);
				numInput=0;
			}
			auto amount=min(128-numInput,data.length);
			input[numInput..numInput+amount]=data[0..amount];
			numInput+=amount;
			data=data[amount..$];
		}
	}
	void finish(scope ubyte[] result)in{
		assert(result.length==hashSize);
	}do{
		input[numInput..$]=0;
		compress(true);
		foreach(i,ref b;result) b=cast(ubyte)(hash[i/8]>>8*(i%8));
		wipe(this);
	}
}

// Arithmetic modulo 2^255 - 19 (originally taken from SUPERCOP's ref10 implementation)

private alias Fe=int[10];
private Fe feAdd(ref const Fe f,ref const Fe g){ Fe h=void; foreach(i;0..10) h[i]=f[i]+g[i]; return h; }
private Fe feSub(ref const Fe f,ref const Fe g){ Fe h=void; foreach(i;0..10) h[i]=f[i]-g[i]; return h; }
private void feSwap(ref Fe f,ref Fe g,int b){ // (constant time)
	int mask=-b;
	mask=volatileLoad(cast(uint*)&mask);
	foreach(i;0..10){
		auto x=(f[i]^g[i])&mask;
		f[i]^=x;
		g[i]^=x;
	}
}
// see the original for the bounds
private enum feCarry=q{
	long c;
	c=(t0+(1L<<25))>>26; t0-=c*(1L<<26); t1+=c;
	c=(t4+(1L<<25))>>26; t4-=c*(1L<<26); t5+=c;
	c=(t1+(1L<<24))>>25; t1-=c*(1L<<25); t2+=c;
	c=(t5+(1L<<24))>>25; t5-=c*(1L<<25); t6+=c;
	c=(t2+(1L<<25))>>26; t2-=c*(1L<<26); t3+=c;
	c=(t6+(1L<<25))>>26; t6-=c*(1L<<26); t7+=c;
	c=(t3+(1L<<24))>>25; t3-=c*(1L<<25); t4+=c;
	c=(t7+(1L<<24))>>25; t7-=c*(1L<<25); t8+=c;
	c=(t4+(1L<<25))>>26; t4-=c*(1L<<26); t5+=c;
	c=(t8+(1L<<25))>>26; t8-=c*(1L<<26); t9+=c;
	c=(t9+(1L<<24))>>25; t9-=c*(1L<<25); t0+=c*19;
	c=(t0+(1L<<25))>>26; t0-=c*(1L<<26); t1+=c;
	Fe h=void;
	h[0]=cast(int)t0; h[1]=cast(int)t1; h[2]=cast(int)t2; h[3]=cast(int)t3; h[4]=cast(int)t4;
	h[5]=cast(int)t5; h[6]=cast(int)t6; h[7]=cast(int)t7; h[8]=cast(int)t8; h[9]=cast(int)t9;
	return h;
};
private Fe feFromBytes(ref const ubyte[32] s){
	long t0=load32(&s[0]);
	long t1=load24(&s[4])<<6;
	long t2=load24(&s[7])<<5;
	long t3=load24(&s[10])<<3;
	long t4=load24(&s[13])<<2;
	long t5=load32(&s[16]);
	long t6=load24(&s[20])<<7;
	long t7=load24(&s[23])<<5;
	long t8=load24(&s[26])<<4;
	long t9=(load24(&s[29])&0x7fffff)<<2;
	mixin(feCarry);
}
private void feToBytes(ref ubyte[32] s,ref const Fe h){
	Fe t=h;
	int q=(19*t[9]+(1<<24))>>25;
	foreach(i;0..5){
		q+=t[2*i]; q>>=26;
		q+=t[2*i+1]; q>>=25;
	}
	q*=19;
	foreach(i;0..5){
		t[2*i]+=q; q=t[2*i]>>26; t[2*i]-=q*(1<<26);
		t[2*i+1]+=q; q=t[2*i+1]>>25; t[2*i+1]-=q*(1<<25);
	}
	store32(&s[0],uint(t[0])|uint(t[1])<<26);
	store32(&s[4],uint(t[1])>>6|uint(t[2])<<19);
	store32(&s[8],uint(t[2])>>13|uint(t[3])<<13);
	store32(&s[12],uint(t[3])>>19|uint(t[4])<<6);
	store32(&s[16],uint(t[5])|uint(t[6])<<25);
	store32(&s[20],uint(t[6])>>7|uint(t[7])<<19);
	store32(&s[24],uint(t[7])>>13|uint(t[8])<<12);
	store32(&s[28],uint(t[8])>>20|uint(t[9])<<6);
	wipe(t);
}
private Fe feMulSmall(ref const Fe f,int g){
	long t0=f[0]*long(g), t1=f[1]*long(g), t2=f[2]*long(g), t3=f[3]*long(g), t4=f[4]*long(g);
	long t5=f[5]*long(g), t6=f[6]*long(g), t7=f[7]*long(g), t8=f[8]*long(g), t9=f[9]*long(g);
	mixin(feCarry);
}
private Fe feMul(ref const Fe f,ref const Fe g){
	int f0 = f[0]; int f1 = f[1]; int f2 = f[2]; int f3 = f[3]; int f4 = f[4];
	int f5 = f[5]; int f6 = f[6]; int f7 = f[7]; int f8 = f[8]; int f9 = f[9];
	int g0 = g[0]; int g1 = g[1]; int g2 = g[2]; int g3 = g[3]; int g4 = g[4];
	int g5 = g[5]; int g6 = g[6]; int g7 = g[7]; int g8 = g[8]; int g9 = g[9];
	int F1 = f1*2; int F3 = f3*2; int F5 = f5*2; int F7 = f7*2; int F9 = f9*2;
	int G1 = g1*19;  int G2 = g2*19;  int G3 = g3*19;
	int G4 = g4*19;  int G5 = g5*19;  int G6 = g6*19;
	int G7 = g7*19;  int G8 = g8*19;  int G9 = g9*19;

	long t0 = f0*cast(long)g0 + F1*cast(long)G9 + f2*cast(long)G8 + F3*cast(long)G7 + f4*cast(long)G6
	       + F5*cast(long)G5 + f6*cast(long)G4 + F7*cast(long)G3 + f8*cast(long)G2 + F9*cast(long)G1;
	long t1 = f0*cast(long)g1 + f1*cast(long)g0 + f2*cast(long)G9 + f3*cast(long)G8 + f4*cast(long)G7
	       + f5*cast(long)G6 + f6*cast(long)G5 + f7*cast(long)G4 + f8*cast(long)G3 + f9*cast(long)G2;
	long t2 = f0*cast(long)g2 + F1*cast(long)g1 + f2*cast(long)g0 + F3*cast(long)G9 + f4*cast(long)G8
	       + F5*cast(long)G7 + f6*cast(long)G6 + F7*cast(long)G5 + f8*cast(long)G4 + F9*cast(long)G3;
	long t3 = f0*cast(long)g3 + f1*cast(long)g2 + f2*cast(long)g1 + f3*cast(long)g0 + f4*cast(long)G9
	       + f5*cast(long)G8 + f6*cast(long)G7 + f7*cast(long)G6 + f8*cast(long)G5 + f9*cast(long)G4;
	long t4 = f0*cast(long)g4 + F1*cast(long)g3 + f2*cast(long)g2 + F3*cast(long)g1 + f4*cast(long)g0
	       + F5*cast(long)G9 + f6*cast(long)G8 + F7*cast(long)G7 + f8*cast(long)G6 + F9*cast(long)G5;
	long t5 = f0*cast(long)g5 + f1*cast(long)g4 + f2*cast(long)g3 + f3*cast(long)g2 + f4*cast(long)g1
	       + f5*cast(long)g0 + f6*cast(long)G9 + f7*cast(long)G8 + f8*cast(long)G7 + f9*cast(long)G6;
	long t6 = f0*cast(long)g6 + F1*cast(long)g5 + f2*cast(long)g4 + F3*cast(long)g3 + f4*cast(long)g2
	       + F5*cast(long)g1 + f6*cast(long)g0 + F7*cast(long)G9 + f8*cast(long)G8 + F9*cast(long)G7;
	long t7 = f0*cast(long)g7 + f1*cast(long)g6 + f2*cast(long)g5 + f3*cast(long)g4 + f4*cast(long)g3
	       + f5*cast(long)g2 + f6*cast(long)g1 + f7*cast(long)g0 + f8*cast(long)G9 + f9*cast(long)G8;
	long t8 = f0*cast(long)g8 + F1*cast(long)g7 + f2*cast(long)g6 + F3*cast(long)g5 + f4*cast(long)g4
	       + F5*cast(long)g3 + f6*cast(long)g2 + F7*cast(long)g1 + f8*cast(long)g0 + F9*cast(long)G9;
	long t9 = f0*cast(long)g9 + f1*cast(long)g8 + f2*cast(long)g7 + f3*cast(long)g6 + f4*cast(long)g5
	       + f5*cast(long)g4 + f6*cast(long)g3 + f7*cast(long)g2 + f8*cast(long)g1 + f9*cast(long)g0;

	
	mixin(feCarry);
}
private Fe feSq(ref const Fe f){
	int f0 = f[0]; int f1 = f[1]; int f2 = f[2]; int f3 = f[3]; int f4 = f[4];
	int f5 = f[5]; int f6 = f[6]; int f7 = f[7]; int f8 = f[8]; int f9 = f[9];
	int f0_2  = f0*2;   int f1_2  = f1*2;   int f2_2  = f2*2;   int f3_2 = f3*2;
	int f4_2  = f4*2;   int f5_2  = f5*2;   int f6_2  = f6*2;   int f7_2 = f7*2;
	int f5_38 = f5*38;  int f6_19 = f6*19;  int f7_38 = f7*38;
	int f8_19 = f8*19;  int f9_38 = f9*38;

	long t0 = f0  *cast(long)f0    + f1_2*cast(long)f9_38 + f2_2*cast(long)f8_19
	       + f3_2*cast(long)f7_38 + f4_2*cast(long)f6_19 + f5  *cast(long)f5_38;
	long t1 = f0_2*cast(long)f1    + f2  *cast(long)f9_38 + f3_2*cast(long)f8_19
	       + f4  *cast(long)f7_38 + f5_2*cast(long)f6_19;
	long t2 = f0_2*cast(long)f2    + f1_2*cast(long)f1    + f3_2*cast(long)f9_38
	       + f4_2*cast(long)f8_19 + f5_2*cast(long)f7_38 + f6  *cast(long)f6_19;
	long t3 = f0_2*cast(long)f3    + f1_2*cast(long)f2    + f4  *cast(long)f9_38
	       + f5_2*cast(long)f8_19 + f6  *cast(long)f7_38;
	long t4 = f0_2*cast(long)f4    + f1_2*cast(long)f3_2  + f2  *cast(long)f2
	       + f5_2*cast(long)f9_38 + f6_2*cast(long)f8_19 + f7  *cast(long)f7_38;
	long t5 = f0_2*cast(long)f5    + f1_2*cast(long)f4    + f2_2*cast(long)f3
	       + f6  *cast(long)f9_38 + f7_2*cast(long)f8_19;
	long t6 = f0_2*cast(long)f6    + f1_2*cast(long)f5_2  + f2_2*cast(long)f4
	       + f3_2*cast(long)f3    + f7_2*cast(long)f9_38 + f8  *cast(long)f8_19;
	long t7 = f0_2*cast(long)f7    + f1_2*cast(long)f6    + f2_2*cast(long)f5
	       + f3_2*cast(long)f4    + f8  *cast(long)f9_38;
	long t8 = f0_2*cast(long)f8    + f1_2*cast(long)f7_2  + f2_2*cast(long)f6
	       + f3_2*cast(long)f5_2  + f4  *cast(long)f4    + f9  *cast(long)f9_38;
	long t9 = f0_2*cast(long)f9    + f1_2*cast(long)f8    + f2_2*cast(long)f7
	       + f3_2*cast(long)f6    + f4  *cast(long)f5_2;

	
	mixin(feCarry);
}
private Fe feSqN(Fe f,int n){
	foreach(i;0..n) f=feSq(f);
	return f;
}
private Fe feInvert(ref const Fe z){ // z^(p-2)
	auto t0=feSq(z), t1=feSqN(t0,2);
	t1=feMul(z,t1);
	t0=feMul(t0,t1);
	auto t2=feSq(t0);
	t1=feMul(t1,t2);
	t2=feSqN(t1,5); t1=feMul(t2,t1);
	t2=feSqN(t1,10); t2=feMul(t2,t1);
	auto t3=feSqN(t2,20); t2=feMul(t3,t2);
	t2=feSqN(t2,10); t1=feMul(t2,t1);
	t2=feSqN(t1,50); t2=feMul(t2,t1);
	t3=feSqN(t2,100); t2=feMul(t3,t2);
	t2=feSqN(t2,50); t1=feMul(t2,t1);
	t1=feSqN(t1,5);
	return feMul(t1,t0);
}

// X25519: the secret that is shared by the owners of two keys (all zero if the public key is invalid)
void x25519(ref ubyte[32] shared_,ref const ubyte[32] secretKey,ref const ubyte[32] publicKey){
	ubyte[32] e=secretKey;
	e[0]&=248;
	e[31]&=127;
	e[31]|=64;
	// Montgomery ladder
	Fe x1=feFromBytes(publicKey), x2=0, z2=0, x3=x1, z3=0, t0, t1;
	x2[0]=z3[0]=1;
	int swap=0;
	foreach_reverse(pos;0..255){
		int b=e[pos/8]>>pos%8&1;
		swap^=b;
		feSwap(x2,x3,swap);
		feSwap(z2,z3,swap);
		swap=b;
		t0=feSub(x3,z3);
		t1=feSub(x2,z2);
		x2=feAdd(x2,z2);
		z2=feAdd(x3,z3);
		z3=feMul(t0,x2);
		z2=feMul(z2,t1);
		t0=feSq(t1);
		t1=feSq(x2);
		x3=feAdd(z3,z2);
		z2=feSub(z3,z2);
		x2=feMul(t1,t0);
		t1=feSub(t1,t0);
		z2=feSq(z2);
		z3=feMulSmall(t1,121666);
		x3=feSq(x3);
		t0=feAdd(t0,z3);
		z3=feMul(x1,z2);
		z2=feMul(t1,t0);
	}
	feSwap(x2,x3,swap);
	feSwap(z2,z3,swap);
	z2=feInvert(z2);
	x2=feMul(x2,z2);
	feToBytes(shared_,x2);
	wipe(e);
	wipe(x1); wipe(x2); wipe(z2); wipe(x3); wipe(z3); wipe(t0); wipe(t1);
}
void x25519PublicKey(ref ubyte[32] publicKey,ref const ubyte[32] secretKey){
	static immutable ubyte[32] basePoint=[9];
	x25519(publicKey,secretKey,basePoint);
}

// Authenticated encryption of a sequence of messages. The key changes with each message (crypto_aead_write, crypto_aead_read)
struct AeadStream{
	@nogc nothrow:
	private ubyte[32] key;
	private ubyte[8] nonce; // (each stream has its own key)
	this(ref const ubyte[32] key){ this.key=key; }
	private static void authenticate(ref ubyte[16] mac,ref const ubyte[32] authKey,scope const(ubyte)[] ad,scope const(ubyte)[] text){
		auto poly=Poly1305(authKey);
		poly.update(ad);
		poly.padBlock();
		poly.update(text);
		poly.padBlock();
		ubyte[16] sizes;
		store64(&sizes[0],ad.length);
		store64(&sizes[8],text.length);
		poly.update(sizes[]);
		poly.finish(mac);
	}
	// encrypts text in place
	void write(scope ubyte[] text,ref ubyte[16] mac,scope const(ubyte)[] ad=null){
		ubyte[64] keys; // (the last 32 bytes are the next key)
		chacha20(keys[],key,nonce,0);
		chacha20(text,key,nonce,1);
		authenticate(mac,keys[0..32],ad,text);
		key=keys[32..64];
		wipe(keys);
	}
	// decrypts text in place, returns false (and leaves everything as it is) if it was changed on its way
	bool read(scope ubyte[] text,ref const ubyte[16] mac,scope const(ubyte)[] ad=null){
		ubyte[64] keys;
		ubyte[16] expected;
		chacha20(keys[],key,nonce,0);
		authenticate(expected,keys[0..32],ad,text);
		bool ok=equalSecret(mac,expected);
		if(ok){
			chacha20(text,key,nonce,1);
			key=keys[32..64];
		}
		wipe(keys);
		wipe(expected);
		return ok;
	}
}
