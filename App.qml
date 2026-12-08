import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import "ui" as UI

Scope {
    id: app
    property alias windowItem: surface
    property alias installedView: installedView
    property alias browseView: browseView
    property bool demo: Quickshell.env("WOW_ADDONS_DEMO") === "1"

    // Installed state, from backend.py list.
    property var setup: ({roots: [], flavors: [], flavor: null})
    readonly property var game: setup.flavor || null
    property var addons: []
    property var checks: ({})
    property var demoNotes: ({})
    property var notesRequest: null
    property var notesResult: null
    property bool gameRunning: false
    property var downloads: []
    property var managerRelease: ({})
    property string managerMessage: ""
    property bool restartNeeded: false
    readonly property bool checkingManager: managerCheck.running
    property string lastChecked: ""

    // The Browse catalog (CurseForge and WoWInterface), loaded from the backend's cache file.
    property var catalog: []
    property var catalogInfo: ({})
    property string catalogMessage: ""
    property var details: ({})
    // CurseForge logos by project slug. The catalog has none, so they're fetched for cards on screen.
    property var cfLogos: ({})
    property var logoQueue: []
    property var logoTried: ({})
    property string detailsId: ""
    property string detailsError: ""

    property string page: "installed"
    property var events: []
    property string status: "Looking for World of Warcraft…"
    property bool failed: false
    property var request: ({})
    property string output: ""
    property string errors: ""
    property string dialogAction: ""
    property var dialogTarget: ({})
    property var installQueue: []
    property var activeInstall: null
    // Active update batch, updated live from backend.py progress events.
    property var updateProgress: null
    readonly property bool updating: !!updateProgress
    // Active update check and its most recent outcome.
    property var checkProgress: null
    property var checkResult: null
    readonly property bool checking: !!checkProgress || checkWorker.running
    readonly property bool busy: !!request.action || !!activeInstall || installQueue.length > 0
    readonly property bool canInstall: !!game && (!busy || !!activeInstall || installQueue.length > 0)

    readonly property var updateIds: addons.filter(a => checks[a.id]?.state === "available").map(a => a.id)
    readonly property int enabledCount: addons.filter(a => a.state !== "disabled").length
    readonly property int outOfDateCount: addons.filter(a => a.outOfDate).length
    // Browse sources the user has turned on; saved to the config file.
    property var sourceOn: ({curseforge: true, wowinterface: true})
    // "source:id" -> installed addon id, from install records and TOC-declared sources.
    readonly property var installedKeys: {
        let keys = {}
        let prefixes = {wowi: "wowinterface"}
        addons.forEach(a => {
            let [prefix, ...rest] = a.id.split(":")
            keys[(prefixes[prefix] || prefix) + ":" + rest.join(":").toLowerCase()] = a.id
            a.links.forEach(l => keys[l.source + ":" + String(l.id).toLowerCase()] = a.id)
        })
        return keys
    }
    // Folder name -> addon id, so the catalog can tell what's already on disk.
    readonly property var folderOwners: {
        let owners = {}
        addons.forEach(a => a.dirs.forEach(d => owners[d.name] = a.id))
        return owners
    }

    property string helperPath: decodeURIComponent(Qt.resolvedUrl("backend.py").toString().replace(/^file:\/\//, ""))
    function helper() { return helperPath }
    function gameLabel(g) {
        g = g === undefined ? game : g
        return g ? g.name + (g.version ? " " + g.version : "") : "No game found"
    }
    function compact(n) {
        if (n >= 1e6) return (n / 1e6).toFixed(n >= 1e7 ? 0 : 1) + "M"
        if (n >= 1e3) return (n / 1e3).toFixed(n >= 1e4 ? 0 : 1) + "K"
        return String(n)
    }
    function formatBytes(n) {
        if (n >= 1024 * 1024 * 1024) return (n / (1024 * 1024 * 1024)).toFixed(1) + " GB"
        if (n >= 1024 * 1024) return (n / (1024 * 1024)).toFixed(1) + " MB"
        if (n >= 1024) return Math.round(n / 1024) + " KB"
        return n + " B"
    }
    function versionText(v) { return !v ? "" : /^\d/.test(v) ? "v" + v : v }
    function fullDate(value) { return value ? new Date(value).toLocaleDateString(Qt.locale(), "MMMM d, yyyy") : "unknown" }
    // Sites with a logo badge; anything else is described in words.
    function hasLogo(source) { return source === "curseforge" || source === "wowinterface" }
    function sourceName(source) {
        return ({wowinterface: "WoWInterface", curseforge: "CurseForge", github: "GitHub", wago: "Wago", file: "Zip file", manual: "Manual install"})[source] || source
    }

    // Version and recent activity for a bug report, with the home folder shortened to ~.
    function reportDetails() {
        let home = Quickshell.env("HOME") || ""
        let lines = ["WoW Addons " + (setup.appVersion || "unknown"),
                     "Game: " + gameLabel() + (game?.interface ? " (interface " + game.interface + ")" : "") + (game ? ", folder " + game.key : ""),
                     "Addons installed: " + addons.length,
                     "Sites on: " + Object.keys(sourceOn).filter(k => sourceOn[k]).join(", "),
                     "", "Recent activity:"]
        events.slice(0, 15).reverse().forEach(e => lines.push((e.error ? "[error] " : "") + e.time + "  " + e.message))
        let text = lines.join("\n")
        return home ? text.split(home).join("~") : text
    }
    function log(message, error, recovery) {
        status = message
        failed = !!error
        events = [{time: new Date().toLocaleTimeString(), message: message, error: !!error, recovery: recovery || null}].concat(events).slice(0, 100)
    }
    function execute(data) {
        if (busy) return
        if (demo) { log("Preview mode: changes are disabled.", false); return }
        start(data)
    }
    function start(data) {
        request = data
        output = ""
        errors = ""
        if (data.action === "update") {
            let ids = data.ids || []
            events = events.map(e => e.recovery?.game === data.game && ids.includes(e.recovery.id)
                ? Object.assign({}, e, {recovery: null}) : e)
            let firstId = ids[0] || ""
            let firstName = addons.find(a => a.id === firstId)?.name || ""
            checkResult = null
            updateProgress = {
                ids: ids.slice(), currentId: firstId, currentName: firstName,
                phase: "", downloaded: 0, size: 0, completed: 0, total: ids.length, done: {}
            }
        }
        // A refresh after a change keeps that change's message in the status line.
        if (!followUp) {
            failed = false
            status = data.action === "update" ? updateSummary()
                : ({list: "Reading your AddOns folder…", install: "Downloading and installing…", requirements: "Installing what it needs…",
                    updateManager: "Updating WoW Addons…", remove: "Moving to the trash…", enable: "Enabling…", disable: "Disabling…", configure: "Saving settings…", linkGithub: "Saving update source…"})[data.action] || "Working…"
        }
        worker.command = ["python3", helper(), JSON.stringify(data)]
        worker.running = true
    }
    function refresh() { execute({action: "list"}) }
    // Manual checks refresh the catalog. Scheduled checks can use the recent cache.
    function checkUpdates(force) {
        if (demo || checking || updating || request.action === "linkGithub" || !game) return
        let checkable = addons.filter(a => (a.links || []).length > 0)
        checkResult = null
        checkProgress = {
            currentId: "",
            currentName: "",
            phase: checkable.some(a => a.links.some(l => l.source !== "github")) ? "catalog" : "",
            completed: 0,
            total: checkable.length
        }
        checkWorker.output = ""
        checkWorker.errors = ""
        checkWorker.forGame = game.addons
        if (!busy) {
            failed = false
            status = checkSummary()
        }
        checkWorker.command = ["python3", helper(), JSON.stringify({action: "check", force: force !== false, progress: true})]
        checkWorker.running = true
    }
    function checkStatus(id) {
        if (!checkProgress || !id) return ""
        return checkProgress.currentId === id ? "Checking…" : ""
    }
    function checkSummary() {
        if (!checkProgress) return ""
        let total = checkProgress.total || 0
        if (checkProgress.phase === "catalog") {
            return total > 0
                ? "Checking " + total + (total === 1 ? " addon" : " addons") + " for updates · Refreshing catalog…"
                : "Checking for updates · Refreshing catalog…"
        }
        if (!total) return "Checking for updates…"
        if (checkProgress.completed >= total) return "Finishing update check…"
        if (total === 1) return "Checking " + (checkProgress.currentName || "addon") + " for updates…"
        let step = Math.min(total, checkProgress.completed + (checkProgress.currentId ? 1 : 0))
        if (!step) return "Checking " + total + " addons for updates…"
        return "Checking " + step + " of " + total + (checkProgress.currentName ? " · " + checkProgress.currentName : "") + "…"
    }
    function checkButtonText() {
        if (!checkProgress || !checkProgress.total || checkProgress.total <= 1 || checkProgress.phase === "catalog") return "Checking…"
        let step = Math.min(checkProgress.total, checkProgress.completed + (checkProgress.currentId ? 1 : 0))
        return step > 0 ? "Checking " + step + "/" + checkProgress.total + "…" : "Checking…"
    }
    function checkFraction() {
        if (!checkProgress || !checkProgress.total || checkProgress.phase === "catalog") return -1
        let fraction = checkProgress.completed / checkProgress.total
        return fraction > 0 ? Math.min(1, fraction) : -1
    }
    function handleCheckProgress(line) {
        if (!line.startsWith("PROGRESS:")) return false
        try {
            let info = JSON.parse(line.slice(9))
            if (!checkProgress) return true
            let total = info.total !== undefined ? info.total : checkProgress.total
            let completed = info.event === "done"
                ? (info.completed !== undefined ? info.completed : checkProgress.completed + 1)
                : checkProgress.completed
            let phase = info.event === "catalog" ? "catalog" : info.event === "start" ? "addon" : checkProgress.phase
            checkProgress = {
                currentId: info.event === "done" ? "" : (info.id || checkProgress.currentId),
                currentName: info.name || checkProgress.currentName,
                phase: phase,
                completed: completed,
                total: total
            }
            if (!busy && (info.event === "catalog" || info.event === "start" || info.event === "done")) status = checkSummary()
        } catch (e) {}
        return true
    }
    function checkManager() {
        if (demo || checkingManager || restartNeeded || request.action === "updateManager") return
        managerCheck.output = ""
        managerMessage = "Checking for a manager update…"
        managerCheck.running = true
    }
    function applyManagerUpdate() {
        if (busy || checkingManager || !managerRelease.available || !managerRelease.installedCopy) return
        execute({action: "updateManager", version: managerRelease.latest})
    }
    function update(ids) {
        if (!ids || !ids.length) return
        let offers = {}
        ids.forEach(id => { if (checks[id]?.offer) offers[id] = checks[id].offer })
        execute({action: "update", ids: ids, offers: offers, game: game?.addons, progress: true})
    }
    function loadNotes(id, offer) {
        notesResult = demo ? demoNotes[id] || {message: "No release notes in the preview."} : null
        notesRequest = demo ? null : {id: id, offer: offer}
        startNotes()
    }
    function clearNotes() {
        notesRequest = null
        notesResult = null
        if (notesWorker.running) notesWorker.running = false
    }
    function startNotes() {
        if (!notesRequest || notesResult || notesWorker.pending) return
        notesWorker.pending = notesRequest
        notesWorker.output = ""
        notesWorker.command = ["python3", helper(), JSON.stringify({action: "releaseNotes", offer: notesRequest.offer})]
        notesWorker.running = true
        notesDeadline.restart()
    }
    function updateStatus(id) {
        if (!updateProgress || !id || updateProgress.ids.indexOf(id) < 0) return ""
        if (updateProgress.done[id] === true) return "Updated"
        if (updateProgress.done[id] === false) return "Update failed"
        if (updateProgress.currentId === id) return "Updating…"
        return "Queued"
    }
    function updateSummary() {
        if (!updateProgress) return ""
        let total = updateProgress.total || 0
        let phase = ""
        if (updateProgress.phase === "downloading") {
            phase = updateProgress.size > 0 && updateProgress.downloaded > 0
                ? "Downloading " + formatBytes(updateProgress.downloaded) + " / " + formatBytes(updateProgress.size)
                : updateProgress.downloaded > 0 ? "Downloading " + formatBytes(updateProgress.downloaded) : "Downloading"
        } else if (updateProgress.phase === "installing") {
            phase = "Installing"
        }
        let suffix = phase ? " · " + phase : ""
        if (total <= 1) return "Updating " + (updateProgress.currentName || "addon") + suffix + "…"
        if (updateProgress.completed >= total) return "Finishing updates…"
        let step = Math.min(total, updateProgress.completed + (updateProgress.currentId ? 1 : 0))
        return "Updating " + step + " of " + total + (updateProgress.currentName ? " · " + updateProgress.currentName : "") + suffix + "…"
    }
    function updateFraction() {
        if (!updateProgress || !updateProgress.total) return -1
        let item = 0
        if (updateProgress.phase === "installing") item = 0.9
        else if (updateProgress.phase === "downloading" && updateProgress.size > 0) {
            item = Math.min(0.85, (updateProgress.downloaded / updateProgress.size) * 0.85)
        }
        let fraction = (updateProgress.completed + item) / updateProgress.total
        return fraction > 0 ? Math.min(1, fraction) : -1
    }
    function handleProgress(line) {
        if (!line.startsWith("PROGRESS:")) return false
        try {
            let info = JSON.parse(line.slice(9))
            if (!updateProgress) return true
            let done = Object.assign({}, updateProgress.done)
            if (info.event === "done" && info.id) done[info.id] = !!info.ok
            let completed = info.event === "done" ? (info.completed || Object.keys(done).length) : updateProgress.completed
            updateProgress = {
                ids: updateProgress.ids,
                currentId: info.event === "done" ? "" : (info.id || updateProgress.currentId),
                currentName: info.name || updateProgress.currentName,
                phase: info.event === "phase" ? (info.phase || "") : "",
                downloaded: info.event === "phase" ? (info.downloaded || 0) : 0,
                size: info.event === "phase" ? (info.size || 0) : 0,
                completed: completed,
                total: info.total || updateProgress.total,
                done: done
            }
            if (info.event === "start" || info.event === "phase") status = updateSummary()
        } catch (e) {}
        return true
    }
    function toggle(addon) { execute({action: addon.state === "enabled" ? "disable" : "enable", id: addon.id}) }
    function installedRowFor(entry) {
        for (let r of entry.sources) {
            let row = installedKeys[r.source + ":" + String(r.id).toLowerCase()] || (r.numericId && installedKeys[r.source + ":" + r.numericId])
            if (row) return row
        }
        return ""
    }
    // Installed addon id -> its Browse listing, so both pages show the same icon.
    readonly property var rowEntries: {
        let map = {}
        if (!addons.length) return map
        for (let e of catalog) {
            let row = installedRowFor(e)
            if (row && !map[row]) map[row] = e  // The catalog is sorted by downloads; keep the main listing.
        }
        return map
    }
    function cfSlug(entry) { return entry ? (entry.sources.find(r => r.source === "curseforge") || {}).id || "" : "" }
    // A CurseForge logo when there is one, else WoWInterface's thumbnail.
    function iconFor(entry) { return entry ? cfLogos[cfSlug(entry)] || entry.thumb || "" : "" }
    function entryState(entry) {
        let row = installedRowFor(entry)
        if (row) return checks[row]?.state === "available" ? "update" : "installed"
        return entry.dirs.some(d => folderOwners[d]) ? "replace" : "install"
    }
    // alternatives: other sites to try, in order, if the first one can't deliver.
    function installEntry(entry, ref, alternatives) {
        if (!ref) return
        let row = installedRowFor(entry)
        let clashes = entry.dirs.filter(d => folderOwners[d] && folderOwners[d] !== row)
        let request = {action: "install", source: ref.source, id: ref.id, alternatives: (alternatives || []).map(r => ({source: r.source, id: r.id}))}
        // Installing an installed addon from its other site replaces that copy, modules and all.
        if (row) request.replaces = row
        request.game = game.addons
        let owners = {}
        entry.dirs.forEach(d => owners[d] = folderOwners[d])
        let job = {key: entry.key, name: entry.name, entry: entry, data: request, owners: owners}
        if (clashes.length) confirm("replace", {name: entry.name, clashes: clashes, job: job})
        else queueInstall(job)
    }
    function queueInstall(job) {
        if (!canInstall || installStatus(job.key)) return
        if (demo) { log("Preview mode: changes are disabled.", false); return }
        installQueue = installQueue.concat([job])
        if (activeInstall) log("Queued " + job.name + ".", false)
        nextInstall()
    }
    function installStatus(key) {
        if (activeInstall && activeInstall.key === key) return "Installing…"
        return installQueue.some(job => job.key === key) ? "Queued" : ""
    }
    function nextInstall() {
        if (request.action || activeInstall || !installQueue.length) return
        let job = installQueue[0]
        installQueue = installQueue.slice(1)
        let entry = job.entry
        if (job.data.game !== game?.addons) log("Skipped " + job.name + " because the selected game changed.", true)
        else if (entry && !job.data.replaces && installedRowFor(entry)) log(job.name + " is already installed.", false)
        else if (entry && entry.dirs.some(d => folderOwners[d] !== job.owners[d])) {
            log("The installed folders for " + job.name + " changed. Select Install again to review them.", true)
        } else {
            activeInstall = job
            start(job.data)
            return
        }
        Qt.callLater(nextInstall)
    }
    function addLocationToQueue(location) {
        queueInstall({key: "location:" + location, name: location, data: {action: "install", location: location, game: game.addons}})
    }
    function wantLogo(slug) {
        if (demo || !slug || cfLogos[slug] || logoTried[slug] || logoQueue.indexOf(slug) >= 0) return
        logoQueue = logoQueue.concat([slug])
        logoTimer.restart()
    }
    // A card scrolled away before its turn; don't fetch its logo.
    function dropLogo(slug) {
        if (logoQueue.indexOf(slug) >= 0) logoQueue = logoQueue.filter(s => s !== slug)
    }
    function fetchLogos(everything) {
        if (logoWorker.running || (!everything && !logoQueue.length)) return
        // Newest requests first: those are the cards on screen now.
        let batch = everything ? [] : logoQueue.slice(-12).reverse()
        logoQueue = logoQueue.filter(s => batch.indexOf(s) < 0)
        let tried = Object.assign({}, logoTried)
        batch.forEach(s => tried[s] = true)
        logoTried = tried
        logoWorker.output = ""
        logoWorker.command = ["python3", helper(), JSON.stringify({action: "logos", slugs: batch, all: !!everything})]
        logoWorker.running = true
    }
    function setSource(name, on) {
        let next = Object.assign({}, sourceOn)
        next[name] = on
        sourceOn = next
        if (demo) return
        configWorker.command = ["python3", helper(), JSON.stringify({action: "configure", sources: next})]
        configWorker.running = true
    }
    function loadCatalog(force) {
        if (demo || catalogWorker.running) return
        catalogMessage = force ? "Downloading the addon catalog…" : "Loading the addon catalog…"
        catalogWorker.output = ""
        catalogWorker.command = ["python3", helper(), JSON.stringify({action: "catalog", force: !!force})]
        catalogWorker.running = true
    }
    function loadDetails(source, id) {
        detailsId = source + ":" + id
        detailsError = ""
        if (demo || details[detailsId] || detailsWorker.running) return
        detailsWorker.output = ""
        detailsWorker.command = ["python3", helper(), JSON.stringify({action: "details", source: source, id: id})]
        detailsWorker.running = true
    }
    function confirmRemove(rows) {
        if (!rows.length || busy) return
        let names = rows.slice(0, 8).map(a => a.name)
        if (rows.length > 8) names.push("and " + (rows.length - 8) + " more")
        confirm("remove", {ids: rows.map(a => a.id), game: game.addons,
                           name: rows.length === 1 ? rows[0].name : rows.length + " selected addons",
                           summary: names.join(", ") + "."})
    }

    function confirm(action, target) {
        dialogAction = action
        dialogTarget = target || {}
        addLocation.text = action === "linkGithub" && target.github ? "https://github.com/" + target.github : ""
        dialog.open()
        if (action === "add" || action === "linkGithub") addLocation.forceActiveFocus()
    }

    function finish(code) {
        let data
        try { data = JSON.parse(output) }
        catch (e) { data = {ok: false, error: errors.trim() || "Something went wrong (exit " + code + ")."} }
        if (!data.ok) {
            if (request.action === "update") updateProgress = null
            log((activeInstall && request.action === "install" ? activeInstall.name + ": " : "") + (data.error || "The operation failed."), true)
            if (request.action === "updateManager") managerMessage = data.error
            if (request.action === "list" && installQueue.length) {
                log("Stopped the install queue because the installed folders could not be refreshed.", true)
                installQueue = []
            }
            return ["install", "remove", "update"].includes(request.action)
        }
        let action = request.action
        if (action === "update") updateProgress = null
        if (action === "updateManager") {
            restartNeeded = true
            managerRelease = {}
            managerMessage = data.message
            log(data.message, false)
            return
        }
        if (action === "list") {
            let before = game?.addons
            setup = data.setup
            addons = data.addons
            gameRunning = data.gameRunning
            if (data.setup.sources) sourceOn = data.setup.sources
            downloads = data.downloads || []
            if (game?.addons !== before) {
                // Another game (or folder): its addons share ids with this one's, so its update results don't apply.
                installedView.markedIds = []
                checks = {}
                lastChecked = ""
                checkResult = null
            } else {
                let kept = {}
                addons.forEach(a => { if (checks[a.id]) kept[a.id] = checks[a.id] })
                checks = kept
            }
            installedView.markedIds = installedView.markedIds.filter(id => addons.some(a => a.id === id))
            if (!game) log("No World of Warcraft install found. Choose its folder in Settings.", true)
            else if (!followUp) status = addons.length + " addons in " + gameLabel() + " · " + enabledCount + " enabled"
            followUp = false
            return
        }
        if (data.results) {
            data.results.forEach(r => {
                let offer = request.offers?.[r.id]
                let recovery = action === "update" && !r.ok && r.recovery && offer
                    ? {action: r.recovery, id: r.id, game: request.game, offer: offer} : null
                log(r.message, !r.ok, recovery)
            })
            let failures = data.results.filter(r => !r.ok).length
            log((data.results.length - failures) + (action === "remove" ? " removed · " : " updated · ") + failures + " failed" + (gameRunning ? " · /reload in game to apply" : ""), failures > 0)
            let next = Object.assign({}, checks)
            data.results.forEach(r => { if (r.ok) delete next[r.id] })
            checks = next
        } else {
            if (action === "linkGithub") {
                let next = Object.assign({}, checks)
                delete next[request.id]
                checks = next
                checkResult = null
            }
            if (action === "install" && request.id) {
                // The installed copy is now current; drop its stale update check.
                let next = Object.assign({}, checks)
                let id = ":" + String(request.id).toLowerCase()
                Object.keys(next).filter(k => k.toLowerCase().endsWith(id)).forEach(k => delete next[k])
                checks = next
            }
            log(data.message + (gameRunning && !["configure", "linkGithub"].includes(action) ? " Restart the game or /reload to apply." : ""), false)
        }
        // Show the folder as it is now, keeping the message above in the status line.
        return true
    }
    property bool followUp: false
    function finishCheck(data) {
        let forGame = checkWorker.forGame
        checkWorker.forGame = ""
        checkProgress = null
        // The game was switched while this ran, so discard the stale results without auto-checking the new game.
        if (forGame && forGame !== (game?.addons || "")) {
            checkResult = null
            if (!busy && game) status = addons.length + " addons in " + gameLabel() + " · " + enabledCount + " enabled"
            return
        }
        if (data.ok && data.game && data.game !== game?.addons) {
            checkResult = null
            return
        }
        if (!data.ok) {
            let message = "Couldn't check for updates. " + (data.error || "Try again.")
            checkResult = {state: "error", message: message}
            log(message, true)
            return
        }
        checks = data.checks || {}
        lastChecked = new Date().toLocaleTimeString(Qt.locale(), Locale.ShortFormat)
        let checked = Object.keys(checks)
        let failures = checked.filter(k => checks[k].state === "error")
        let unclear = checked.filter(k => checks[k].state === "unknown")
        let upToDate = checked.filter(k => checks[k].state === "current").length
        failures.forEach(k => log((addons.find(a => a.id === k)?.name || k) + " couldn't be checked. " + checks[k].message, true))
        let count = updateIds.length
        let base = !checked.length ? "No addons with an update source to check."
            : count ? count + (count === 1 ? " update available" : " updates available")
            : upToDate && !failures.length && !unclear.length
                ? (upToDate === 1 ? "1 checked addon is up to date" : "All " + upToDate + " checked addons are up to date")
            : upToDate ? upToDate + (upToDate === 1 ? " addon is up to date" : " addons are up to date")
            : failures.length ? failures.length + (failures.length === 1 ? " addon couldn't be checked (see Activity)" : " addons couldn't be checked (see Activity)")
            : unclear.length + (unclear.length === 1 ? " addon couldn't be compared (see each addon)" : " addons couldn't be compared (see each addon)")
        let parts = [base]
        if (failures.length && (count || upToDate)) parts.push(failures.length + " couldn't be checked (see Activity)")
        if (unclear.length && (count || upToDate || failures.length)) parts.push(unclear.length + " couldn't be compared (see each addon)")
        let summary = parts.join(" · ")
        let resultState = failures.length > 0 ? "error"
            : !checked.length ? "empty"
            : count > 0 ? "available"
            : "current"
        checkResult = {state: resultState, message: summary}
        log(summary, failures.length > 0)
    }

    Component.onCompleted: {
        Quickshell.watchFiles = false
        if (demo) demoFile.path = Qt.resolvedUrl("tests/demo.json")
        else {
            refresh()
            loadCatalog(false)
            fetchLogos(true)  // Logos remembered from earlier sessions.
        }
    }
    FileView {
        id: demoFile
        onLoaded: {
            let data = JSON.parse(text())
            app.setup = data.setup
            app.addons = data.addons
            app.checks = data.checks
            app.demoNotes = data.releaseNotes || {}
            app.catalog = data.catalog
            app.details = data.details
            app.catalogInfo = data.catalogInfo
            app.sourceOn = data.setup.sources
            app.downloads = data.downloads
            app.status = "Preview mode · example data · changes disabled"
        }
    }
    FileView {
        id: catalogFile
        onLoaded: {
            try {
                app.catalog = JSON.parse(text()).entries
                app.catalogMessage = app.catalogInfo.message || ""
            } catch (e) {
                app.catalogMessage = "The saved catalog could not be read. Use Refresh catalog."
            }
        }
        onLoadFailed: app.catalogMessage = "The saved catalog could not be opened. Use Refresh catalog."
    }
    // Check for addon and manager updates after each six hours of uptime.
    Timer {
        interval: 6 * 3600 * 1000
        repeat: true
        running: !app.demo
        onTriggered: {
            app.checkUpdates(false)
            app.checkManager()
        }
    }
    Process {
        id: checkWorker
        property string output: ""
        property string errors: ""
        property string forGame: ""
        stdout: SplitParser { onRead: data => checkWorker.output += data + "\n" }
        stderr: SplitParser { onRead: data => { if (!app.handleCheckProgress(data)) checkWorker.errors += data + "\n" } }
        onExited: exitCode => {
            let data
            try { data = JSON.parse(output) }
            catch (e) { data = {ok: false, error: errors.trim() || "The update helper failed (exit " + exitCode + ")."} }
            app.finishCheck(data)
        }
    }
    // Notes never make the app busy or delay an update check.
    Timer {
        id: notesDeadline
        interval: 18000
        onTriggered: {
            if (notesWorker.pending && notesWorker.pending === app.notesRequest)
                app.notesResult = {message: "Release notes took too long to load. Try again or open the source page."}
            notesWorker.running = false
        }
    }
    Process {
        id: notesWorker
        property var pending: null
        property string output: ""
        stdout: SplitParser { onRead: data => notesWorker.output += data + "\n" }
        onExited: {
            notesDeadline.stop()
            if (pending && pending === app.notesRequest && !app.notesResult) {
                let data
                try { data = JSON.parse(output) } catch (e) { data = {} }
                app.notesResult = data.notes || {message: "Couldn’t load release notes. Try again or open the source page."}
            }
            pending = null
            Qt.callLater(app.startNotes)
        }
    }
    Process {
        id: managerCheck
        property string output: ""
        command: ["python3", app.helper(), '{"action":"checkManager"}']
        stdout: SplitParser { onRead: data => managerCheck.output += data + "\n" }
        onExited: {
            let result
            try { result = JSON.parse(output) } catch (e) { result = {} }
            app.managerRelease = result
            app.managerMessage = !result.ok ? "Manager update check failed. " + (result.error || "Try again.")
                : result.available ? "WoW Addons " + result.latest + " is available." + (result.installedCopy ? "" : " Open the installed app to update.")
                : "WoW Addons is up to date."
        }
    }
    Process { id: configWorker }
    Timer { id: logoTimer; interval: 250; onTriggered: app.fetchLogos(false) }
    Process {
        id: logoWorker
        property string output: ""
        stdout: SplitParser { onRead: data => logoWorker.output += data + "\n" }
        onExited: {
            try {
                let data = JSON.parse(output)
                if (data.ok) app.cfLogos = Object.assign({}, app.cfLogos, data.logos)
            } catch (e) {}
            if (app.logoQueue.length) logoTimer.restart()
        }
    }
    Process {
        id: worker
        stdout: SplitParser { onRead: data => app.output += data + "\n" }
        stderr: SplitParser { onRead: data => { if (!app.handleProgress(data)) app.errors += data + "\n" } }
        onExited: exitCode => {
            if (app.finish(exitCode)) {
                app.followUp = true
                Qt.callLater(() => app.start({action: "list"}))
            } else {
                app.followUp = false
                app.request = {}
                app.updateProgress = null
                app.activeInstall = null
                Qt.callLater(app.nextInstall)
            }
        }
    }
    Process {
        id: catalogWorker
        property string output: ""
        stdout: SplitParser { onRead: data => catalogWorker.output += data + "\n" }
        onExited: {
            let data
            try { data = JSON.parse(output) } catch (e) { data = {ok: false, error: "The catalog helper failed."} }
            if (!data.ok) { app.catalogMessage = data.error; return }
            app.catalogInfo = data
            if (catalogFile.path === data.path) catalogFile.reload()
            else catalogFile.path = data.path
        }
    }
    Process {
        id: detailsWorker
        property string output: ""
        stdout: SplitParser { onRead: data => detailsWorker.output += data + "\n" }
        onExited: {
            let data
            try { data = JSON.parse(output) } catch (e) { data = {ok: false, error: "The details helper failed."} }
            if (!data.ok) { app.detailsError = data.error; return }
            let next = Object.assign({}, app.details)
            next[data.details.source + ":" + data.details.id] = data.details
            app.details = next
            // The user may have opened another addon while this one loaded.
            if (app.detailsId && !app.details[app.detailsId]) {
                let [source, ...rest] = app.detailsId.split(":")
                app.loadDetails(source, rest.join(":"))
            }
        }
    }

    FloatingWindow {
        id: window
        title: "WoW Addons"
        visible: true
        implicitWidth: 1200
        implicitHeight: 800
        minimumSize: Qt.size(960, 640)
        color: UI.Theme.background
        Connections {
            target: surface.Window.window
            function onClosing(event) {
                if (app.busy) {
                    event.accepted = false
                    app.status = "Still working. Close the window when this finishes."
                } else {
                    Qt.quit()
                }
            }
        }

        Shortcut { sequence: "Ctrl+F"; onActivated: app.page === "browse" ? browseView.focusSearch() : installedView.focusSearch() }
        Shortcut { sequence: "Ctrl+R"; onActivated: app.page === "browse" ? app.loadCatalog(true) : app.refresh() }
        Shortcut { sequence: "Ctrl+N"; enabled: app.canInstall; onActivated: app.confirm("add", null) }
        Shortcut { sequence: "Ctrl+1"; onActivated: app.page = "installed" }
        Shortcut { sequence: "Ctrl+2"; onActivated: app.page = "browse" }
        Shortcut {
            sequence: "Escape"
            onActivated: {
                if (installedView.closeNotes()) return
                else if (browseView.detailsOpen) browseView.closeDetails()
                else if (dialog.opened) dialog.close()
                else if (app.page === "browse" && browseView.clearSearch()) return
                else if (app.page === "installed" && installedView.clearSearch()) return
                else if (!app.busy) Qt.quit()
            }
        }

        Rectangle {
            id: surface
            anchors.fill: parent
            color: window.color
            RowLayout {
                anchors.fill: parent
                spacing: 0
                ColumnLayout {
                    Layout.preferredWidth: 200
                    Layout.maximumWidth: 200
                    Layout.fillHeight: true
                    Layout.margins: 18
                    spacing: 9
                    Rectangle {
                        Layout.topMargin: 12
                        implicitWidth: 43; implicitHeight: 43; radius: 13
                        color: UI.Theme.accent
                        UI.Label { anchors.centerIn: parent; text: "󰓥"; font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 24; color: UI.Theme.accentText }
                    }
                    UI.Label { text: "WOW\nADDONS"; font.pixelSize: 20; font.weight: Font.Bold; font.letterSpacing: 1.8; lineHeight: 1.12; Layout.topMargin: 8 }
                    Item { Layout.preferredHeight: 24 }
                    Repeater {
                        model: [{key: "installed", name: "▦   Installed" + (app.updateIds.length ? "   ·  " + app.updateIds.length + " ↑" : "")}, {key: "browse", name: "◈   Browse"}, {key: "activity", name: "≡   Activity"}, {key: "settings", name: "⚙   Settings"}]
                        delegate: AbstractButton {
                            id: nav
                            required property var modelData
                            objectName: "nav-" + modelData.key
                            Layout.fillWidth: true
                            implicitHeight: 42
                            onClicked: app.page = modelData.key
                            contentItem: UI.Label { text: nav.modelData.name; leftPadding: 12; verticalAlignment: Text.AlignVCenter; font.pixelSize: 13; color: app.page === nav.modelData.key ? UI.Theme.accent : UI.Theme.muted }
                            background: Rectangle { radius: 8; color: app.page === nav.modelData.key ? UI.Theme.selected : nav.hovered ? UI.Theme.hover : "transparent"; border.color: nav.activeFocus ? UI.Theme.accent : "transparent" }
                        }
                    }
                    Item { Layout.fillHeight: true }
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: gameCard.implicitHeight + 24
                        radius: 10
                        color: UI.Theme.surface
                        border.color: UI.Theme.border
                        ColumnLayout {
                            id: gameCard
                            anchors.fill: parent
                            anchors.margins: 12
                            spacing: 3
                            UI.Label { text: "GAME"; color: UI.Theme.muted; font.pixelSize: 9; font.letterSpacing: 1.5 }
                            UI.Label { Layout.fillWidth: true; text: app.game ? app.game.name : "Not found"; font.weight: Font.DemiBold; font.pixelSize: 13; elide: Text.ElideRight }
                            UI.Label { Layout.fillWidth: true; visible: !!app.game; text: app.game ? "Version " + (app.game.version || "unknown") : ""; color: UI.Theme.muted; font.pixelSize: 11 }
                            UI.Label { Layout.fillWidth: true; visible: app.gameRunning; text: "● Running"; color: UI.Theme.accent; font.pixelSize: 11 }
                        }
                        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: app.page = "settings" }
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.margins: 28
                    spacing: 16
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10
                        UI.Label { text: ({installed: "Installed", browse: "Browse", activity: "Activity", settings: "Settings"})[app.page]; font.pixelSize: 28; font.weight: Font.DemiBold }
                        Item { Layout.fillWidth: true }
                        UI.ActionButton { objectName: "checkButton"; visible: app.page === "installed"; text: app.checking ? app.checkButtonText() : "↻  Check updates"; enabled: !app.checking && !app.updating && !!app.game; onClicked: app.checkUpdates(true) }
                        UI.ActionButton {
                            objectName: "updateAll"
                            visible: app.page === "installed" && (app.updateIds.length > 0 || app.updating)
                            text: app.updating
                                ? (app.updateProgress.total > 1
                                    ? "Updating " + Math.min(app.updateProgress.total, app.updateProgress.completed + (app.updateProgress.currentId ? 1 : 0)) + "/" + app.updateProgress.total + "…"
                                    : "Updating…")
                                : "Update all (" + app.updateIds.length + ")"
                            enabled: !app.busy
                            onClicked: app.confirm("updateAll", null)
                        }
                        UI.ActionButton { visible: app.page === "browse"; text: catalogWorker.running ? "Loading…" : "↻  Refresh catalog"; enabled: !catalogWorker.running && !app.demo; onClicked: app.loadCatalog(true) }
                        UI.ActionButton { objectName: "addButton"; text: "+  Add addon"; primary: true; enabled: app.canInstall; onClicked: app.confirm("add", null) }
                    }
                    Rectangle { Layout.fillWidth: true; implicitHeight: 1; color: UI.Theme.border }
                    Rectangle {
                        id: checkBanner
                        objectName: "checkBanner"
                        readonly property bool isError: !app.checking && app.checkResult?.state === "error"
                        readonly property bool isAvailable: !app.checking && app.checkResult?.state === "available"
                        visible: app.checking || (!!app.checkResult && !app.updating && app.page === "installed")
                        Layout.fillWidth: true
                        implicitHeight: checkBannerColumn.implicitHeight + 22
                        radius: 10
                        color: app.checking || isAvailable ? UI.Theme.selected
                            : isError ? UI.Theme.mix(UI.Theme.background, UI.Theme.danger, 0.14)
                            : UI.Theme.surface
                        border.color: app.checking || isAvailable ? UI.Theme.accent
                            : isError ? UI.Theme.danger
                            : UI.Theme.border
                        ColumnLayout {
                            id: checkBannerColumn
                            anchors.fill: parent
                            anchors.margins: 11
                            spacing: 8
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 10
                                Rectangle {
                                    id: checkPulse
                                    implicitWidth: 8; implicitHeight: 8; radius: 4
                                    color: checkBanner.isError ? UI.Theme.danger : UI.Theme.accent
                                    SequentialAnimation on opacity {
                                        running: checkBanner.visible && app.checking
                                        loops: Animation.Infinite
                                        NumberAnimation { to: 0.25; duration: 600; easing.type: Easing.InOutQuad }
                                        NumberAnimation { to: 1.0; duration: 600; easing.type: Easing.InOutQuad }
                                        onRunningChanged: { if (!running) checkPulse.opacity = 1.0 }
                                    }
                                }
                                UI.Label {
                                    objectName: "checkBannerLabel"
                                    Layout.fillWidth: true
                                    text: app.checking ? app.checkSummary() : (app.checkResult?.message || "")
                                    color: checkBanner.isError ? UI.Theme.danger : UI.Theme.foreground
                                    font.pixelSize: 13
                                    font.weight: Font.Medium
                                    elide: Text.ElideRight
                                }
                                UI.Label {
                                    objectName: "checkBannerCount"
                                    visible: app.checking && (app.checkProgress?.total || 0) > 1 && (app.checkProgress?.completed || 0) > 0
                                    text: (app.checkProgress?.completed || 0) === (app.checkProgress?.total || 0)
                                        ? (app.checkProgress?.completed || 0) + " of " + (app.checkProgress?.total || 0) + " checked"
                                        : (app.checkProgress?.completed || 0) + " checked"
                                    color: UI.Theme.muted
                                    font.pixelSize: 11
                                }
                                UI.ActionButton {
                                    objectName: "dismissCheckResult"
                                    visible: !app.checking && !!app.checkResult
                                    text: "Dismiss"
                                    implicitHeight: 30
                                    onClicked: app.checkResult = null
                                }
                            }
                            UI.ProgressBar {
                                objectName: "checkProgressBar"
                                visible: app.checking
                                Layout.fillWidth: true
                                active: checkBanner.visible && app.checking
                                readonly property real fraction: app.checkFraction()
                                indeterminate: fraction < 0
                                value: Math.max(0, fraction)
                            }
                        }
                    }
                    Rectangle {
                        id: updateBanner
                        objectName: "updateBanner"
                        visible: app.updating
                        Layout.fillWidth: true
                        implicitHeight: updateBannerColumn.implicitHeight + 22
                        radius: 10
                        color: UI.Theme.selected
                        border.color: UI.Theme.accent
                        ColumnLayout {
                            id: updateBannerColumn
                            anchors.fill: parent
                            anchors.margins: 11
                            spacing: 8
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 10
                                Rectangle {
                                    id: updatePulse
                                    implicitWidth: 8; implicitHeight: 8; radius: 4
                                    color: UI.Theme.accent
                                    SequentialAnimation on opacity {
                                        running: updateBanner.visible
                                        loops: Animation.Infinite
                                        NumberAnimation { to: 0.25; duration: 600; easing.type: Easing.InOutQuad }
                                        NumberAnimation { to: 1.0; duration: 600; easing.type: Easing.InOutQuad }
                                        onRunningChanged: { if (!running) updatePulse.opacity = 1.0 }
                                    }
                                }
                                UI.Label {
                                    objectName: "updateBannerLabel"
                                    Layout.fillWidth: true
                                    text: app.updateSummary()
                                    font.pixelSize: 13
                                    font.weight: Font.Medium
                                    elide: Text.ElideRight
                                }
                                UI.Label {
                                    objectName: "updateBannerCount"
                                    visible: (app.updateProgress?.total || 0) > 1 && (app.updateProgress?.completed || 0) > 0
                                    text: (app.updateProgress?.completed || 0) === (app.updateProgress?.total || 0)
                                        ? (app.updateProgress?.completed || 0) + " of " + (app.updateProgress?.total || 0) + " done"
                                        : (app.updateProgress?.completed || 0) + " done"
                                    color: UI.Theme.muted
                                    font.pixelSize: 11
                                }
                            }
                            UI.ProgressBar {
                                objectName: "updateProgressBar"
                                Layout.fillWidth: true
                                active: updateBanner.visible
                                readonly property real fraction: app.updateFraction()
                                indeterminate: fraction < 0
                                value: Math.max(0, fraction)
                            }
                        }
                    }
                    StackLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        currentIndex: ["installed", "browse", "activity", "settings"].indexOf(app.page)
                        InstalledView { id: installedView; app: app }
                        BrowseView { id: browseView; app: app; catalogLoading: catalogWorker.running; detailsLoading: detailsWorker.running }
                        ListView {
                            clip: true
                            spacing: 10
                            model: app.events
                            ScrollBar.vertical: UI.ScrollBar {}
                            delegate: Rectangle {
                                id: eventRow
                                required property var modelData
                                width: ListView.view.width - 12
                                height: eventColumn.implicitHeight + 26
                                radius: 10
                                color: UI.Theme.surface
                                ColumnLayout {
                                    id: eventColumn
                                    anchors.left: parent.left; anchors.right: parent.right; anchors.top: parent.top; anchors.margins: 13
                                    UI.Label { text: eventRow.modelData.time; color: UI.Theme.muted; font.pixelSize: 10 }
                                    UI.Label { Layout.fillWidth: true; text: eventRow.modelData.message; color: eventRow.modelData.error ? UI.Theme.danger : UI.Theme.foreground; wrapMode: Text.Wrap; font.pixelSize: 12 }
                                    RowLayout {
                                        id: recoveryRow
                                        readonly property var item: eventRow.modelData.recovery
                                        readonly property var current: item ? app.checks[item.id]?.offer : null
                                        visible: !!item && item.game === app.game?.addons && !!current
                                            && current.source === item.offer.source && current.id === item.offer.id
                                            && current.revision === item.offer.revision
                                        enabled: !app.busy && !app.checking
                                        UI.ActionButton {
                                            visible: recoveryRow.item?.action === "retry"
                                            text: "Retry update"
                                            onClicked: app.update([recoveryRow.item.id])
                                        }
                                        UI.ActionButton {
                                            visible: recoveryRow.item?.action === "recheck"
                                            text: "Check for updates"
                                            onClicked: app.checkUpdates(true)
                                        }
                                        UI.ActionButton {
                                            visible: recoveryRow.item?.action === "manual" && !!recoveryRow.item?.offer.url
                                            text: "Open addon page ↗"
                                            onClicked: Qt.openUrlExternally(recoveryRow.item.offer.url.split("/files/")[0].split("#")[0])
                                        }
                                        UI.ActionButton {
                                            visible: recoveryRow.item?.action === "manual"
                                            text: "Add downloaded ZIP…"
                                            onClicked: app.confirm("add", {manualZip: true})
                                        }
                                    }
                                }
                            }
                            UI.Label { anchors.centerIn: parent; visible: app.events.length === 0; text: "Installs, updates, and changes will appear here."; color: UI.Theme.muted }
                        }
                        SettingsView { app: app }
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        Rectangle {
                            id: statusDot
                            implicitWidth: 6; implicitHeight: 6; radius: 3
                            color: app.failed ? UI.Theme.danger : (app.busy || app.checking) ? UI.Theme.warning : UI.Theme.accent
                            SequentialAnimation on opacity {
                                running: app.busy || app.checking || catalogWorker.running
                                loops: Animation.Infinite
                                NumberAnimation { to: 0.25; duration: 600; easing.type: Easing.InOutQuad }
                                NumberAnimation { to: 1.0; duration: 600; easing.type: Easing.InOutQuad }
                                onRunningChanged: { if (!running) statusDot.opacity = 1.0 }
                            }
                        }
                        UI.Label {
                            Layout.fillWidth: true
                            text: app.status.replace(/\n/g, " · ")
                            elide: Text.ElideRight; font.pixelSize: 11
                            color: app.failed ? UI.Theme.danger : UI.Theme.muted
                            UI.Tooltip { visible: statusHover.hovered && parent.truncated; text: app.status }
                            HoverHandler { id: statusHover }
                        }
                        UI.ActionButton {
                            visible: !!app.managerRelease.available || app.restartNeeded
                            text: app.restartNeeded ? "Manager updated" : "Manager update available"
                            onClicked: app.page = "settings"
                        }
                        UI.Pill { visible: app.installQueue.length > 0; text: app.installQueue.length + " queued"; ink: UI.Theme.accent }
                        UI.Pill { visible: app.gameRunning; text: "Game running · /reload after changes"; ink: UI.Theme.warning }
                        UI.ActionButton { text: "Refresh"; enabled: !app.busy; implicitHeight: 30; onClicked: app.refresh() }
                    }
                }
            }
        }

        Popup {
            id: dialog
            objectName: "dialog"
            anchors.centerIn: parent
            width: 540
            padding: 26
            modal: true
            focus: true
            closePolicy: Popup.CloseOnEscape
            background: Rectangle { radius: 16; color: UI.Theme.surface; border.color: UI.Theme.accent }
            Overlay.modal: Rectangle { color: UI.Theme.scrim }
            contentItem: ColumnLayout {
                spacing: 16
                UI.Label {
                    Layout.fillWidth: true
                    text: app.dialogAction === "add" ? (app.dialogTarget?.manualZip ? "Install a downloaded ZIP" : "Add an addon")
                        : app.dialogAction === "linkGithub" ? "GitHub update source"
                        : app.dialogAction === "remove" ? "Remove " + app.dialogTarget.name + "?"
                        : app.dialogAction === "replace" ? "Replace existing folders?"
                        : "Install " + app.updateIds.length + " update" + (app.updateIds.length === 1 ? "?" : "s?")
                    font.pixelSize: 24; font.weight: Font.DemiBold; wrapMode: Text.WordWrap
                }
                UI.Label {
                    Layout.fillWidth: true
                    text: app.dialogAction === "add" && app.dialogTarget?.manualZip
                        ? "Choose the publisher’s ZIP for " + app.gameLabel() + ". Installing a ZIP can switch the addon to manual updates."
                        : app.dialogAction === "add" ? "Paste an addon's CurseForge or WoWInterface page, or the path of a .zip you downloaded. The right file is picked for " + app.gameLabel() + "."
                        : app.dialogAction === "linkGithub" ? "Paste the publisher’s GitHub repository for " + app.dialogTarget.name + ". It must publish a stable addon ZIP named after the addon folder. Only link a repository you trust."
                        : app.dialogAction === "remove" ? (app.dialogTarget.summary || "") + " The folders move to the trash. Saved settings stay in WTF."
                        : app.dialogAction === "replace" ? (app.dialogTarget.name || "This addon") + " installs folders you already have: " + (app.dialogTarget.clashes || []).join(", ") + ". The current copies move to the trash."
                        : app.updateIds.map(id => "  •  " + (app.addons.find(a => a.id === id)?.name || id) + "  →  " + (app.checks[id]?.latest || "")).join("\n")
                    font.pixelSize: 13; color: UI.Theme.muted; wrapMode: Text.Wrap; lineHeight: 1.4
                }
                UI.SearchField {
                    id: addLocation
                    objectName: "addLocation"
                    visible: app.dialogAction === "add" || app.dialogAction === "linkGithub"
                    Layout.fillWidth: true
                    implicitHeight: 43
                    placeholderText: app.dialogAction === "linkGithub" ? "https://github.com/owner/repository" : "curseforge.com/wow/addons/…  ·  wowinterface.com/downloads/…  ·  ~/Downloads/addon.zip"
                    onAccepted: { if (confirmButton.enabled) confirmButton.clicked() }
                }
                ColumnLayout {
                    visible: app.dialogAction === "add" && app.downloads.length > 0
                    Layout.fillWidth: true
                    spacing: 6
                    UI.Label { text: "RECENT DOWNLOADS"; color: UI.Theme.muted; font.pixelSize: 9; font.letterSpacing: 1.5 }
                    Repeater {
                        model: app.downloads
                        delegate: UI.ActionButton {
                            required property var modelData
                            Layout.fillWidth: true
                            implicitHeight: 32
                            text: modelData.name
                            onClicked: addLocation.text = modelData.path
                        }
                    }
                }
                UI.Label { visible: app.demo; text: "Preview only. Actions are disabled."; color: UI.Theme.warning; font.pixelSize: 12 }
                RowLayout {
                    Item { Layout.fillWidth: true }
                    UI.ActionButton {
                        objectName: "clearGithubLink"
                        text: "Clear link"
                        visible: app.dialogAction === "linkGithub" && !!app.dialogTarget.github
                        enabled: !app.busy && !app.checking
                        onClicked: {
                            dialog.close()
                            app.execute({action: "linkGithub", id: app.dialogTarget.id, game: app.dialogTarget.game, url: ""})
                        }
                    }
                    UI.ActionButton { objectName: "cancelDialog"; text: "Cancel"; onClicked: dialog.close() }
                    UI.ActionButton {
                        id: confirmButton
                        objectName: "confirmDialog"
                        text: ({add: "Install", remove: "Move to trash", replace: "Replace and install", updateAll: "Update all", linkGithub: "Save source"})[app.dialogAction] || "OK"
                        primary: app.dialogAction !== "remove"
                        danger: app.dialogAction === "remove"
                        enabled: app.dialogAction === "add" ? app.canInstall && addLocation.text.trim().length > 0
                            && (!app.dialogTarget?.manualZip || /\.zip$/i.test(addLocation.text.trim()))
                            : app.dialogAction === "linkGithub" ? !app.busy && !app.checking && addLocation.text.trim().length > 0
                            : app.dialogAction === "replace" ? app.canInstall : !app.busy
                        onClicked: {
                            let action = app.dialogAction
                            dialog.close()
                            if (action === "add") app.addLocationToQueue(addLocation.text.trim())
                            else if (action === "linkGithub") app.execute({action: "linkGithub", id: app.dialogTarget.id, game: app.dialogTarget.game, url: addLocation.text.trim()})
                            else if (action === "remove") app.execute({action: "remove", ids: app.dialogTarget.ids, game: app.dialogTarget.game})
                            else if (action === "replace") app.queueInstall(app.dialogTarget.job)
                            else app.update(app.updateIds.slice())
                        }
                    }
                }
            }
        }
    }
}
