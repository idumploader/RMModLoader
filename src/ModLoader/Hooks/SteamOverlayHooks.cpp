#include "SteamOverlayHooks.hpp"

#include "../ModLoader.hpp"
#include "../SteamOverlay/SteamOverlay.hpp"
#include "../SteamOverlay/GdiRender.hpp"

#include "../SteamOverlay/DLLResolver.hpp"
#include <chrono>

namespace rm_modloader {

	// Cached DIBSection-backed memory DC
	static HDC s_memDC = nullptr;
	static HBITMAP s_memBmp = nullptr;
	static void* s_memBits = nullptr;
	static int s_memW = 0, s_memH = 0;
    static HGDIOBJ s_oldBmp = nullptr;
    static bool s_overlay_ready=false;
    static uint64_t s_overlay_frames=0;
    static double s_overlay_ms=0;
    static thread_local bool s_presenting=false;

    uint64_t steam_overlay_frame_count() { return s_overlay_frames; }
    double steam_overlay_render_ms() { return s_overlay_ms; }
    bool steam_overlay_ready() { return s_overlay_ready; }

    static bool ensure_frame_buffer(HDC target, int width, int height) {
        if (s_memDC && s_memW == width && s_memH == height) return true;
        if (s_memDC) {
            SelectObject(s_memDC, s_oldBmp);
            DeleteObject(s_memBmp);
            DeleteDC(s_memDC);
            s_memDC=nullptr;
            s_memBmp=nullptr;
            s_memBits=nullptr;
        }
        BITMAPINFO info{};
        info.bmiHeader.biSize=sizeof(BITMAPINFOHEADER);
        info.bmiHeader.biWidth=width;
        info.bmiHeader.biHeight=-height;
        info.bmiHeader.biPlanes=1;
        info.bmiHeader.biBitCount=32;
        info.bmiHeader.biCompression=BI_RGB;
        s_memDC=CreateCompatibleDC(target);
        if (!s_memDC) return false;
        s_memBmp=CreateDIBSection(target,&info,DIB_RGB_COLORS,&s_memBits,nullptr,0);
        if (!s_memBmp) {
            DeleteDC(s_memDC);
            s_memDC=nullptr;
            return false;
        }
        s_oldBmp=SelectObject(s_memDC,s_memBmp);
        if (!s_oldBmp || s_oldBmp==HGDI_ERROR) {
            DeleteObject(s_memBmp);
            DeleteDC(s_memDC);
            s_memDC=nullptr;
            s_memBmp=nullptr;
            s_memBits=nullptr;
            return false;
        }
        s_memW=width;
        s_memH=height;
        return true;
    }

    struct ScreenHook : Screen {
        static int(__thiscall Screen::* original_update)(int target, int vsync);
        static int(__thiscall Screen::* original_draw)(HDC target, int left, int top);

        int __thiscall update_hook(int target, int vsync) {
            struct Scope {
                bool previous=s_presenting;
                Scope() { s_presenting=true; }
                ~Scope() { s_presenting=previous; }
            } scope;
            return (this->*original_update)(target,vsync);
        }

        int __thiscall draw_hook(HDC target, int left, int top) {
            // RGSS draws the screen into a small strip and copies it to target
            // repeatedly. This outer call ends after every strip has reached
            // target, while its DC is still valid and before presentation.
            int result=(this->*original_draw)(target,left,top);
            // 0x10FB40 is also used by freeze and snap_to_bitmap. Only the
            // native update_screen entry presents to the player.
            if (!result || !s_presenting || !s_overlay_ready || !target) return result;
            const int width=rect.right-rect.left;
            const int height=rect.bottom-rect.top;
            if (width<=0 || height<=0 || !ensure_frame_buffer(target,width,height)) return result;
            const auto begin=std::chrono::steady_clock::now();
            if (!BitBlt(s_memDC,0,0,width,height,target,left,top,SRCCOPY)) return result;
            SteamOverlay_RenderFrame(static_cast<uint32_t*>(s_memBits),width,height,false);
            ++s_overlay_frames;
            if (g_drew_this_frame) {
                BITMAPINFO info{};
                info.bmiHeader.biSize=sizeof(BITMAPINFOHEADER);
                info.bmiHeader.biWidth=width;
                info.bmiHeader.biHeight=-height;
                info.bmiHeader.biPlanes=1;
                info.bmiHeader.biBitCount=32;
                info.bmiHeader.biCompression=BI_RGB;
                SetDIBitsToDevice(target,left,top,width,height,0,0,0,height,s_memBits,&info,DIB_RGB_COLORS);
            }
            s_overlay_ms+=std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-begin).count();
            return result;
        }
    };

    int(__thiscall Screen::* ScreenHook::original_draw)(HDC target, int left, int top)=nullptr;
    int(__thiscall Screen::* ScreenHook::original_update)(int target, int vsync)=nullptr;

	void apply_steam_overlay_hooks() {
		auto steam_overlay_config = mod_loader->get_config().get("steam_overlay");
		if (!steam_overlay_config || !steam_overlay_config->get<bool>()) {
			mod_loader->log_info("Steam overlay disabled in config\n");
			return;
		}

		mod_loader->add_preinit_handler([] {
			if (!SteamOverlay_Init(mod_loader->get_game()->window_handle)) {
				mod_loader->log_error("Failed to init steam overlay!\n");
				//mod_loader->log_error("hwnd={}\n", reinterpret_cast<uintptr_t>(mod_loader->get_game()->window_handle));
				return;
			}

            s_overlay_ready=true;
            mod_loader->hook_method(0x10E660, &ScreenHook::update_hook, &ScreenHook::original_update);
            mod_loader->hook_method(0x10FB40, &ScreenHook::draw_hook, &ScreenHook::original_draw);
		});

		mod_loader->log_info("Applied steam overlay hooks\n");
	}
}
