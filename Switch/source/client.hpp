#pragma once
#include <string>

struct Mac {
    std::string address, fingerprint, token;
    bool valid() const;
    std::string fetch(const std::string& id, bool cover, std::string& data) const;
    std::string pages(const std::string& id, int& count, int& index) const;
    std::string page(const std::string& id, int index, std::string& bytes) const;
    std::string sync(const std::string& id, int index, int seconds, int visited, long long sequence) const;
    // Empty result means success. A fresh discovery only requests public info.
    std::string discover();
    std::string pair(const std::string& code);
    std::string reconnect() const;
};
