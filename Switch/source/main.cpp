#include <switch.h>
#include <cstdio>
#include "menu.hpp"
#include "pairing.hpp"

int browse(const Mac&, PadState&, bool);
namespace {
constexpr const char* labels[] = {"Connect to Mac", "Library", "Downloads", "Controller test", "About"};
static_assert(sizeof(labels) / sizeof(labels[0]) == Menu::count);

void draw(const Menu& menu, u64 held, const Pairing& pairing) {
    consoleClear();
    std::printf("\x1b[3;6H\x1b[36mCOMIC VIEWER\x1b[0m    /    SWITCH                     %s",
                pairing.busy ? "CONNECTING" : pairing.online() ? "CONNECTED" : "OFFLINE");
    std::printf("\x1b[5;6H--------------------------------------------------------------");
    if (!menu.detail) {
        std::printf("\x1b[8;6HHOME");
        for (int i = 0; i < Menu::count; ++i) {
            std::printf("\x1b[%d;6H%s  %-25s\x1b[0m", 11 + 3*i,
                        i == menu.row ? "\x1b[46;30m >" : "  ", labels[i]);
        }
        std::printf("\x1b[24;6HUp / Down   Move      A   Open      +   Exit");
    } else {
        std::printf("\x1b[8;6H\x1b[36m%s\x1b[0m", labels[menu.row]);
        if (menu.row == 0) {
            pairing.draw();
        } else if (menu.row == 1) {
            std::printf("\x1b[11;6H%s", pairing.online() ? "Cannot initialize display. Press B and retry." : "Connect to your Mac before opening Library.");
        } else if (menu.row == 2) {
            std::printf("\x1b[11;6HDownloads unavailable. Press B and retry.");
        } else if (menu.row == 3) {
            std::printf("\x1b[10;6HHold a button or move the left stick to highlight inputs.");
            struct Key { u64 mask; const char* name; };
            constexpr Key keys[] = {
                {HidNpadButton_AnyUp, "UP"}, {HidNpadButton_AnyDown, "DOWN"},
                {HidNpadButton_AnyLeft, "LEFT"}, {HidNpadButton_AnyRight, "RIGHT"},
                {HidNpadButton_A, "A"}, {HidNpadButton_X, "X"}, {HidNpadButton_Y, "Y"},
                {HidNpadButton_Minus, "-"}, {HidNpadButton_L, "L"}, {HidNpadButton_R, "R"},
                {HidNpadButton_ZL, "ZL"}, {HidNpadButton_ZR, "ZR"}
            };
            int i = 0;
            for (auto key : keys) {
                std::printf("\x1b[%d;%dH%s %-6s\x1b[0m", 13 + (i/4)*3, 6 + (i%4)*12,
                            held & key.mask ? "\x1b[46;30m" : "", key.name);
                ++i;
            }
        } else {
            std::printf("\x1b[11;6HComic Viewer   /   0.7.0");
            std::printf("\x1b[13;6HOffline reader   /   built with devkitPro and libnx");
        }
        std::printf("\x1b[24;6HB   Back      +   Exit");
    }
}
}

int main() {
    consoleInit(nullptr);
    padConfigureInput(1, HidNpadStyleSet_NpadStandard);
    PadState pad;
    padInitializeDefault(&pad);
    Menu menu;
    u64 previous = 0;
    Pairing pairing;
    pairing.available = R_SUCCEEDED(socketInitializeDefault());
    draw(menu, 0, pairing);
    while (appletMainLoop()) {
        padUpdate(&pad);
        const u64 down = padGetButtonsDown(&pad);
        const u64 held = padGetButtons(&pad);
        if (down & HidNpadButton_Plus) menu.handle(Action::quit);
        if (!menu.running) break;
        bool completed = pairing.finish();
        if (down & HidNpadButton_B) menu.handle(Action::back);
        else if (menu.detail && menu.row == 0 && !completed) pairing.handle(down);
        else if ((down & HidNpadButton_A) && (menu.row==2 || (menu.row==1 && pairing.online())) && !pairing.busy) {
            consoleExit(nullptr);
            int result = browse(pairing.server(), pad,menu.row==2);
            if (!result) {
                if (pairing.available) socketExit();
                return 0;
            }
            consoleInit(nullptr);
            menu.detail = result < 0;
        }
        else if (down & HidNpadButton_A) menu.handle(Action::select);
        else if (down & HidNpadButton_AnyUp) menu.handle(Action::up);
        else if (down & HidNpadButton_AnyDown) menu.handle(Action::down);
        if (held != previous || down || completed) draw(menu, held, pairing);
        previous = held;
        consoleUpdate(nullptr);
    }
    pairing.finish(true);
    if (pairing.available) socketExit();
    consoleExit(nullptr);
    return 0;
}
