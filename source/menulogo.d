// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// The waving "sacrifice" logo of the original's main menu (Sacrifice.exe, handler of the canvas `logo` in the form
// `titl`: 0x40f500, drawing 0x40f170). The canvas (512x128) is a grid of 16x10 quads textured with TXTR:LOGO
// (MAIN.WAD!/titl.FLDR, 256x256: the left half of the logo is the top half of the texture, the right half the
// bottom half). Every grid point has a phase; the points move up and down by 40·0.08·sin(t+phase), i.e. by up to
// 3.2 units. The phases of a column start random and drift slowly, all points of a column by the same amount.

module menulogo;

import std.math: sin;

struct MenuLogo{
	enum numColumns=16, numRows=10; // quads (0x40f170: columns while <16, rows while <10)
	enum maxTicksPerFrame=12; // (catching up after a stall)

	private enum tau=6.28318; // (the original's 2π, 0x4bf840)

	bool initialized=false;
	double[numColumns+1][numRows+1] phases; // (0x4dc308, 17 doubles per row)
	double time=0.0; // (0x4dc8f0)
	private uint seed=1;
	private float tickTime=0.0f;

	// MSVCRT rand() (the original uses the C library's generator, shared with other code)
	private int random(){
		seed=seed*214013+2531011;
		return seed>>16&0x7fff;
	}

	// event 1 of the canvas (the form is opened): 0x40f54a. (The flag at 0x4dc8ec that would skip this is never set.)
	void initialize(){
		auto keepSeed=seed;
		this=MenuLogo.init;
		seed=keepSeed;
		foreach(i;0..numColumns+1){
			double phase=random()/32768.0*tau;
			foreach(j;0..numRows+1){
				phase+=random()/32768.0-0.25;
				phases[j][i]=phase;
			}
		}
		initialized=true;
	}

	// event 3 of the canvas, once per 60 Hz tick: 0x40f61d
	void tick(){
		if(!initialized) initialize();
		time+=0.016;
		if(time>=tau) time-=tau;
		foreach(i;0..numColumns+1){
			auto delta=random()/32768.0*0.01-0.005;
			foreach(j;0..numRows+1) phases[j][i]+=delta;
		}
	}

	void advance(float seconds){
		if(!initialized) initialize();
		tickTime+=seconds;
		int ticks=0;
		while(tickTime>=1.0f/60.0f){
			tickTime-=1.0f/60.0f;
			if(++ticks>maxTicksPerFrame){ tickTime=0.0f; break; }
			tick();
		}
	}

	// vertical displacement of a grid point, in units of the canvas (0x40f245: 40·0.08·sin(t+phase))
	float offset(int i,int j)const{
		return cast(float)(40.0*0.08*sin(time+phases[j][i]));
	}

	// grid of the canvas: four vertices per quad (the texture is split between columns 7 and 8),
	// vertex k of quad (i,j) is corner (i+(k&1),j+(k>>1))
	enum numVertices=4*numColumns*numRows;
	enum numFaces=2*numColumns*numRows;
	static int quadIndex(int i,int j){ return i+numColumns*j; }
	// texture coordinates of a corner of quad (i,j): columns 0-7 use the top half, 8-15 the bottom half
	static float[2] texcoord(int i,int j,int corner){
		int ci=i+(corner&1), cj=j+(corner>>1);
		auto half=i>=numColumns/2;
		return [(ci-(half?numColumns/2:0))*(1.0f/(numColumns/2)),(half?0.5f:0.0f)+cj*0.05f];
	}
}
