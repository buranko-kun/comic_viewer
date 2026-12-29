# Comic Viewer for Switch

S3 browses the Mac library and shows covers. Page reading comes in S4.

Download ComicViewer-Switch from a successful Switch Actions run. Extract the zip
to the microSD root so the app is at `/switch/ComicViewer/ComicViewer.nro`.
Launch Comic Viewer from the Homebrew Menu.

## Connect to a Mac

1. Join the same trusted Wi-Fi network and enable sharing on the Mac.
2. Open Connect to Mac and press A. Enter the Mac's IPv4 address and port,
   for example `192.168.1.7:8080`. Omit the scheme and trailing slash.
3. Compare both lines with the Mac's Certificate fingerprint. If any digit
   differs, press Y to reject. Only on a match press A and enter the six-digit
   pairing code. Request a new code on the Mac if it expired.
4. Press A again to test authenticated library access. This reads the HTTP
   status without displaying your library.
5. Optional: press X to remember the device. The token is stored unencrypted
   in `/switch/ComicViewer/device.txt`. Anyone with the file could use your
   library access. Keep it private. On later launches press A to reconnect.
   Y removes the local pairing. Revoke the corresponding device on the Mac
   as well, including after temporary sessions or if the card is lost.

## Browse

After connecting, press B and select Library. The directional buttons or
stick move between cards. L and R jump by 12 items. A opens a folder or
comic details. B returns to the prior selection. X refreshes the current
folder and clears cached covers. Plus exits. If the Mac is still scanning,
try X after it finishes.

The client keeps at most 36 decoded tiles and one listing on screen. It
accepts up to 4 MiB per folder listing and 1 MiB per JPEG. Folders have
icons, since the server provides thumbnails only for comics.

## Hardware smoke test

- Move up from Connect to Mac to wrap to About. Move down to return.
- Press A on Controller test. Hold the directions, face buttons and triggers
  to check highlighting. Release each button and check it clears.
- B returns to the selected row. Plus exits from any screen.
- Repeat in handheld and docked modes with paired controllers.

## Build

With devkitPro's switch-dev and the Switch ports for mbedTLS, json-c,
libjpeg-turbo, FreeType, HarfBuzz, PNG, bzip2 and zlib installed and DEVKITPRO set, run
`make -C Switch` from the repository root. Output goes to
`Switch/build/ComicViewer.nro`. CI uses a pinned devkitA64 container.
The menu test also runs on a host with a C++17 compiler using
`g++ -std=c++17 -ISwitch/source Switch/tests/menu.cpp -o menu-test && ./menu-test`.
