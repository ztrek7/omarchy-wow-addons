"""Read-only, best-effort summaries for the exact file an update check offered."""
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from html import unescape
from html.parser import HTMLParser
import re

from library import Problem
import github_addons
import sources
import wowdir

CF_HOST = "www.curseforge.com"
GITHUB_API = "api.github.com"
MAX_FILES = 4
MAX_PRS = 5
MAX_BULLETS = 8
TIMEOUT = 5


@dataclass
class Line:
    text: str
    heading: int = 0
    links: tuple = ()
    bullet: bool = False


class NoteHTML(HTMLParser):
    blocks = {"p", "div", "li", "br", "ul", "ol", "tr", "blockquote", "hr", *(f"h{n}" for n in range(1, 7))}

    def __init__(self):
        super().__init__()
        self.lines, self.words, self.links = [], [], []
        self.heading = 0
        self.bullet = False
        self.hidden = None
        self.credit = False

    def flush(self):
        text = " ".join("".join(self.words).split())
        if text:
            self.lines.append(Line(text, self.heading, tuple(self.links), self.bullet))
        self.words, self.links = [], []

    def handle_starttag(self, tag, attrs):
        if tag in {"script", "style"}:
            self.hidden = tag
        if self.hidden:
            return
        if tag in self.blocks:
            self.flush()
        if tag.startswith("h") and tag[1:].isdigit():
            self.heading = int(tag[1:])
        if tag == "li":
            self.bullet = True
        if tag == "a":
            url = dict(attrs).get("href") or ""
            self.links.append(url)
            # Packager credit such as “(Author)” linked to an individual commit.
            self.credit = bool(re.fullmatch(r"https://github\.com/[^/]+/[^/]+/commit/[0-9a-f]+", url, re.I)
                               and "".join(self.words).rstrip().endswith("("))

    def handle_endtag(self, tag):
        if tag == self.hidden:
            self.hidden = None
        if self.hidden:
            return
        if tag in self.blocks:
            self.flush()
        if tag.startswith("h") and tag[1:].isdigit():
            self.heading = 0
        if tag == "li":
            self.bullet = False
        if tag == "a":
            self.credit = False

    def handle_data(self, data):
        if not self.hidden and not self.credit:
            self.words.append(data)


MARKDOWN_LINK = re.compile(r"\[([^\]\n]+)\]\((https?://[^\s)]+)\)")
MARKDOWN_BOLD = re.compile(r"(\*\*|__)(?=\S)(.+?)(?<=\S)\1")
BULLET = re.compile(r"^(?:[-*+•]|\d+[.)])\s+")


def note_lines(raw):
    text = raw if isinstance(raw, str) else ""
    # Keep author-supplied links available for PR resolution, even when not shown.
    text = sources.BBCODE_MEDIA.sub("", text)
    text = sources.BBCODE_LINK.sub(lambda m: f"[{m[2]}]({m[1]})", text)
    text = re.sub(r"\[\*\]", "\n- ", text)
    text = re.sub(r"\[/?(?:b|i|u|s|color|size|font|list|quote|code|url)(?:=[^\]]+)?\]", "", text, flags=re.I)
    if re.search(r"<\s*(?:p|div|li|br|h[1-6]|a|ul|ol|script|style)\b", text, re.I):
        parser = NoteHTML()
        parser.feed(text)
        parser.close()
        parser.flush()
        return parser.lines
    lines, continued = [], False
    for raw_line in unescape(text).splitlines():
        line = raw_line.strip()
        if not line:
            continued = False
            continue
        heading = re.match(r"^(#{1,6})\s+", line)
        bullet = bool(BULLET.match(line))
        line = BULLET.sub("", line) if bullet else re.sub(r"^#{1,6}\s+", "", line)
        links = tuple(MARKDOWN_LINK.findall(line))
        line = MARKDOWN_BOLD.sub(r"\2", MARKDOWN_LINK.sub(r"\1", line)).strip()
        urls = tuple(url for _, url in links)
        if continued and not bullet and not heading and raw_line.startswith((" ", "\t")):
            lines[-1].text += " " + line
            lines[-1].links += urls
        else:
            lines.append(Line(line, len(heading[1]) if heading else 0, urls, bullet))
            continued = bullet
    return lines


