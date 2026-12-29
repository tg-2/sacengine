// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import util,assets;
import dlib.core.stream,dlib.image,dlib.image.color;
import std.stdio, std.string, std.algorithm, std.path, std.exception, std.conv: text;

SuperImage loadSXTX(string filename,int chromaKey=-1){
	filename=fixPath(filename);
	enforce(filename.endsWith(".SXTX"),text("not an SXTX file: ",filename));
	auto base = filename[0..$-".SXTX".length];
	if(replacementPath(base) in textureReplacements) return textureReplacements[replacementPath(base)];
	auto raw=readFile(filename);
	enforce(raw.length>=18,text("SXTX '",filename,"' too small for TGA header (",raw.length," bytes)"));
	uint idLength=raw[0], colorMapType=raw[1], imageType=raw[2];
	uint width=raw[12]|(cast(uint)raw[13]<<8), height=raw[14]|(cast(uint)raw[15]<<8);
	uint bpp=raw[16];
	enforce(colorMapType==0&&(imageType==2||imageType==10),
		text("SXTX '",filename,"' has unsupported TGA type ",imageType," or color map type ",colorMapType," (only uncompressed/RLE RGB supported)"));
	enforce(bpp==24||bpp==32,text("SXTX '",filename,"' has unsupported bit depth ",bpp," (expected 24 or 32)"));
	enforce(width>0&&height>0&&width<=short.max&&height<=short.max,
		text("SXTX '",filename,"' has invalid dimensions ",width,"x",height));
	size_t channels=bpp/8;
	size_t imageBytes=cast(size_t)width*height*channels;
	size_t offset=18+idLength;
	enforce(offset<=raw.length,text("SXTX '",filename,"' truncated before pixel data (id length ",idLength,", file size ",raw.length,")"));
	if(imageType==2){
		enforce(imageBytes<=raw.length-offset,
			text("SXTX '",filename,"' truncated pixel data (need ",imageBytes," bytes, have ",raw.length-offset,")"));
	}else{
		size_t srcPos=offset, dstPos=0;
		while(dstPos<imageBytes){
			enforce(srcPos<raw.length,text("SXTX '",filename,"' truncated RLE packet stream at byte ",srcPos));
			ubyte packet=raw[srcPos++];
			size_t count=(packet&0x7f)+1;
			enforce(count*channels<=imageBytes-dstPos,
				text("SXTX '",filename,"' RLE packet overflows pixel buffer (packet count ",count," pixels at offset ",dstPos/channels,")"));
			size_t packetBytes=(packet&0x80)?channels:count*channels;
			enforce(packetBytes<=raw.length-srcPos,text("SXTX '",filename,"' truncated RLE packet at byte ",srcPos));
			srcPos+=packetBytes;
			dstPos+=count*channels;
		}
	}
	auto img=loadTGA(new ArrayStream(raw)); // (reads damaged files without noticing, or crashes: therefore the checks above)
	if(chromaKey<0) return img;
	auto nimg=image(img.width,img.height,4); // TODO: process data only once
	auto data=img.data,ndata=nimg.data;
	auto key=cast(uint)chromaKey&0xffffff;
	foreach(i;0..nimg.data.length/4){
		ndata[4*i..4*i+3]=data[channels*i..channels*i+3];
		auto rgb=(cast(uint)data[channels*i]<<16)|(cast(uint)data[channels*i+1]<<8)|data[channels*i+2];
		ndata[4*i+3]=rgb==key?0:255;
	}
	img.free();
	return nimg;
}
