// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Textures with a transparent color (widgets): the transparent parts are cut out. The transparent color must not be visible
// where the texture is filtered, so transparent pixels get the color of their surroundings, and the edge is where the
// filtered alpha is one half.
module cutout;

import dlib.image: SuperImage, PixelFormat;
import derelict.opengl;
import std.algorithm: max, min, sort;

enum cutoutThreshold=0.5f; // (as in the shaders of WidgetBackend and WidgetShadowBackend in dagon)

private struct Level{
	int width,height;
	float[4][] pixels; // (alpha between 0 and 1)
	ref float[4] opIndex(int x,int y){ return pixels[y*width+x]; }
}

// half the size, the colors weighted with alpha
private Level nextLevel(ref Level level){
	auto next=Level(max(1,level.width/2),max(1,level.height/2));
	next.pixels=new float[4][](next.width*next.height);
	foreach(y;0..next.height) foreach(x;0..next.width){
		float[4] sum=0.0f;
		foreach(dy;0..2) foreach(dx;0..2){
			auto pixel=level[min(2*x+dx,level.width-1),min(2*y+dy,level.height-1)];
			foreach(c;0..3) sum[c]+=pixel[3]*pixel[c];
			sum[3]+=pixel[3];
		}
		if(sum[3]>0.0f) foreach(c;0..3) sum[c]/=sum[3];
		sum[3]*=0.25f;
		next[x,y]=sum;
	}
	return next;
}

// transparent pixels: the average color of the visible neighbors (the texture repeats), otherwise the one of the next level
private void fillTransparent(ref Level level,Level* next){
	auto filled=level.pixels.dup;
	foreach(y;0..level.height) foreach(x;0..level.width){
		if(level[x,y][3]>0.0f) continue;
		float[4] sum=0.0f;
		foreach(dy;-1..2) foreach(dx;-1..2){
			auto pixel=level[(x+dx+level.width)%level.width,(y+dy+level.height)%level.height];
			foreach(c;0..3) sum[c]+=pixel[3]*pixel[c];
			sum[3]+=pixel[3];
		}
		if(sum[3]>0.0f) foreach(c;0..3) filled[y*level.width+x][c]=sum[c]/sum[3];
		else if(next) filled[y*level.width+x][0..3]=(*next)[min(x/2,next.width-1),min(y/2,next.height-1)][0..3];
	}
	level.pixels=filled;
}

private float visiblePart(ref Level level,float threshold){
	size_t visible=0;
	foreach(ref pixel;level.pixels) visible+=pixel[3]>=threshold;
	return float(visible)/level.pixels.length;
}

// factor for alpha, so the same part of the texture remains visible (otherwise, e.g., leaves become thinner with the distance)
private float alphaFactor(ref Level level,float visible){
	auto alphas=new float[](level.pixels.length);
	foreach(i,ref alpha;alphas) alpha=level.pixels[i][3];
	alphas.sort!"a>b";
	auto count=max(1,cast(size_t)(visible*alphas.length+0.5f));
	auto threshold=alphas[min(count,alphas.length)-1];
	return threshold>0.0f?cutoutThreshold/threshold:1.0f;
}

private ubyte toUbyte(float value){ return cast(ubyte)(max(0.0f,min(value,255.0f))+0.5f); }

private void store(ref Level level,float factor,ubyte[] data){
	foreach(i,ref pixel;level.pixels){
		foreach(c;0..3) data[4*i+c]=toUbyte(pixel[c]);
		data[4*i+3]=toUbyte(255.0f*min(1.0f,factor*pixel[3]));
	}
}

// the levels of a texture (each half the size of the previous one); null: the image has no transparent parts
ubyte[][] cutoutLevels(SuperImage image){
	if(!image||image.pixelFormat!=PixelFormat.RGBA8) return null;
	enum minSize=4; // smaller levels have no shape
	auto data=image.data;
	auto base=Level(image.width,image.height);
	base.pixels=new float[4][](base.width*base.height);
	bool transparent=false;
	foreach(i,ref pixel;base.pixels){
		foreach(c;0..3) pixel[c]=data[4*i+c];
		pixel[3]=data[4*i+3]/255.0f;
		transparent|=data[4*i+3]==0;
	}
	if(!transparent) return null;
	auto levels=[base];
	while(min(levels[$-1].width,levels[$-1].height)/2>=minSize) levels~=nextLevel(levels[$-1]);
	auto visible=visiblePart(levels[0],cutoutThreshold);
	auto result=new ubyte[][](levels.length);
	foreach_reverse(i,ref level;levels){
		auto factor=i==0?1.0f:alphaFactor(level,visible);
		fillTransparent(level,i+1<levels.length?&levels[i+1]:null);
		result[i]=new ubyte[](4*level.pixels.length);
		store(level,factor,result[i]);
	}
	return result;
}

// replaces the levels of a texture that was created from the image
void uploadCutoutLevels(GLuint texture,SuperImage image){
	auto levels=cutoutLevels(image);
	if(!levels.length) return;
	glBindTexture(GL_TEXTURE_2D,texture);
	glPixelStorei(GL_UNPACK_ALIGNMENT,1);
	foreach(i,level;levels)
		glTexImage2D(GL_TEXTURE_2D,cast(int)i,GL_RGBA8,max(1,image.width>>i),max(1,image.height>>i),0,GL_RGBA,GL_UNSIGNED_BYTE,level.ptr);
	glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAX_LEVEL,cast(int)levels.length-1);
	glBindTexture(GL_TEXTURE_2D,0);
}
