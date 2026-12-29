# Comic Viewer for Switch

S1 is an offline controller preview. No server, credentials or comic files are needed.

Download ComicViewer-Switch from a successful Switch Actions run. Extract the zip
to the microSD root so the app is at `/switch/ComicViewer/ComicViewer.nro`.
Launch Comic Viewer from the Homebrew Menu.

## Hardware smoke test

- Move up from Library to wrap to About. Move down to return.
- Press A on Controller test. Hold the directions, face buttons and triggers
  to check highlighting. Release each button and check it clears.
- B returns to the selected row. Plus exits from any screen.
- Repeat in handheld and docked modes with paired controllers.

## Build

With devkitPro's switch-dev toolchain installed and DEVKITPRO set, run
`make -C Switch` from the repository root. Output goes to
`Switch/build/ComicViewer.nro`. CI uses a pinned devkitA64 container.
The menu test also runs on a host with a C++17 compiler using
`g++ -std=c++17 -ISwitch/source Switch/tests/menu.cpp -o menu-test && ./menu-test`.
