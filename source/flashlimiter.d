// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Reduced flashing for photosensitive players (--reduce-flashing). The brightness of each part of the image can only rise
// slowly, whatever makes it brighter: lightning, explosions, flickering lights, ... Getting darker is not limited.
// A flash is a pair of opposing changes of at least 10% of the maximum brightness, and more than three of them within a second
// are dangerous (WCAG 2.3.1). With maxRise, a flash that lasts up to a quarter of a second stays below 10%.
// This also holds for each color channel, for saturated red. The interface is drawn later, so it is not changed.
// When the camera turns, the earlier brightness is looked up in the same direction, so turning is not limited.
module flashlimiter;

import core.time: MonoTime;
import dlib.math.matrix: Matrix4x4f, Matrix3x3f, matrix4x4to3x3;
import dagon.core.ownership: Owner;
import dagon.graphics.rc: RenderingContext;
import dagon.graphics.postproc: PostFilter;
import derelict.opengl;

final class FlashLimiter: PostFilter{
	enum maxRise=0.35f; // of the brightness (linear, 0 to 1) per second
	enum gridWidth=32, gridHeight=24; // (each cell is an average of the area around it: small parts of the image can flash)
	enum cutCosine=0.7f; // cosine of the angle between two frames (45 degrees) for which the camera did not turn, but jumped
	RenderingContext* rc3d; // of the game
	private Matrix3x3f lastRotation;
	private GLuint[2] framebuffers,textures; // red, green: allowed luminance and largest channel, blue, alpha: the same without the limit
	private int current=0;
	private GLuint gridProgram,vertexArray;
	private GLint colorLoc,previousLoc,riseLoc,turnLoc,focalLoc,gridLoc;
	private MonoTime lastTime;
	private bool active=false;