VERSION_TOKEN = re.compile(r"(?<![\w.])v?\d+(?:\.\d+)*(?:[-_](?:alpha|beta|rc|release|stable|final|r\d+|[a-z]{3,})\d*)?(?![\w.])", re.I)


def version_token(value):
    return re.sub(r"[-_](?:release|stable|final)$", "", value.lower().removeprefix("v"))


def version_at(line, known):
    if line.bullet:
        return None
    text = re.sub(r"\b\d{4}-\d\d-\d\d\b", "", line.text).strip()
    for match in VERSION_TOKEN.finditer(text):
        token = version_token(match[0])
        before = text[:match.start()].strip(" []():")
        after = text[match.end():].strip(" []():-–—")
        if before and not line.heading and not re.fullmatch(r"(?:version|ver\.?|release)", before, re.I):
            continue
        if not line.heading and after and not re.match(r"(?:changes|release|notes|\d{1,2}/\d{1,2})\b", after, re.I):
            continue
        if token in known or "." in token or (not before and not after):
            return token
    return None


def version_sections(lines, target, installed="", exact_file=False):
    """Select a target section, and any provably newer sections in a WoWInterface history."""
    target, installed = version_token(target), version_token(installed)
    if exact_file:
        # CF display names often wrap versions with addon names/game labels or use a zip filename.
        candidates = {version_token(m[0]) for m in VERSION_TOKEN.finditer(target.removesuffix(".zip"))}
        if len(candidates) == 1:
            target = candidates.pop()
    positions = [(i, token) for i, line in enumerate(lines) if (token := version_at(line, {target, installed}))]
    if not positions:
        return (lines, True) if exact_file else ([], False)
    start, first = positions[0]
    if first != target and not (exact_file and target.startswith(first + "-") and "-" not in first
                                and target.split("-", 1)[1] in {"forever", "classic", "retail", "mainline", "era", "tbc", "wrath", "mists", "cata", "vanilla", "titan"}):
        return [], False
    end = positions[1][0] if len(positions) > 1 else len(lines)
    if exact_file:
        return lines[start + 1:end], True
    # Don't guess about earlier versions if the author doesn't list the installed one or
    # the intervening headings don't form a descending version history.
    previous = first
    for i, token in positions[1:]:
        if sources.compare_versions(previous, token) != 1:
            break
        if token == installed:
            boundaries = {pos for pos, _ in positions}
            return [line for pos, line in enumerate(lines[start + 1:i], start + 1) if pos not in boundaries], True
        previous = token
    return lines[start + 1:end], False


REPO = r"([a-z0-9-]{1,39}/[a-z0-9_.-]{1,100})"
GH_LINK = re.compile(r"https://github\.com/" + REPO + r"/(?:pull|issues|compare|commit|tree|releases)(?:/|$)", re.I)
PR_LINK = re.compile(r"https://github\.com/" + REPO + r"/pull/(\d{1,10})(?:[/?#]|$)", re.I)
BARE_PR = re.compile(r"^(?:merge(?:d)?\s+(?:pull request\s+|PR\s+)?|pull request\s+|PR\s+)?(?:\(#?(\d{1,10})\)|#(\d{1,10})|(?:PR|request)\s+(\d{1,10}))(?:\s+from\s+\S+)?\.?$", re.I)
NAMED_PR = re.compile(r"^(?:(?:merged?\s+)?(?:pull request|PR)\s+)?" + REPO + r"#(\d{1,10})\.?$", re.I)
NOISE = re.compile(r"^(?:merge\b|(?:full\s+)?changelog\b|(?:build|version|release|tag|commit|packag(?:e|ing))\s*[:#\d]|"
                   r"(?:virustotal|sha-?256)\s*:|"
                   r"(?:bump(?:ed)?|updat(?:e|ed)|set)\s+(?:(?:the\s+)?(?:toc|interface|version)|\.toc)\b|"
                   r"(?:remove unused code|minor (?:fixes|changes)|bug fixes|(?:various|miscellaneous) (?:bug )?fixes|"
                   r"(?:fixed|fix) (?:a )?(?:bugs?|issues?)|work in progress|initial release|known issues|new features(?: and fixes)?)\.?$|"
                   r"(?:no (?:user.facing |notable )?changes|thanks\b|credits\b|https?://|/reload\b|"
                   r"@\S+\s+made their first contribution\b|(?:\w+\s+)?(?:ci|workflow)\s+(?:changes|updates)\b))", re.I)


