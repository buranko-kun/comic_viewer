#include "client.hpp"
#include "library.hpp"
#include "storage.hpp"
#include "download.hpp"
#include <cassert>
#include <iostream>

int main(int argc, char** argv) {
    assert(argc == 3);
    Mac mac;
    mac.address = "127.0.0.1:1234/path";
    assert(!mac.discover().empty());
    mac.address = argv[1];
    auto error = mac.discover();
    if (!error.empty()) std::cerr << error << std::endl;
    assert(error.empty() && mac.fingerprint == argv[2]);
    assert(!mac.pair("1234").empty());
    auto trusted = mac.fingerprint;
    mac.fingerprint = std::string(64, '0');
    assert(mac.pair("012345").find("Certificate changed") == 0);
    mac.fingerprint = trusted;
    assert(mac.pair("111111").find("Code rejected") == 0);
    assert(mac.pair("222222").find("Too many") == 0);
    assert(mac.pair("333333").find("Invalid device") == 0);
    assert(!mac.valid());
    assert(mac.pair("012345").empty() && mac.valid());
    assert(mac.reconnect().empty());
    Shelf shelf;
    std::string data;
    assert(mac.fetch("", false, data).empty() && shelf.parse(data));
    assert(shelf.scanning && shelf.size()==1 && shelf.books[0].folder);
    assert(mac.fetch(shelf.books[0].id, false, data).empty() && shelf.parse(data));
    assert(shelf.size()==512 && !shelf.books[0].folder && !shelf.scanning);
    assert(shelf.books[0].title=="Café 0" && shelf.books[0].count==32);
    shelf.move(Shelf::page);
    assert(shelf.first()==12);
    shelf.move(-Shelf::columns);
    assert(shelf.cursor==6 && shelf.first()==0);
    shelf.move(1000);
    assert(shelf.cursor==511 && shelf.first()==504);
    shelf.move(-1000);
    assert(shelf.cursor==0);
    assert(!shelf.parse("{}") && shelf.size()==512);
    assert(!mac.fetch("../invalid", true, data).empty());
    assert(mac.fetch(shelf.books[0].id, true, data).empty());
    Cover cover;
    assert(!cover.decode("broken"));
    assert(cover.decode(data) && cover.pixels.size()==174*216);
    assert((cover.pixels[108*174+87] & 255)>240);
    int count=0,index=0;
    assert(mac.pages("book-0",count,index).empty() && count==32 && index==7);
    assert(mac.page("book-0",index,data).empty());
    Page page;
    assert(page.decode(data) && page.w==400 && page.h==600);
    std::vector<uint32_t> screen(1280*720);
    Page sample{2,2,{1,2,3,4}};
    int corners[]={1,3,4,2};
    for (int i=0;i<4;++i) {
        Viewport v{i};
        v.render(sample,screen.data(),1280);
        assert(screen[280]==unsigned(corners[i]));
        v.zoom=6; v.panX=100000; v.panY=-100000;
        v.render(sample,screen.data(),1280);
        assert(v.panX==800 && v.panY==-1080);
    }
    storage::Store store(mac.fingerprint,"book-0");
    assert(store.init());
    auto mark=store.advance(8,20,3);
    assert(store.save(mark) && store.bookmark().pending);
    assert(store.advance(9,21,4).sequence>mark.sequence);
    assert(store.sync(mac,mark).empty() && !store.bookmark().pending);
    assert(store.bookmark().index==8);
    storage::Download file{storage::Store(mac.fingerprint,"offline"),0,"Offline test"};
    std::atomic<int> done{0};
    std::atomic<bool> cancel{false};
    assert(!file.fetch(mac,done,cancel).empty() && done==1);
    auto partial=storage::Download::shelf();
    assert(partial.size()==1 && partial.books[0].count==0);
    cancel=true;
    assert(file.fetch(mac,done,cancel).find("Paused")==0);
    assert(storage::Download::lookup(partial.books[0].id).count==0);
    assert(storage::Download::lookup(partial.books[0].id,true).count==2);
    cancel=false;
    assert(file.fetch(mac,done,cancel).empty() && done==2);
    auto downloads=storage::Download::shelf();
    assert(downloads.size()==1 && downloads.books[0].count==2);
    auto saved=storage::Download::lookup(downloads.books[0].id);
    assert(saved.store.bookmark().index==1 && page.decode(saved.bytes(1)));
    assert(saved.removePages() && storage::Download::shelf().size()==0);
    assert(saved.store.bookmark().index==1);
    assert(shelf.parse(R"({"groups":[],"comics":[]})") && shelf.size()==0);
    mac.fingerprint = std::string(64, '0');
    assert(mac.reconnect().find("Certificate changed") == 0);
    assert(store.sync(mac,mark)=="Connect to the original Mac.");
    assert(mac.page("book-0",0,data).find("Certificate changed")==0);
    mac.fingerprint = trusted;
    mac.token = std::string(64, 'B');
    assert(mac.reconnect().find("Access revoked") == 0);
}