	this(Owner o){
		super(null,null,o);
		gridLoc=glGetUniformLocation(shaderProgram,"grid");
		gridProgram=createProgram(gridVertexShader,gridFragmentShader);
		colorLoc=glGetUniformLocation(gridProgram,"fbColor");
		previousLoc=glGetUniformLocation(gridProgram,"previous");
		riseLoc=glGetUniformLocation(gridProgram,"rise");
		turnLoc=glGetUniformLocation(gridProgram,"turn");
		focalLoc=glGetUniformLocation(gridProgram,"focal");
		glGenVertexArrays(1,&vertexArray);
		glGenTextures(2,textures.ptr);
		glGenFramebuffers(2,framebuffers.ptr);
		GLint savedFramebuffer;
		glGetIntegerv(GL_FRAMEBUFFER_BINDING,&savedFramebuffer);
		foreach(i;0..2){
			glBindTexture(GL_TEXTURE_2D,textures[i]);
			glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA16F,gridWidth,gridHeight,0,GL_RGBA,GL_FLOAT,null);
			glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_LINEAR);
			glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_LINEAR);
			glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_S,GL_CLAMP_TO_EDGE);
			glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_T,GL_CLAMP_TO_EDGE);
			glBindFramebuffer(GL_FRAMEBUFFER,framebuffers[i]);
			glFramebufferTexture2D(GL_FRAMEBUFFER,GL_COLOR_ATTACHMENT0,GL_TEXTURE_2D,textures[i],0);
		}
		glBindTexture(GL_TEXTURE_2D,0);
		glBindFramebuffer(GL_FRAMEBUFFER,savedFramebuffer);
	}
	~this(){
		glDeleteProgram(gridProgram);
		glDeleteVertexArrays(1,&vertexArray);
		glDeleteFramebuffers(2,framebuffers.ptr);
		glDeleteTextures(2,textures.ptr);
	}
	void reset(){ active=false; }

	private enum gridVertexShader=q{
		#version 330 core
		out vec2 texCoord;
		void main(){
			texCoord=vec2((gl_VertexID<<1)&2,gl_VertexID&2);
			gl_Position=vec4(2.0*texCoord-1.0,0.0,1.0);
		}
	};
	private enum gridFragmentShader=q{
		#version 330 core
		precision highp float;
		uniform sampler2D fbColor;
		uniform sampler2D previous;
		uniform float rise;
		uniform mat3 turn; // direction in the current view to direction in the previous view
		uniform vec2 focal;
		in vec2 texCoord;
		out vec4 frag_color;
		void main(){
			const int n=16;
			vec2 radius=2.0/vec2(textureSize(previous,0));
			vec3 sum=vec3(0.0);
			float weights=0.0;
			for(int j=0;j<n;j++) for(int i=0;i<n;i++){
				vec2 offset=2.0*(vec2(i,j)+0.5)/float(n)-1.0;
				float weight=(1.0-abs(offset.x))*(1.0-abs(offset.y));
				sum+=weight*pow(max(textureLod(fbColor,texCoord+offset*radius,0.0).rgb,vec3(0.0)),vec3(2.2));
				weights+=weight;
			}
			vec3 color=sum/weights;
			vec2 brightness=vec2(dot(color,vec3(0.2126,0.7152,0.0722)),max(color.r,max(color.g,color.b)));
			vec3 direction=turn*vec3((2.0*texCoord-1.0)/focal,-1.0);
			vec2 position=0.5*focal*direction.xy/max(-direction.z,1e-3)+0.5;
			vec2 allowed=brightness;
			if(position==clamp(position,0.0,1.0)) allowed=min(allowed,texture(previous,position).rg+rise);
			frag_color=vec4(allowed,brightness);
		}
	};
	override string fragmentShader(){
		return q{
			#version 330 core
			precision highp float;
			uniform sampler2D fbColor;
			uniform sampler2D grid;
			in vec2 texCoord;
			out vec4 frag_color;
			void main(){
				vec4 brightness=max(texture(grid,texCoord),vec4(1e-5));
				vec2 factor=brightness.rg/brightness.ba;
				frag_color=vec4(texture(fbColor,texCoord).rgb*pow(min(min(factor.x,factor.y),1.0),1.0/2.2),1.0);
			}
		};
	}
	override void bind(RenderingContext* rc){
		super.bind(rc);
		glActiveTexture(GL_TEXTURE1);
		glBindTexture(GL_TEXTURE_2D,textures[current]);
		glUniform1i(gridLoc,1);
		glActiveTexture(GL_TEXTURE0);
	}
	override void unbind(RenderingContext* rc){
		glActiveTexture(GL_TEXTURE1);
		glBindTexture(GL_TEXTURE_2D,0);
		super.unbind(rc);
	}
	override void render(RenderingContext* rc){
		updateGrid();
		super.render(rc);
	}
	private void updateGrid(){
		auto time=MonoTime.currTime;
		auto elapsed=1e-9f*(time-lastTime).total!"nsecs";
		lastTime=time;
		auto rise=active?maxRise*(elapsed<0.1f?elapsed:0.1f):1e4f; // (at first, there is no limit)
		active=true;
		auto rotation=rc3d?matrix4x4to3x3(rc3d.viewMatrix):Matrix3x3f.identity;
		auto turn=lastRotation*rotation.transposed; // (row 2: the direction of the camera)
		if(!(turn[2,2]>cutCosine)) turn=Matrix3x3f.identity;
		lastRotation=rotation;

		GLint savedFramebuffer;
		GLint[4] savedViewport;
		glGetIntegerv(GL_FRAMEBUFFER_BINDING,&savedFramebuffer);
		glGetIntegerv(GL_VIEWPORT,savedViewport.ptr);
		auto scissor=glIsEnabled(GL_SCISSOR_TEST), blend=glIsEnabled(GL_BLEND), depth=glIsEnabled(GL_DEPTH_TEST), cull=glIsEnabled(GL_CULL_FACE);
		if(scissor) glDisable(GL_SCISSOR_TEST);
		if(blend) glDisable(GL_BLEND);
		if(depth) glDisable(GL_DEPTH_TEST);
		if(cull) glDisable(GL_CULL_FACE);
		scope(exit){
			glBindFramebuffer(GL_FRAMEBUFFER,savedFramebuffer);
			glViewport(savedViewport[0],savedViewport[1],savedViewport[2],savedViewport[3]);
			if(scissor) glEnable(GL_SCISSOR_TEST);
			if(blend) glEnable(GL_BLEND);
			if(depth) glEnable(GL_DEPTH_TEST);
			if(cull) glEnable(GL_CULL_FACE);
		}
		glBindFramebuffer(GL_FRAMEBUFFER,framebuffers[1-current]);
		glViewport(0,0,gridWidth,gridHeight);
		glUseProgram(gridProgram);
		glActiveTexture(GL_TEXTURE1);
		glBindTexture(GL_TEXTURE_2D,textures[current]);
		glActiveTexture(GL_TEXTURE0);
		glBindTexture(GL_TEXTURE_2D,inputBuffer.colorTexture);
		glUniform1i(colorLoc,0);
		glUniform1i(previousLoc,1);
		glUniform1f(riseLoc,rise);
		glUniformMatrix3fv(turnLoc,1,GL_FALSE,turn.arrayof.ptr);
		glUniform2f(focalLoc,rc3d?rc3d.projectionMatrix[0,0]:1.0f,rc3d?rc3d.projectionMatrix[1,1]:1.0f);
		glBindVertexArray(vertexArray);
		glDrawArrays(GL_TRIANGLES,0,3);
		glBindVertexArray(0);
		glActiveTexture(GL_TEXTURE1);
		glBindTexture(GL_TEXTURE_2D,0);
		glActiveTexture(GL_TEXTURE0);
		glBindTexture(GL_TEXTURE_2D,0);
		glUseProgram(0);
		current=1-current;
	}
}

private GLuint createProgram(string vertexSource,string fragmentSource){
	auto program=glCreateProgram();
	void attach(GLenum type,string source){
		import std.stdio: stderr;
		auto shader=glCreateShader(type);
		const(char)* data=source.ptr;
		auto length=cast(GLint)source.length;
		glShaderSource(shader,1,&data,&length);
		glCompileShader(shader);
		GLint success;
		glGetShaderiv(shader,GL_COMPILE_STATUS,&success);
		if(!success){
			char[1000] message=void;
			GLint size;
			glGetShaderInfoLog(shader,cast(GLint)message.length,&size,message.ptr);
			stderr.writeln("flash limiter: ",message[0..size]);
		}
		glAttachShader(program,shader);
		glDeleteShader(shader);
	}
	attach(GL_VERTEX_SHADER,vertexSource);
	attach(GL_FRAGMENT_SHADER,fragmentSource);
	glLinkProgram(program);
	return program;
}
