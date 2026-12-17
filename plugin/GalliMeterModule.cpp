// GalliMeterModule.cpp - the whole native side of GalliMeter's window.
//
// Everything else (the drawing hook, the renderer, the shared texture cache and the Lua API) comes
// from nui, compiled in beside this file from plugin/nui/ (an unchanged copy of nui 1.3.1,
// https://github.com/jintawk/nui, BSD 3-Clause, see NUI-LICENSE).
//
// Build with build.sh (or build.bat on Windows); the result is libs/_gallimeter.dll.
// The DLL only needs rebuilding when something in plugin/ changes.
#include <windows.h>

#include "host.hpp"

namespace {
// "name" is the client name nui reports in status() (15 characters at most);
// "version" is what nui.version() returns. This is the DLL's own version, not the addon's.
nui::HostConfig const kConfig {"gallimeter", "1.0"};
}  // namespace

BOOL WINAPI DllMain(HINSTANCE, DWORD reason, LPVOID) {
    // host_detach() touches no Direct3D, takes no lock and waits on nothing, so it is safe here.
    if (reason == DLL_PROCESS_DETACH) nui::host_detach();
    return TRUE;
}

// require('_gallimeter') in GalliMeter.lua lands here.
extern "C" __declspec(dllexport) int __cdecl luaopen__gallimeter(lua_State* L) {
    return nui::host_open(L, kConfig);
}
