// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// The moving tunnel behind the original's menus (Sacrifice.exe, object 0x4f3f70: init 0x4bb710, tick 0x4bba80,
// drawing 0x4bbcf0). The view flies through a tube of 33 rings with 60 sides each, textured with TXTR:tunl
// (MAIN.WAD!/titl.FLDR). The tube follows a path of sine bends, its radius drifts, rings flicker and get darker
// with distance, a brighter pulse travels towards the viewer and the view slowly rolls about the tube's axis.
// The original advances the tunnel once per 60 Hz tick while a menu screen other than logo, lprg, opts, igam and
// loby is shown (0x40fb60).

module menutunnel;

import std.math: sin, cos, tan, abs, trunc, copysign, PI;
import std.algorithm: min, max, clamp;

struct MenuTunnel{
	enum numRings=33; // (+0x5d)
	enum numSides=60; // (+0x61)
	enum length=100.0; // distance from the first to the last ring (+0x4d..+0x55)
	enum ringGap=length/(numRings-1);
	enum maxTicksPerFrame=12; // (catching up after a stall)

	private enum tau=6.28318; // (the original's 2π, 0x4bf840)
	private enum double quarterTurn=PI/2; // (0x3ff921f9f01b866e)

	static struct Bend{ // path of the tube (0x4bc0e0), sampled by 0x4bc8e0
		int numBendRings=MenuTunnel.numRings; // length of the bend, in rings
		double t=0.0; // position along the bend, in rings
		double phase=0.0;
		double amplitude=0.0;
		double x=0.0,z=0.0; // start
		double[3] at(double s)const{
			auto offset=(sin(3.14159/numBendRings*s+phase)-sin(phase))*amplitude;
			return [x,s/(MenuTunnel.numRings-1)*length,z+offset];
		}
	}
	static struct Ring{
		Bend bend; // bend at the time the ring was placed
		double t=0.0; // position along the bend
		double y=0.0; // position along the tunnel axis
		double x=0.0,z=0.0;
		double radius=4.0;
		double phase=0.0; // phase of the rim's ripple
		float brightness=0.5f;
		float[3] color=[1.0f,1.0f,1.0f];
	}

	bool initialized=false;
	Ring[numRings] rings;
	Bend bend;
	double scroll=0.0; // (+0x75) the view moves 0.12 per tick
	double radius=4.0, radiusSpeed=0.0, radiusAcceleration=0.0; // (+0x99,+0x9d,+0xa5)
	double roll=0.0, rollSpeed=0.0, rollAcceleration=0.0; // (+0xc5,+0xd1,+0xd9)
	double ringPhase=0.0; // (+0x2c5)
	double ripplePhase=0.0; // (+0x2dd)
	double textureV=0.0; // texture row of the first ring (+0x7d)
	int pulse=-1; // ring index of the bright pulse (+0x2e5)
	float pulseBrightness=0.0f; // (+0x2e9)
	double[numSides+1] ripple;
	private uint seed=1;
	private uint jitterSeed=1;
	private float tickTime=0.0f;

	// MSVCRT rand() (the original uses the C library's generator)
	private int random(){
		seed=seed*214013+2531011;
		return seed>>16&0x7fff;
	}
	private int jitterRandom(){ // (drawing has its own sequence, so that the tunnel's motion does not depend on the frame rate)
		jitterSeed=jitterSeed*214013+2531011;
		return jitterSeed>>16&0x7fff;
	}

	void initialize(){ // 0x4bb710
		this=MenuTunnel.init;
		foreach(i;0..numSides+1)
			ripple[i]=(sin(double(i)/numSides*tau)+1.0)*3.14159;
		foreach(i,ref ring;rings){
			ring.t=i;
			ring.y=i*ringGap;
		}
		startBend();
		initialized=true;
	}

	private void startBend(){ // 0x4bc0e0: 24 to 60 rings long, amplitude 24 to 48, bending the other way than the last one
		Bend next;
		next.numBendRings=cast(int)(random()/32768.0*36.0+24.0);
		next.amplitude=(random()/32768.0+1.0)*24.0;
		next.phase=bend.phase==quarterTurn?-quarterTurn:quarterTurn;
		next.x=rings[$-1].x;
		next.z=rings[$-1].z;
		bend=next;
	}

