#pragma once

enum class Action { up, down, select, back, quit };

struct Menu {
    static constexpr int count = 5;
    int row = 0;
    bool detail = false;
    bool running = true;

    void handle(Action action) {
        if (action == Action::quit) running = false;
        else if (action == Action::back) detail = false;
        else if (!detail) {
            if (action == Action::select) detail = true;
            if (action == Action::up) row = (row + count - 1) % count;
            if (action == Action::down) row = (row + 1) % count;
        }
    }
};
