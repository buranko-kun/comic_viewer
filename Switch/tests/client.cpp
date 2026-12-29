#include "client.hpp"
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
    mac.fingerprint = std::string(64, '0');
    assert(mac.reconnect().find("Certificate changed") == 0);
    mac.fingerprint = trusted;
    mac.token = std::string(64, 'B');
    assert(mac.reconnect().find("Access revoked") == 0);
}
