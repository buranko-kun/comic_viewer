#include "screen.hpp"
#include "reader.hpp"

namespace {
struct Place { std::string id, title; int cursor; };
struct Tile { std::string id; Cover image; };
struct Browser {
    Mac mac;
    bool offline=false;
    enum class Confirm { none, erase, sync };
    Confirm confirm=Confirm::none;
    Screen screen;
    Shelf shelf, pending;
    std::vector<Place> path{{"", "Library", 0}};
    std::deque<Tile> cache;
    Tile tile;
    Thread thread{};
    std::string error, message;
    bool busy=false, listing=false, reload=true, detail=false, dirty=true;

    void work() {
        if (offline) {
            error.clear();
            if (listing) pending=storage::Download::shelf();
            else {
                auto file=storage::Download::lookup(tile.id);
                if (!file.count || !tile.image.decode(file.bytes(0),1600)) error="No cover";
            }
            return;
        }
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
        confirm=Confirm::none;
        shelf={};
        message.clear();
        reload=true;
        detail=false;
        status.clear();
    }
    std::string status;
    bool input(u64 down) {
        if (!down) return true;
        dirty=true;
        if (down & HidNpadButton_B) {
            if (detail) { detail=false; status.clear(); }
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
    bool download(PadState& pad,const Book& b) {
        auto file=offline ? storage::Download::lookup(b.id,true) :
            storage::Download{storage::Store(mac.fingerprint,b.id),b.count,b.title};
        if (!mac.valid() || file.store.pin!=mac.fingerprint) {
            status="Connect to the original Mac first.";
            return true;
        }
        std::atomic<int> done{0};
        std::atomic<bool> cancel{false};
        std::string outcome;
        Worker job;
        if (!job.start([&]{ outcome=file.fetch(mac,done,cancel); })) {
            status="Cannot start download.";
            return true;
        }
        int previous=-1;
        while (!job.finish()) {
            if (!appletMainLoop()) { cancel=true; return false; }
            padUpdate(&pad);
            auto down=padGetButtonsDown(&pad);
            if (down&HidNpadButton_Plus) { cancel=true; return false; }
            if (down&HidNpadButton_B) cancel=true;
            int progress=done.load();
            if (previous!=progress || down) {
                auto total=b.count>0?" / "+std::to_string(b.count):std::string{};
                notice(screen,b.title,cancel?"Pausing...":"Saved "+std::to_string(progress)+total+" pages      B   Pause");
                previous=progress;
            }
            svcSleepThread(16000000);
        }
        if (offline && outcome.empty()) {
            cache.clear();
            path.back().cursor=shelf.cursor;
            reset();
        }
        status=outcome.empty()?"Saved to Downloads.":outcome;
        return true;
    }
    bool action(PadState& pad,u64 down) {
        dirty=true;
        finish(true);
        auto& b=shelf.books[shelf.cursor];
        auto file=offline?storage::Download::lookup(b.id,!b.count):
            storage::Download{storage::Store(mac.fingerprint,b.id),b.count,b.title};
        if (confirm!=Confirm::none) {
            auto choice=confirm;
            confirm=Confirm::none;
            status.clear();
            if (!(down&HidNpadButton_A)) return true;
            if (choice==Confirm::erase) {
                if (!file.removePages()) status="Could not remove all files.";
                else { cache.clear(); reset(); }
            } else {
                notice(screen,b.title,"Syncing bookmark...");
                status=file.store.sync(mac,file.store.bookmark());
                if (status.empty()) status="Bookmark synced.";
            }
        } else if (offline && (down&HidNpadButton_Y)) {
            confirm=Confirm::erase;
            status="Remove pages from microSD?     A   Confirm     B   Cancel";
        } else if (offline && b.count && (down&HidNpadButton_X)) {
            auto mark=file.store.bookmark();
            if (!mark.pending) status="No local changes.";
            else if (mac.fingerprint!=file.store.pin || !mac.valid()) status="Connect to the original Mac first.";
            else {
                confirm=Confirm::sync;
                status="Replace Mac bookmark with page "+std::to_string(mark.index+1)+"?    A   Confirm    B   Cancel";
            }
        } else if ((!offline && (down&HidNpadButton_X)) || (offline && !b.count && (down&HidNpadButton_A))) {
            return download(pad,b);
        } else if (down&HidNpadButton_A) {
            Reader reader(screen,pad,mac,b,offline);
            bool back=reader.run();
            if (reader.shown>=0 && back) notice(screen,"Saving bookmark...",b.title);
            reader.worker.finish(true);
            status=reader.savePosition(true);
            return back;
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
            screen.text(330,387,19,grey,!offline?"A   Read       X   Download to microSD":
                book.count?"A   Read offline       X   Sync bookmark       Y   Remove":"A   Resume download       Y   Remove",890);
            screen.text(330,445,19,mint,status,880);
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
int browse(const Mac& mac, PadState& pad,bool offline) {
    Browser browser;
    browser.mac=mac;
    browser.offline=offline;
    if (offline) browser.path.front().title="Downloads";
    if (!browser.screen.init()) return -1;
    int result=0;
    while (appletMainLoop()) {
        padUpdate(&pad);
        u64 down=padGetButtonsDown(&pad);
        if (down & HidNpadButton_Plus) break;
        browser.finish();
        if (browser.detail && down && (browser.confirm!=Browser::Confirm::none ||
            (down & (HidNpadButton_A|HidNpadButton_X|HidNpadButton_Y)))) {
            if (!browser.action(pad,down)) break;
            continue;
        }
        if (!browser.input(down)) { result=1; break; }
        browser.load();
        if (browser.dirty) browser.draw();
        else svcSleepThread(16000000);
    }
    browser.finish(true);
    return result;
}
