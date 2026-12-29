#pragma once
#include "storage.hpp"
#include <atomic>

namespace storage {
struct Download {
    Store store;
    int count=0;
    std::string title;

    std::string pagePath(int index) const {
        return store.path+"/"+std::to_string(index)+".jpg";
    }
    std::string bytes(int index) const {
        if (store.path.empty() || index<0 || index>=count) return {};
        return readFile(pagePath(index),8*1024*1024);
    }
    static Download lookup(const std::string& key,bool partial=false) {
        Download invalid{Store("",""),0,{}};
        if (key.size()!=64 || key.find_first_not_of("0123456789abcdef")!=std::string::npos) return invalid;
        auto path=root+"/"+key;
        std::istringstream input(readFile(path+(partial?"/plan":"/complete")));
        std::string pin,id,name;
        int total=0;
        if (!(input>>pin>>id>>total) || total<1 || total>100000 ||
            !(std::getline(input>>std::ws,name))) return invalid;
        Store store(pin,id);
        if (store.path!=path) return invalid;
        return {store,total,name};
    }
    static Shelf shelf() {
        Shelf shelf;
        auto dir=opendir(root.c_str());
        if (!dir) return shelf;
        while (auto entry=readdir(dir)) {
            auto d=lookup(entry->d_name);
            if (d.count) shelf.books.push_back({entry->d_name,d.title,false,d.count});
            else {
                auto plan=lookup(entry->d_name,true);
                if (plan.count) shelf.books.push_back({entry->d_name,"Paused - "+plan.title,false,0});
            }
        }
        closedir(dir);
        std::sort(shelf.books.begin(),shelf.books.end(),[](auto& a,auto& b){return a.title<b.title;});
        return shelf;
    }
    std::string fetch(const Mac& mac,std::atomic<int>& done,const std::atomic<bool>& cancel) {
        if (cancel) return "Paused. Start download again to resume.";
        if (mac.fingerprint!=store.pin || !store.init()) return "Check Mac connection and microSD.";
        int resume=0;
        auto error=mac.pages(store.id,count,resume);
        if (!error.empty()) return error;
        for (char& c : title) if (c=='\r' || c=='\n') c=' ';
        auto key=store.path.substr(root.size()+1);
        auto prior=lookup(key);
        if (prior.count) return "Already downloaded. Remove the saved copy to replace it.";
        const auto info=store.pin+"\n"+store.id+"\n"+std::to_string(count)+"\n"+title+"\n";
        const auto plan=store.path+"/plan";
        auto old=readFile(plan);
        if (!old.empty() && old!=info) return "Comic changed. Remove the partial download first.";
        if (!writeFile(plan,info)) return "Cannot write to microSD.";
        Page check;
        for (int i=0;i<count;++i) {
            if (cancel) return "Paused. Start download again to resume.";
            if (old.empty() || !check.decode(bytes(i))) {
                std::string data;
                error=mac.page(store.id,i,data);
                if (!error.empty()) return error;
                if (!check.decode(data)) return "Invalid page. Retry to resume.";
                if (!writeFile(pagePath(i),data)) return "Write failed. Check available microSD space.";
            }
            done=i+1;
        }
        if (!store.bookmark().sequence && !store.save({1,resume,0,0,false})) return "Cannot save bookmark.";
        if (!writeFile(store.path+"/complete",info)) return "Cannot finish download.";
        return {};
    }
    bool removePages() const {
        if (store.path.empty() || count<=0) return false;
        for (int i=0;i<count;++i) {
            for (auto suffix : {"",".part",".bak"}) {
                if (std::remove((pagePath(i)+suffix).c_str()) && errno!=ENOENT) return false;
            }
        }
        for (auto file : {"/plan","/complete","/plan.bak","/complete.bak"})
            if (std::remove((store.path+file).c_str()) && errno!=ENOENT) return false;
        return true;
    }
};
}