	private void placeRing(ref Ring ring,ref const Ring previous){ // 0x4bc250
		auto at=bend.at(bend.t);
		ring.x=at[0];
		ring.z=at[2];
		ring.radius=radius;
		ring.t=bend.t;
		ring.phase=ringPhase;
		ring.bend=bend;
		if(abs(pulse-(numRings-1))>=10){
			ring.brightness=clamp(cast(float)((random()-0x4063)*1.9073486328125e-06+previous.brightness),0.3f,0.8f);
		}else if(pulse<numRings-1){
			ring.brightness=previous.brightness-(previous.brightness-pulseBrightness)*0.5f;
		}else if(pulse==numRings-1){
			ring.brightness=1.0f;
		}else ring.brightness=(1.0f-previous.brightness)*0.5f+previous.brightness;
		foreach(k;0..3)
			ring.color[k]=clamp(cast(float)((random()-0x4063)*9.5367431640625e-07+previous.color[k]),0.6f,1.4f);
	}

	private void updateRadius(){ // 0x4bc460: radius between 3 and 6
		radiusAcceleration=clamp(radiusAcceleration+(random()-0x4000)*6.103515625e-05*0.0005,-0.005,0.005);
		radiusSpeed+=radiusAcceleration;
		if(abs(radiusSpeed)>0.05){
			radiusSpeed=copysign(0.05,radiusSpeed);
			radiusAcceleration=0.0;
		}
		radius=clamp(radius+radiusSpeed,3.0,6.0);
	}

	private void updateRoll(){ // 0x4bc5a0
		enum maxAcceleration=0.003067958984375, maxSpeed=0.0122718359375;
		rollAcceleration=clamp(rollAcceleration+(random()-0x4000)*6.103515625e-05*2.3968429565429687e-05,-maxAcceleration,maxAcceleration);
		rollSpeed+=rollAcceleration;
		if(abs(rollSpeed)>maxSpeed){
			rollSpeed=copysign(maxSpeed,rollSpeed);
			rollAcceleration=0.0;
		}
		roll+=rollSpeed;
		if(roll>=tau) roll-=tau;
		else if(roll<=-tau) roll+=tau;
	}

	void tick(){ // 0x4bba80
		if(!initialized) initialize();
		ripplePhase-=0.03;
		if(ripplePhase<0.0) ripplePhase+=tau;
		scroll-=0.12;
		while(rings[0].y-rings[1].y>=scroll){ // the view passed a ring: rings move one place towards the view, a new one is placed at the far end
			scroll+=rings[1].y-rings[0].y;
			foreach(i;0..numRings-1){
				auto y=rings[i].y;
				rings[i]=rings[i+1];
				rings[i].y=y;
			}
			placeRing(rings[$-1],rings[$-2]);
			bend.t+=1.0;
			if(bend.numBendRings<bend.t) startBend();
			// 0x4bc820
			ringPhase+=0.785398;
			if(ringPhase>=tau) ringPhase-=tau;
			if(pulse>=-10) --pulse;
			else if(random()<0x1000){
				pulse=numRings+10;
				pulseBrightness=rings[$-1].brightness;
			}
			updateRadius();
			// 0x4bc8a0: the texture moves with the rings
			textureV+=0.125;
			if(textureV>=1.0) textureV-=1.0;
		}
		updateRoll();
	}

	void advance(float seconds){
		tickTime+=max(seconds,0.0f)*60.0f;
		auto ticks=cast(int)tickTime;
		tickTime-=ticks;
		foreach(_;0..min(ticks,maxTicksPerFrame)) tick();
	}

