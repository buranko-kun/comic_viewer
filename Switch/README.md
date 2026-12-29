# Comic Viewer for Switch

Version 0.7 streams comics from the Mac and supports offline reading on microSD.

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

## Read

Select a comic and press A again to read. L and R or left and right turn
pages. ZR zooms in, ZL zooms out, the left stick pans and X fits the page.
Y rotates by 90 degrees. Minus toggles the controls. A retries a failed page.
B returns to details and Plus exits. A request already in progress can take
up to eight seconds to finish. Pages are JPEGs with a 1,600 pixel maximum
edge and an 8 MiB transfer cap. The reader holds two decoded pages.

The reader saves a local bookmark when a page appears. Closing a streamed
comic posts the last displayed page to the Mac. If the Switch and Mac
positions differ after an unsuccessful sync or offline session, choose A for
the Switch position or X for the Mac. B cancels without choosing either.

## Downloads

Press X on a comic's Library details to download its pages. Allow enough
space for the entire book. B pauses after the current request. Downloads
shows partial copies as Paused. Reconnect to the same Mac and press A on
the paused item's details to resume. Remove and download again if the Mac
copy changed, since page contents can change without changing the page count.

Open Downloads from Home without connecting, select a completed comic,
and press A again to read. After reconnecting, X on its details offers
to replace the Mac bookmark with the offline position. Y then A removes
the downloaded pages but preserves the bookmark. Files under
`/switch/ComicViewer/books` include unencrypted pages, titles, identifiers
and reading positions. Forgetting a connection leaves those files in place.

## Hardware smoke test

- Move up from Connect to Mac to wrap to About. Move down to return.
- Press A on Controller test. Hold the directions, face buttons and triggers
  to check highlighting. Release each button and check it clears.
- B returns to the selected row. Plus exits from any screen.
- Repeat in handheld and docked modes with paired controllers.
- Check portrait rotation, page turns, zoom boundaries and resume on Mac.
- Pause a download, resume, then relaunch without Wi-Fi and read it.
- Reconnect, sync the offline bookmark, and confirm the page on the Mac.

## Build

With devkitPro's switch-dev and the Switch ports for mbedTLS, json-c,
libjpeg-turbo, FreeType, HarfBuzz, PNG, bzip2 and zlib installed and DEVKITPRO set, run
`make -C Switch` from the repository root. Output goes to
`Switch/build/ComicViewer.nro`. CI uses a pinned devkitA64 container.
The menu test also runs on a host with a C++17 compiler using
`g++ -std=c++17 -ISwitch/source Switch/tests/menu.cpp -o menu-test && ./menu-test`.
