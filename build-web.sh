#!/bin/bash
# Builds the engine for web browsers (WebAssembly, WebGL 2) into build-web/. Needed:
# - LDC 1.43 or newer with the ldc2-*-addon-wasi package unpacked into it (LDC=path of ldc2)
# - the WASI SDK (WASI_SDK_PATH), the sources of FreeType 2.13 (FREETYPE)
# - DerelictUtil, DerelictFT, DerelictAL, audio-formats: in DEPS, or where dub puts them
# - optional, for --zerotier-network: the sources of libzt with its submodules ext/ZeroTierOne and ext/lwip (LIBZT)
# Serve build-web/ with any web server and open index.html.
set -e
cd "$(dirname "$0")"
LDC=${LDC:-./ldc2-1.43.0-linux-x86_64/bin/ldc2}
WASI_SDK_PATH=${WASI_SDK_PATH:-./wasi-sdk-34.0-x86_64-linux}
FREETYPE=${FREETYPE:-freetype}
LIBZT=${LIBZT:-libzt}
DEPS=${DEPS:-$HOME/.dub/packages}
OUT=${OUT:-build-web}
export PATH="$WASI_SDK_PATH/bin:$PATH"
find_source(){ # (package, file that identifies its source folder)
	local f=$(find "$DEPS" -path "*$2" | head -1)
	[ -n "$f" ] || { echo "$1 not found in $DEPS" >&2; exit 1; }
	echo "${f%/$2}"
}
mkdir -p "$OUT/obj"
INC="-Iweb/shim -Iweb/source -Isource -Imods/xmas/source -Idlib -Idagon/src -Idagon/DerelictGL3/source -Idagon/DerelictSDL2/source"
INC="$INC -I$(find_source DerelictFT derelict/freetype/ft.d) -I$(find_source DerelictAL derelict/openal/al.d) -I$(find_source DerelictUtil derelict/util/loader.d) -I$(find_source audio-formats audioformats/package.d)"
if [ ! -f "$OUT/obj/libfreetype.a" ]; then
	mkdir -p "$OUT/obj/ft"
	for f in base/ftbase base/ftinit base/ftsystem base/ftglyph base/ftbitmap base/ftmm base/ftbbox base/ftdebug gzip/ftgzip autofit/autofit truetype/truetype cff/cff psaux/psaux psnames/psnames pshinter/pshinter sfnt/sfnt smooth/smooth raster/raster; do
		wasm32-wasip1-clang -O2 -mllvm -wasm-enable-sjlj -mllvm -wasm-use-legacy-eh=false -DFT2_BUILD_LIBRARY '-DFT_CONFIG_MODULES_H="ftmodule.h"' \
			-Iweb/freetype -I"$FREETYPE/include" -c "$FREETYPE/src/$f.c" -o "$OUT/obj/ft/$(basename $f).o"
	done
	llvm-ar rc "$OUT/obj/libfreetype.a" "$OUT"/obj/ft/*.o
fi
python3 web/gen_gl.py
$LDC -mtriple=wasm32-unknown-wasip1 ${FLAGS:--O2 -release -boundscheck=on} -i -i=-web_platform -i=-web_gl -i=-derelict.util.sharedlib \
	-d-version=SacEngineAudioFormats $(printf -- "-d-version=%s " decodeMP3 decodeWAV decodeFLAC decodeOGG decodeMOD decodeXM encodeWAV) $INC -J.git \
	-c -of="$OUT/obj/sacengine.o" source/app.d $(find mods/xmas/source -name '*.d')
$LDC -mtriple=wasm32-unknown-wasip1 -O2 $INC -c -of="$OUT/obj/platform.o" web/source/web_platform.d web/source/web_gl.d web/shim/derelict/util/sharedlib.d
$LDC -mtriple=wasm32-unknown-wasip1 "$OUT/obj/platform.o" "$OUT/obj/sacengine.o" "$OUT/obj/libfreetype.a" -of="$OUT/sacengine.wasm" \
	-L-lsetjmp -L-lwasi-emulated-mman -L-lwasi-emulated-signal -L-lwasi-emulated-process-clocks \
	-L-z -Lstack-size=67108864 -L--max-memory=4294967296 -L--initial-memory=268435456 -L--strip-all \
	$(for f in web_window web_focus web_key web_text web_mouse_move web_mouse_button web_wheel web_clipboard web_alloc web_free web_frame; do echo -L--export=$f; done)
if [ -d "$LIBZT/ext/ZeroTierOne/node" ] && [ -d "$LIBZT/ext/lwip/src" ]; then # (a module of its own, only loaded with --zerotier-network)
	if [ ! -f "$OUT/zerotier.wasm" ] || [ -n "$(find web/zerotier -newer "$OUT/zerotier.wasm" -type f)" ]; then
		mkdir -p "$OUT/obj/zt"
		ZT="$LIBZT/ext/ZeroTierOne"
		CFLAGS="-O2 -w -fwasm-exceptions -mllvm -wasm-use-legacy-eh=false"
		for f in "$LIBZT"/ext/lwip/src/core/*.c "$LIBZT"/ext/lwip/src/core/ipv4/*.c "$LIBZT/ext/lwip/src/netif/ethernet.c"; do
			wasm32-wasip1-clang $CFLAGS -Iweb/zerotier/include -I"$LIBZT/ext/lwip/src/include" -c "$f" -o "$OUT/obj/zt/lwip_$(basename "$f" .c).o"
		done
		for f in "$ZT"/node/*.cpp web/zerotier/zerotier.cpp; do
			wasm32-wasip1-clang++ $CFLAGS -std=c++17 -include web/zerotier/compat.hpp $([ "$(basename "$f")" = Utils.cpp ] && echo "-Dopen=zt_random_open -Dread=zt_random_read") \
				-Iweb/zerotier/include -I"$ZT" -I"$ZT/include" -I"$LIBZT/ext/lwip/src/include" -c "$f" -o "$OUT/obj/zt/$(basename "$f" .cpp).o"
		done
		wasm32-wasip1-clang++ -O2 -w -fwasm-exceptions -mexec-model=reactor "$OUT"/obj/zt/*.o -lunwind -o "$OUT/zerotier.wasm" \
			-Wl,--strip-all -Wl,--max-memory=268435456 -Wl,-z,stack-size=4194304
	fi
	cat "$LIBZT/LICENSE.txt" "$LIBZT/ext/lwip/COPYING" > "$OUT/zerotier-LICENSE.txt"
else
	echo "libzt not found in $LIBZT: build without ZeroTier"
fi
cp web/index.html web/*.js web/serve.py "$OUT/"
cp -r web/font "$OUT/"
if [ -d languages ]; then # (translations: a web server does not list files, so main.js reads their names from a file)
	mkdir -p "$OUT/languages"
	cp languages/*.txt "$OUT/languages/"
	(cd languages && ls *.txt) > "$OUT/languages/list"
fi
ls -la "$OUT"/*.wasm
