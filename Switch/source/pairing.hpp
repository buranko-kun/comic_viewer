#pragma once
#include <switch.h>
#include <cstdio>
#include <fstream>
#include <sys/stat.h>
#include "client.hpp"

class Pairing {
    static constexpr auto path = "sdmc:/switch/ComicViewer/device.txt";
    enum class Job { find, pair, check };
    Mac mac;
    std::string message, code;
    bool saved = false;
    bool connected = false;
    Thread worker{};
    Job job = Job::find;
    // Only the worker accesses mac, code and result while busy.
    std::string result;

    static std::string input(bool secret) {
        SwkbdConfig keyboard{};
        if (R_FAILED(swkbdCreate(&keyboard, 0))) return {};
        swkbdConfigMakePresetDefault(&keyboard);
        swkbdConfigSetHeaderText(&keyboard, secret ? "Mac pairing code" : "Mac IPv4 and port");
        swkbdConfigSetGuideText(&keyboard, secret ? "Six digits" : "192.168.1.7:8080");
        swkbdConfigSetStringLenMax(&keyboard, secret ? 6 : 21);
        if (secret) {
            swkbdConfigSetType(&keyboard, SwkbdType_NumPad);
            swkbdConfigSetPasswordFlag(&keyboard, 1);
        }
        char text[96]{};
        auto status = swkbdShow(&keyboard, text, sizeof text);
        swkbdClose(&keyboard);
        return R_SUCCEEDED(status) ? text : "";
    }

    void run() {
        if (job == Job::find) result = mac.discover();
        else if (job == Job::pair) result = mac.pair(code);
        else result = mac.reconnect();
    }

    void start(Job next) {
        job = next;
        connected = false;
        message = "Could not start connection.";
        if (R_FAILED(threadCreate(&worker, [](void* ctx) { static_cast<Pairing*>(ctx)->run(); },
                                  this, nullptr, 512*1024, 0x2C, -2))) return;
        if (R_FAILED(threadStart(&worker))) { threadClose(&worker); return; }
        busy = true;
    }

    void save() {
        mkdir("sdmc:/switch/ComicViewer", 0777);
        std::ofstream file(path);
        file << mac.address << '\n' << mac.fingerprint << '\n' << mac.token << '\n';
        file.close();
        saved = !file.fail();
        if (!saved) std::remove(path);
        message = saved ? "Saved. Select Connect on your next launch." : "Could not save on microSD.";
    }

public:
    bool busy = false;
    bool available = false;
    Pairing() {
        std::ifstream file(path);
        if (file >> mac.address >> mac.fingerprint >> mac.token && mac.valid()) saved = true;
        else mac = {};
    }
    bool online() const { return connected; }
    const Mac& server() const { return mac; }

    bool finish(bool wait = false) {
        if (!busy || (!wait && R_FAILED(waitSingle(waiterForHandle(worker.handle), 0)))) return false;
        threadWaitForExit(&worker);
        threadClose(&worker);
        busy = false;
        code.clear();
        message = result;
        connected = result.empty() && job != Job::find;
        if (connected) message = job == Job::pair ? "Device paired." : "Library access confirmed.";
        return true;
    }
    void handle(u64 down) {
        if (!available || busy) return;
        if (down & HidNpadButton_Y) {
            if (saved && std::remove(path) != 0) { message = "Could not remove device.txt."; return; }
            mac = {};
            saved = connected = false;
            message = "Cleared locally. Revoke old devices on your Mac.";
        } else if ((down & HidNpadButton_X) && connected && !saved) {
            save();
        } else if (down & HidNpadButton_A) {
            if (mac.valid()) start(Job::check);
            else if (mac.fingerprint.empty()) {
                mac.address = input(false);
                if (!mac.address.empty()) start(Job::find);
            } else {
                code = input(true);
                if (!code.empty()) start(Job::pair);
            }
        }
    }
    void draw() const {
        if (!available) { std::printf("\x1b[10;6HNetwork unavailable. Check Wi-Fi and restart."); return; }
        if (busy) { std::printf("\x1b[10;6HContacting Mac..."); return; }
        if (mac.fingerprint.empty()) {
            std::printf("\x1b[10;6HEnable sharing in Comic Viewer on your Mac.");
            std::printf("\x1b[12;6HA   Enter IPv4:port without https://");
        } else {
            std::printf("\x1b[10;6H%s", mac.address.c_str());
            if (mac.valid()) {
                std::printf("\x1b[12;6HA   %s     Y   Forget locally", connected ? "Test library access" : "Connect");
                if (connected && !saved) {
                    std::printf("\x1b[14;6HX   Save token on microSD (unencrypted)");
                    std::printf("\x1b[15;6HAnyone with the card could access your shared library.");
                } else if (saved) std::printf("\x1b[14;6HSaved on this microSD");
            } else {
                std::printf("\x1b[12;6HCompare all 64 digits with Certificate fingerprint on Mac.");
                std::printf("\x1b[14;6H%.32s\x1b[15;6H%s", mac.fingerprint.c_str(), mac.fingerprint.c_str()+32);
                std::printf("\x1b[17;6HA   Matches, enter code       Y   Reject");
            }
        }
        std::printf("\x1b[20;6H%s", message.c_str());
    }
};
