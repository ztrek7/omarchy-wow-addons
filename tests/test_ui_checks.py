import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import textwrap
import unittest

from helpers import ROOT

HAS_QUICKSHELL_UI = (
    bool(shutil.which("quickshell"))
    and Path("/usr/share/omarchy/shell/Commons").is_dir()
)


FAKE_HELPER = textwrap.dedent("""\
    #!/usr/bin/env python3
    import json
    from pathlib import Path
    import sys
    import time

    state_dir = Path(sys.argv[0]).resolve().parent
    log_path = state_dir / "actions.jsonl"
    queue_path = state_dir / "check_queue.json"
    request = json.loads(sys.argv[1]) if len(sys.argv) > 1 else {"action": "list"}
    action = request.get("action")
    with log_path.open("a") as fh:
        fh.write(json.dumps(request) + "\\n")

    game_addons = str(state_dir / "wow/_classic_era_/Interface/AddOns")
    if action == "list":
        fixture = json.loads((state_dir / "demo.json").read_text())
        setup = fixture["setup"]
        setup["flavor"]["addons"] = game_addons
        addons = [a for a in fixture["addons"] if a["id"] in ("curseforge:bagsort", "wowi:9001")]
        print(json.dumps({"ok": True, "setup": setup, "addons": addons, "gameRunning": False, "downloads": []}))
        sys.exit(0)

    if action == "catalog":
        cat_file = state_dir / "catalog.json"
        cat_file.write_text(json.dumps({"entries": []}))
        print(json.dumps({"ok": True, "path": str(cat_file), "count": 0, "sources": {}, "message": ""}))
        sys.exit(0)

    if action == "logos":
        print(json.dumps({"ok": True, "logos": {}}))
        sys.exit(0)

    if action == "check":
        queue = json.loads(queue_path.read_text())
        scenario = queue.pop(0)
        queue_path.write_text(json.dumps(queue))
        progress = bool(request.get("progress"))
        for event in scenario.get("events", []):
            if progress:
                sys.stderr.write("PROGRESS:" + json.dumps(event) + "\\n")
                sys.stderr.flush()
            time.sleep(0.06)
        if scenario.get("crash"):
            sys.stderr.write(scenario["crash"] + "\\n")
            sys.stderr.flush()
            sys.exit(1)
        response = dict(scenario["response"])
        if response.get("ok") and "game" not in response:
            response["game"] = game_addons
        print(json.dumps(response))
        sys.exit(0)

    if action == "releaseNotes":
        assert request["offer"]["revision"] == 2000
        attempts = sum(json.loads(line)["action"] == action for line in log_path.read_text().splitlines())
        if attempts == 1:
            time.sleep(0.25)
            print(json.dumps({"ok": True, "notes": {"bullets": ["Fixed the waypoint arrow after changing zones."], "message": ""}}))
        elif attempts == 2:
            time.sleep(0.2)
            sys.exit(1)
        else:
            time.sleep(2)
            print(json.dumps({"ok": True, "notes": {"bullets": ["Must not show this stale result."], "message": ""}}))
        sys.exit(0)

    print(json.dumps({"ok": False, "error": f"Unexpected test action: {action}"}))
""")


