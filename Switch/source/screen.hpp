#pragma once
#include <switch.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include <deque>
#include "library.hpp"
#include "client.hpp"


using Color = uint32_t;
constexpr Color ink = 0xff19120f, white = 0xfffaf8f4, mint = 0xffc7ed62, grey = 0xffb3a89f;
struct Screen {
    Framebuffer fb{};
    FT_Library ft{};
    FT_Face font{};
    bool service = false, ready = false;
    Color* pixels = nullptr;
    int stride = 0;
    bool init() {
        PlFontData data{};
        service = R_SUCCEEDED(plInitialize(PlServiceType_User));
        if (!service || R_FAILED(plGetSharedFontByType(&data, PlSharedFontType_Standard)) ||
            FT_Init_FreeType(&ft) || FT_New_Memory_Face(ft, static_cast<FT_Byte*>(data.address), data.size, 0, &font))
            return false;
        ready = R_SUCCEEDED(framebufferCreate(&fb, nwindowGetDefault(), 1280, 720, PIXEL_FORMAT_RGBA_8888, 2));
        return ready && R_SUCCEEDED(framebufferMakeLinear(&fb));
    }
    ~Screen() {
        if (ready) framebufferClose(&fb);
        if (font) FT_Done_Face(font);
        if (ft) FT_Done_FreeType(ft);
        if (service) plExit();
    }
    void box(int x, int y, int w, int h, Color color) {
        for (int i=0; i<h; ++i) std::fill_n(pixels + (y+i)*stride+x, w, color);
    }
    void text(int x, int y, int size, Color color, const std::string& value, int width) {
        int end = std::min(1280, x+width);
        FT_Set_Pixel_Sizes(font, 0, size);
        for (size_t i=0; i<value.size();) {
            unsigned c = static_cast<unsigned char>(value[i++]);
            int extra = c<128 ? 0 : c<192 ? -1 : c<224 ? 1 : c<240 ? 2 : c<245 ? 3 : -1;
            if (extra<0 || i+extra>value.size()) continue;
            if (extra) c &= 0x7f >> (extra+1);
            while (extra--) c = (c<<6) | (value[i++] & 63);
            if (c<32 || FT_Load_Char(font, c, FT_LOAD_RENDER | FT_LOAD_NO_BITMAP)) continue;
            auto g = font->glyph;
            auto& b = g->bitmap;
            if (x + int(g->advance.x>>6) > end) break;
            for (int r=0; r<int(b.rows); ++r) for (int j=0; j<int(b.width); ++j) {
                int px=x+g->bitmap_left+j, py=y-g->bitmap_top+r;
                if (px<0 || px>=end || py<0 || py>=720) continue;
                unsigned a=b.buffer[r*b.pitch+j];
                auto& dest=pixels[py*stride+px];
                Color mixed=0xff000000;
                for (int shift : {0,8,16})
                    mixed |= ((((color>>shift)&255)*a+((dest>>shift)&255)*(255-a))/255)<<shift;
                dest=mixed;
            }
            x += g->advance.x >> 6;
        }
    }
    void begin() {
        u32 bytes;
        pixels = static_cast<Color*>(framebufferBegin(&fb, &bytes));
        stride = bytes/4;
        box(0,0,1280,720,ink);
    }
};
