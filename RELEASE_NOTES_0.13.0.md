# Tokenboard 0.13.0

Tokenboard now runs on Linux and Windows too. Both apps are in beta. They count with the same code as the Mac app, so the same logs give the same day.

## What's new

- **Tokenboard for Linux (beta).** For Ubuntu 24.04, Debian 13, Fedora 40 and newer, on x64 and Arm. One file to install: a `.deb`, or a `.tar.gz` for other distributions. The dial sits in the tray of KDE, Xfce and others, and on Ubuntu. GNOME elsewhere shows no tray without its AppIndicator extension; open Tokenboard from the launcher there.
- **Tokenboard for Windows (beta).** For Windows 10 version 1809 or newer and Windows 11. One installer, for you alone, without an administrator. The dial sits beside the clock, at first behind the arrow. Computers with an Arm processor need Windows 11.
- **One look.** The front page and every page behind it have the Mac app's layout, colours and icons, in light and dark. Menus, folder pickers and larger text are your system's own.
- **The same promises.** Your usage stays on your computer. The only downloads are the price list and the newest version number, and only after you allow them.

[How to install each of them](https://github.com/Typiqally/tokenboard#install)

## What beta means

Every change is tested on Ubuntu 24.04, Windows 11 and Windows Server 2022, but only on virtual machines: not yet on ordinary computers, with a graphics card or a second screen. Discord sharing on Windows and the Narrator screen reader have not been tried. The Windows installer is not signed yet, so Windows warns that it does not know the publisher; the README says how to check the file first. Please [report what looks off](https://github.com/Typiqally/tokenboard/issues).

## On the Mac

The Mac app looks and works as in 0.12.0. One fix: a refresh no longer waits for reminders to be delivered before it counts as finished.

The database format is the same as in 0.12.0, so your history stays as it is. Homebrew users run `brew upgrade --cask tokenboard`; remove quarantine from the upgraded app again, as on first install.
