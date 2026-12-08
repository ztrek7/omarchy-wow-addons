import hashlib
from unittest.mock import patch

from helpers import FakeInstall, make_addon, make_zip, toc, library, sources, wowdir
import backend
import catalog
import github_addons
import release_notes

REPO = "owner/bags"
LINK = f"https://github.com/{REPO}"
KEY = "local:Bags"


def release(zip_data, version="2.0", folder="Bags", revision=20, release_id=10, repo=REPO):
    name = f"{folder}-{version}.zip"
    return {"draft": False, "prerelease": False, "tag_name": "v" + version, "id": release_id,
            "body": "### Fixed\n- **Fixed missing bag items** after changing characters.\n\n**VirusTotal**: 0 engines flagged the archive.",
            "assets": [{"name": name, "state": "uploaded", "id": revision, "size": len(zip_data),
                        "digest": "sha256:" + hashlib.sha256(zip_data).hexdigest(),
                        "browser_download_url": f"https://github.com/{repo}/releases/download/v{version}/{name}"}]}


class GitHubUpdates(FakeInstall):
    def link(self, url=LINK, key=KEY):
        return backend.link_github({"id": key, "game": self.game["addons"], "url": url})

    def offer(self, key=KEY):
        return backend.check({})["checks"][key]["offer"]

    def update(self, offer, key=KEY):
        return backend.update({"ids": [key], "game": self.game["addons"], "offers": {key: offer}})["results"][0]

    def test_link_check_preview_update_and_clear(self):
        make_addon(self.addons, "Bags", Version="1.0")
        settings = self.flavor / "WTF" / "test-settings.txt"
        settings.parent.mkdir()
        settings.write_text("preserve")
        self.link("https://github.com/Owner/Bags/releases/")
        self.assertEqual(backend.overview({})["addons"][0]["github"], REPO)
        library.set_enabled(self.game, KEY, False)
        data = make_zip({"Bags/Bags.toc": toc("Bags", Version="2.0")})
        published = release(data)
        published["assets"].append({"name": "Desktop-mac.zip", "state": "uploaded"})
        with patch.object(sources, "fetch_json", return_value=published) as fetch, \
                patch.object(sources, "archive_chunks", return_value=[data]) as download, \
                patch.object(catalog, "refresh") as refresh:
            offer = self.offer()
            refresh.assert_not_called()
            download.assert_not_called()  # Checking doesn't download the ZIP.
            self.assertEqual((offer["source"], offer["revision"], offer["installedVersion"]), ("github", 20, "1.0"))
            notes = release_notes.preview(offer)
            self.assertTrue(fetch.call_args.args[0].endswith("/releases/10"))
            self.assertEqual(notes["bullets"], ["Fixed missing bag items after changing characters."])
            self.assertIn("this release only", notes["message"])
            self.assertTrue(self.update(offer)["ok"])
            self.assertTrue(download.call_args.kwargs["exact_hosts"])
            self.assertEqual(backend.check({})["checks"][KEY]["state"], "current")
        row = backend.overview({})["addons"][0]
        self.assertEqual((row["id"], row["source"], row["github"], row["state"], row["tocVersion"]),
                         (KEY, "github", REPO, "disabled", "2.0"))
        self.assertEqual(settings.read_text(), "preserve")
        self.assertTrue((library.TRASH / "files/Bags/Bags.toc").is_file())
        self.link("")
        self.assertEqual(backend.check({})["checks"], {})

    def test_imported_zip_can_be_linked_without_modifying_the_addon(self):
        data = make_zip({"Bags/Bags.toc": toc("Bags", Version="1.0")})
        path = self.home / "Bags.zip"
        path.write_bytes(data)
        backend.install({"location": str(path)})
        self.link(key="file:bags")
        with patch.object(sources, "fetch_json", return_value=release(data)):
            self.assertEqual(self.offer("file:bags")["id"], REPO)
        self.assertFalse(library.TRASH.exists())
        # The same folder on a different game doesn't inherit the link.
        wowdir.save_config({"flavor": "_retail_"})
        make_addon(self.root / "_retail_/Interface/AddOns", "Bags", interface="120100", Version="1.0")
        self.assertEqual(backend.check({})["checks"], {})

    def test_changed_offer_source_or_asset_never_downloads(self):
        make_addon(self.addons, "Bags", Version="1.0")
        self.link()
        data = make_zip({"Bags/Bags.toc": toc("Bags", Version="2.0")})
        with patch.object(sources, "fetch_json", return_value=release(data)):
            offer = self.offer()
        with patch.object(sources, "fetch_json", return_value=release(data, revision=21)), patch.object(sources, "archive_chunks") as download:
            self.assertIn("offered file changed", self.update(offer)["message"])
            self.assertIn("release changed", release_notes.preview(offer)["message"])
            download.assert_not_called()
        self.link("https://github.com/elsewhere/bags")
        with patch.object(sources, "fetch_json", return_value=release(data, repo="elsewhere/bags")), patch.object(sources, "archive_chunks") as download:
            self.assertFalse(self.update(offer)["ok"])
            self.assertIn("Check for updates", self.update(None)["message"])
            download.assert_not_called()

    def test_wrong_game_version_checksum_or_folder_never_replaces_installed_files(self):
        original = make_addon(self.addons, "Bags", Version="1.0") / "Bags.toc"
        make_addon(self.addons, "Other")
        self.link()
        valid = make_zip({"Bags/Bags.toc": toc("Bags", Version="2.0")})
        cases = (
            ({"Wrong/Wrong.toc": toc("Wrong", Version="2.0")}, "doesn't contain"),
            ({"Bags/Bags.toc": toc("Bags", "16001", Version="2.0")}, "support for the selected game"),
            ({"Bags/Bags.toc": toc("Bags", Version="1.7")}, "doesn't match the release"),
            ({"Bags/Bags.toc": toc("Bags", Version="2.0"), "other/other.toc": toc("other")}, "overwrite another addon"),
            (None, "checksum"),
        )
        for files, error in cases:
            with self.subTest(error=error):
                data = make_zip(files) if files else valid[:-1] + b"x"
                with patch.object(sources, "fetch_json", return_value=release(data if files else valid)), \
                        patch.object(sources, "archive_chunks", return_value=[data]):
                    result = self.update(self.offer())
                self.assertFalse(result["ok"])
                self.assertIn(error, result["message"])
                self.assertIn("Version: 1.0", original.read_text())
                self.assertFalse(library.TRASH.exists())

    def test_rejects_untrusted_or_ambiguous_assets_and_prereleases(self):
        for url in ("https://github.com.example/owner/bags", "https://github.com/owner/bags/zipball/main",
                    "https://github.com/owner/..", "http://github.com/owner/bags", "file:///tmp/test.zip"):
            self.assertIsNone(github_addons.repo_from_url(url), url)
        data = release(b"data")
        asset = data["assets"][0]
        for invalid in (dict(data, prerelease=True), dict(data, draft=True), dict(data, assets=[]),
                        dict(data, assets=[asset, asset]), dict(data, tag_name="nightly"),
                        dict(data, assets=[dict(asset, browser_download_url=asset["browser_download_url"].replace("owner/", "other/"))])):
            with patch.object(sources, "fetch_json", return_value=invalid), self.assertRaises(sources.Problem):
                github_addons.release(REPO, "Bags")
        hosts = github_addons.DOWNLOAD_HOSTS
        self.assertFalse(sources.trusted("https://attacker.github.com/download.zip", hosts, exact=True))
        self.assertFalse(sources.trusted("https://github.com:8888/download.zip", hosts, exact=True))

    def test_twinmap_website_resolves_curseforge_first_and_github_if_unavailable(self):
        game = self.root / "_forever_"
        game.mkdir()
        (self.root / ".build.info").write_text("Product!STRING:0|Version!STRING:0\nwowf|1.60.1.71139\n")
        self.game = wowdir.resolve()["flavor"]
        addons = game / "Interface/AddOns"
        make_addon(addons, "TwinmapForever", "Twinmap Forever", "16001", Version="1.4.0", **{"X-Website": "https://twinmap.app"})
        make_addon(addons, "Lookalike", interface="16001", Version="1.0", **{"X-Website": "https://twinmap.app"})
        key = "local:TwinmapForever"
        data = make_zip({"TwinmapForever/TwinmapForever.toc": toc("Twinmap Forever", "16001", Version="1.4.1", **{"X-Website": "https://twinmap.app"})})
        cf = {"id": 1801670, "title": "Twinmap Forever", "files": [
            {"id": 100, "name": "TwinmapForever-1.4.1.zip", "display": "Twinmap Forever 1.4.1", "type": "release",
             "versions": ["1.60.1"], "filesize": len(data)}]}
        with patch.object(catalog, "refresh"), patch.object(catalog, "listing", return_value={"flavours": ["forever_classic"]}), \
                patch.object(sources, "cfwidget", return_value=cf), patch.object(sources, "fetch_json") as fetch:
            checks = backend.check({})["checks"]
            self.assertEqual(set(checks), {key})
            self.assertEqual((checks[key]["state"], checks[key]["source"], checks[key]["latest"]), ("available", "curseforge", "1.4.1"))
            fetch.assert_not_called()
        official = release(data, "1.4.1", "TwinmapForever", repo="catubba/twinmap-forever")
        with patch.object(catalog, "refresh"), patch.object(catalog, "listing", return_value={"flavours": ["forever_classic"]}), \
                patch.object(sources, "cfwidget", side_effect=sources.Problem("offline")), patch.object(sources, "fetch_json", return_value=official), \
                patch.object(sources, "archive_chunks", return_value=[data]):
            offer = self.offer(key)
            self.assertEqual((offer["source"], offer["id"], offer["version"]), ("github", "catubba/twinmap-forever", "1.4.1"))
            self.assertTrue(self.update(offer, key)["ok"])

        # A later install from CurseForge must retain the publisher's GitHub fallback.
        state = library.load_state()
        installed = library.packages(state, self.game)[0]
        installed.update(key="curseforge:twinmap-forever", source="curseforge", sourceId="twinmap-forever")
        library.save_state(state)
        with patch.object(catalog, "refresh"), patch.object(sources, "cfwidget", side_effect=sources.Problem("offline")), \
                patch.object(sources, "fetch_json", return_value=official):
            result = backend.check({})["checks"][installed["key"]]
        self.assertEqual((result["state"], result.get("source")), ("current", "github"))