HARNESS_QML = textwrap.dedent("""\
    import QtQuick
    import Quickshell
    import "{root_url}" as Main

    Main.App {{
        id: app
        demo: false
        helperPath: "{helper_path}"

        function find(item, name) {{
            if (!item) return null
            if (item.objectName === name) return item
            for (let child of item.children || []) {{
                let match = find(child, name)
                if (match) return match
            }}
            return null
        }}
        function assert(condition, message) {{
            if (!condition) {{
                console.error("CHECK TEST FAILED: " + message)
                Qt.exit(1)
                throw new Error(message)
            }}
        }}

        property int phase: 0
        property int ticks: 0
        property bool sawMidCheck: false
        property bool sawSecondAddon: false

        Timer {{
            id: driver
            interval: 40
            running: true
            repeat: true
            onTriggered: {{
                app.ticks++
                if (app.ticks > 250) {{
                    app.assert(false, "timed out in phase " + app.phase + " (checking=" + app.checking + ", status=" + app.status + ")")
                }}
                let checkButton = app.find(app.windowItem, "checkButton")
                let checkBanner = app.find(app.windowItem, "checkBanner")
                let checkBannerLabel = app.find(app.windowItem, "checkBannerLabel")
                let checkProgressBar = app.find(app.windowItem, "checkProgressBar")
                let updateAll = app.find(app.windowItem, "updateAll")
                let overlay = app.windowItem.Window.window.contentItem
                let whatChanged = app.find(app.installedView, "whatChangedButton")

                if (app.phase === 0) {{
                    // Wait for local startup listing to finish.
                    if (app.busy || app.addons.length !== 2) return
                    app.ticks = 0
                    app.phase = 1
                    return
                }}

                if (app.phase === 1) {{
                    // Hold briefly after startup to ensure no deferred auto-check runs.
                    app.assert(!app.checking, "startup must not trigger automatic addon update checks")
                    app.assert(app.lastChecked === "", "lastChecked stays empty before explicit check")
                    app.assert(!checkBanner.visible, "check banner stays hidden after startup")
                    if (app.ticks < 10) return

                    // Scenario 1: explicit check -> updates found.
                    checkButton.clicked()
                    app.assert(app.checking, "checking becomes true immediately on explicit click")
                    app.assert(checkBanner.visible && checkProgressBar.visible, "checking banner and progress bar visible immediately")
                    app.assert(!checkButton.enabled, "check button disabled while checking")
                    // Duplicate trigger while in flight must be ignored.
                    app.checkUpdates(true)
                    app.sawMidCheck = false
                    app.sawSecondAddon = false
                    app.ticks = 0
                    app.phase = 2
                    return
                }}

                if (app.phase === 2) {{
                    if (app.checking) {{
                        app.assert(checkBanner.visible && checkProgressBar.visible, "checking indicator stays visible while in flight")
                        if (checkBannerLabel.text.indexOf("BagSort") >= 0) app.sawMidCheck = true
                        if (checkBannerLabel.text.indexOf("Quest Compass") >= 0) app.sawSecondAddon = true
                        return
                    }}
                    app.assert(app.sawMidCheck && app.sawSecondAddon, "progress updates streamed through banner")
                    app.assert(checkBanner.visible && !checkProgressBar.visible && checkBanner.isAvailable && !checkBanner.isError,
                               "updates-found banner displayed cleanly")
                    app.assert(checkBannerLabel.text === "1 update available", "updates-found label: " + checkBannerLabel.text)
                    app.assert(updateAll.visible && app.updateIds.length === 1, "Update all button appears for found update")
                    app.assert(checkButton.enabled && checkButton.text === "↻  Check updates" && app.lastChecked !== "",
                               "check button re-enabled and lastChecked recorded")

                    app.installedView.selectedId = "wowi:9001"
                    app.assert(whatChanged.visible && !app.notesRequest, "notes are requested only when opened")
                    whatChanged.clicked()
                    app.assert(!app.busy && !app.checking && app.find(overlay, "notesInstall").enabled, "loading notes doesn't block updates")
                    app.assert(app.find(overlay, "notesMessage").text === "Loading release notes…", "shows separate notes loading state")
                    app.ticks = 0
                    app.phase = 6
                    return
                }}

                if (app.phase === 3) {{
                    if (app.checking) {{
                        app.assert(checkBanner.visible && checkProgressBar.visible, "indicator stays visible on up-to-date check")
                        return
                    }}
                    app.assert(checkBanner.visible && !checkProgressBar.visible && !checkBanner.isError && !app.failed,
                               "up-to-date outcome displayed without error")
                    app.assert(checkBannerLabel.text === "All 2 checked addons are up to date",
                               "up-to-date label: " + checkBannerLabel.text)
                    app.assert(checkButton.enabled && !updateAll.visible, "Update all hidden when up to date")
                    app.assert(!whatChanged.visible && !app.notesRequest && !app.notesResult, "changed offer closes the preview and drops its result")

                    // Scenario 3: explicit check -> top-level error response.
                    checkButton.clicked()
                    app.assert(app.checking && checkBanner.visible && checkProgressBar.visible && !checkButton.enabled,
                               "error scenario starts with immediate indicator")
                    app.ticks = 0
                    app.phase = 4
                    return
                }}

                if (app.phase === 4) {{
                    if (app.checking) return
                    app.assert(checkBanner.visible && !checkProgressBar.visible && checkBanner.isError && app.failed,
                               "top-level failure shows error banner and clears checking state")
                    app.assert(checkBannerLabel.text === "Couldn't check for updates. Network offline.",
                               "error banner text: " + checkBannerLabel.text)
                    app.assert(checkButton.enabled, "check button recovers after error")

                    // Scenario 4: explicit check -> helper crashes (non-zero exit, non-JSON output).
                    checkButton.clicked()
                    app.assert(app.checking && checkBanner.visible && checkProgressBar.visible,
                               "crash scenario starts with immediate indicator")
                    app.ticks = 0
                    app.phase = 5
                    return
                }}

                if (app.phase === 5) {{
                    if (app.checking) return
                    app.assert(checkBanner.visible && !checkProgressBar.visible && checkBanner.isError && app.failed,
                               "helper crash clears checking state and shows error")
                    app.assert(checkBannerLabel.text.indexOf("Helper exploded") >= 0,
                               "crash stderr surfaced: " + checkBannerLabel.text)
                    app.assert(checkButton.enabled, "check button recovers after helper crash")
                    console.log("CHECK UI INTEGRATION PASSED")
                    stop()
                    Qt.quit()
                }}

                if (app.phase === 6) {{
                    if (!app.notesResult) return
                    app.assert(app.find(overlay, "notesBullet").text === "Fixed the waypoint arrow after changing zones.", "notes worker populates plain-text bullets")
                    app.find(overlay, "closeNotes").clicked()
                    whatChanged.clicked()
                    app.phase = 7
                    return
                }}

                if (app.phase === 7) {{
                    if (!app.notesResult) return
                    app.assert(app.find(overlay, "notesMessage").text.includes("Couldn’t load release notes"), "notes worker failure is shown, without invented changes")
                    app.assert(app.find(overlay, "notesSource").visible && app.find(overlay, "notesInstall").enabled, "source and update remain available after failure")
                    app.find(overlay, "closeNotes").clicked()
                    whatChanged.clicked()
                    // While a third lookup is loading, a new check can finish and invalidate the old offer.
                    app.phase = 8
                    app.ticks = 0
                    return
                }}

                if (app.phase === 8 && app.ticks >= 3) {{
                    checkButton.clicked()
                    app.assert(app.checking && !app.notesResult && checkBanner.visible && checkProgressBar.visible && !checkButton.enabled,
                               "second explicit check shows immediate progress during a notes lookup")
                    app.phase = 3
                }}
            }}
        }}
    }}
""")


