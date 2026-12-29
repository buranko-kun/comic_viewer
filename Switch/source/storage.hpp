#pragma once
#include "library.hpp"
#include "page.hpp"
#include "client.hpp"
#include <chrono>
#include <cstdio>
#include <fstream>
#include <dirent.h>
#include <sys/stat.h>
#include <mbedtls/md.h>
#include <sstream>

namespace storage {
#ifdef __SWITCH__
inline const std::string base="sdmc:/switch/ComicViewer";
#else
inline const std::string base="ComicViewer-test";
#endif
inline const std::string root=base+"/books";

inline bool writeFile(const std::string& path,const std::string& data) {
    const auto tmp=path+".part", backup=path+".bak";
    std::ofstream file(tmp,std::ios::binary);
    file.write(data.data(),data.size());
    file.close();
    if (!file) { std::remove(tmp.c_str()); return false; }
    // FAT may not replace existing destinations. Keep the last good version.
    if (!std::rename(tmp.c_str(),path.c_str())) {
        std::remove(backup.c_str());
        return true;
    }
    if (std::rename(path.c_str(),backup.c_str())) return false;
    if (std::rename(tmp.c_str(),path.c_str())) {
        std::rename(backup.c_str(),path.c_str());
        return false;
    }
    std::remove(backup.c_str());
    return true;
}

inline std::string readFile(const std::string& path,size_t limit=16384) {
    std::ifstream file(path,std::ios::binary|std::ios::ate);
    if (!file) file.open(path+".bak",std::ios::binary|std::ios::ate);
    if (!file || file.tellg()<=0 || size_t(file.tellg())>limit) return {};
    std::string bytes(size_t(file.tellg()),0);
    file.seekg(0);
    if (!file.read(bytes.data(),bytes.size())) return {};
    return bytes;
}

struct Mark {
    long long sequence=0;
    int index=0, seconds=0, visited=0;
    bool pending=false;
};

struct Store {
    std::string pin,id,path;
    Store(std::string fingerprint,std::string comic):pin(std::move(fingerprint)),id(std::move(comic)) {
        std::string key=pin+"/"+id;
        unsigned char hash[32];
        auto sha=mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
        if (!sha || mbedtls_md(sha,reinterpret_cast<const unsigned char*>(key.data()),key.size(),hash))
            return;
        char text[65];
        for (int i=0;i<32;++i) std::snprintf(text+2*i,3,"%02x",unsigned(hash[i]));
        path=root+"/"+text;
    }
    bool init() const {
        if (path.empty()) return false;
        mkdir(base.c_str(),0777);
        mkdir(root.c_str(),0777);
        mkdir(path.c_str(),0777);
        struct stat st{};
        return stat(path.c_str(),&st)==0 && S_ISDIR(st.st_mode);
    }
    Mark bookmark() const {
        Mark m;
        if (path.empty()) return m;
        std::istringstream in(readFile(path+"/position",256));
        if (!(in>>m.sequence>>m.index>>m.seconds>>m.visited>>m.pending) ||
            m.index<0 || m.index>=100000 || m.sequence<1 || m.sequence>=9000000000000000000LL) return {};
        return m;
    }
    bool save(const Mark& m) const {
        std::ostringstream out;
        out<<m.sequence<<" "<<m.index<<" "<<m.seconds<<" "<<m.visited<<" "<<m.pending;
        return !path.empty() && writeFile(path+"/position",out.str());
    }
    Mark advance(int index,int seconds,int visited) const {
        using namespace std::chrono;
        long long now=duration_cast<milliseconds>(system_clock::now().time_since_epoch()).count();
        return {std::max(now,bookmark().sequence+1),index,seconds,visited,true};
    }
    std::string sync(const Mac& mac,Mark m) const {
        if (mac.fingerprint!=pin) return "Connect to the original Mac.";
        auto error=mac.sync(id,m.index,m.seconds,m.visited,m.sequence);
        if (!error.empty()) return error;
        m.pending=false;
        return save(m) ? "" : "Synced, but microSD write failed.";
    }
};
}
