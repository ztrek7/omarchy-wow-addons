"""Installed addons: list, enable, disable, remove, and place new folders.

Disabling moves folders to Interface/AddOns.disabled so the change applies to
every character and survives the game rewriting WTF/.../AddOns.txt on logout.
Nothing is deleted outright: replaced and removed folders go to the trash.
"""
import datetime
import json
import os
from pathlib import Path
import re
import shutil
import tempfile
import time
import urllib.parse

import wowdir

DATA = Path(os.environ.get("XDG_DATA_HOME") or wowdir.HOME / ".local/share")
STATE = DATA / "wow-addons" / "state.json"
TRASH = DATA / "Trash"
STAGING_PREFIX = ".wow-addons-staging-"
UPDATABLE = ("wowinterface", "curseforge")


class Problem(Exception):
    """A failure the user can act on; its message is shown as-is."""


def now():
    return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")


def load_state():
    try:
        data = json.loads(STATE.read_text())
        return data if isinstance(data, dict) and isinstance(data.get("installs"), dict) else {"installs": {}}
    except (OSError, ValueError):
        return {"installs": {}}


def save_state(state):
    wowdir.write_atomic(STATE, json.dumps(state, indent=2) + "\n")


def packages(state, game):
    return state["installs"].setdefault(game["addons"], [])


def github_links(state, game):
    return state.setdefault("githubLinks", {}).setdefault(game["addons"], {})


def locations(game):
    addons = Path(game["addons"])
    return addons, addons.parent / wowdir.DISABLED_DIR


def folders(game):
    """{folder name: (path, enabled)} across enabled and disabled locations; enabled wins on duplicates."""
    enabled, disabled = locations(game)
    found = {}
    for base, is_enabled in ((disabled, False), (enabled, True)):
        try:
            children = list(base.iterdir())
        except OSError:
            continue
        for child in children:
            if child.is_dir() and not child.name.startswith("."):
                found[child.name] = (child, is_enabled)
    return found


def prefix(name):
    return re.split(r"[-_ ]", name, maxsplit=1)[0].lower()


def group_unmanaged(names, meta):
    """Fold module folders (DBM-Raids depends on DBM-Core) into the addon they extend."""
    parent = {}
    for name in names:
        info = meta[name]
        candidates = [info["group"]] if info["group"] in names and info["group"] != name else []
        candidates += [d for d in info["dependencies"] if d in names and d != name and prefix(d) == prefix(name)]
        if candidates:
            parent[name] = candidates[0]

    def root(name, seen=()):
        up = parent.get(name)
        return name if not up or up in seen else root(up, seen + (name,))

    groups = {}
    for name in sorted(names, key=str.lower):
        groups.setdefault(root(name), []).append(name)
    return groups


def state_label(dirs):
    states = {d["enabled"] for d in dirs}
    return "enabled" if states == {True} else "disabled" if states == {False} else "partial"


def list_addons(game, state=None):
    state = load_state() if state is None else state
    present = folders(game)
    meta = {name: wowdir.read_addon(path, game) for name, (path, _) in present.items()}
    rows, owned = [], set()
    records = packages(state, game)
    github = github_links(state, game)
    for record in list(records):
        dirs = [d for d in record["dirs"] if d in present]
        if not dirs:
            records.remove(record)  # Deleted outside the app.
            continue
        owned.update(dirs)
        rows.append(row(record["key"], dirs, present, meta, record, github.get(record["key"])))
    unmanaged = [name for name in present if name not in owned]
    for main, members in group_unmanaged(unmanaged, meta).items():
        key = "local:" + main
        rows.append(row(key, members, present, meta, None, github.get(key), main))
    for key in github.keys() - {r["id"] for r in rows}:
        del github[key]
    rows.sort(key=lambda r: r["name"].lower())
    return rows