class ManualAddonChecksUI(unittest.TestCase):
    @unittest.skipUnless(HAS_QUICKSHELL_UI, "needs Quickshell and Omarchy Commons")
    def test_startup_skips_auto_check_and_manual_check_handles_all_outcomes(self):
        with tempfile.TemporaryDirectory() as temp:
            temp_dir = Path(temp)
            (temp_dir / "Commons").symlink_to("/usr/share/omarchy/shell/Commons", target_is_directory=True)
            helper = temp_dir / "fake_backend.py"
            helper.write_text(FAKE_HELPER)
            helper.chmod(0o755)
            scenarios = [
                {
                    "events": [
                        {"event": "catalog", "total": 2},
                        {"event": "start", "id": "curseforge:bagsort", "name": "BagSort", "current": 1, "total": 2},
                        {"event": "done", "id": "curseforge:bagsort", "name": "BagSort", "state": "current", "completed": 1, "total": 2},
                        {"event": "start", "id": "wowi:9001", "name": "Quest Compass", "current": 2, "total": 2},
                        {"event": "done", "id": "wowi:9001", "name": "Quest Compass", "state": "available", "completed": 2, "total": 2},
                    ],
                    "response": {
                        "ok": True,
                        "checks": {
                            "curseforge:bagsort": {"state": "current", "latest": "1.0.0", "source": "curseforge"},
                            "wowi:9001": {"state": "available", "latest": "2.5.0", "source": "wowinterface", "offer": {
                                "source": "wowinterface", "id": "9001", "revision": 2000, "version": "2.5.0", "installedVersion": "2.4.1",
                                "url": "https://www.wowinterface.com/downloads/info9001#changelog",
                            }},
                        },
                    },
                },
                {
                    "events": [
                        {"event": "catalog", "total": 2},
                        {"event": "start", "id": "curseforge:bagsort", "name": "BagSort", "current": 1, "total": 2},
                        {"event": "done", "id": "curseforge:bagsort", "name": "BagSort", "state": "current", "completed": 1, "total": 2},
                        {"event": "start", "id": "wowi:9001", "name": "Quest Compass", "current": 2, "total": 2},
                        {"event": "done", "id": "wowi:9001", "name": "Quest Compass", "state": "current", "completed": 2, "total": 2},
                    ],
                    "response": {
                        "ok": True,
                        "checks": {
                            "curseforge:bagsort": {"state": "current", "latest": "1.0.0", "source": "curseforge"},
                            "wowi:9001": {"state": "current", "latest": "2.4.0", "source": "wowinterface"},
                        },
                    },
                },
                {
                    "events": [{"event": "catalog", "total": 2}],
                    "response": {"ok": False, "error": "Network offline."},
                },
                {
                    "events": [{"event": "catalog", "total": 2}],
                    "crash": "Helper exploded",
                },
            ]
            (temp_dir / "check_queue.json").write_text(json.dumps(scenarios))
            shutil.copyfile(ROOT / "tests/demo.json", temp_dir / "demo.json")
            harness = temp_dir / "Harness.qml"
            harness.write_text(HARNESS_QML.format(root_url=ROOT.as_uri(), helper_path=str(helper)))

            env = dict(os.environ, QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="software")
            env.pop("WOW_ADDONS_DEMO", None)
            result = subprocess.run(
                ["quickshell", "-n", "-p", str(harness)],
                env=env,
                capture_output=True,
                text=True,
                timeout=30,
            )
            self.assertEqual(result.returncode, 0, f"stdout:\n{result.stdout}\nstderr:\n{result.stderr}")
            self.assertIn("CHECK UI INTEGRATION PASSED", result.stdout + result.stderr)

            logged = [json.loads(line) for line in (temp_dir / "actions.jsonl").read_text().splitlines() if line.strip()]
            actions = [entry.get("action") for entry in logged]
            self.assertIn("list", actions)
            self.assertNotIn("checkManager", actions)
            self.assertNotIn("update", actions)
            self.assertEqual(actions.count("releaseNotes"), 3, actions)
            self.assertLess(actions.index("check"), actions.index("releaseNotes"))
            # Exactly 4 explicit checks (one per scenario; no automatic startup check and duplicate click ignored).
            check_calls = [entry for entry in logged if entry.get("action") == "check"]
            self.assertEqual(len(check_calls), 4, check_calls)
            self.assertTrue(all(call.get("force") is True and call.get("progress") is True for call in check_calls), check_calls)


if __name__ == "__main__":
    unittest.main()