	// view-space vertices of all rings for the given screen size (0x4bbcf0, 0x4bc950)
	static struct Vertex{
		float[3] position; // x right, y up, z towards the viewer (OpenGL convention)
		float[2] texcoord;
		ubyte[4] color;
	}
	enum numVertices=numRings*(numSides+1);
	enum numFaces=2*(numRings-1)*numSides;
	static int vertexIndex(int ring,int side){ return ring*(numSides+1)+side; }
	// faces from the far end towards the viewer, so that nearer walls are drawn over farther ones
	static void fillIndices(uint[3][] indices)in{
		assert(indices.length==numFaces);
	}do{
		int f=0;
		for(int i=numRings-2;i>=0;i--){
			foreach(k;0..numSides){
				uint a=vertexIndex(i,k+1), b=vertexIndex(i+1,k+1), c=vertexIndex(i,k), d=vertexIndex(i+1,k);
				indices[f++]=[a,b,c];
				indices[f++]=[b,d,c];
			}
		}
	}
	// the view: the eye follows ring 1 and looks at ring 5; the horizontal half-angle of the view is 45° (RENDERWINDOW)
	static float[2] viewTangents(int width,int height){
		auto aspect=cast(double)height/width;
		auto halfAngle=PI/4.0*min(1.0,0.75/aspect);
		auto tanWidth=tan(halfAngle);
		return [cast(float)tanWidth,cast(float)(tanWidth*aspect)];
	}
	void fillVertices(Vertex[] vertices)in{
		assert(vertices.length==numVertices);
	}do{
		if(!initialized) initialize();
		auto fraction=scroll/-ringGap;
		auto cosRoll=cos(roll), sinRoll=sin(roll);
		double[3] turn(double x,double y,double z){ return [cosRoll*x+sinRoll*z,y,-sinRoll*x+cosRoll*z]; }
		double[3] pointOn(ref Ring ring){
			auto at=ring.bend.at(ring.t+fraction);
			return turn(at[0],ring.y-scroll,at[2]);
		}
		static double[3] sub(double[3] a,double[3] b){ return [a[0]-b[0],a[1]-b[1],a[2]-b[2]]; }
		static double dot(double[3] a,double[3] b){ return a[0]*b[0]+a[1]*b[1]+a[2]*b[2]; }
		static double[3] cross(double[3] a,double[3] b){ return [a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]]; }
		static double[3] normalize(double[3] a){
			auto l=dot(a,a)^^0.5;
			return l>0.0?[a[0]/l,a[1]/l,a[2]/l]:a;
		}
		auto eye=pointOn(rings[1]), target=pointOn(rings[5]);
		auto forward=normalize(sub(target,eye));
		auto right=normalize(cross([0.0,0.0,1.0],forward));
		auto up=cross(forward,right);
		foreach(i,ref ring;rings){
			auto level=trunc((numRings-cast(int)i)*ring.brightness/cast(double)numRings*255.0);
			ubyte[4] color=255;
			foreach(k;0..3) color[k]=cast(ubyte)min(255,cast(int)(level*ring.color[k]));
			auto jitter=max(0,10-abs(pulse-cast(int)i));
			auto v=cast(float)(textureV+i*0.125);
			foreach(k;0..numSides+1){
				auto index=vertexIndex(cast(int)i,k);
				auto vertex=&vertices[index];
				if(k==numSides){
					vertex.position=vertices[vertexIndex(cast(int)i,0)].position;
				}else{
					auto angle=k*(tau/numSides);
					auto wobble=sin(ripple[k]+ring.phase+ripplePhase)*0.08*ring.radius;
					if(jitter) wobble+=(jitterRandom()-0x4000)*6.103515625e-05*jitter*0.01;
					auto reach=ring.radius+wobble;
					auto world=turn(cos(angle)*reach+ring.x,ring.y,sin(angle)*reach+ring.z);
					auto d=sub(world,eye);
					vertex.position=[cast(float)dot(d,right),cast(float)dot(d,up),-cast(float)dot(d,forward)];
				}
				vertex.texcoord=[cast(float)k/numSides,v];
				vertex.color=color;
			}
		}
	}
}

// OpenGL drawing (texture × vertex colour, opaque, no culling: material flags 0x8010001 in the original)
import dagon.core.ownership: Owner;
import dagon.graphics.materials.generic: GenericMaterial, GLSLMaterialBackend;
import dagon.graphics.rc: RenderingContext;
import dagon.graphics.texture: Texture;
import derelict.opengl;

final class MenuTunnelRenderer: GLSLMaterialBackend{
	private enum vertexShader=q{
		#version 330 core
		precision highp float;
		uniform mat4 projectionMatrix;
		layout (location = 0) in vec3 va_Vertex;
		layout (location = 1) in vec2 va_Texcoord;
		layout (location = 2) in vec4 va_Color;
		out vec2 texCoord;
		out vec4 vertexColor;
		void main(){
			texCoord = va_Texcoord;
			vertexColor = va_Color;
			gl_Position = projectionMatrix * vec4(va_Vertex, 1.0);
		}
	};
	private enum fragmentShader=q{
		#version 330 core
		precision highp float;
		uniform sampler2D diffuseTexture;
		in vec2 texCoord;
		in vec4 vertexColor;
		out vec4 frag_color;
		void main(){
			frag_color = vec4(texture(diffuseTexture, texCoord).rgb * vertexColor.rgb, 1.0);
		}
	};
	override string vertexShaderSrc(){ return vertexShader; }
	override string fragmentShaderSrc(){ return fragmentShader; }

	private GLint projectionMatrixLoc, diffuseTextureLoc;
	private GLuint vao, vbo, ebo;
	private MenuTunnel.Vertex[] vertices;

