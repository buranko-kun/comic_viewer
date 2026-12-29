#include <switch.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include <deque>
#include "library.hpp"
#include "client.hpp"

namespace {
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

struct Place { std::string id, title; int cursor; };
struct Tile { std::string id; Cover image; };
struct Browser {
    Mac mac;
    Screen screen;
    Shelf shelf, pending;
    std::vector<Place> path{{"", "Library", 0}};
    std::deque<Tile> cache;
    Tile tile;
    Thread thread{};
    std::string error, message;
    bool busy=false, listing=false, reload=true, detail=false, dirty=true;

    void work() {
        std::string body;
        error=mac.fetch(tile.id, !listing, body);
        if (!error.empty()) return;
        if (listing) {
            if (!pending.parse(body)) error="Invalid library response";
        } else if (!tile.image.decode(body)) error="Cover unavailable";
    }
    void start(bool list, const std::string& id) {
        listing=list;
        tile={id, {}};
        if (R_SUCCEEDED(threadCreate(&thread, [](void* ctx){ static_cast<Browser*>(ctx)->work(); },
                                     this,nullptr,512*1024,0x2c,-2))) {
            if (R_SUCCEEDED(threadStart(&thread))) { busy=true; return; }
            threadClose(&thread);
        }
        message="Cannot start loader. Press X to retry.";
        dirty=true;
    }
    void finish(bool wait=false) {
        if (!busy || (!wait && R_FAILED(waitSingle(waiterForHandle(thread.handle),0)))) return;
        threadWaitForExit(&thread);
        threadClose(&thread);
        busy=false;
        dirty=true;
        if (listing && !reload) {
            message=error;
            if (error.empty()) {
                shelf=std::move(pending);
                shelf.move(path.back().cursor);
            }
        } else if (!listing && !reload) {
            if (error.find("revoked")!=std::string::npos || error.find("Certificate")!=std::string::npos)
                message=error;
            cache.push_front(std::move(tile));
            if (cache.size()>36) cache.pop_back();
        }
    }
    const Cover* find(const std::string& id) const {
        for (const auto& item : cache) if (item.id==id) return &item.image;
        return nullptr;
    }
    void load() {
        if (busy || !message.empty()) return;
        if (reload) {
            reload=false;
            start(true,path.back().id);
            return;
        }
        int first=shelf.first();
        for (int n=0; n<Shelf::page; ++n) {
            int i=first+(shelf.cursor-first+n)%Shelf::page;
            if (i>=shelf.size()) continue;
            auto& b=shelf.books[i];
            if (!b.folder && !find(b.id)) { start(false,b.id); break; }
        }
    }
    void reset() {
        shelf={};
        message.clear();
        reload=true;
        detail=false;
    }
    bool input(u64 down) {
        if (!down) return true;
        dirty=true;
        if (down & HidNpadButton_B) {
            if (detail) detail=false;
            else if (path.size()==1) return false;
            else { path.pop_back(); reset(); }
        } else if (down & HidNpadButton_X) {
            path.back().cursor=shelf.cursor;
            cache.clear();
            reset();
        } else if (!detail && shelf.size()) {
            if (down & HidNpadButton_A) {
                auto& b=shelf.books[shelf.cursor];
                if (b.folder) {
                    path.back().cursor=shelf.cursor;
                    path.push_back({b.id,b.title,0});
                    reset();
                } else detail=true;
            } else if (down & HidNpadButton_AnyLeft) shelf.move(-1);
            else if (down & HidNpadButton_AnyRight) shelf.move(1);
            else if (down & HidNpadButton_AnyUp) shelf.move(-Shelf::columns);
            else if (down & HidNpadButton_AnyDown) shelf.move(Shelf::columns);
            else if (down & HidNpadButton_L) shelf.move(-Shelf::page);
            else if (down & HidNpadButton_R) shelf.move(Shelf::page);
        }
        return true;
    }
    void card(int x,int y,const Book& b,bool selected) {
        if (selected) screen.box(x-4,y-4,182,224,mint);
        screen.box(x,y,174,216,0xff302620);
        auto cover=find(b.id);
        if (b.folder) {
            screen.box(x+28,y+67,54,15,mint);
            screen.box(x+28,y+77,118,75,0xffaace55);
            screen.text(x+40,y+125,19,ink,"FOLDER",100);
            if (b.count>0) screen.text(x+28,y+187,17,white,std::to_string(b.count)+" items",130);
        } else if (cover && !cover->pixels.empty()) {
            for (int r=0;r<216;++r)
                std::copy_n(cover->pixels.data()+r*174,174,screen.pixels+(y+r)*screen.stride+x);
        } else screen.text(x+22,y+115,17,grey,cover?"No cover":"Loading...",145);
        screen.text(x,y+244,17,selected?mint:white,b.title,174);
    }
    void draw() {
        screen.begin();
        screen.text(48,46,22,mint,"COMIC VIEWER",195);
        screen.text(260,46,26,white,path.back().title,750);
        if (shelf.size()) screen.text(1030,46,19,grey,std::to_string(shelf.cursor+1)+" / "+std::to_string(shelf.size()),220);
        if (detail) {
            auto& book=shelf.books[shelf.cursor];
            card(95,200,book,true);
            screen.text(330,277,32,white,book.title,880);
            screen.text(330,325,21,mint,book.count>0?std::to_string(book.count)+" pages":"Page count unknown",800);
            screen.text(330,387,19,grey,"Reading is coming in S4.",750);
        } else if (!shelf.size()) {
            screen.text(48,315,26,white,!message.empty()?message:busy?"Loading library...":
                shelf.scanning?"Mac is scanning. Press X to refresh.":"This folder is empty.",1190);
        } else {
            for (int n=0;n<12 && shelf.first()+n<shelf.size();++n) {
                int i=shelf.first()+n;
                card(48+n%6*202,82+n/6*270,shelf.books[i],i==shelf.cursor);
            }
            screen.text(48,631,20,white,message.empty()?shelf.books[shelf.cursor].title:message,1180);
        }
        screen.box(48,649,1184,1,0xff41332a);
        screen.text(48,691,19,grey,detail?"B   Back       +   Exit":
            "A   Open       B   Back       L / R   Page       X   Refresh       +   Exit",1190);
        framebufferEnd(&screen.fb);
        dirty=false;
    }
};
}

// Return -1 on display failure, 0 on application exit, 1 on back.
int browse(const Mac& mac, PadState& pad) {
    Browser browser;
    browser.mac=mac;
    if (!browser.screen.init()) return -1;
    int result=0;
    while (appletMainLoop()) {
        padUpdate(&pad);
        u64 down=padGetButtonsDown(&pad);
        if (down & HidNpadButton_Plus) break;
        browser.finish();
        if (!browser.input(down)) { result=1; break; }
        browser.load();
        if (browser.dirty) browser.draw();
        else svcSleepThread(16000000);
    }
    browser.finish(true);
    return result;
}
