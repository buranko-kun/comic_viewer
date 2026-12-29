#pragma once
#include "screen.hpp"
#include "page.hpp"
#include "download.hpp"
#include <set>
#include <functional>

struct Worker {
    Thread thread{};
    bool busy=false;
    std::function<void()> operation;
    bool start(std::function<void()> fn) {
        operation=std::move(fn);
        if (R_FAILED(threadCreate(&thread, [](void* p){static_cast<Worker*>(p)->operation();},
                                   this,nullptr,512*1024,0x2c,-2))) return false;
        if (R_FAILED(threadStart(&thread))) { threadClose(&thread); return false; }
        busy=true;
        return true;
    }
    bool finish(bool wait=false) {
        if (!busy || (!wait && R_FAILED(waitSingle(waiterForHandle(thread.handle),0)))) return false;
        threadWaitForExit(&thread);
        threadClose(&thread);
        operation={};
        busy=false;
        return true;
    }
    ~Worker() { finish(true); }
};

inline void notice(Screen& screen,const std::string& title,const std::string& info) {
    screen.begin();
    screen.text(60,315,30,white,title,1160);
    screen.text(60,380,22,mint,info,1160);
    framebufferEnd(&screen.fb);
}

struct Reader {
    Screen& screen;
    PadState& pad;
    const Mac& mac;
    const Book& book;
    storage::Store store;
    bool offline=false;
    std::set<int> visited;
    double elapsed=0;
    bool conflict=false;
    bool writable=false;
    Page current, pending;
    Viewport view;
    int count=0, target=0, shown=-1, loading=-1, cached=-1, failedPrefetch=-1;
    int direction=1;
    bool dirty=true, hud=true;
    std::string error, result;
    Worker worker;

    Reader(Screen& s,PadState& p,const Mac& m,const Book& b,bool local):
        screen(s),pad(p),mac(m),book(b),store(local?storage::Download::lookup(b.id).store:
        storage::Store(m.fingerprint,b.id)),offline(local) {}

    std::string savePosition(bool send) {
        if (shown<0) return {};
        auto mark=store.advance(shown,int(elapsed),int(visited.size()));
        bool saved=writable && store.save(mark);
        if (!send || offline) return saved ? "Saved locally" : "Bookmark not saved. Check microSD.";
        auto failure=store.sync(mac,mark);
        if (failure.empty()) return "Bookmark synced";
        return saved ? "Saved on Switch. Reopen to retry sync." : failure;
    }

    void draw() {
        screen.begin();
        if (shown>=0) view.render(current,screen.pixels,screen.stride);
        if (hud || shown!=target || !error.empty()) {
            screen.box(0,0,1280,46,ink);
            screen.text(28,31,20,white,book.title,960);
            screen.text(1020,31,20,mint,std::to_string(target+1)+" / "+std::to_string(count),245);
            screen.box(0,670,1280,50,ink);
            screen.text(28,703,19,white,!error.empty()?error+"   A Retry   B Back":
                shown!=target?"Loading page...     B Back":
                "L/R   Turn     ZL/ZR   Zoom     Stick   Pan     Y   Rotate     X   Fit     -   Hide     B   Back",1230);
        }
        framebufferEnd(&screen.fb);
        dirty=false;
    }
    void pump() {
        if (worker.finish()) {
            cached=result.empty()?loading:-1;
            if (!result.empty()) failedPrefetch=loading;
            if (loading==target && !result.empty()) { error=result; dirty=true; }
        }
        if (worker.busy || !error.empty()) return;
        if (target==cached) {
            std::swap(current,pending);
            cached=shown;
            shown=target;
            visited.insert(shown);
            view.reset();
            dirty=true;
        }
        // Hold the displayed page and at most one adjacent page.
        int adjacent=shown+direction;
        if (target==shown && (cached==adjacent || adjacent<0 || adjacent>=count || adjacent==failedPrefetch)) return;
        loading=target==shown?adjacent:target;
        cached=-1;
        if (!worker.start([this]{
            std::string bytes;
            if (offline) {
                bytes=storage::Download{store,count,book.title}.bytes(loading);
                result=bytes.empty()?"Missing downloaded page.":"";
            } else result=mac.page(book.id,loading,bytes);
            if (result.empty() && !pending.decode(bytes)) result="Invalid page image.";
        })) { error="Unable to start page loader."; dirty=true; }
    }
    void controls(u64 down) {
        if (down & HidNpadButton_A) error.clear();
        if (down & HidNpadButton_Minus) hud=!hud;
        int next=target;
        if (down & (HidNpadButton_R|HidNpadButton_Right)) ++next;
        if (down & (HidNpadButton_L|HidNpadButton_Left)) --next;
        if (next>=0 && next<count && next!=target) {
            direction=next>target?1:-1;
            target=next;
            error.clear();
        }
        if (down & HidNpadButton_Y) { view.rotation=(view.rotation+1)%4; view.reset(); }
        if (down & HidNpadButton_ZR) view.zoom=std::min(6,view.zoom+1);
        if (down & HidNpadButton_ZL) view.zoom=std::max(0,view.zoom-1);
        if (down & HidNpadButton_X) { view.zoom=0; view.reset(); }
        auto stick=padGetStickPos(&pad,0);
        bool pan=view.zoom && (std::abs(stick.x)>6000 || std::abs(stick.y)>6000);
        if (pan) { view.panX+=stick.x/1300; view.panY-=stick.y/1300; }
        dirty |= pan || down!=0;
    }
    bool run() {
        notice(screen,book.title,"Opening comic...");
        writable=store.init();
        auto local=store.bookmark();
        auto tick=std::chrono::steady_clock::now();
        if (offline) {
            count=book.count;
            target=std::clamp(local.index,0,count-1);
        } else if (!worker.start([this]{ result=mac.pages(book.id,count,target); })) result="Could not start loader.";
        while (appletMainLoop()) {
            padUpdate(&pad);
            u64 down=padGetButtonsDown(&pad);
            auto now=std::chrono::steady_clock::now();
            if (shown>=0) elapsed+=std::min(1.0,std::chrono::duration<double>(now-tick).count());
            tick=now;
            if (down & (HidNpadButton_B|HidNpadButton_Plus)) return !(down&HidNpadButton_Plus);
            if (!countReady) {
                if (worker.busy && !worker.finish()) { svcSleepThread(16000000); continue; }
                if (!result.empty()) {
                    if (dirty) notice(screen,result,"B   Back");
                    dirty=false;
                    svcSleepThread(16000000);
                    continue;
                }
                countReady=true;
                conflict=local.pending && local.index<count && local.index!=target;
                if (conflict) {
                    notice(screen,"Choose a bookmark","A   Switch page "+std::to_string(local.index+1)+
                        "      X   Mac page "+std::to_string(target+1)+"      B   Cancel");
                    continue;
                }
            }
            if (conflict) {
                if (down&HidNpadButton_A) target=local.index;
                else if (!(down&HidNpadButton_X)) { svcSleepThread(16000000); continue; }
                conflict=false;
            }
            int previous=shown;
            controls(down);
            pump();
            if (dirty) draw();
            else svcSleepThread(16000000);
            if (shown!=previous && writable) savePosition(false);
        }
        return false;
    }
    bool countReady=false;
};
