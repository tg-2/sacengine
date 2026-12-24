// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// the colors that move behind the wizard in the original's menus (Game3d.dll: SetupPlasma 0x16026a60, Plasma 0x16026ae0, table
// 0x160268b0; used by Sacrifice.exe 0x4a4030): each color channel is the sum of two sine waves in x and two in y
module plasma;

struct PlasmaLayer{
	int[2] stepX, stepY, speedX, speedY; // (4096: a period)
	int time=0; // in ticks of 1/60 s
	void initialize(){
		import std.random: uniform;
		foreach(values;[&stepX,&stepY,&speedX,&speedY]) foreach(ref value;*values) value=uniform!"[]"(3,18);
		time=0;
	}
}
struct Plasma{
	enum size=256; // size of the original
	enum imageSize=128; // (every second pixel is enough for the size of the form)
	PlasmaLayer[3] layers; // red, green, blue
	bool initialized=false;
	private static immutable int[4096] sine=(){
		import std.math: sin, PI;
		int[4096] result;
		foreach(i,ref value;result) value=cast(int)((sin(i*(2.0*PI/4096))+1.0)*32768.0);
		return result;
	}();
	void initialize(){
		foreach(ref layer;layers) layer.initialize();
		initialized=true;
	}
	void advance(int ticks){ foreach(ref layer;layers) layer.time+=ticks; }
	void draw(scope ubyte[] rgba)in{
		assert(rgba.length==4*imageSize*imageSize);
	}do{
		enum step=size/imageSize;
		foreach(channel,ref layer;layers){
			int[imageSize] columns=void, rows=void;
			foreach(i;0..imageSize){
				int wave(int[2] steps,int[2] speeds){
					int result=0;
					foreach(k;0..2) result+=sine[(layer.time*speeds[k]+(step*i-size/2)*steps[k])&4095];
					return result;
				}
				columns[i]=wave(layer.stepX,layer.speedX);
				rows[i]=wave(layer.stepY,layer.speedY);
			}
			foreach(y;0..imageSize) foreach(x;0..imageSize){
				auto sum=columns[x]+rows[y]; // up to 4·65536
				rgba[4*(imageSize*y+x)+channel]=cast(ubyte)(sum>=4*65536?255:sum>>10);
			}
		}
		foreach(i;0..imageSize*imageSize) rgba[4*i+3]=255;
	}
}