def pr_reference(line, repo):
    if match := NAMED_PR.fullmatch(line.text):
        return match[1].lower(), match[2]
    match = BARE_PR.fullmatch(line.text)
    if not match and not re.fullmatch(r"(?:merged?\s+)?(?:pull request|PR)[:.]?", line.text, re.I):
        return None
    links = {m.groups() for url in line.links if (m := PR_LINK.match(url))}
    number = next((n for n in match.groups() if n), None) if match else None
    if links:
        if len(links) == 1:
            owner, linked = links.pop()
            if not number or number == linked:
                return owner.lower(), linked
        return None
    return (repo, number) if repo and number else None


def pr_title(ref):
    repo, number = ref
    if repo.split("/")[1] in {".", ".."}:
        return ""
    try:
        data = sources.fetch_json(f"https://{GITHUB_API}/repos/{repo}/pulls/{number}", hosts=(GITHUB_API,), limit=256 * 1024, timeout=TIMEOUT)
    except Problem:
        return ""
    return data.get("title", "") if isinstance(data, dict) and data.get("merged_at") and data.get("number") == int(number) else ""


def concise(text):
    text = " ".join(text.replace("`", "").split()).strip()
    text = re.sub(r"\s*(?:\(\s*\)|\(#\d+\)|by @\S+ in https://\S+)\s*\.?$", "", text).strip()
    if NOISE.search(text) or len(text.split()) < 3 or not re.search(r"[A-Za-zÀ-ž]", text):
        return ""
    if len(text) <= 195:
        return text
    first = re.split(r"(?<=[.!?])\s+(?=[A-Z])", text, maxsplit=1)[0]
    return first if 26 <= len(first) <= 195 else text[:192].rsplit(" ", 1)[0].rstrip(",;:-") + "…"


def highlights(groups):
    candidates = []
    for lines in groups:
        repos = {m[1].lower() for line in lines for url in line.links if (m := GH_LINK.match(url))}
        repo = next(iter(repos)) if len(repos) == 1 else None
        for line in lines:
            if not line.heading:
                ref = pr_reference(line, repo)
                if ref:
                    candidates.append(("", ref))
                elif text := concise(line.text):
                    candidates.append((text, None))
    refs = list(dict.fromkeys(ref for _, ref in candidates if ref))[:MAX_PRS]
    with ThreadPoolExecutor(max_workers=MAX_PRS) as pool:
        titles = dict(zip(refs, pool.map(pr_title, refs)))
    seen, bullets = set(), []
    for text, ref in candidates:
        text = concise(titles.get(ref) or "") if ref else text
        key = text.rstrip(".!?").casefold()
        if text and key not in seen:
            seen.add(key)
            bullets.append(text)
    return bullets


def numeric(value):
    return int(value) if re.fullmatch(r"[0-9]{1,16}", str(value)) else 0


def cf_range(offer, files):
    target, installed = offer["revision"], numeric(offer.get("installedRevision"))
    flavour = offer.get("flavour")
    eligible = {f["id"]: f for f in files if isinstance(f, dict) and numeric(f.get("id")) and isinstance(f["id"], int)
                and f.get("type") == "release" and str(f.get("name", "")).lower().endswith(".zip")
                and flavour and any(wowdir.game_flavour(str(v)) == flavour for v in f.get("versions") or [])}
    label = lambda f: f.get("display") or f["name"]
    if target not in eligible or label(eligible[target]) != offer["version"]:
        return [(target, offer["version"])], False
    if not installed:
        matches = [key for key, f in eligible.items() if key < target and sources.same_version(label(f), offer.get("installedVersion"))]
        installed = matches[0] if len(matches) == 1 else 0
    if not installed or installed not in eligible or installed >= target:
        return [(target, offer["version"])], False
    ids = sorted((key for key in eligible if installed < key <= target), reverse=True)
    versions = [(key, label(eligible[key])) for key in ids]
    return versions[:MAX_FILES], len(versions) <= MAX_FILES


def cf_notes(project, file):
    file_id, version = file
    data = sources.fetch_json(f"https://{CF_HOST}/api/v1/mods/{project}/files/{file_id}/change-log",
                              hosts=(CF_HOST,), limit=512 * 1024, timeout=TIMEOUT)
    if not isinstance(data, dict) or "changelogBody" not in data:
        raise Problem("CurseForge did not return a changelog.")
    return version_sections(note_lines(data["changelogBody"]), version, exact_file=True)


