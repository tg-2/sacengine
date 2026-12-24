// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// OpenGL drawing of rain, snow, ... (RAIN and SNOW, Game3d.dll 0x160449f0 and 0x16044f40): drops in a cube around the
// camera. The original moves each drop on the CPU and wraps it around at the faces of the cube. Here, the vertex shader
// computes the position of each drop from its number and the time, there is no data per drop.
// The mesh is static (va_Vertex: number of the drop, side, height).
module weatherbackend;

import dlib.math.vector;
import dagon.core.ownership: Owner;
import dagon.graphics.materials.shadeless: ShadelessColorBackend;
import derelict.opengl;

final class WeatherBackend: ShadelessColorBackend{
	private enum weatherVertexShader=q{
		#version 330 core
		precision highp float;
		precision highp int;

		layout (location = 0) in vec3 va_Vertex;
		layout (location = 2) in vec2 va_Texcoord;

		out vec2 texCoord;
		out vec4 vertexColor;

		uniform mat4 modelViewMatrix; // (origin: the camera)
		uniform mat4 projectionMatrix;

		uniform vec4 cube;    // position of the drops relative to the camera (without random movement), extent
		uniform vec4 drift;   // standard deviation of the random velocity, damping
		uniform vec3 drops;   // number of drops, number of drops that are completely visible, smallest number that is not drawn
		uniform vec2 size;    // half the width, height of the streaks of rain (0: sprite)
		uniform float time;

		float random(uint n){ // [0,1)
			n *= 0x9E3779B1u;
			n ^= n >> 15; n *= 0x85EBCA77u;
			n ^= n >> 13; n *= 0xC2B2AE3Du;
			n ^= n >> 16;
			return float(n >> 8) / 16777216.0;
		}
		// The random velocity in the original is v=(v+random)*damping in each tick. This has the same variance and nearly the
		// same spectrum: four waves whose frequencies are taken from quarters of the spectrum with equal power.
		float wander(uint seed){
			float result = 0.0;
			for(int i = 0; i < 4; i++){
				float quantile = 0.25 * (float(i) + 0.1 + 0.8 * random(seed + uint(2 * i)));
				float frequency = drift.w * tan(1.5707963 * quantile);
				result += sin(frequency * time + 6.2831853 * random(seed + uint(2 * i + 1))) / frequency;
			}
			return 0.70710678 * result;
		}

		void main(){
			int id = int(va_Vertex.x + 0.5);
			float opacity = clamp((drops.x - float(id)) / max(drops.x - drops.y, 1.0), 0.0, 1.0);
			texCoord = va_Texcoord;
			if(float(id) >= drops.z || opacity <= 0.0){
				vertexColor = vec4(0.0);
				gl_Position = vec4(2.0, 2.0, 2.0, 1.0); // (outside)
				return;
			}
			uint seed = uint(id) * 32u;
			vec3 position = cube.xyz + 2.0 * cube.w * vec3(random(seed), random(seed + 1u), random(seed + 2u));
			if(drift.w > 0.0) position += drift.xyz * vec3(wander(seed + 4u), wander(seed + 12u), wander(seed + 20u));
			position = mod(position, 2.0 * cube.w) - cube.w;
			float width = size.x * (0.8 + 0.4 * random(seed + 3u));
			vec4 corner;
			if(size.y > 0.0){
				// a triangle: the drop at the bottom, white and nearly transparent, and where it was 8 ticks before
				float top = 0.5 * va_Vertex.z + 0.5;
				position.z += size.y * top;
				corner = modelViewMatrix * vec4(position, 1.0);
				corner.x += width * va_Vertex.y * (1.0 - top);
				vertexColor = vec4(vec3(1.0 - 0.75 * top), 1.0 - top);
			}else{
				corner = modelViewMatrix * vec4(position, 1.0);
				corner.xy += width * va_Vertex.yz;
				vertexColor = vec4(1.0);
			}
			vertexColor.a *= opacity;
			gl_Position = projectionMatrix * corner;
		}
	};
	private enum weatherFragmentShader=q{
		#version 330 core
		precision highp float;

		uniform sampler2D diffuseTexture;
		uniform float alpha;
		uniform float energy;
		uniform vec4 information;
		uniform float silhouette; // the texture darkens the background (Zero, 1-SrcColor in the original)

		in vec2 texCoord;
		in vec4 vertexColor;

		layout(location = 0) out vec4 frag_color;
		layout(location = 1) out vec4 frag_luma;
		layout(location = 2) out vec4 frag_information;

		void main(){
			vec4 col = texture(diffuseTexture, texCoord);
			if(silhouette > 0.0) col = vec4(0.0, 0.0, 0.0, 1.0 - pow(1.0 - col.g, 2.2));
			col *= vertexColor;
			float opacity = col.a * alpha;
			if(opacity <= 0.0) discard;
			frag_color = vec4(pow(col.rgb, vec3(2.2)) * energy, opacity);
			frag_luma = vec4(energy * dot(col.rgb, vec3(0.27, 0.67, 0.06)), 0.0, 0.0, opacity);
			frag_information = information;
		}
	};
	override string vertexShaderSrc(){ return weatherVertexShader; }
	override string fragmentShaderSrc(){ return weatherFragmentShader; }

	private GLint cubeLoc, driftLoc, dropsLoc, sizeLoc, timeLoc, silhouetteLoc;
	this(Owner owner){
		super(owner);
		cubeLoc=glGetUniformLocation(shaderProgram,"cube");
		driftLoc=glGetUniformLocation(shaderProgram,"drift");
		dropsLoc=glGetUniformLocation(shaderProgram,"drops");
		sizeLoc=glGetUniformLocation(shaderProgram,"size");
		timeLoc=glGetUniformLocation(shaderProgram,"time");
		silhouetteLoc=glGetUniformLocation(shaderProgram,"silhouette");
	}
	// (the backend is bound)
	void setWeather(Vector3f offset,float extent,Vector4f drift,Vector3f drops,Vector2f size,float time,bool silhouette){
		glUniform4f(cubeLoc,offset.x,offset.y,offset.z,extent);
		glUniform4fv(driftLoc,1,drift.arrayof.ptr);
		glUniform3fv(dropsLoc,1,drops.arrayof.ptr);
		glUniform2fv(sizeLoc,1,size.arrayof.ptr);
		glUniform1f(timeLoc,time);
		glUniform1f(silhouetteLoc,silhouette?1.0f:0.0f);
	}
}
