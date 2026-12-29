#pragma once
#include <string>

struct Mac {
    std::string address, fingerprint, token;
    bool valid() const;
    // Empty result means success. A fresh discovery only requests public info.
    std::string discover();
    std::string pair(const std::string& code);
    std::string reconnect() const;
};
