#pragma once
#include <string>

struct Mac {
    std::string address, fingerprint, token;
    bool valid() const;
    std::string fetch(const std::string& id, bool cover, std::string& data) const;
    // Empty result means success. A fresh discovery only requests public info.
    std::string discover();
    std::string pair(const std::string& code);
    std::string reconnect() const;
};
