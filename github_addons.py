"""Public GitHub Releases for addons linked from Installed."""
import re
from urllib.parse import urlsplit

from library import Problem, folders
import sources
import wowdir

API = "api.github.com"
DOWNLOAD_HOSTS = ("github.com", "release-assets.githubusercontent.com")
REPO = r"[a-z0-9](?:[a-z0-9-]{0,37}[a-z0-9])?/[a-z0-9_][a-z0-9_.-]{0,99}"
VERSION = r"v?[0-9]{1,9}(?:\.[0-9]{1,9}){0,5}"


def repo_from_url(text):
    match = re.fullmatch(rf"https://github\.com/({REPO})(?:/releases)?/?", text.strip(), re.I | re.ASCII)
    return match[1].lower() if match else None


def valid_repo(repo):
    return bool(re.fullmatch(REPO, repo, re.ASCII))


def archive_version(filename, folder):
    match = re.fullmatch(rf"{re.escape(folder)}[-_]({VERSION})\.zip", filename, re.I | re.ASCII)
    return match[1].lower().removeprefix("v") if match else ""


def release_url(repo, tag):
    if valid_repo(repo) and re.fullmatch(VERSION, tag, re.ASCII):
        return f"https://github.com/{repo}/releases/tag/{tag}"
    return ""


def release(repo, folder, release_id=None, timeout=10):
    if not valid_repo(repo) or (release_id is not None and (type(release_id) is not int or release_id <= 0)):
        raise Problem("The GitHub repository or release is invalid.")
    path = release_id if release_id is not None else "latest"
    data = sources.fetch_json(f"https://{API}/repos/{repo}/releases/{path}", hosts=(API,), exact_hosts=True,
                              limit=2 * 1024**2, timeout=timeout)
    if not isinstance(data, dict) or data.get("draft") is not False or data.get("prerelease") is not False:
        raise Problem("No stable GitHub release was found.")
    tag, number = data.get("tag_name"), data.get("id")
    if not isinstance(tag, str) or not (page := release_url(repo, tag)) or type(number) is not int or number <= 0:
        raise Problem("The GitHub release doesn't have a supported version tag (like v1.2.3).")
    if release_id is not None and number != release_id:
        raise Problem("GitHub returned a different release.")
    version = tag.removeprefix("v")
    assets = data.get("assets")
    candidates = []
    for asset in assets if isinstance(assets, list) else []:
        if not isinstance(asset, dict) or asset.get("state") != "uploaded":
            continue
        name = asset.get("name")
        if not isinstance(name, str) or not re.fullmatch(r"[a-z0-9_.-]+\.zip", name, re.I | re.ASCII):
            continue
        if name.lower() == f"{folder.lower()}.zip" or archive_version(name, folder) == version:
            candidates.append(asset)
    if len(candidates) != 1:
        raise Problem(f"Expected one published {folder}.zip or {folder}-{version}.zip asset; found {len(candidates)}. Source archives aren't used.")
    asset = candidates[0]
    url, size, revision = asset.get("browser_download_url"), asset.get("size"), asset.get("id")
    if (not isinstance(url, str) or not sources.trusted(url, ("github.com",), exact=True)
            or type(size) is not int or not 0 < size <= sources.MAX_DOWNLOAD or type(revision) is not int or revision <= 0):
        raise Problem("GitHub didn't provide a valid addon ZIP download.")
    tail = f"/releases/download/{tag}/{asset['name']}"
    parts = urlsplit(url)
    if parts.query or parts.fragment or parts.path[:-len(tail)].lower() != f"/{repo}" or not parts.path.endswith(tail):
        raise Problem("GitHub didn't return a download from the linked repository and release.")
    digest = asset.get("digest") or ""
    if not isinstance(digest, str) or (digest and not re.fullmatch(r"sha256:[a-f0-9]{64}", digest)):
        raise Problem("GitHub returned an unsupported ZIP checksum.")
    return {"version": version, "tag": tag, "releaseId": number, "fileId": revision, "folder": folder,
            "url": page, "download": url, "size": size, "sha256": digest.removeprefix("sha256:"), "body": data.get("body")}


def verify_archive(staged, row, game, version):
    """Check the actual TOC and existing folder ownership before replacing anything."""
    main = row["folder"]
    if main not in staged:
        raise Problem(f"The ZIP doesn't contain the installed {main} folder. Nothing was installed.")
    meta = wowdir.read_addon(staged[main], game)
    flavours = {wowdir.game_flavour(f"{i // 10000}.{i // 100 % 100}.{i % 100}") for i in meta["interfaces"]}
    if not meta["loadable"] or not game.get("flavour") or game["flavour"] not in flavours:
        raise Problem("The ZIP doesn't list support for the selected game. Nothing was installed.")
    if sources.compare_versions(meta["version"], version) != 0:
        raise Problem("The ZIP's addon version doesn't match the release. Nothing was installed.")
    owned = {d["name"] for d in row["dirs"]}
    existing = {n.casefold() for n in folders(game) if n not in owned}
    if existing.intersection(n.casefold() for n in staged) or len({n.casefold() for n in staged}) != len(staged):
        raise Problem("The ZIP would overwrite another addon's folder. Nothing was installed.")