def source_url(offer):
    ident = str(offer.get("id") or "")
    if offer.get("source") == "github":
        return github_addons.release_url(ident, str(offer.get("tag") or ""))
    if offer.get("source") == "wowinterface" and numeric(ident):
        return f"https://www.wowinterface.com/downloads/info{ident}#changelog"
    if offer.get("source") == "curseforge" and re.fullmatch(r"[a-z0-9][a-z0-9-]{0,149}", ident) and numeric(offer.get("revision")):
        return f"https://{CF_HOST}/wow/addons/{ident}/files/{offer['revision']}/changelog" if not ident.isdigit() else ""
    return ""


def preview(offer):
    url = source_url(offer)
    result = {"url": url, "bullets": [], "message": ""}
    version = str(offer.get("version") or "")
    revision = numeric(offer.get("revision"))
    ident = str(offer.get("id") or "")
    groups, coverage, missing, target_offline = [], False, False, False
    try:
        if offer.get("source") == "curseforge" and revision and re.fullmatch(r"[a-z0-9][a-z0-9-]{0,149}", ident):
            project = numeric(offer.get("projectId"))
            files = [(revision, version)]
            try:
                data = sources.cfwidget(project or ident, timeout=TIMEOUT)
                actual_project = numeric(data.get("id"))
                if project and project != actual_project:
                    raise Problem("CurseForge project changed.")
                project = actual_project
                if not url and (slug := sources.curseforge_project((data.get("urls") or {}).get("curseforge"))):
                    result["url"] = source_url(dict(offer, id=slug))
                files, coverage = cf_range(dict(offer, revision=revision), data["files"])
            except Problem:
                pass  # With a known project ID the offered file's notes can still be read.
            if not project:
                raise Problem("Couldn't identify the CurseForge project.")
            def fetch_file(file):
                try:
                    return cf_notes(project, file)
                except Problem:
                    return None
            with ThreadPoolExecutor(max_workers=MAX_FILES) as pool:
                notes = list(pool.map(fetch_file, files))
            groups = [note[0] for note in notes if note]
            missing = any(not note or not note[1] or not note[0] for note in notes)
            target_offline = notes[0] is None
            if all(note is None for note in notes):
                raise Problem("Couldn't read the changelog for the offered file.")
        elif offer.get("source") == "wowinterface" and url:
            data = sources.wowi_item(ident, limit=512 * 1024, timeout=TIMEOUT)
            if not sources.same_version(data.get("UIVersion"), version) or (revision and numeric(data.get("UIDate")) != revision):
                return dict(result, message="The listing changed. Check for updates again to see its release notes.")
            lines, coverage = version_sections(note_lines(data.get("UIChangeLog")), version, offer.get("installedVersion") or "")
            groups = [lines]
        elif offer.get("source") == "github" and url and revision and numeric(offer.get("releaseId")):
            data = github_addons.release(ident, str(offer.get("folder") or ""), numeric(offer["releaseId"]), timeout=TIMEOUT)
            if (data["fileId"], data["tag"], data["version"], data["sha256"]) != (revision, offer["tag"], version, offer.get("sha256")):
                return dict(result, message="The GitHub release changed. Check for updates again to see its release notes.")
            lines, _ = version_sections(note_lines(data["body"]), version, exact_file=True)
            groups = [lines]
    except Problem:
        return dict(result, message="Couldn’t load release notes from the source. Try again or open the source page.")

    bullets = highlights(groups)
    if not bullets:
        if target_offline:
            return dict(result, message="Couldn’t load release notes for the offered version. Try again or open the source page.")
        return dict(result, message="No specific changes could be verified from the published notes for this update.")
    caveats = []
    if target_offline:
        caveats.append("Couldn’t load notes for the offered version. Showing earlier changes only.")
    elif offer.get("source") == "github":
        caveats.append("Showing notes for this release only.")
    elif not coverage or missing:
        caveats.append("Some releases in this upgrade may not be covered.")
    if len(bullets) > MAX_BULLETS:
        caveats.append("Showing highlights; see the source for more.")
    return dict(result, bullets=bullets[:MAX_BULLETS], message=" ".join(caveats))
