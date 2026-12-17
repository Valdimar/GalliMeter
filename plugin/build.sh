#!/bin/sh
# Builds libs/_gallimeter.dll: GalliMeterModule.cpp plus the whole nui library, one static
# 32-bit DLL (the game is 32-bit).
#
#   Windows: open "MSYS2 MINGW32", run  pacman -S mingw-w64-i686-gcc  once, then
#            sh /c/path/to/Windower4/addons/GalliMeter/plugin/build.sh
#            (or just double-click build.bat)
#   Linux / WSL: sudo apt install g++-mingw-w64-i686, then  sh plugin/build.sh
#
#   NUI_GXX=<compiler> sh build.sh     pick the compiler
#   NUI_OUT=<path> sh build.sh         build somewhere else
#
# Unload the addon first (//lua unload GalliMeter): the game locks a loaded DLL.
set -e
cd "$(dirname "$0")"

if [ -n "$NUI_GXX" ]; then
    GXX="$NUI_GXX"
elif command -v i686-w64-mingw32-g++ >/dev/null 2>&1; then
    GXX=i686-w64-mingw32-g++
else
    GXX=g++   # MSYS2's MINGW32 shell: its g++ already targets 32-bit Windows
fi

OUT="${NUI_OUT:-../libs/_gallimeter.dll}"
mkdir -p "$(dirname "$OUT")"

"$GXX" -std=c++17 -O2 -m32 -shared -Wall -Wextra -Inui \
    GalliMeterModule.cpp nui/*.cpp exports.def \
    -o "$OUT" -s -static -static-libgcc -static-libstdc++

echo "built $OUT"
