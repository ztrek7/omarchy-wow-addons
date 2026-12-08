import QtQuick
import Quickshell
import "."

// Run with WOW_ADDONS_DEMO=1 quickshell -n -p Smoke.qml. Uses tests/demo.json only.
// Set SMOKE_SHOTS to a folder to save screenshots of each page.
App {
    id: app
    function find(item, name) {
        if (item.objectName === name) return item
        for (let child of item.children || []) {
            let match = find(child, name)
            if (match) return match
        }
        return null
    }
    function check(condition, message) {
        if (!condition) { console.error("SMOKE FAILED: " + message); Qt.exit(1); throw new Error(message) }
    }
    function names(list) { return list.map(x => x.name).join(", ") }
    property var steps: []
    property int step: 0
    function shot(name, next) {
        let folder = Quickshell.env("SMOKE_SHOTS")
        if (!folder) { next(); return }
        app.windowItem.grabToImage(result => { result.saveToFile(folder + "/" + name + ".png"); next() })
    }
    function popupShot(name, next) {
        let folder = Quickshell.env("SMOKE_SHOTS")
        if (!folder) { next(); return }
        let body = app.find(app.windowItem.Window.window.contentItem, "notesBody")
        app.check(body.grabToImage(result => {
            app.check(result.saveToFile(folder + "/" + name + ".png"), "saved " + name)
            next()
        }), "captured " + name)
    }
    Timer {
        interval: 1000
        running: true
        onTriggered: {
            app.check(app.demo, "demo mode (set WOW_ADDONS_DEMO=1)")
            let installed = app.installedView
            let status = app.find(installed, "statusFilter"), source = app.find(installed, "sourceFilter")
            let sort = app.find(installed, "installedSort"), search = app.find(installed, "installedSearch")
            app.check(status && source && sort && search, "installed controls exist")
            app.check(installed.results.length === 5, "all five installed addons listed: " + app.names(installed.results))
            app.check(installed.results[0].name === "BagSort", "sorted by name")
            status.currentIndex = 3
            app.check(app.names(installed.results) === "Quest Compass, Trade Ledger", "update filter includes hand installs with a source")
            status.currentIndex = 4
            app.check(app.names(installed.results) === "Old Timers", "out of date filter")
            status.currentIndex = 2
            app.check(app.names(installed.results) === "Minimal Frames", "disabled filter")
            status.currentIndex = 5
            app.check(app.names(installed.results) === "Old Timers", "missing requirements filter")
            app.check(installed.badges(installed.results[0])[0].text === "Needs TimerLib", "missing requirement badge")
            status.currentIndex = 0
            source.currentIndex = 3
            app.check(app.names(installed.results) === "Old Timers, Trade Ledger", "manual source filter")
            source.currentIndex = 1
            app.check(app.names(installed.results) === "BagSort", "CurseForge source filter")
            source.currentIndex = 2
            app.check(app.names(installed.results) === "Minimal Frames, Quest Compass", "WoWInterface source filter")
            source.currentIndex = 0
            sort.currentIndex = 1
            app.check(installed.results[0].name === "Trade Ledger", "Z–A sort")
            sort.currentIndex = 2
            app.check(installed.results[0].name === "BagSort", "recently installed sort")
            sort.currentIndex = 3
            app.check(app.names(installed.results.slice(0, 3)) === "Old Timers, Quest Compass, Trade Ledger", "needs attention sort puts missing requirements first")
            sort.currentIndex = 0
            search.text = "COMPASS"
            app.check(app.names(installed.results) === "Quest Compass", "case-insensitive search")
            search.text = "questcompass_options"
            app.check(installed.results.length === 1, "search matches folder names")
            search.text = ""
            // Installed addons use their Browse listing's icon.
            app.check(app.rowEntries["wowi:9001"]?.name === "Quest Compass", "installed addon matched to its listing")
            app.check(app.rowEntries["local:TradeLedger"]?.name === "Trade Ledger", "hand install matched through its TOC source")
            app.check(!app.rowEntries["local:OldTimers"], "no listing, no icon")
            installed.selectedId = "local:TradeLedger"
            let linkGithub = app.find(installed, "linkGithubButton")
            app.check(linkGithub.visible && linkGithub.enabled, "manual addon can link a GitHub release source")
            linkGithub.clicked()
            let overlay = app.windowItem.Window.window.contentItem
            let repoField = app.find(overlay, "addLocation"), saveRepo = app.find(overlay, "confirmDialog")
            app.check(repoField.visible && !saveRepo.enabled, "source dialog requires a link")
            repoField.text = "https://github.com/author/tradeledger"
            app.check(saveRepo.enabled && saveRepo.text === "Save source", "source dialog accepts a repository")
            app.find(overlay, "cancelDialog").clicked()
            let logo = Qt.resolvedUrl("assets/sources/curseforge.png").toString()
            app.cfLogos = {"quest-compass": logo}
            app.check(app.iconFor(app.rowEntries["wowi:9001"]) === logo, "same icon as Browse")
            let selected = ["wowi:9001", "local:TradeLedger"]
            selected.forEach(id => installed.mark(id))
            let removeSelected = app.find(installed, "removeSelected")
            app.check(removeSelected.visible && removeSelected.text.includes("(2)"), "bulk remove counts checked addons")
            removeSelected.clicked()
            app.check(selected.every(id => app.dialogTarget.ids.includes(id)) && app.dialogTarget.game === app.game.addons,
                      "confirmation captures the selected addons and game")
            app.find(app.windowItem.Window.window.contentItem, "cancelDialog").clicked()
            selected.forEach(id => installed.mark(id))
            installed.selectedId = "wowi:9001"
            app.check(app.updateIds.length === 2, "two updates available")
            app.check(app.find(app.windowItem, "nav-installed").contentItem.text.indexOf("2 ↑") > 0, "update count in navigation")
            app.checkUpdates(true)
            app.check(!app.checking, "demo mode never checks the network")

            let checkButton = app.find(app.windowItem, "checkButton")
            let checkBanner = app.find(app.windowItem, "checkBanner")
            let checkBannerLabel = app.find(app.windowItem, "checkBannerLabel")
            let checkBannerCount = app.find(app.windowItem, "checkBannerCount")
            let checkProgressBar = app.find(app.windowItem, "checkProgressBar")
            let dismissCheck = app.find(app.windowItem, "dismissCheckResult")
            let lastCheckedLabel = app.find(installed, "lastCheckedLabel")
            app.check(checkButton && checkBanner && checkBannerLabel && checkProgressBar && dismissCheck, "check indicator controls exist")
            app.check(!checkBanner.visible && checkButton.enabled && checkButton.text === "↻  Check updates", "check banner hidden and button ready when idle")
            app.check(!app.handleCheckProgress("regular stderr line"), "non-progress check stderr passes through")

            let savedChecks = app.checks
            let savedLastChecked = app.lastChecked
            let savedEvents = app.events
            let savedFailed = app.failed
            let savedCheckStatus = app.status
            let compassRow = app.addons.find(a => a.id === "wowi:9001"), ledgerRow = app.addons.find(a => a.id === "local:TradeLedger")
            app.checkProgress = {currentId: "", currentName: "", phase: "catalog", completed: 0, total: 2}
            app.check(app.checking && checkBanner.visible && checkProgressBar.visible && !checkButton.enabled, "checking banner and progress bar visible immediately")
            app.check(checkBannerLabel.text.indexOf("Refreshing catalog") > 0 && app.checkFraction() < 0, "catalog phase shows indeterminate progress: " + checkBannerLabel.text)
            app.check(lastCheckedLabel.visible && lastCheckedLabel.text === "Checking for updates…", "header label shows checking")
            app.check(app.handleCheckProgress('PROGRESS:{"event":"start","id":"wowi:9001","name":"Quest Compass","current":1,"total":2}'), "check start progress handled")
            app.check(checkBannerLabel.text === "Checking 1 of 2 · Quest Compass…" && checkButton.text === "Checking 1/2…", "check progress shows active addon: " + checkBannerLabel.text)
            app.check(installed.badges(compassRow)[0].text === "Checking…", "active row shows Checking badge")
            app.check(app.find(installed, "detailUpdateText").text === "Checking for updates…", "detail panel shows Checking text")
            app.handleCheckProgress('PROGRESS:{"event":"done","id":"wowi:9001","name":"Quest Compass","state":"available","completed":1,"total":2}')
            app.handleCheckProgress('PROGRESS:{"event":"start","id":"local:TradeLedger","name":"Trade Ledger","current":2,"total":2}')
            app.check(app.checkFraction() === 0.5 && checkBannerCount.visible && checkBannerCount.text === "1 checked" && checkButton.text === "Checking 2/2…",
                      "check progress advances across addons: " + checkBannerCount.text)
            app.check(installed.badges(ledgerRow)[0].text === "Checking…", "second row shows Checking badge")

            // Updates found outcome
            app.finishCheck({ok: true, game: app.game.addons, checks: {"wowi:9001": {state: "available", latest: "2.4.1", source: "wowinterface"},
                                                                        "local:TradeLedger": {state: "current", latest: "3.1.0", source: "curseforge"}}})
            app.check(!app.checking && checkBanner.visible && !checkProgressBar.visible && checkBanner.isAvailable && !checkBanner.isError, "updates-found outcome transitions cleanly")
            app.check(checkBannerLabel.text === "1 update available" && checkButton.enabled && checkButton.text === "↻  Check updates" && !!app.lastChecked && !app.failed,
                      "updates-found summary and button reset: " + checkBannerLabel.text)
            dismissCheck.clicked()
            app.check(!checkBanner.visible && !app.checkResult, "dismiss hides check outcome banner")

            // Up-to-date (no updates) outcome
            app.checkProgress = {currentId: "local:TradeLedger", currentName: "Trade Ledger", phase: "addon", completed: 1, total: 2}
            app.finishCheck({ok: true, game: app.game.addons, checks: {"wowi:9001": {state: "current", latest: "2.4.0", source: "wowinterface"},
                                                                        "local:TradeLedger": {state: "current", latest: "3.1.0", source: "curseforge"}}})
            app.check(!app.checking && checkBanner.visible && !checkProgressBar.visible && !checkBanner.isError && !app.failed, "up-to-date outcome clears checking state")
            app.check(checkBannerLabel.text === "All 2 checked addons are up to date", "up-to-date message: " + checkBannerLabel.text)

            // No checkable addons outcome
            app.checkProgress = {currentId: "", currentName: "", phase: "", completed: 0, total: 0}
            app.finishCheck({ok: true, game: app.game.addons, checks: {}})
            app.check(!app.checking && checkBanner.visible && !checkProgressBar.visible && !checkBanner.isError && !app.failed, "empty check clears checking state")
            app.check(checkBannerLabel.text === "No addons with an update source to check.", "empty check message: " + checkBannerLabel.text)

            // Partial failure and top-level failure outcomes
            app.checkProgress = {currentId: "local:TradeLedger", currentName: "Trade Ledger", phase: "addon", completed: 1, total: 2}
            app.finishCheck({ok: true, game: app.game.addons, checks: {"wowi:9001": {state: "available", latest: "2.4.1", source: "wowinterface"},
                                                                        "local:TradeLedger": {state: "error", message: "CurseForge: timed out"}}})
            app.check(!app.checking && checkBanner.visible && !checkProgressBar.visible && checkBanner.isError && app.failed, "partial failure shows error banner without getting stuck")
            app.check(checkBannerLabel.text === "1 update available · 1 couldn't be checked (see Activity)", "partial failure message: " + checkBannerLabel.text)

            app.checkProgress = {currentId: "wowi:9001", currentName: "Quest Compass", phase: "addon", completed: 0, total: 1}
            app.finishCheck({ok: false, error: "Network unreachable."})
            app.check(!app.checking && checkBanner.visible && !checkProgressBar.visible && checkBanner.isError && app.failed && checkButton.enabled,
                      "top-level failure clears checking state and shows error")
            app.check(checkBannerLabel.text === "Couldn't check for updates. Network unreachable.", "top-level error message: " + checkBannerLabel.text)

            // Restore fixture state for remaining smoke checks
            app.checkProgress = null
            app.checkResult = null
            app.checks = savedChecks
            app.lastChecked = savedLastChecked
            app.events = savedEvents
            app.failed = savedFailed
            app.status = savedCheckStatus
            app.check(!checkBanner.visible, "check banner hidden after reset")

            let banner = app.find(app.windowItem, "updateBanner")
            let bannerLabel = app.find(app.windowItem, "updateBannerLabel")
            let bannerCount = app.find(app.windowItem, "updateBannerCount")
            let updateAll = app.find(app.windowItem, "updateAll")
            let installUpdate = app.find(installed, "installUpdateButton")
            let detailUpdateText = app.find(installed, "detailUpdateText")
            app.check(banner && !banner.visible, "update banner hidden when idle")
            app.check(!app.handleProgress("regular error output"), "non-progress stderr passes through")
            let savedStatus = app.status
            app.request = {action: "update", ids: ["wowi:9001", "local:TradeLedger"]}
            app.updateProgress = {ids: ["wowi:9001", "local:TradeLedger"], currentId: "wowi:9001", currentName: "Quest Compass",
                                  phase: "", downloaded: 0, size: 0, completed: 0, total: 2, done: {}}
            app.check(banner.visible && bannerLabel.text === "Updating 1 of 2 · Quest Compass…", "update banner shows active addon: " + bannerLabel.text)
            app.check(updateAll.text === "Updating 1/2…" && !updateAll.enabled, "update all button shows progress: " + updateAll.text)
            app.check(installUpdate.text === "Updating…" && !installUpdate.enabled, "detail button shows updating: " + installUpdate.text)
            app.check(detailUpdateText.text.indexOf("Downloading and installing") === 0, "detail text shows active update")
            let compass = app.addons.find(a => a.id === "wowi:9001"), ledger = app.addons.find(a => a.id === "local:TradeLedger")
            app.check(installed.badges(compass)[0].text === "Updating…", "active row badge shows Updating")
            app.check(installed.badges(ledger)[0].text === "Update queued", "queued row badge shows Update queued")
            app.check(app.browseView.actionText(app.catalog.find(e => e.name === "Quest Compass")) === "Updating…", "browse card shows Updating")
            app.check(app.browseView.actionText(app.catalog.find(e => e.name === "Trade Ledger")) === "Queued", "browse card shows Queued")
            app.check(app.updateFraction() < 0, "indeterminate progress before byte size or completion")
            app.check(app.handleProgress('PROGRESS:{"event":"phase","id":"wowi:9001","name":"Quest Compass","phase":"downloading","downloaded":2621440,"size":5242880,"current":1,"total":2}'),
                      "progress event handled")
            app.check(bannerLabel.text.indexOf("2.5 MB / 5.0 MB") > 0 && app.updateFraction() > 0, "download progress updates banner and bar: " + bannerLabel.text)
            app.handleProgress('PROGRESS:{"event":"done","id":"wowi:9001","name":"Quest Compass","ok":true,"completed":1,"total":2}')
            app.handleProgress('PROGRESS:{"event":"start","id":"local:TradeLedger","name":"Trade Ledger","current":2,"total":2}')
            app.check(updateAll.text === "Updating 2/2…" && bannerCount.visible && bannerCount.text === "1 done", "batch progress advances to second addon")
            app.check(installed.badges(compass)[0].text === "Updated" && installed.badges(ledger)[0].text === "Updating…", "row badges track completed and active addons")
            app.updateProgress = null
            app.request = {}
            app.status = savedStatus
            app.check(!banner.visible && updateAll.text === "Update all (2)" && installUpdate.text === "Install update", "indicators reset after update")

            let browse = app.browseView
            let game = app.find(browse, "gameFilter"), hide = app.find(browse, "hideInstalled")
            let bsort = app.find(browse, "browseSort"), category = app.find(browse, "categoryFilter")
            let updated = app.find(browse, "updatedFilter"), bsearch = app.find(browse, "browseSearch")
            app.check(game && hide && bsort && category && updated && bsearch, "browse controls exist")
            let entries = r => r.map(x => x.entry)
            let byName = name => app.catalog.find(e => e.name === name)
            app.check(browse.results.every(x => x.refs.some(r => browse.fitsRef(r))), "default shows addons made for this game")
            app.check(!entries(browse.results).some(e => e.name === "Retail Only Meter"), "CurseForge flavour filter")
            app.check(JSON.stringify(game.model) === JSON.stringify(["WoW Classic Era 1.15.7", "WoW Retail 12.1.0", "Any game version"]), "game menu lists detected games: " + JSON.stringify(game.model))
            app.check(game.currentIndex === 0, "game menu starts on the game in use")
            let first = byName("Forge Timers"), second = byName("Arcane Bags")
            app.activeInstall = {key: first.key}
            app.check(browse.canAct(second) && !browse.canAct(first), "other addons stay installable during a download")
            app.installQueue = [{key: second.key}]
            app.check(browse.actionText(first) === "Installing…" && browse.actionText(second) === "Queued" && !browse.canAct(second),
                      "active and queued installs are labeled and deduplicated")
            app.installQueue = []
            app.activeInstall = null
            let forGame = browse.results.length
            game.activated(2)
            app.check(browse.anyGame && game.currentIndex === 2, "any game version")
            app.check(browse.results.length === app.catalog.length && forGame < app.catalog.length, "any game version shows everything once")
            app.check(app.names(entries(browse.results.slice(0, 2))) === "Trade Ledger, Quest Compass", "most downloaded sums every site's downloads")
            app.check(browse.results[1].downloads === 1250000 + 482000, "downloads total")
            bsort.currentIndex = 2
            app.check(browse.results[0].entry.name === "Arcane Bags", "name sort")
            bsort.currentIndex = 3
            app.check(browse.results[0].entry.name === "Trade Ledger Classic Fix", "reverse name sort")
            bsort.currentIndex = 1
            app.check(browse.results.every((x, i) => i === 0 || browse.results[i - 1].updated >= x.updated), "recently updated sort")
            bsort.currentIndex = 0
            app.check(app.entryState(byName("Quest Compass")) === "update", "installed from one site, matched in a merged entry")
            app.check(app.entryState(byName("Minimal Frames")) === "installed", "installed state")
            app.check(app.entryState(byName("Trade Ledger")) === "update", "hand install matched through its TOC source")
            app.check(app.entryState(byName("Trade Ledger Classic Fix")) === "replace", "fork using the same folder needs confirmation")
            app.check(browse.bestRef(byName("Quest Compass")).source === "curseforge", "installs from the most recently updated site")

            let curse = app.find(browse, "source-curseforge"), wowi = app.find(browse, "source-wowinterface")
            app.check(curse && wowi && curse.checked && wowi.checked, "both sources on by default")
            app.check(!app.find(browse, "source-tukui"), "only CurseForge and WoWInterface")
            app.check(wowi.text.indexOf("⚠") > 0 && curse.text.indexOf("⚠") < 0, "source errors are flagged")
            app.check(!app.catalog.some(e => e.sources.some(r => r.source === "github" || r.source === "tukui")), "no other sources in the catalog")
            let total = browse.results.length
            app.setSource("curseforge", false)
            app.check(!entries(browse.results).some(e => e.name === "Forge Timers") && entries(browse.results).some(e => e.name === "Quest Compass"), "turning CurseForge off keeps merged entries")
            app.check(browse.bestRef(byName("Quest Compass")).source === "wowinterface", "install falls back to an enabled site")
            app.setSource("wowinterface", false)
            app.check(browse.results.length === 0, "all sources off")
            app.setSource("curseforge", true); app.setSource("wowinterface", true)
            app.check(browse.results.length === total, "sources back on")

            hide.checked = true
            app.check(!entries(browse.results).some(e => ["Quest Compass", "Minimal Frames", "Trade Ledger", "Trade Ledger Classic Fix"].indexOf(e.name) >= 0), "hide installed")
            hide.checked = false
            // Exercise both sides of the date filter without aging out the fixture.
            let originalCatalog = app.catalog
            app.catalog = app.catalog.map((e, i) => Object.assign({}, e, {
                sources: e.sources.map(r => Object.assign({}, r, {updated: Date.now() - (i === 0 ? 1 : 60) * 86400000}))
            }))
            updated.currentIndex = 1
            app.check(browse.results.length === 1 && browse.results[0].entry.key === originalCatalog[0].key, "updated past month")
            updated.currentIndex = 0
            app.catalog = originalCatalog
            category.currentIndex = 1 + browse.categories.findIndex(c => c.name === "Unit Mods")
            app.check(browse.results.length > 0 && browse.results.every(x => x.entry.category === "Unit Mods"), "category filter")
            category.currentIndex = 0
            bsearch.text = "timers"
            app.check(browse.results.length === 11, "browse search: " + browse.results.length)
            bsearch.text = ""
            game.activated(0)
            app.check(!browse.anyGame && browse.results.length === forGame, "back to the game in use")
            app.check(app.fullDate(Date.UTC(2026, 8, 21, 12)) === "September 21, 2026", "full dates")
            let report = app.reportDetails()
            app.check(report.indexOf("Game: WoW Classic Era 1.15.7") >= 0 && report.indexOf(Quickshell.env("HOME")) < 0, "report details: " + report)
            bsearch.forceActiveFocus(); bsearch.text = "bags"
            app.check(browse.clearSearch() && bsearch.text === "", "Escape clears a search first")

            // Only claim what a site lists: a 2019 addon for 1.13.2 is Classic Era, not WoW Forever.
            let shaman = byName("Old Blue Shaman")
            app.check(browse.listedText(shaman.sources) === "Listed for WoW Classic Era", "Classic Era addon listed as such: " + browse.listedText(shaman.sources))
            let era = app.setup
            let forever = {key: "_classic_beta_", name: "WoW Forever Beta", version: "1.60.1", interface: 16001, major: 1, flavour: "forever_classic", addons: "/tmp/demo/x", path: "/tmp/demo/x"}
            app.setup = Object.assign({}, era, {flavor: forever, flavors: era.flavors.concat([forever])})
            app.check(browse.listedText(shaman.sources) === "Listed for WoW Classic Era 1.13.2", "not claimed for WoW Forever: " + browse.listedText(shaman.sources))
            app.check(!entries(browse.results).some(e => e.name === "Old Blue Shaman"), "Classic Era addon hidden for WoW Forever")
            app.check(entries(browse.results).some(e => e.name === "Trade Ledger"), "addon tagged for WoW Forever shown")
            app.check(browse.listedText(byName("Trade Ledger").sources) === "Listed for WoW Forever", "Forever tag named without Beta")
            app.check(browse.results.every(x => x.refs.some(r => (r.flavours || []).indexOf("forever_classic") >= 0)), "every result is listed for WoW Forever")
            app.setup = era

            app.shot("installed", () => {
                app.request = {action: "update", ids: ["wowi:9001", "local:TradeLedger"]}
                app.updateProgress = {ids: ["wowi:9001", "local:TradeLedger"], currentId: "wowi:9001", currentName: "Quest Compass",
                                      phase: "downloading", downloaded: 2621440, size: 5242880, completed: 0, total: 2, done: {}}
                app.status = app.updateSummary()
                Qt.callLater(() => app.shot("updating", () => {
                    app.updateProgress = null
                    app.request = {}
                    app.status = savedStatus
                    app.page = "browse"
                    Qt.callLater(() => app.shot("browse", () => {
                        browse.openDetails(app.catalog.find(e => e.name === "Quest Compass"))
                        detailsTimer.start()
                    }))
                }))
            })
        }
    }
    Timer {
        id: detailsTimer
        interval: 400
        onTriggered: {
            app.check(app.browseView.detailsOpen && app.browseView.info?.name === "Quest Compass", "details popup shows fetched details")
            app.browseView.closeDetails()
            app.page = "settings"
            let nativeWindow = app.windowItem.Window.window
            app.request = {action: "list"}
            nativeWindow.close()
            app.check(nativeWindow.visible, "closing while busy keeps the window visible")
            app.request = {}
            Qt.callLater(() => app.shot("settings", () => {
                app.page = "installed"
                app.installedView.selectedId = "wowi:9001"
                app.find(app.installedView, "whatChangedButton").clicked()
                notesTimer.start()
            }))
        }
    }
    Timer {
        id: notesTimer
        interval: 100
        onTriggered: {
            let overlay = app.windowItem.Window.window.contentItem
            app.check(app.find(overlay, "notesVersion")?.text.includes("2.4.1  →  2.5.0"), "preview separates the installed and offered versions")
            app.check(app.find(overlay, "notesBullet")?.text.includes("hide the waypoint arrow in combat"), "preview displays specific changes as bullets")
            app.check(app.find(overlay, "notesSource")?.visible && app.find(overlay, "notesInstall")?.enabled, "source and install available before updating")
            app.popupShot("what-changed", () => {
                app.find(overlay, "closeNotes").clicked()
                app.installedView.selectedId = "local:TradeLedger"
                app.find(app.installedView, "whatChangedButton").clicked()
                missingNotesTimer.start()
            })
        }
    }
    Timer {
        id: missingNotesTimer
        interval: 100
        onTriggered: {
            let overlay = app.windowItem.Window.window.contentItem
            app.check(app.find(overlay, "notesMessage")?.text.includes("No specific changes"), "missing notes are explicit")
            app.check(!app.find(overlay, "notesBullet") && app.find(overlay, "notesSource")?.visible, "no invented changes; source remains available")
            app.popupShot("what-changed-missing", () => { console.log("SMOKE PASSED"); Qt.quit() })
        }
    }
}