def row(key, dirs, present, meta, record, github=None, main=None):
    record = record or {}
    main = main or record.get("folder")
    if main not in dirs:
        # Older install records may only list the folders. Use a shared core when there is one.
        groups = group_unmanaged(dirs, meta)
        main = next(iter(groups)) if len(groups) == 1 else min(dirs, key=lambda d: (len(d), d.lower()))
    info = meta[main]
    entries = [{"name": d, "title": meta[d]["title"], "enabled": present[d][1], "outOfDate": meta[d]["outOfDate"],
                "loadable": meta[d]["loadable"], "path": str(present[d][0])} for d in sorted(dirs, key=str.lower)]
    # Required addons (## Dependencies) that aren't installed, or are installed but disabled.
    own = {d.lower() for d in dirs}
    installed = {name.lower(): enabled for name, (_, enabled) in present.items()}
    needs = sorted({dep for d in dirs for dep in meta[d]["dependencies"]
                    if dep.lower() not in own and not dep.lower().startswith("blizzard_")}, key=str.lower)
    missing = [dep for dep in needs if dep.lower() not in installed]
    turned_off = [dep for dep in needs if installed.get(dep.lower()) is False]
    if github:
        links = [{"source": "github", "id": github}]
    else:
        if record.get("source") in UPDATABLE:
            declared = [{"source": record["source"], "id": record["sourceId"]}]
        else:
            # A ZIP is pinned unless explicitly linked or its publisher is recognized.
            declared = [] if record.get("source") == "file" else info["links"]
        links = declared + [l for l in info["websiteSources"] if all(d["source"] != l["source"] for d in declared)]
    return {
        "id": key,
        "name": record.get("name") or info["title"],
        "version": record.get("version") or info["version"],
        "tocVersion": info["version"],
        "author": record.get("author") or info["author"],
        "notes": info["notes"],
        "website": record.get("url") or info["website"],
        "category": record.get("category") or info["category"],
        "interfaces": info["interfaces"],
        "savedVariables": sorted({v for d in dirs for v in meta[d]["savedVariables"]}),
        "dirs": entries,
        "state": state_label(entries),
        "outOfDate": any(e["outOfDate"] for e in entries),
        "loadable": any(e["loadable"] for e in entries),
        "managed": bool(record),
        "source": record.get("source", "manual"),
        "sourceId": record.get("sourceId", ""),
        "updated": record.get("updated", 0),
        "installedAt": record.get("installedAt", ""),
        "path": entries[[e["name"] for e in entries].index(main)]["path"],
        "folder": main,
        "github": github or "",
        "knownPublisher": bool(info["websiteSources"]),
        "links": links,
        "requires": needs,
        "missing": missing,
        "requiresDisabled": turned_off,
    }


def find_row(game, key, state):
    match = next((r for r in list_addons(game, state) if r["id"] == key), None)
    if not match:
        raise Problem("That addon is no longer installed. Refresh to see the current folder.")
    return match


def set_enabled(game, key, enable, state=None):
    state = load_state() if state is None else state
    target = find_row(game, key, state)
    enabled, disabled = locations(game)
    source, destination = (disabled, enabled) if enable else (enabled, disabled)
    moving = [d["name"] for d in target["dirs"] if d["enabled"] != enable]
    clashes = [name for name in moving if (destination / name).exists()]
    if clashes:
        raise Problem(f"Both {enabled.name} and {disabled.name} contain {', '.join(clashes)}. Remove one copy first.")
    destination.mkdir(exist_ok=True)
    for name in moving:
        os.rename(source / name, destination / name)
    save_state(state)
    verb = "Enabled" if enable else "Disabled"
    return f"{verb} {target['name']} ({len(moving)} folder{'s' if len(moving) != 1 else ''})."


