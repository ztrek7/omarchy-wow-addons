# WoW Addons

An addon manager for World of Warcraft on [Omarchy](https://omarchy.org). Browse addons from CurseForge and WoWInterface, install them in one click, and keep them up to date. You don't need the CurseForge app or an account.

![Browsing addons for WoW Forever, with icons, download counts, and which sites carry each one](assets/browse.png)

## Install

Built for Omarchy 4.x with Quickshell and Python 3. The installer checks for
both commands and Omarchy's shell theme module at
`/usr/share/omarchy/shell/Commons`.

```bash
git clone https://github.com/ztrek7/omarchy-wow-addons
cd omarchy-wow-addons
python3 scripts/install.py
```

Open **WoW Addons** from the app launcher (**Super + Space**).

## Use

1. Choose your game in **Browse** or **Settings**. The app looks in common Wine
   and Proton prefixes; if it misses yours, choose the World of Warcraft folder
   in Settings. Check the detected game and version before installing addons.
2. Search or filter **Browse**, select an addon, and install it. The app also
   tries to install required addons from its supported sources. Keep clicking
   **Install** on other addons to queue them. The app installs them in order.
3. Use **Installed** to check for updates, update, disable, or remove addons.
   Opening the app lists your addons. Click **Check updates** to see progress by addon,
   or leave the app open for its scheduled six-hour check. Select an addon with an update
   and open **What changed?** for highlights and a link to the source. Some releases may
   not have usable notes. If the offered file changes before you install, check again. To
   uninstall several addons together, check their boxes, click **Remove selected**,
   and confirm.

![Installed addons with their versions and status, and details for Questie](assets/installed.png)

Disabling moves addon folders to `Interface/AddOns.disabled`, affecting every
character. Removed or replaced addons go to the trash; settings in the game's
`WTF` folder are left alone. If WoW is open, type `/reload` after changes.

## Sources and limits

- **CurseForge and WoWInterface** power Browse. For a manually installed or
  ZIP-imported addon, select it in **Installed → Link GitHub source…**, paste
  the publisher’s public repository URL, then click **Check updates**.
  GitHub projects must publish a stable release with a packaged addon ZIP.
  Wago downloads and arbitrary website or ZIP URLs are not supported.
- Game labels come from the sites' listings, not a promise that an addon works
  with your client. **Any game version** can expose addons listed for other games.
- CurseForge listings depend on community catalog data and CFWidget. When a
  file list is stale, the app refuses it and may use a suitable WoWInterface
  listing instead. If neither works, download the ZIP yourself and add it.
- Addons copied into the game by hand can be checked when their metadata identifies a
  supported source for your game. The manager recognizes `twinmap.app` for Twinmap
  Forever without a link: it checks CurseForge first, then the official GitHub
  release if CurseForge can't answer. Other ZIP imports stay as-is unless you link them.
- If two version strings cannot be reliably ordered, the app reports that
  instead of offering a possible downgrade.

See the [reference](docs/REFERENCE.md) for catalog behavior and stored files.

## Update the manager

The manager checks for a new stable GitHub release every six hours while
the app stays open. You can also use **Settings → Check for update**. When a newer release
is available, choose **Update to…** in the installed app, then close and reopen
WoW Addons from the launcher. Updating the manager preserves your addons and settings.

To install the current development version from your original checkout, close
the app and run:

```bash
git pull --ff-only
python3 scripts/install.py
```

## Remove the manager

From the checkout:

```bash
python3 scripts/install.py --uninstall
```

This removes the app, launcher entry, and icon. Your addons, settings, and state remain.

## Problems and development

Open an [issue](https://github.com/ztrek7/omarchy-wow-addons/issues/new/choose).
Use **Settings → Copy details for a report** to collect useful diagnostics.
See [CONTRIBUTING.md](CONTRIBUTING.md) for offline tests and running from a checkout.

## License

MIT. The CurseForge and WoWInterface logos belong to those sites. They're only used to show where an addon comes from.

This project isn't affiliated with Blizzard Entertainment, CurseForge, WoWInterface, or Wago. World of Warcraft is a trademark of Blizzard Entertainment, Inc.
