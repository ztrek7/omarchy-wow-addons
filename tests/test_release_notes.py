import json
from unittest.mock import patch

from helpers import FakeInstall, sources
import release_notes


def cf_file(file_id, display, game="1.15.7", release="release"):
    return {"id": file_id, "display": display, "name": f"Compass-{display}.zip", "versions": [game], "type": release}


CF_OFFER = {"source": "curseforge", "id": "compass", "projectId": "30", "revision": 50,
            "version": "v2.3.0", "installedVersion": "v2.0.0", "installedRevision": 40, "flavour": "vanilla_classic"}
WOWI_OFFER = {"source": "wowinterface", "id": "19", "revision": 5500, "version": "v2.3.0-release", "installedVersion": "v2.0.0"}


class Notes(FakeInstall):
    def test_curseforge_skips_only_same_game_releases_and_resolves_prs(self):
        files = [cf_file(39, "v1.9.0"), cf_file(40, "v2.0.0"), cf_file(47, "v2.1.1", "1.60.1"),
                 cf_file(48, "v2.2.0"), cf_file(49, "v2.3.0-beta1", release="beta"), cf_file(50, "v2.3.0"), cf_file(51, "v2.4.0")]
        newest = '''<h2>Quest Compass 2.3.0</h2><p>Build: e123abc</p>
        <p><a href="https://github.com/example/compass/compare/v2.2.0...v2.3.0">Full Changelog</a></p>
        <ul><li>Added a combat toggle for the arrow (<a href="https://github.com/example/compass/commit/abc123">dev</a>).</li>
        <li>Merge pull request #14 from contributor/arrow</li>
        <li><a href="https://github.com/example/compass/pull/15">#15</a></li>
        <li>Merge branch 'main'</li><li>Updated the TOC for retail</li>
        <li>Various bug fixes</li></ul>
        <h2>Other Bundle 5.0.1</h2><ul><li>Added unrelated raids</li></ul>
        <h2>Quest Compass 2.2.0</h2><ul><li>Wrong duplicate text</li></ul>'''
        fixtures = {"https://api.cfwidget.com/30": {"id": 30, "files": files},
                    "https://www.curseforge.com/api/v1/mods/30/files/50/change-log": {"changelogBody": newest},
                    "https://www.curseforge.com/api/v1/mods/30/files/48/change-log": {"changelogBody": "<ul><li>Removed obsolete quest pins.</li></ul>"},
                    "https://api.github.com/repos/example/compass/pulls/14": {"number": 14, "merged_at": "2026-05-31", "title": "Fixed route markers disappearing in caves"},
                    "https://api.github.com/repos/example/compass/pulls/15": {"number": 15, "merged_at": None, "title": "Added an unmerged feature"}}
        with patch.object(sources, "fetch", side_effect=lambda url, **_: json.dumps(fixtures[url]).encode()) as fetch:
            result = release_notes.preview(CF_OFFER)
        self.assertEqual({call.args[0] for call in fetch.call_args_list}, set(fixtures))
        self.assertEqual(result, {"url": "https://www.curseforge.com/wow/addons/compass/files/50/changelog", "message": "", "bullets": [
            "Added a combat toggle for the arrow", "Fixed route markers disappearing in caves", "Removed obsolete quest pins."]})

    def test_curseforge_uses_exact_file_if_history_is_offline(self):
        def fetch(url, **_):
            if url == "https://api.cfwidget.com/30":
                raise sources.Problem("offline")
            self.assertTrue(url.endswith("/50/change-log"))
            return b'{"changelogBody":"<p>Fixed the empty quest tracker after logout.</p>"}'
        with patch.object(sources, "fetch", side_effect=fetch):
            result = release_notes.preview(CF_OFFER)
        self.assertEqual(result["bullets"], ["Fixed the empty quest tracker after logout."])
        self.assertIn("may not be covered", result["message"])

    def test_curseforge_offered_version_offline_does_not_mislabel_older_changes(self):
        files = [cf_file(40, "v2.0.0"), cf_file(45, "v2.2.0"), cf_file(50, "v2.3.0")]
        def fetch(url, **_):
            if url == "https://api.cfwidget.com/30":
                return {"id": 30, "files": files}
            if url.endswith("/45/change-log"):
                return {"changelogBody": "<p>Removed the old zone selector.</p>"}
            raise sources.Problem("offline")
        with patch.object(sources, "fetch_json", side_effect=fetch):
            result = release_notes.preview(CF_OFFER)
        self.assertEqual(result["bullets"], ["Removed the old zone selector."])
        self.assertIn("Showing earlier changes only", result["message"])

    def test_curseforge_empty_or_wrong_version_notes_are_not_a_network_error(self):
        files = [cf_file(50, "v2.3.0")]
        for body in ("", "<h2>6.1.0</h2><p>Added an unrelated feature.</p>"):
            with self.subTest(body=body), patch.object(sources, "fetch_json", side_effect=lambda url, **_: (
                    {"id": 30, "files": files} if "cfwidget" in url else {"changelogBody": body})):
                result = release_notes.preview(CF_OFFER)
                self.assertFalse(result["bullets"])
                self.assertIn("No specific changes", result["message"])

    def test_curseforge_missing_or_ambiguous_base_and_range_cap(self):
        files = [cf_file(i, f"v2.2.{i}") for i in range(41, 50)] + [cf_file(50, "v2.3.0"), cf_file(40, "v2.0.0")]
        range_, complete = release_notes.cf_range(CF_OFFER, files)
        self.assertEqual([i for i, _ in range_], [50, 49, 48, 47])
        self.assertFalse(complete)
        # A hand install cannot be matched to one of two files with the same display version.
        hand = dict(CF_OFFER, installedRevision=0)
        self.assertEqual(release_notes.cf_range(hand, files + [cf_file(42, "v2.0.0")]), ([(50, "v2.3.0")], False))
        self.assertEqual(release_notes.cf_range(CF_OFFER, files[0:2]), ([(50, "v2.3.0")], False))

    def test_wowinterface_bbcode_only_covers_proven_range(self):
        notes = """[b]v2.3.0[/b]
[list][*]Added a combat toggle that hides the arrow.[*]Fixed the arrow &amp; map pins after a reload.[/list]
## v2.2.0
- Improved marker contrast on snowy terrain.
  Works on the minimap too.
## v2.0.0
- Removed a feature that was already removed in the installed version.
## v1.9.0
- Fixed something unrelated.
"""
        with patch.object(sources, "fetch_json", return_value=[{"UIVersion": "2.3.0-release", "UIDate": "5500", "UIChangeLog": notes}]) as fetch:
            result = release_notes.preview(WOWI_OFFER)
            target_only = release_notes.preview(dict(WOWI_OFFER, installedVersion="2.2.3"))
        self.assertIn("/filedetails/19.json", fetch.call_args.args[0])
        self.assertEqual(result["bullets"], ["Added a combat toggle that hides the arrow.", "Fixed the arrow & map pins after a reload.",
                                             "Improved marker contrast on snowy terrain. Works on the minimap too."])
        self.assertEqual(result["message"], "")
        self.assertEqual(target_only["bullets"], result["bullets"][:2])
        self.assertIn("may not be covered", target_only["message"])

    def test_wowinterface_changed_listing_unversioned_notes_and_offline(self):
        info = {"UIVersion": "2.3.0-release", "UIDate": "5500", "UIChangeLog": "- Fixed map pins (unknown release)."}
        with patch.object(sources, "fetch_json", return_value=[info]):
            result = release_notes.preview(WOWI_OFFER)
        self.assertEqual(result["bullets"], [])
        self.assertIn("No specific changes", result["message"])
        with patch.object(sources, "fetch_json", return_value=[dict(info, UIDate=6000)]):
            result = release_notes.preview(WOWI_OFFER)
        self.assertIn("listing changed", result["message"])
        with patch.object(sources, "fetch_json", side_effect=sources.Problem("offline")):
            result = release_notes.preview(WOWI_OFFER)
        self.assertIn("Couldn’t load", result["message"])
        self.assertEqual(result["url"], "https://www.wowinterface.com/downloads/info19#changelog")

    def test_only_specific_bullets_without_guessing_pr_repository(self):
        notes = """<ul>
        <li>Merge pull request #99 from other/thing</li>
        <li>Removed the obsolete map menu.</li>
        <li>Removed the obsolete map menu</li>
        <li><a href="https://github.com/example/compass/compare/v2.1...v2.2">Full Changelog</a></li>
        <li><a href="https://github.com/other/unrelated/commit/444">Build: 444</a></li>
        <li><script>Added a misleading feature to the app</script></li>
        </ul>"""
        self.assertEqual(release_notes.highlights([release_notes.note_lines(notes)]), ["Removed the obsolete map menu."])

    def test_exact_curseforge_notes_do_not_show_another_version(self):
        notes = release_notes.note_lines("<h2>Version 6.0.1</h2><p>Added something unrelated.</p>")
        self.assertEqual(release_notes.version_sections(notes, "v6.0.0", exact_file=True), ([], False))
