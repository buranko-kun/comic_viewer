#pragma once
#include <algorithm>
#include <cstdint>
#include <string>
#include <vector>
#include <turbojpeg.h>

struct Page {
    int w=0, h=0;
    std::vector<uint32_t> pixels;
    bool decode(const std::string& bytes) {
        auto jpg=tjInitDecompress();
        if (!jpg) return false;
        auto data=reinterpret_cast<const unsigned char*>(bytes.data());
        int width=0,height=0,sub=0,space=0;
        bool ok=tjDecompressHeader3(jpg,data,bytes.size(),&width,&height,&sub,&space)==0 &&
            width>0 && height>0 && width<=1600 && height<=1600;
        if (ok) {
            pixels.resize(width*height);
            ok=tjDecompress2(jpg,data,bytes.size(),reinterpret_cast<unsigned char*>(pixels.data()),
                             width,0,height,TJPF_RGBA,TJFLAG_STOPONWARNING)==0;
        }
        tjDestroy(jpg);
        if (ok) { w=width; h=height; }
        else { w=h=0; pixels.clear(); }
        return ok;
    }
};

struct Viewport {
    int rotation=0, zoom=0, panX=0, panY=0;
    void reset() { panX=panY=0; }
    void render(const Page& page, uint32_t* dest, int stride) {
        int w=rotation%2?page.h:page.w, h=rotation%2?page.w:page.h;
        if (!w || !h) return;
        constexpr double factors[]={1,1.25,1.5,2,2.5,3,4};
        double scale=std::min(1280.0/w,720.0/h)*factors[zoom];
        int width=std::max(1,int(w*scale)), height=std::max(1,int(h*scale));
        int mx=std::max(0,(width-1280)/2), my=std::max(0,(height-720)/2);
        panX=std::clamp(panX,-mx,mx);
        panY=std::clamp(panY,-my,my);
        int left=(1280-width)/2-panX,top=(720-height)/2-panY;
        int xmap[1280];
        for (int x=std::max(0,left);x<std::min(1280,left+width);++x) xmap[x]=(x-left)*w/width;
        for (int y=std::max(0,top);y<std::min(720,top+height);++y) {
            int v=(y-top)*h/height;
            for (int x=std::max(0,left);x<std::min(1280,left+width);++x) {
                int u=xmap[x], source;
                switch (rotation) {
                    case 1: source=(page.h-1-u)*page.w+v; break;
                    case 2: source=(page.h-1-v)*page.w+page.w-1-u; break;
                    case 3: source=u*page.w+page.w-1-v; break;
                    default: source=v*page.w+u;
                }
                dest[y*stride+x]=page.pixels[source];
            }
        }
    }
};
