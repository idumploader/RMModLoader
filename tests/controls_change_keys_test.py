"""Run with MSVC cl.exe available (VS developer prompt).
Compile the actual key hook with a fake OS reader, without launching the game.
"""
from pathlib import Path
import subprocess
import tempfile

source = (Path(__file__).resolve().parents[1] / 'src/ModLoader/Hooks/ControlsChangeHooks.cpp').read_text()
start = source.index('SHORT __stdcall ControlsChangeHooks::get_key_state_hook')
end = source.index('\n\tRubyValue', start)
hook = source[start:end]
preamble = r"""
#include <array>
#include <cassert>
#include <cstdio>
using SHORT = short;
constexpr int VK_LEFT=37, VK_UP=38, VK_RIGHT=39, VK_DOWN=40, VK_SPACE=32;
std::array<int,256> controls_changer_binds{};
int movement_keys=-1, action_keys=-1;
int held=-1;
SHORT read_key(int key) { return key == held ? static_cast<SHORT>(0x8000) : 0; }
struct ControlsChangeHooks {
 static SHORT (*orig_GetKeyState)(int);
 static SHORT __stdcall get_key_state_hook(int);
};
SHORT (*ControlsChangeHooks::orig_GetKeyState)(int)=read_key;
"""
checks = r"""
int main() {
 const int arrows[]={VK_LEFT,VK_UP,VK_RIGHT,VK_DOWN};
 const int letters[]={'A','W','D','S'};
 for (bool custom : {false,true}) {
  controls_changer_binds.fill(0);
  if(custom) {
   for(int i=0;i<4;++i) controls_changer_binds[arrows[i]]=letters[i];
   controls_changer_binds['A']=VK_LEFT;
   controls_changer_binds['Q']=VK_UP;
   controls_changer_binds['D']=VK_RIGHT;
   controls_changer_binds['S']=VK_DOWN;
   controls_changer_binds['W']='X';
   controls_changer_binds['Z']=' ';
   controls_changer_binds['X']='Q';
  }
  for(int actions=-1;actions<=3;++actions) {
  if(actions==0) continue;
  action_keys=actions;
  for(int mode=-1;mode<=3;++mode) {
   movement_keys=mode;
   for(int i=0;i<4;++i) for(int family=0;family<2;++family) {
    held=family ? letters[i] : arrows[i];
    bool enabled=mode<0 ? (family == int(custom)) : bool(mode & (family ? 2 : 1));
    assert(bool(ControlsChangeHooks::get_key_state_hook(arrows[i])) == enabled);
    if(mode>=0 && enabled) {
     for(int action : {'A','S','D','Q','W','X','Z'})
      assert(!ControlsChangeHooks::get_key_state_hook(action));
    }
   }
   for(int pair=0;pair<2;++pair) {
    const bool enabled=actions<0 ? (pair==int(custom)) : bool(actions & (pair ? 2 : 1));
    held=pair ? VK_SPACE : 'Z';
    assert(bool(ControlsChangeHooks::get_key_state_hook('Z')) == enabled);
    held=pair ? 'Q' : 'X';
    assert(bool(ControlsChangeHooks::get_key_state_hook('X')) == enabled);
    if(actions>=0) {
     for(int extra : {'A','S','D','Q','W'})
      assert(!ControlsChangeHooks::get_key_state_hook(extra));
    }
   }
   for(int key : {13,27}) {
    held=key;
    assert(ControlsChangeHooks::get_key_state_hook(key));
   }
  }
  }
 }
 puts("PASS: stock/custom bindings, movement/action combinations, collisions, confirm/cancel and Enter/Esc");
}
"""
with tempfile.TemporaryDirectory() as folder:
    folder=Path(folder)
    cpp=folder/'keys.cpp'
    cpp.write_text(preamble+hook+checks)
    exe=folder/'keys.exe'
    subprocess.run(['cl.exe','/nologo','/EHsc',str(cpp),'/Fe:'+str(exe)],cwd=folder,check=True)
    subprocess.run([str(exe)],check=True)