	this(Owner owner){
		super(owner);
		projectionMatrixLoc=glGetUniformLocation(shaderProgram,"projectionMatrix");
		diffuseTextureLoc=glGetUniformLocation(shaderProgram,"diffuseTexture");
		vertices=new MenuTunnel.Vertex[](MenuTunnel.numVertices);
		auto indices=new uint[3][](MenuTunnel.numFaces);
		MenuTunnel.fillIndices(indices);
		GLint oldVAO;
		glGetIntegerv(GL_VERTEX_ARRAY_BINDING,&oldVAO);
		glGenVertexArrays(1,&vao);
		glBindVertexArray(vao);
		glGenBuffers(1,&vbo);
		glBindBuffer(GL_ARRAY_BUFFER,vbo);
		glBufferData(GL_ARRAY_BUFFER,vertices.length*MenuTunnel.Vertex.sizeof,null,GL_STREAM_DRAW);
		enum stride=cast(GLsizei)MenuTunnel.Vertex.sizeof;
		glEnableVertexAttribArray(0);
		glVertexAttribPointer(0,3,GL_FLOAT,GL_FALSE,stride,cast(void*)MenuTunnel.Vertex.position.offsetof);
		glEnableVertexAttribArray(1);
		glVertexAttribPointer(1,2,GL_FLOAT,GL_FALSE,stride,cast(void*)MenuTunnel.Vertex.texcoord.offsetof);
		glEnableVertexAttribArray(2);
		glVertexAttribPointer(2,4,GL_UNSIGNED_BYTE,GL_TRUE,stride,cast(void*)MenuTunnel.Vertex.color.offsetof);
		glGenBuffers(1,&ebo);
		glBindBuffer(GL_ELEMENT_ARRAY_BUFFER,ebo);
		glBufferData(GL_ELEMENT_ARRAY_BUFFER,indices.length*uint.sizeof*3,indices.ptr,GL_STATIC_DRAW);
		glBindVertexArray(oldVAO);
		glBindBuffer(GL_ARRAY_BUFFER,0);
	}
	~this(){
		if(ebo) glDeleteBuffers(1,&ebo);
		if(vbo) glDeleteBuffers(1,&vbo);
		if(vao) glDeleteVertexArrays(1,&vao);
	}
	override void bind(GenericMaterial material,RenderingContext* rc){}
	override void unbind(GenericMaterial material,RenderingContext* rc){}

	// draws the tunnel over the current viewport
	void draw(ref MenuTunnel tunnel,Texture texture){
		GLint[4] viewport;
		glGetIntegerv(GL_VIEWPORT,viewport.ptr);
		auto width=viewport[2], height=viewport[3];
		if(width<=0||height<=0||!texture) return;
		tunnel.fillVertices(vertices);
		auto tangents=MenuTunnel.viewTangents(width,height);
		enum near=0.05f, far=200.0f;
		float[16] projection=0.0f; // (column-major)
		projection[0]=1.0f/tangents[0];
		projection[5]=1.0f/tangents[1];
		projection[10]=(far+near)/(near-far);
		projection[11]=-1.0f;
		projection[14]=2.0f*far*near/(near-far);
		GLint program, oldVAO, activeTexture, oldTexture;
		glGetIntegerv(GL_CURRENT_PROGRAM,&program);
		glGetIntegerv(GL_VERTEX_ARRAY_BINDING,&oldVAO);
		glGetIntegerv(GL_ACTIVE_TEXTURE,&activeTexture);
		glActiveTexture(GL_TEXTURE0);
		glGetIntegerv(GL_TEXTURE_BINDING_2D,&oldTexture);
		auto depthTest=glIsEnabled(GL_DEPTH_TEST), cull=glIsEnabled(GL_CULL_FACE), blend=glIsEnabledi(GL_BLEND,0);
		GLboolean depthWrite;
		glGetBooleanv(GL_DEPTH_WRITEMASK,&depthWrite);
		glDisable(GL_DEPTH_TEST);
		glDepthMask(GL_FALSE);
		glDisable(GL_CULL_FACE);
		glDisablei(GL_BLEND,0);
		glUseProgram(shaderProgram);
		glUniformMatrix4fv(projectionMatrixLoc,1,GL_FALSE,projection.ptr);
		glUniform1i(diffuseTextureLoc,0);
		texture.bind();
		glBindVertexArray(vao);
		glBindBuffer(GL_ARRAY_BUFFER,vbo);
		glBufferData(GL_ARRAY_BUFFER,vertices.length*MenuTunnel.Vertex.sizeof,null,GL_STREAM_DRAW);
		glBufferSubData(GL_ARRAY_BUFFER,0,vertices.length*MenuTunnel.Vertex.sizeof,vertices.ptr);
		glDrawElements(GL_TRIANGLES,cast(GLsizei)(MenuTunnel.numFaces*3),GL_UNSIGNED_INT,null);
		glBindBuffer(GL_ARRAY_BUFFER,0);
		glBindVertexArray(oldVAO);
		if(depthTest) glEnable(GL_DEPTH_TEST);
		glDepthMask(depthWrite);
		if(cull) glEnable(GL_CULL_FACE);
		if(blend) glEnablei(GL_BLEND,0);
		glBindTexture(GL_TEXTURE_2D,oldTexture);
		glActiveTexture(activeTexture);
		glUseProgram(program);
	}
}
