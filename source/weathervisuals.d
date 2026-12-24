// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Drawing of the weather (weather.d) and its effect on the sky and the fog. This does not change the state of the game.
module weathervisuals;

import dlib.math.vector, dlib.math.quaternion, dlib.image.color;
import std.algorithm: min, max;
import std.math: fmod, pow;
import state, weather, txtr, sacobject: SacSky;

struct WeatherVisuals(B){
	enum maxDrops=512; // (at most twice as many as the original draws in front of the camera)
	enum rainStreakFrames=8; // (length of the streaks, 0x1604a678)
	// The original blends the rain with an opacity of 32/255 in gamma space. This looks similar after tone mapping.
	enum rainOpacity=0.5f*32.0f/255.0f;
	B.Material[WeatherType.max+1] materials;
	B.Mesh mesh;
	static immutable string[WeatherType.max+1] textures=[ // tags in the table at 0x160572c0
		WeatherType.rain:    null,
		WeatherType.snow:    "extracted/main/MAIN.WAD!/envi.FLDR/snow.TXTR",
		WeatherType.hail:    "extracted/main/MAIN.WAD!/envi.FLDR/hail.TXTR",
		WeatherType.cinders: "extracted/charlie/Bloo.WAD!/Pyro.FLDR/txtr.FLDR/embr.TXTR",
		WeatherType.ash:     "extracted/main/MAIN.WAD!/envi.FLDR/ash_.TXTR",
		WeatherType.insects: "extracted/Daniel/DanC.WAD!/char.FLDR/swm1.TXTR",
	];
	static B.Mesh createMesh(){
		auto mesh=B.makeMesh(4*maxDrops,2*maxDrops);
		foreach(uint i;0..maxDrops){
			foreach(k;0..4){
				auto x=k&1, y=k>>1;
				mesh.vertices[4*i+k]=Vector3f(i,2.0f*x-1.0f,2.0f*y-1.0f);
				mesh.texcoords[4*i+k]=Vector2f(x,1.0f-y);
			}
			mesh.indices[2*i]=[4*i,4*i+1,4*i+2];
			mesh.indices[2*i+1]=[4*i+1,4*i+3,4*i+2];
		}
		mesh.normals[]=Vector3f(0.0f,0.0f,0.0f);
		B.finalizeMesh(mesh);
		return mesh;
	}
	static WeatherVisuals!B create(B.Texture whiteTexture){
		WeatherVisuals!B result;
		foreach(type,ref material;result.materials){
			material=B.makeMaterial(B.weatherMaterialBackend);
			material.depthWrite=false;
			material.blending=B.Blending.Transparent;
			material.energy=SacSky!B.energy;
			material.diffuse=textures[type]?B.makeTexture(loadTXTR(textures[type]),false):whiteTexture;
			if(type==WeatherType.rain) material.transparency=rainOpacity;
		}
		result.mesh=createMesh();
		return result;
	}
	void render(ObjectState!B state,Vector3f camera,B.RenderContext rc){
		foreach(type,ref effect;state.weather.effects){
			auto drops=max(effect.numDrops,effect.numFaded);
			if(!(drops>0.0f)) continue;
			auto parameters=&weatherParameters[type];
			auto material=materials[type];
			material.bind(rc);
			B.disableCulling();
			scope(success){
				B.enableCulling();
				material.unbind(rc);
			}
			material.backend.setTransformation(camera,Quaternionf.identity(),rc);
			auto extent=parameters.extent, period=2.0f*extent;
			auto time=double(state.frame)/updateFPS;
			auto fall=cast(float)fmod(parameters.speed*time,double(period));
			auto offset=Vector3f(extent-fmod(camera.x,period),extent-fmod(camera.y,period),extent-fmod(camera.z,period)-fall);
			auto drift=Vector4f(parameters.drift,parameters.drift,parameters.driftZ,parameters.damping);
			auto counts=Vector3f(drops,min(effect.numDrops,effect.numFaded),min(maxDrops,2*parameters.numDrawn));
			auto size=type==WeatherType.rain?Vector2f(0.08f,parameters.speed*rainStreakFrames/60.0f):Vector2f(0.1f,0.0f);
			B.setWeather(offset,extent,drift,counts,size,cast(float)time,type==WeatherType.insects);
			mesh.render(rc);
		}
	}
}

// Rain and hail make the sky and the fog dark (original: ATMOS::UpdateFogging, 0x16044140 and 0x16044410)
enum weatherFogStart=100.0f, weatherFogEnd=500.0f;
enum weatherSkyColor=0.023f; // of the fog and the background (original: 16/255, this is the energy that looks like it after tone mapping)
enum weatherSkyBrightness=0.25f; // of the textures of the sky
// energy of the sky that makes it look darker by this factor after tone mapping (dagon: ACES, exposure 0.5)
float weatherSkyEnergy(float brightness){ return pow(brightness,1.6f); }
// 0: as without weather, 1: values above (weighted average of rain and hail, weights 1 and 0.5 times the square of the intensity)
float weatherDarkness(ref const Weather weather){
	auto rain=weather.effects[WeatherType.rain].intensity, hail=weather.effects[WeatherType.hail].intensity;
	auto rainWeight=rain*rain, hailWeight=0.5f*hail*hail, weight=rainWeight+hailWeight;
	return weight>0.0f?(rainWeight*rain+hailWeight*hail)/weight:0.0f;
}
