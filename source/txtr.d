// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import util,assets;
import dlib.image,dlib.image.color;
import std.stdio, std.string, std.range, std.algorithm, std.path, std.exception;
import std.conv: text;

SuperImage loadTXTR(string filename){
	int numFrames,frameWidth,frameHeight;
	return loadTXTR(filename,numFrames,frameWidth,frameHeight);
}

SuperImage loadTXTR(string filename,out int numFrames,out int frameWidth,out int frameHeight){
	filename=fixPath(filename);
	enforce(filename.endsWith(".TXTR")||filename.endsWith(".ICON"),text("not a TXTR or ICON file: ",filename));
	auto base = filename.endsWith(".TXTR") ? filename[0..$-".TXTR".length] : filename[0..$-".ICON".length];
	enforce(base.length>=4,text("texture filename has no 4-character tag: ",filename));
	char[4] tag;
	import std.utf:byChar;
	copy(base[$-4..$].byChar.retro,tag[].byChar);
	if(tag in textureReplacementsSloppy) return textureReplacementsSloppy[tag];
	if(replacementPath(base) in textureReplacements) return textureReplacements[replacementPath(base)];
	auto txt=readFile(filename);
	enforce(txt.length>=36,text("TXTR '",filename,"' header too small: expected at least 36 bytes, got ",txt.length));
	auto width=parseLE(txt[0..4]);
	txt=txt[4..$];
	auto height=parseLE(txt[0..4]);
	txt=txt[4..$];
	auto tmp=txt[0..4].dup;
	txt=txt[4..$];
	reverse(tmp);
	bool grayscale=false;
	string pal=cast(string)tmp.idup;
	auto hasAlphaColor=!!(txt[0]&4);
	auto hasExplicitAlpha=!!(txt[2]&1);
	ubyte[3] alphaColor=[txt[6],txt[5],txt[4]];
	txt=txt[8..$];
	numFrames=cast(int)parseLE(txt[0..4]);
	frameWidth=cast(int)parseLE(txt[4..8]);
	frameHeight=cast(int)parseLE(txt[8..12]);
	txt=txt[16..$]; // TODO: what is txt[12..16] ?
	enforce(width>0&&height>0&&width<=32768&&height<=32768,text("TXTR '",filename,"' has invalid dimensions ",width,"x",height));
	size_t numPixels=cast(size_t)width*height;
	ubyte[] alphaChannel;
	if(hasExplicitAlpha){
		enforce(txt.length==2*numPixels,text("TXTR '",filename,"' pixel data size mismatch (",width,"x",height," with alpha needs ",2*numPixels," bytes, got ",txt.length,")"));
		alphaChannel=txt[numPixels..2*numPixels];
		txt=txt[0..numPixels];
	}
	enforce(txt.length==numPixels,text("TXTR '",filename,"' pixel data size mismatch (expected ",numPixels," bytes, got ",txt.length,")"));
	ubyte[] palt;
	if(pal.toLower()=="gray"){
		grayscale=true;
	}else{
		auto palFile=buildPath(dirName(filename), pal~".PALT");
		palt=inFile(filename,readFile(palFile));
		enforce(palt.length>=8+3*256,text("palette '",palFile,"' for TXTR '",filename,"' is too small (",palt.length," bytes)"));
		palt=palt[8..8+3*256]; // header bytes (TODO: figure out what they mean)
	}
	auto channels=3+(hasAlphaColor||hasExplicitAlpha);
	auto img=image(width, height, channels);
	auto data=img.data;
	static foreach(schannels;3..5){
		if(channels==schannels){
			foreach(i;0..data.length/schannels){
				auto ccol=txt[i];
				ubyte[3] tcol;
				if(grayscale) tcol=[ccol,ccol,ccol];
				else tcol=[palt[3*ccol+0],palt[3*ccol+1],palt[3*ccol+2]];
				data[schannels*i..schannels*i+3]=tcol[];
				static if(schannels==4){
					if(!(hasAlphaColor&&tcol==alphaColor))
						data[schannels*i+3]=alphaChannel.length?alphaChannel[i]:255;
				}
			}
			goto Lend;
		}
	}
Lend:;
	return img;
}
