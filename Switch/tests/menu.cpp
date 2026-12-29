#include <cassert>
#include "menu.hpp"

int main() {
    Menu menu;
    assert(menu.running && !menu.detail && menu.row == 0);
    menu.handle(Action::back);
    assert(menu.running && !menu.detail);
    menu.handle(Action::up);
    assert(menu.row == Menu::count - 1);
    menu.handle(Action::down);
    for (int i = 0; i < Menu::count; ++i) {
        assert(menu.row == i);
        menu.handle(Action::select);
        menu.handle(Action::down);
        assert(menu.detail && menu.row == i);
        menu.handle(Action::back);
        assert(!menu.detail && menu.row == i);
        menu.handle(Action::down);
    }
    assert(menu.row == 0);
    menu.handle(Action::select);
    menu.handle(Action::quit);
    assert(!menu.running);
}