def trash(path):
    """Move a path to the freedesktop trash so a mistaken removal can be undone."""
    path = Path(path)
    files, info = TRASH / "files", TRASH / "info"
    files.mkdir(parents=True, exist_ok=True)
    info.mkdir(parents=True, exist_ok=True)
    name, counter = path.name, 1
    while (files / name).exists() or (info / f"{name}.trashinfo").exists():
        counter += 1
        name = f"{path.name}.{counter}"
    stamp = datetime.datetime.now().strftime("%Y-%m-%dT%H:%M:%S")
    (info / f"{name}.trashinfo").write_text(
        f"[Trash Info]\nPath={urllib.parse.quote(str(path.absolute()))}\nDeletionDate={stamp}\n")
    shutil.move(str(path), str(files / name))
    return files / name


def copies(game, name):
    """Every copy of a folder: the listing shows one when both AddOns and AddOns.disabled have it."""
    return [base / name for base in locations(game) if (base / name).is_dir()]


def remove(game, key, state=None):
    state = load_state() if state is None else state
    target = find_row(game, key, state)
    records = packages(state, game)
    for d in target["dirs"]:
        # Trash the hidden copy too, or it would reappear as a disabled addon.
        for path in copies(game, d["name"]):
            trash(path)
    records[:] = [r for r in records if r["key"] != key]
    github_links(state, game).pop(key, None)
    save_state(state)
    note = " Its saved settings stay in WTF." if target["savedVariables"] else ""
    count = len(target["dirs"])
    return f"Moved {target['name']} to the trash ({count} folder{'s' if count != 1 else ''}).{note}"


def install(game, staged, record, state=None, replaces=None):
    """Move staged addon folders into place.

    staged maps folder name -> extracted path on the same filesystem as AddOns.
    replaces is the installed addon this one takes over, when it comes from a
    different site than before (an update that fell back to the other site).
    Folders keep their current enabled/disabled location, and new ones stay off
    when the whole package was turned off. Existing copies go to the trash, and
    so do folders the previous version had but this one doesn't.
    """
    state = load_state() if state is None else state
    old = next((r for r in list_addons(game, state) if r["id"] == (replaces or record["key"])), None)
    records = packages(state, game)
    enabled, disabled = locations(game)
    enabled.mkdir(parents=True, exist_ok=True)
    present = folders(game)
    keys = {record["key"], replaces or record["key"]}
    previous = [r for r in records if r["key"] in keys]
    was_off = bool(old) and old["state"] == "disabled"
    replaced = []
    for name, source in staged.items():
        destination = disabled if was_off else enabled
        if name in present:
            destination = enabled if present[name][1] else disabled
            for path in copies(game, name):
                trash(path)
            replaced.append(name)
        destination.mkdir(exist_ok=True)
        os.rename(source, destination / name)
    # Only folders an install here put in place are retired; a hand install's grouping is a guess.
    retired = sorted({d for r in previous for d in r["dirs"] if d not in staged and d in present}, key=str.lower)
    for name in retired:
        for path in copies(game, name):
            trash(path)
    # A folder belongs to one package; the newest install takes it over.
    for other in records:
        if other["key"] not in keys:
            other["dirs"] = [d for d in other["dirs"] if d not in staged]
    records[:] = [r for r in records if r["key"] not in keys and r["dirs"]]
    first = next((r.get("installedAt") for r in previous if r.get("installedAt")), None)
    record = dict(record, dirs=sorted(staged, key=str.lower), installedAt=first or now())
    if old and old["folder"] in staged and not record.get("folder"):
        record["folder"] = old["folder"]
    if previous:
        record["updatedAt"] = now()
    records.append(record)
    save_state(state)
    return {"replaced": replaced, "retired": retired, "record": record}


def staging_dir(game):
    """A scratch folder beside AddOns, so moving extracted folders into place is a rename."""
    parent = Path(game["addons"]).parent
    parent.mkdir(parents=True, exist_ok=True)
    # Clear out folders left behind by an install that was interrupted a day or more ago.
    for old in parent.glob(STAGING_PREFIX + "*"):
        try:
            if time.time() - old.stat().st_mtime > 86400:
                shutil.rmtree(old, ignore_errors=True)
        except OSError:
            pass
    return Path(tempfile.mkdtemp(prefix=STAGING_PREFIX, dir=parent))
