// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import util;
version(WebAssembly){}else import std.mmfile;
import std.stdio, std.zlib, std.algorithm, std.path, std.conv;
import std.string, std.exception;

class WadManager{
	version(WebAssembly){}else MmFile[] wads;
	ubyte[][string] files;
	string[][char[4]] byExt;
	private void toFile(alias filenameCallback,T...)(ubyte[] data,string name,T args){
		files[name]=data;
		byExt[name[$-4..$][0..4]]~=name;
		static if(!is(typeof(filenameCallback)==int))
			filenameCallback(data,name,args);
	}
	void indexWADs(string dataDir){
		import std.file:dirEntries,SpanMode;
		import std.uni: icmp;
		foreach(string wad;dirEntries(dataDir,SpanMode.depth)){
			if(icmp(wad.extension,".wad")!=0) continue; // (*.WAD on some discs)
			enforce(wad.startsWith(dataDir));
			auto directory=buildPath("extracted",relativePath(absolutePath(wad[0..$-".wad".length]),absolutePath(dataDir)));
			auto folder=relativePath(absolutePath(wad),absolutePath(dataDir)).pathSplitter.front;
			auto name=wad.baseName;
			bool isLanguage=["lang_","langp3_","sfx_","gfx_"].any!(prefix=>name.length>prefix.length&&icmp(name[0..prefix.length],prefix)==0);
			bool required=!isLanguage&&(folder==name||icmp(folder,"local")==0);
			try indexWAD(wad,directory);
			catch(Exception e){
				if(required) throw e;
				stderr.writeln("\nwarning: ",e.msg); // (it can be one of several languages)
			}
			write(".");
			stdout.flush();
		}
		writeln();
	}
	void indexWAD(alias filenameCallback=0,alias dataCallback=0,bool memoryMap=true,T...)(string wadPath,string dirPath,T args){
		version(WebAssembly) enum useMmFile=false; // (no mmap)
		else enum useMmFile=memoryMap;
		static if(useMmFile){
			auto wad=new MmFile(wadPath);
			wads~=wad;
			auto input=cast(ubyte[])wad[];
		}else{
			static import file=std.file;
			auto input=cast(ubyte[])file.read(wadPath);
		}
		enforce(input.length>=20,text("WAD '",wadPath,"' is too small for a 20-byte header (",input.length," bytes)"));
		enforce(input[0..4]==cast(ubyte[])"WAD>",text("file '",wadPath,"' is not a valid WAD archive (bad magic)"));
		static if(!is(typeof(dataCallback)==int))
			dataCallback(input,args);
		auto infoOff=parseLE(input[4..8]);
		auto infoSize=parseLE(input[8..12]);
		auto unknown1=parseLE(input[12..16]);
		auto unknown2=parseLE(input[16..20]);
		size_t infoOffset=infoOff;
		enforce(infoOffset>=20&&infoOffset<=input.length,text("WAD '",wadPath,"' has invalid directory offset ",infoOff," (file size ",input.length,")"));
		ubyte[] info;
		try info=cast(ubyte[])uncompress(input[infoOffset..$]);
		catch(Exception e) enforce(0,text("failed to decompress directory of WAD '",wadPath,"': ",e.msg));
		int[string][string] names;
		Stack!size_t dirSiz;
		string odir=dirPath;
		size_t offset=20, entryIndex=0;
		while(info.length){
			enforce(info.length>=28,text("truncated directory entry ",entryIndex," in WAD '",wadPath,"' (",info.length," bytes left, need 28)"));
			auto tmp=info.eat(4).dup;
			reverse(tmp);
			auto name=cast(string)tmp.idup;
			auto tmp2=info.eat(4).dup;
			reverse(tmp2);
			auto ext=cast(string)tmp2.idup;
			if(ext !in names) names[ext]=(int[string]).init;
			auto filename=buildPath(odir,normalizeFilename(name));
			auto zsize=parseLE(info.eat(4));
			auto size=parseLE(info.eat(4));
			auto subfiles=parseLE(info.eat(4));
			auto type=parseLE(info.eat(4));
			auto unknown=parseLE(info.eat(4));
			void checkDataRange(scope const(char)[] what,size_t sizeToRead){
				enforce(offset<=input.length&&sizeToRead<=input.length-offset,
					text("file '",what,"' in WAD '",wadPath,"' (entry ",entryIndex,") extends past end of archive: offset ",offset,", size ",sizeToRead,", archive size ",input.length));
			}
			auto kind=type<=2?type:subfiles!=0?1:zsize<size?2:0; // (other types occur, too)
			switch(kind){
				case 0: // uncompressed file
					enforce(subfiles==0,text("WAD '",wadPath,"' file '",filename,"' has unexpected subfile count ",subfiles));
					enforce(size==zsize,text("WAD '",wadPath,"' uncompressed file '",filename,"' has mismatched sizes ",zsize," and ",size));
					checkDataRange(filename,size);
					toFile!filenameCallback(input[offset..offset+size],text(filename,".",ext),args);
					offset+=size;
					break;
				case 2: // compressed file
					enforce(subfiles==0,text("WAD '",wadPath,"' compressed file '",filename,"' has unexpected subfile count ",subfiles));
					checkDataRange(filename,zsize);
					ubyte[] fileData;
					try fileData=zsize?cast(ubyte[])uncompress(input[offset..offset+zsize]):[];
					catch(Exception e) enforce(0,text("failed to decompress file '",filename,"' in WAD '",wadPath,"' (entry ",entryIndex,"): ",e.msg));
					toFile!filenameCallback(fileData,text(filename,".",ext),args);
					offset+=zsize;
					break;
				case 1: // folder
					if(!dirSiz.empty) --dirSiz.top; // (not 0, see below)
					odir=text(filename,".",ext);
					dirSiz.push(subfiles);
					break;
				default: assert(0);
			}
			if(type!=1&&subfiles==0){
				enforce(!dirSiz.empty,text("file '",filename,"' in WAD '",wadPath,"' (entry ",entryIndex,") is not in a folder"));
				--dirSiz.top;
			}
			while(!dirSiz.empty && dirSiz.top==0){
				dirSiz.pop;
				odir=dirName(odir);
			}
			++entryIndex;
		}
		enforce(dirSiz.empty,text("unclosed folders at end of WAD directory in '",wadPath,"' (corrupted directory)"));
	}
}
