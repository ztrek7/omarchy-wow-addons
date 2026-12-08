# WoW Addons reference

[Back to the README](../README.md) · [Development](../CONTRIBUTING.md)

## Where the addons come from

Browse downloads from CurseForge and WoWInterface. When supplied by the site, the download size or checksum is checked. You can also import a `.zip` you downloaded yourself.

For an existing hand install or ZIP import, you can link the publisher’s public GitHub repository from Installed. The link applies only to that addon in that game folder. GitHub checks look at the latest stable release with a numeric tag (such as `v1.2.3`). It must have one attached `AddonFolder.zip` or `AddonFolder-1.2.3.zip`, named after the installed folder. The app checks the file size and any published SHA-256, then checks the ZIP for the installed folder, release version, and game in the TOC before replacing anything. The manager does not use GitHub’s generated source archives, branches, installers, or arbitrary website download URLs.

Twinmap Forever is recognized by its folder, the WoW Forever client, and its `twinmap.app` TOC website. That website identifies its CurseForge listing and official GitHub repository; the manager does not fetch the website during an update check.

WoWInterface supplies a public addon list. For CurseForge, the app uses the public [instawow catalog](https://github.com/layday/instawow-data), plus [CFWidget](https://www.cfwidget.com/) for logos, details, and file lists. This route does not require the user to supply a CurseForge API key.

CFWidget's copy of a project occasionally stops updating. The app checks each file list against the catalog's last-updated date and won't install an old version from a stale copy. If WoWInterface has an up-to-date copy of the same addon, listed for your game, it installs that instead and tells you. If not, it says so, and you can download the addon from its page and add the `.zip`. The app never swaps in an older version just because it's available.

[Wago](https://addons.wago.io) downloads aren't supported by this app. When an addon is also on Wago, its details link to the Wago page.

## Game detection and beta leftovers

WoW Forever's release client lives in `_forever_` and uses Battle.net product
code `wowf`. The manager reads its version from `.build.info`, including during
preinstallation before the game creates an `Interface` folder.

When build records are available, folders with neither a build record nor a WoW
executable are ignored. This keeps addons left by an uninstalled beta from being
mistaken for an installed game. Those files are not deleted or copied into the
release client; install fresh addons for the selected game through Browse.

## Files it keeps

| What | Where |
| --- | --- |
| Settings (game folder, game version, sites) | `~/.config/wow-addons/config.json` |
| Where addons were installed from and linked GitHub repositories | `~/.local/share/wow-addons/state.json` |
| Addon catalog, refreshed every 6 hours | `~/.cache/wow-addons/` |
| The app itself | `~/.local/share/wow-addons/app` |

The paths above are defaults. `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, and
`XDG_CACHE_HOME` override their respective base directories.
