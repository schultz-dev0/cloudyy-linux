// modules/spotlight/SpotlightService.qml — shared launcher brain (Spotlight + Command Center modes)
pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import "../.."
import "../../overview/services"
import "../commandcenter/applibrary"
import "../commandcenter/powermenu"

Singleton {
    id: svc

    readonly property string homeDir: Quickshell.env("HOME") || ""
    readonly property string themeCtl: "cloudyy-theme"
    readonly property string cloudCenter: "cloudyy-center"
    readonly property string searchScript: Qt.resolvedUrl("search.sh").toString().replace("file://", "")
    // Command Center data + helper scripts live in modules/commandcenter/
    readonly property string commandsJson: Qt.resolvedUrl("../commandcenter/commands.json").toString().replace("file://", "")
    readonly property string ccRoot: homeDir + "/cloudyy-linux/cloud-center"
    readonly property string watchScript: Qt.resolvedUrl("../../overview/services/watch_paths.py").toString().replace("file://", "")
    readonly property string hyprbindsScript: Qt.resolvedUrl("../commandcenter/scripts/hyprbinds.sh").toString().replace("file://", "")
    readonly property string cycleCtlScript: Qt.resolvedUrl("../commandcenter/scripts/cycle-ctl.sh").toString().replace("file://", "")
    readonly property string llamaMgmtScript: Qt.resolvedUrl("../commandcenter/scripts/llama-mgmt.sh").toString().replace("file://", "")
    readonly property string llamaServiceScript: "cloudyy-quickshell-llama-service"
    readonly property string openWebuiMgmtScript: Qt.resolvedUrl("../commandcenter/scripts/open-webui-mgmt.sh").toString().replace("file://", "")
    readonly property string packagesCtlScript: Qt.resolvedUrl("../commandcenter/scripts/packages-ctl.sh").toString().replace("file://", "")
    readonly property string timerMgmtScript: Qt.resolvedUrl("../commandcenter/scripts/timer-mgmt.sh").toString().replace("file://", "")
    readonly property string emojiDataScript: Qt.resolvedUrl("../commandcenter/scripts/emoji-data.sh").toString().replace("file://", "")

    // Spotlight-only category filter bar. Sigil typed as the first character
    // of an empty query switches category, same as clicking its pill.
    readonly property var categorySigils: ({
            ">": "apps", "/": "commands", ";": "clipboard", ":": "emoji", "!": "calculator", "$": "currency", "?": "web"
        })
    property string activeCategory: ""
    property var clipboardRows: []
    property var emojiRows: []

    property bool visible: false
    property bool keyboardGrab: false
    property bool closing: false
    property string mode: "spotlight"
    property string anchor: "top"
    property string query: ""
    property var results: []
    property int selectedIndex: 0
    property var browseStack: []
    // Rows that open a generated list (no browseStack push): they drill down
    // (›, rule 2) and the open list names itself in the search field (rule 3).
    readonly property var listActionTypes: ["keybinds", "llama_models", "llama_models_list", "packages_list"]
    property string listLabel: ""
    readonly property bool inGeneratedList: showingKeybinds || llamaListMode !== "" || packagesListMode !== ""
    property var registry: []
    property var settingsRegistry: []
    property var entryIndex: ({})
    property var childIndex: ({})
    property var searchIndex: ({})
    property bool settingsRefreshPending: false
    property var keybindRows: []
    property bool showingKeybinds: false
    property bool registryLoaded: false
    property string powerProfile: "balanced"
    property string llamaServiceStatus: ""
    property string openWebuiStatus: ""
    property var cycleState: ({})
    property string packagesListMode: ""
    property string packagesListFilter: ""
    property string packageManager: ""
    property string pendingPackageName: ""
    property var packageRows: []
    property string llamaListMode: ""
    property string llamaListFilter: ""
    property string llamaListOp: ""
    property string pendingLlamaModel: ""
    property var llamaModelRows: []

    readonly property int overlayWidth: 640
    readonly property int topMargin: 80
    readonly property int rowHeight: 46
    readonly property int debounceMs: 200
    readonly property int appFileDelayMs: 650
    readonly property int maxFileResults: 10

    property int searchEpoch: 0
    property var searchExtras: []
    property var lastCommandHits: []
    property int cycleStateEpoch: 0

    signal requestFocus()

    Component {
        id: procProto
        Process {}
    }

    function launch(cmd) {
        if (!cmd || cmd.length === 0)
            return;
        const resolved = cmd.map(part => {
            if (part === "_cloud_center")
                return cloudCenter;
            return part;
        });
        const p = procProto.createObject(svc, { command: resolved });
        p.runningChanged.connect(() => {
            if (!p.running)
                p.destroy();
        });
        p.running = true;
    }

    function runLlamaServiceAction(op, arg) {
        llamaServiceProc.op = op || "";
        llamaServiceProc.arg = arg || "";
        llamaServiceProc.running = false;
        llamaServiceProc.running = true;
    }

    function runOpenWebuiServiceAction(op) {
        openWebuiServiceProc.op = op || "";
        openWebuiServiceProc.running = false;
        openWebuiServiceProc.running = true;
    }

    function resolveScript(path) {
        if (path === "_theme_next")
            return ["bash", themeCtl, "next"];
        if (path === "_updater")
            return ["kitty", "--hold", "cloudyy-update"];
        if (path === "_system_info")
            return ["kitty", "-e", "sh", "-c", "fastfetch 2>/dev/null || neofetch 2>/dev/null || echo 'No system info tool'; read -p 'Press Enter...'"];
        if (path === "_llama_pull_custom")
            return ["bash", llamaMgmtScript, "pull-custom"];
        if (path === "_timer_create_custom")
            return ["bash", timerMgmtScript, "create-custom"];
        if (path === "_timer_stopwatch_start")
            return ["bash", timerMgmtScript, "stopwatch-start"];
        if (path === "_timer_pause_resume")
            return ["bash", timerMgmtScript, "pause-resume"];
        if (path === "_timer_reset")
            return ["bash", timerMgmtScript, "reset"];
        if (path === "_timer_stop")
            return ["bash", timerMgmtScript, "stop"];
        return ["bash", "-lc", path];
    }

    function entryById(id) {
        return entryIndex[id] || null;
    }

    function rebuildSearchIndex() {
        const entries = registry.concat(settingsRegistry);
        const byId = {};
        const children = {};
        for (const entry of entries) {
            byId[entry.id] = entry;
            if (entry.page)
                continue;
            const parent = entry.parent ?? "";
            if (!children[parent])
                children[parent] = [];
            children[parent].push(entry);
        }
        entryIndex = byId;
        childIndex = children;
        const prepared = {};
        for (const entry of entries) {
            const haystack = entryHaystack(entry);
            prepared[entry.id] = {
                label: normalizeText(entry.label),
                collapsedLabel: collapseText(entry.label),
                tokens: tokensOf(entry.label),
                keywords: (entry.keywords || []).map(k => normalizeText(k)),
                haystack: haystack,
                collapsedHaystack: collapseText(haystack)
            };
        }
        searchIndex = prepared;
        if (visible)
            refreshDisplay();
    }

    onRegistryChanged: rebuildSearchIndex()
    onSettingsRegistryChanged: rebuildSearchIndex()

    function stripJsonComments(text) {
        return `${text ?? ""}`
            .replace(/\/\*[\s\S]*?\*\//g, "")
            .replace(/^\s*\/\/.*$/gm, "");
    }

    function parseCommandsRegistry(text) {
        return JSON.parse(stripJsonComments(text));
    }

    function childrenOf(parentId) {
        return childIndex[parentId ?? ""] || [];
    }

    function currentParentId() {
        if (browseStack.length === 0)
            return null;
        return browseStack[browseStack.length - 1];
    }

    function currentBrowseItems() {
        if (mode === "apps")
            return [];
        const parentId = currentParentId();
        if (mode === "command")
            return childrenOf(parentId).map(e => commandResult(e));
        return [];
    }

    function keybindResults() {
        return keybindRows.map(k => ({
                type: "keybind",
                label: k.description || (k.dispatcher + " " + k.arg).trim(),
                combo: k.combo,
                dispatcher: k.dispatcher,
                arg: k.arg,
                icon: "󱊨"
            }));
    }

    function profileForEntryId(id) {
        if (id === "power.performance")
            return "performance";
        if (id === "power.balanced")
            return "balanced";
        if (id === "power.saver")
            return "power-saver";
        return "";
    }

    function fontFamilyForEntry(entry) {
        const action = entry.action || {};
        if (action.type === "font" && typeof action.family === "string")
            return action.family;
        return "";
    }

    function cycleIntervalLabel(secs) {
        const map = { 300: "5 min", 600: "10 min", 900: "15 min", 1800: "30 min",
            3600: "1 hour", 7200: "2 hours", 14400: "4 hours" };
        return map[secs] || `${secs}s`;
    }

    // Rule 2: labels are bare; live state goes to the row's right slot.
    function displayLabel(entry) {
        const id = entry.id || "";
        const cs = cycleState || {};
        if (id === "cycle.toggle")
            return cs.cycle_enabled ? "Disable Wallpaper Cycling" : "Enable Wallpaper Cycling";
        return entry.label;
    }

    function entryState(entry) {
        const id = entry.id || "";
        const cs = cycleState || {};
        if (id === "cycle.interval")
            return cycleIntervalLabel(cs.cycle_interval || 1800);
        if (id === "cycle.order")
            return cs.cycle_order === "sequential" ? "Sequential" : "Random";
        if (id.indexOf("cycle.interval.") === 0)
            return Number(id.split(".").pop()) === Number(cs.cycle_interval || 0) ? "Current" : "";
        if (id === "cycle.order.random")
            return cs.cycle_order === "random" ? "Current" : "";
        if (id === "cycle.order.sequential")
            return cs.cycle_order === "sequential" ? "Current" : "";
        if (id === "power" && powerProfile) {
            const names = { "performance": "Performance", "balanced": "Balanced", "power-saver": "Power Saver" };
            return names[powerProfile] || powerProfile;
        }
        if (id === "ai.run" && llamaServiceStatus)
            return llamaServiceStatus === "stopped" ? "" : llamaServiceStatus;
        if (id === "ai.chat" && openWebuiStatus)
            return "Open WebUI " + (openWebuiStatus === "running" ? "Running" : "Stopped");
        return "";
    }

    function commandResult(entry) {
        const hasChildren = childrenOf(entry.id).length > 0;
        const action = entry.action || {};
        const navigable = action.type === "navigate"
            || listActionTypes.indexOf(action.type) >= 0
            || (hasChildren && action.type !== "exec" && action.type !== "applibrary" && action.type !== "apps" && action.type !== "powermenu");
        const parent = entry.parent ? entryById(entry.parent) : null;
        const profileKey = profileForEntryId(entry.id);
        const fontFamily = fontFamilyForEntry(entry);
        const fontActive = fontFamily.length > 0 && fontFamily === Theme.fontFamily;
        const isActive = (profileKey.length > 0 && powerProfile === profileKey) || fontActive;
        return {
            type: "command",
            id: entry.id,
            label: displayLabel(entry),
            icon: entry.icon || "󰧭",
            // Location only for search hits — while browsing you already know (rule 2).
            context: entry.context || (query.trim().length > 0 && parent ? parent.label : ""),
            state: isActive ? "Active" : entryState(entry),
            entry: entry,
            navigable: navigable,
            isActive: isActive,
            // Preview face for Appearance › Fonts rows.
            fontFamily: fontFamily
        };
    }

    function normalizeText(text) {
        return `${text ?? ""}`.toLowerCase().trim().replace(/[^\w\s-]/g, " ").replace(/\s+/g, " ");
    }

    function collapseText(text) {
        return normalizeText(text).replace(/\s+/g, "");
    }

    function tokensOf(text) {
        return normalizeText(text).split(" ").filter(token => token.length > 0);
    }

    function entryHaystack(entry) {
        const parts = [entry.label, entry.id.replace(/\./g, " ")];
        const keys = entry.keywords || [];
        for (let i = 0; i < keys.length; i++)
            parts.push(keys[i]);
        let parentId = entry.parent;
        const visited = {};
        while (parentId) {
            if (visited[parentId])
                break;
            visited[parentId] = true;
            const parent = entryById(parentId);
            if (!parent)
                break;
            parts.push(parent.label);
            parentId = parent.parent;
        }
        return normalizeText(parts.join(" "));
    }

    function scoreCommandEntry(entry, needle, queryTokens) {
        const action = entry.action || {};
        const hasChildren = childrenOf(entry.id).length > 0;
        if (action.type === "navigate" && !hasChildren)
            return 0;

        const prepared = searchIndex[entry.id];
        const labelNorm = prepared.label;
        const haystack = prepared.haystack;
        const labelTokens = prepared.tokens;
        const collapsedNeedle = collapseText(needle);
        let score = 0;

        if (labelNorm === needle)
            score = Math.max(score, 100);
        if (prepared.collapsedLabel === collapsedNeedle)
            score = Math.max(score, 98);

        const keywords = prepared.keywords;
        for (let i = 0; i < keywords.length; i++) {
            const kwNorm = keywords[i];
            if (kwNorm === needle)
                score = Math.max(score, 96);
            if (collapseText(kwNorm) === collapsedNeedle)
                score = Math.max(score, 94);
            if (kwNorm.startsWith(needle))
                score = Math.max(score, 88);
            if (needle.startsWith(kwNorm) && kwNorm.length >= 3)
                score = Math.max(score, 72);
            if (kwNorm.includes(needle))
                score = Math.max(score, 66);
            if (needle.includes(kwNorm) && kwNorm.length >= 4)
                score = Math.max(score, 58);
        }

        if (labelNorm.startsWith(needle))
            score = Math.max(score, 86);
        if (haystack.includes(needle))
            score = Math.max(score, 78);
        if (prepared.collapsedHaystack.includes(collapsedNeedle))
            score = Math.max(score, 76);

        if (queryTokens.length > 0) {
            const matchedTokens = queryTokens.filter(token => haystack.includes(token));
            if (matchedTokens.length === queryTokens.length) {
                const labelHits = queryTokens.filter(token => labelTokens.includes(token)).length;
                const prefixHits = queryTokens.filter(token => labelTokens.some(word => word.startsWith(token))).length;
                score = Math.max(score, 68 + labelHits * 10 + prefixHits * 4);
            } else if (matchedTokens.length > 0) {
                score = Math.max(score, 40 + matchedTokens.length * 12);
            }
        }

        for (let t = 0; t < queryTokens.length; t++) {
            const token = queryTokens[t];
            for (let w = 0; w < labelTokens.length; w++) {
                if (labelTokens[w].startsWith(token))
                    score = Math.max(score, 54);
            }
        }

        if (action.type === "navigate" && hasChildren && score < 95)
            score = Math.floor(score * 0.82);

        return score;
    }

    function matchCommands(q) {
        const needle = normalizeText(q);
        if (!needle || !registryLoaded)
            return [];
        const queryTokens = tokensOf(needle);
        const scored = [];
        const entries = registry.concat(settingsRegistry);
        for (let i = 0; i < entries.length; i++) {
            const entry = entries[i];
            const score = scoreCommandEntry(entry, needle, queryTokens);
            if (score > 0)
                scored.push({ score: score, item: commandResult(entry) });
        }
        scored.sort((a, b) => b.score - a.score);
        return scored.map(s => s.item);
    }

    function matchApps(q) {
        const needle = normalizeText(q);
        const tokens = tokensOf(needle);
        return AppLibraryService.catalog.filter(app => {
            const hay = normalizeText([app.name, app.genericName, app.comment, app.id, app.exec].join(" "));
            return tokens.every(token => hay.includes(token));
        }).sort((a, b) => {
            const rank = app => normalizeText(app.name) === needle ? 2 : normalizeText(app.name).startsWith(needle) ? 1 : 0;
            return rank(b) - rank(a);
        }).slice(0, 8).map(app => {
            const identity = HyprlandData.primaryIdentityForApp(app);
            return Object.assign({}, app, { type: "app", identity: identity,
                isRunning: HyprlandData.isIdentityRunning(identity) });
        });
    }

    Connections {
        target: AppLibraryService
        function onCatalogChanged() {
            if (svc.visible && svc.query.trim().length > 0)
                svc.refreshDisplay();
        }
    }

    function cancelAsyncSearch() {
        debounce.stop();
        fileResultFlush.stop();
        searchEpoch++;
        searchProc.running = false;
        searchExtras = [];
        lastCommandHits = [];
    }

    function isInPowerMenu() {
        if (currentParentId() === "power")
            return true;
        for (let i = 0; i < browseStack.length; i++) {
            if (browseStack[i] === "power")
                return true;
        }
        return false;
    }

    function isInLlamaServiceMenu() {
        const parentId = currentParentId();
        if (parentId === "ai")
            return true;
        for (let i = 0; i < browseStack.length; i++) {
            const id = browseStack[i];
            if (id === "ai")
                return true;
        }
        return false;
    }

    function isInAiChatMenu() {
        const parentId = currentParentId();
        if (parentId === "ai" || parentId === "ai.chat")
            return true;
        for (let i = 0; i < browseStack.length; i++) {
            const id = browseStack[i];
            if (id === "ai" || id === "ai.chat")
                return true;
        }
        return false;
    }

    function applySearchResults(commands, extras) {
        const calc = results.filter(r => {
            if (r.type !== "calculator" && r.type !== "currency" && r.type !== "time")
                return false;
            return (r.expression ?? "") === query;
        });
        const apps = extras.filter(r => r.type === "app");
        const files = extras.filter(r => r.type === "file");
        if (mode === "spotlight")
            results = calc.concat(apps).concat(commands).concat(files);
        else
            results = calc.concat(commands).concat(apps).concat(files);
        applyCategoryFilter();
        if (selectedIndex >= results.length)
            selectedIndex = results.length > 0 ? 0 : -1;
    }

    // Post-filters `results` down to the active Spotlight category pill.
    // clipboard/emoji own `results` outright (see filterClipboardRows/
    // filterEmojiRows) so they're left alone here.
    function applyCategoryFilter() {
        if (mode !== "spotlight" || activeCategory === "")
            return;
        let filtered = results;
        if (activeCategory === "apps")
            filtered = results.filter(r => r.type === "app");
        else if (activeCategory === "commands")
            filtered = results.filter(r => r.type === "command" && r.entry);
        else if (activeCategory === "calculator")
            filtered = results.filter(r => r.type === "calculator" || r.type === "time");
        else if (activeCategory === "currency")
            filtered = results.filter(r => r.type === "currency");
        else if (activeCategory === "web")
            filtered = [];
        if (filtered.length !== results.length)
            results = filtered;
    }

    function setCategory(cat) {
        if (mode !== "spotlight" || !cat)
            return;
        activeCategory = (activeCategory === cat) ? "" : cat;
        selectedIndex = -1;
        if (activeCategory === "clipboard")
            loadClipboardList();
        else if (activeCategory === "emoji")
            loadEmojiData();
        else
            refreshDisplay();
    }

    function loadClipboardList() {
        results = [{ type: "command", label: "Loading clipboard…", subtitle: "", icon: "📋", entry: null }];
        clipboardListProc.running = false;
        clipboardListProc.running = true;
    }

    function clipboardRowsToResults(rows) {
        return rows.map(r => ({
                type: "clipboard_entry",
                entryId: r.id,
                label: r.preview,
                icon: "📋",
                thumb: clipboardThumbIds[r.id] ? clipboardThumbDir + "/" + r.id + ".png" : ""
            }));
    }

    function filterClipboardRows() {
        const q = normalizeText(query);
        let rows = clipboardRows;
        if (q.length > 0)
            rows = clipboardRows.filter(r => normalizeText(r.preview).indexOf(q) >= 0);
        results = clipboardRowsToResults(rows);
        if (results.length === 0) {
            results = [{
                    type: "command",
                    label: q.length > 0 ? "No matching clipboard entries" : "Clipboard is empty",
                    subtitle: "",
                    icon: "📋",
                    entry: null
                }];
        }
        selectedIndex = -1;
    }

    function loadEmojiData() {
        if (emojiRows.length > 0) {
            filterEmojiRows();
            return;
        }
        results = [{ type: "command", label: "Loading emoji…", subtitle: "", icon: "😀", entry: null }];
        emojiDataProc.running = false;
        emojiDataProc.running = true;
    }

    function emojiRowsToResults(rows) {
        return rows.slice(0, 150).map(r => ({
                type: "emoji",
                char: r.char,
                label: r.name,
                subtitle: r.keywords || "",
                icon: r.char
            }));
    }

    function filterEmojiRows() {
        const q = normalizeText(query);
        let rows = emojiRows;
        if (q.length > 0) {
            rows = emojiRows.filter(r =>
                normalizeText(r.name).indexOf(q) >= 0 || normalizeText(r.keywords || "").indexOf(q) >= 0);
        }
        results = emojiRowsToResults(rows);
        if (results.length === 0) {
            results = [{ type: "command", label: "No matching emoji", subtitle: "", icon: "😀", entry: null }];
        }
        selectedIndex = -1;
    }

    function closeSubPanels() {
        if (AppLibraryService.visible)
            AppLibraryService.close();
        if (PowerMenuService.visible)
            PowerMenuService.close();
    }

    function loadCommandsRegistry() {
        registryFile.reload();
    }

    function openMode(m) {
        closeSubPanels();
        mode = m;
        browseStack = [];
        cancelAsyncSearch();
        query = "";
        results = [];
        selectedIndex = -1;
        keybindRows = [];
        showingKeybinds = false;
        activeCategory = "";
        svc.showPanel();
        if (m === "command")
            loadCommandsRegistry();
        refreshDynamicState();
        refreshDisplay();
        requestFocus();
    }

    function restoreFromAppLibrary(m, stack) {
        closeSubPanels();
        mode = m || "command";
        browseStack = stack ? stack.slice() : [];
        cancelAsyncSearch();
        query = "";
        results = [];
        selectedIndex = -1;
        showingKeybinds = false;
        svc.showPanel();
        refreshDynamicState();
        refreshDisplay();
        requestFocus();
    }

    function showPanel() {
        hideTimer.stop();
        closing = false;
        visible = true;
        keyboardGrab = true;
    }

    function finishClose() {
        visible = false;
        closing = false;
        cancelAsyncSearch();
        query = "";
        results = [];
        selectedIndex = 0;
        browseStack = [];
        keybindRows = [];
        showingKeybinds = false;
        packagesListMode = "";
        packagesListFilter = "";
        packageRows = [];
        pendingPackageName = "";
        packageManager = "";
        llamaListMode = "";
        llamaListFilter = "";
        llamaListOp = "";
        pendingLlamaModel = "";
        llamaModelRows = [];
        activeCategory = "";
        clipboardRows = [];
    }

    function close() {
        keyboardGrab = false;
        if (!visible && !closing) {
            finishClose();
            return;
        }
        if (closing)
            return;
        closing = true;
        hideTimer.restart();
    }

    function toggle() {
        if (visible && mode === "spotlight")
            close();
        else
            openMode("spotlight");
    }

    Timer {
        id: hideTimer
        interval: 140
        repeat: false
        onTriggered: svc.finishClose()
    }

    function browseInto(id) {
        browseStack = browseStack.concat([id]);
        selectedIndex = -1;
        refreshDynamicState();
        refreshDisplay();
    }

    function browseBack() {
        if (showingKeybinds) {
            showingKeybinds = false;
            keybindRows = [];
            selectedIndex = -1;
            refreshDisplay();
            requestFocus();
            return true;
        }
        if (llamaListMode === "confirm") {
            llamaListMode = llamaListOp;
            pendingLlamaModel = "";
            query = "";
            filterLlamaModelRows();
            selectedIndex = -1;
            requestFocus();
            return true;
        }
        if (llamaListMode) {
            llamaListMode = "";
            llamaListFilter = "";
            llamaListOp = "";
            llamaModelRows = [];
            pendingLlamaModel = "";
            query = "";
            selectedIndex = -1;
            refreshDisplay();
            requestFocus();
            return true;
        }
        if (packagesListMode === "confirm") {
            packagesListMode = packagesListFilter;
            pendingPackageName = "";
            query = "";
            filterPackageRows();
            selectedIndex = -1;
            requestFocus();
            return true;
        }
        if (packagesListMode) {
            packagesListMode = "";
            packagesListFilter = "";
            packageRows = [];
            pendingPackageName = "";
            query = "";
            selectedIndex = -1;
            refreshDisplay();
            requestFocus();
            return true;
        }
        if (browseStack.length > 0) {
            browseStack = browseStack.slice(0, browseStack.length - 1);
            selectedIndex = -1;
            refreshDynamicState();
            refreshDisplay();
            return true;
        }
        return false;
    }

    function refreshDisplay() {
        if (showingKeybinds) {
            results = keybindResults();
            selectedIndex = results.length > 0 ? Math.max(0, selectedIndex) : -1;
            return;
        }
        if (llamaListMode && llamaListMode !== "confirm") {
            filterLlamaModelRows();
            return;
        }
        if (packagesListMode && packagesListMode !== "confirm") {
            filterPackageRows();
            return;
        }
        if (activeCategory === "clipboard") {
            filterClipboardRows();
            return;
        }
        if (activeCategory === "emoji") {
            filterEmojiRows();
            return;
        }
        if (query.trim().length > 0) {
            runSearch();
            return;
        }
        cancelAsyncSearch();
        if (mode === "command")
            results = currentBrowseItems();
        else
            results = [];
        selectedIndex = -1;
    }

    function runSearch() {
        const q = query.trim();
        if (!q) {
            refreshDisplay();
            return;
        }

        cancelAsyncSearch();
        const epoch = searchEpoch;
        searchProc.activeEpoch = epoch;
        searchProc.activeQuery = q;
        lastCommandHits = matchCommands(q);
        searchExtras = (activeCategory === "" || activeCategory === "apps") ? matchApps(q) : [];
        applySearchResults(lastCommandHits, searchExtras);
        selectedIndex = results.length > 0 ? 0 : -1;

        if ((mode === "spotlight" || mode === "command") && activeCategory === "" && q.length >= 3)
            debounce.restart();
    }

    function appendSearchResult(result) {
        if (searchProc.activeEpoch !== searchEpoch)
            return;
        if (searchProc.activeQuery !== query.trim())
            return;
        if (result.type === "app") {
            result.identity = HyprlandData.primaryIdentityForApp(result);
            result.isRunning = HyprlandData.isIdentityRunning(result.identity);
        }
        searchExtras = searchExtras.concat([result]);
        if (!fileResultFlush.running)
            fileResultFlush.start();
    }

    function activateIndex(idx) {
        if (idx < 0)
            return;
        if (idx >= results.length)
            return;
        const r = results[idx];
        if (r.type === "command" && !r.entry)
            return;
        if (r.type === "command")
            activateCommand(r.entry);
        else if (r.type === "app") {
            const identity = r.identity || HyprlandData.primaryIdentityForApp(r);
            HyprDispatch.activateIdentity(identity, { app: r });
            close();
        } else if (r.type === "keybind") {
            const args = ["hyprctl", "dispatch", r.dispatcher];
            if (r.arg && r.arg.length > 0)
                args.push(r.arg);
            launch(args);
            close();
        } else if (r.type === "file") {
            launch(["xdg-open", r.path]);
            close();
        } else if (r.type === "calculator" || r.type === "currency" || r.type === "time") {
            launch(["wl-copy", r.result]);
            close();
        } else if (r.type === "clipboard_entry") {
            launch(["bash", "-c", "cliphist decode \"$1\" | wl-copy", "_", r.entryId]);
            close();
        } else if (r.type === "emoji") {
            launch(["wl-copy", r.char]);
            close();
        } else if (r.type === "llama_model") {
            if (llamaListMode === "delete") {
                pendingLlamaModel = r.name;
                llamaListMode = "confirm";
                results = [
                    {
                        type: "llama_action",
                        action: "confirm_delete",
                        label: "Confirm Deletion",
                        name: r.name,
                        icon: "󰆴",
                        subtitle: r.name
                    },
                    {
                        type: "llama_action",
                        action: "cancel",
                        label: "Cancel",
                        icon: "󰘐",
                        subtitle: "Back to model list"
                    }
                ];
                selectedIndex = 0;
            } else if (llamaListMode === "info") {
                launch(["bash", llamaMgmtScript, "info", r.name]);
                close();
            } else {
                // Models list: Enter loads the model (stopping whatever holds the GPU), or stops it if it is the one running.
                runLlamaServiceAction(r.running ? "stop" : "switch", r.name);
                close();
            }
        } else if (r.type === "llama_action") {
            if (r.action === "confirm_delete") {
                const model = r.name || pendingLlamaModel;
                launch(["bash", llamaMgmtScript, "remove", model]);
                llamaListMode = "";
                llamaListFilter = "";
                llamaListOp = "";
                llamaModelRows = [];
                pendingLlamaModel = "";
                close();
            } else {
                llamaListMode = llamaListOp;
                pendingLlamaModel = "";
                query = "";
                filterLlamaModelRows();
                selectedIndex = -1;
            }
        } else if (r.type === "package") {
            if (packagesListFilter === "explicit") {
                pendingPackageName = r.name;
                if (r.pm)
                    packageManager = r.pm;
                packagesListMode = "confirm";
                results = [
                    {
                        type: "package_action",
                        action: "confirm_remove",
                        label: "Confirm Removal",
                        name: r.name,
                        icon: "󰆴",
                        subtitle: r.name
                    },
                    {
                        type: "package_action",
                        action: "cancel",
                        label: "Cancel",
                        icon: "󰘐",
                        subtitle: "Back to package list"
                    }
                ];
                selectedIndex = 0;
            } else {
                launch(["bash", packagesCtlScript, "info", r.name]);
                close();
            }
        } else if (r.type === "package_action") {
            if (r.action === "confirm_remove") {
                const pkg = r.name || pendingPackageName;
                launch(["bash", packagesCtlScript, "remove", pkg]);
                packagesListMode = "";
                packagesListFilter = "";
                packageRows = [];
                pendingPackageName = "";
                close();
            } else {
                packagesListMode = packagesListFilter;
                pendingPackageName = "";
                query = "";
                filterPackageRows();
                selectedIndex = -1;
            }
        }
    }

    function runCycleAction(op, value) {
        optimisticCycleOp(op, value);
        const args = ["bash", cycleCtlScript, op];
        if (value !== undefined && value !== null && `${value}`.length > 0)
            args.push(`${value}`);
        cycleCtlProc.command = args;
        cycleCtlProc.running = false;
        cycleCtlProc.running = true;
    }

    function optimisticCycleOp(op, value) {
        const cs = cycleState || {};
        if (op === "toggle-cycle") {
            cycleState = Object.assign({}, cs, {
                cycle_enabled: !cs.cycle_enabled
            });
        } else if (op === "set-interval") {
            const n = Number(`${value ?? cs.cycle_interval ?? 1800}`);
            if (Number.isFinite(n))
                cycleState = Object.assign({}, cs, { cycle_interval: n });
        } else if (op === "set-order") {
            cycleState = Object.assign({}, cs, { cycle_order: `${value ?? cs.cycle_order ?? "random"}` });
        }
        if (visible && isInCycleMenu())
            reloadCommandResults();
    }

    function activateCommand(entry) {
        if (!entry)
            return;
        const action = entry.action || {};
        const hasChildren = childrenOf(entry.id).length > 0;

        if (action.type === "applibrary" || action.type === "apps") {
            AppLibraryService.openFromCommandCenter(mode, browseStack);
            return;
        }
        if (action.type === "powermenu") {
            PowerMenuService.openFromCommandCenter(mode, browseStack);
            return;
        }
        if (action.type === "theme") {
            // IPC avoids importing ThemePickerService (it already imports us).
            launch(["qs", "ipc", "call", "themepicker", "open"]);
            return;
        }
        if (action.type === "font") {
            const family = action.family || "";
            if (!family.length)
                return;
            // Optimistic Active marker; cloudyy-font persists + kitty, FileView confirms.
            Theme.fontFamily = family;
            reloadCommandResults();
            const p = procProto.createObject(svc, { command: ["cloudyy-font", "set", family] });
            p.runningChanged.connect(() => {
                if (!p.running) {
                    reloadCommandResults();
                    p.destroy();
                }
            });
            p.running = true;
            return;
        }
        if (action.type === "navigate" || (hasChildren && action.type !== "exec")) {
            browseInto(entry.id);
            return;
        }
        if (listActionTypes.indexOf(action.type) >= 0)
            listLabel = displayLabel(entry);
        if (action.type === "keybinds") {
            showingKeybinds = true;
            keybindRows = [];
            results = [];
            selectedIndex = -1;
            loadKeybinds();
            return;
        }
        if (action.type === "llama_models") {
            loadLlamaModels();
            return;
        }
        if (action.type === "llama_models_list") {
            loadLlamaModelList(action.filter || "installed", action.op || "info");
            return;
        }
        if (action.type === "llama_pull") {
            launch(["bash", llamaMgmtScript, "pull", action.model || ""]);
            close();
            return;
        }
        if (action.type === "llama_service") {
            runLlamaServiceAction(action.op || "");
            return;
        }
        if (action.type === "open_webui_service") {
            runOpenWebuiServiceAction(action.op || "");
            return;
        }
        if (action.type === "packages_list") {
            loadPackageList(action.filter || "all");
            return;
        }
        if (action.type === "power_profile") {
            launch(["powerprofilesctl", "set", action.profile]);
            Qt.callLater(() => {
                loadPowerProfile();
                reloadCommandResults();
            });
            return;
        }
        if (action.type === "cycle") {
            runCycleAction(action.op, action.value);
            return;
        }
        if (action.type === "exec") {
            launch(action.command);
            close();
            return;
        }
        if (action.type === "external") {
            launch(action.command);
            close();
            return;
        }
        if (action.type === "script") {
            launch(resolveScript(action.path));
            close();
            return;
        }
    }

    function loadKeybinds() {
        keybindRows = [];
        keybindsProc.running = true;
    }

    function loadPowerProfile() {
        powerProfileProc.running = true;
    }

    function loadLlamaServiceStatus() {
        llamaServiceStatusProc.running = true;
    }

    function loadOpenWebuiStatus() {
        openWebuiStatusProc.running = true;
    }

    function loadCycleState() {
        cycleStateEpoch++;
        cycleStateProc.epoch = cycleStateEpoch;
        cycleStateProc.running = false;
        cycleStateProc.running = true;
    }

    function loadLlamaModels() {
        llamaListMode = "";
        llamaListFilter = "";
        llamaListOp = "";
        llamaModelsProc.running = false;
        llamaModelsProc.running = true;
    }

    function loadLlamaModelList(filter, op) {
        llamaListMode = op || "info";
        llamaListFilter = filter || "installed";
        llamaListOp = op || "info";
        llamaModelRows = [];
        llamaModelsListProc.filter = llamaListFilter;
        llamaModelsListProc.running = false;
        llamaModelsListProc.running = true;
    }

    function llamaModelRowsToResults(rows) {
        let subtitle = "Model info";
        let icon = "󰋼";
        if (llamaListOp === "stop") {
            subtitle = "Stop loaded model";
            icon = "󰓩";
        } else if (llamaListOp === "delete") {
            subtitle = "Permanently remove model";
            icon = "󰆴";
        }
        const out = [];
        for (let i = 0; i < rows.length; i++) {
            const r = rows[i];
            out.push({
                type: "llama_model",
                name: r.name,
                label: r.name,
                icon: icon,
                subtitle: subtitle
            });
        }
        return out;
    }

    function filterLlamaModelRows() {
        const q = normalizeText(query);
        let rows = llamaModelRows;
        if (q.length > 0) {
            rows = [];
            for (let i = 0; i < llamaModelRows.length; i++) {
                if (normalizeText(llamaModelRows[i].name).indexOf(q) >= 0)
                    rows.push(llamaModelRows[i]);
            }
        }
        results = llamaModelRowsToResults(rows);
        if (results.length === 0) {
            let label = "No models installed";
            if (llamaListFilter === "running")
                label = "No models are currently loaded";
            results = [{
                type: "command",
                label: label,
                subtitle: llamaListFilter === "running" ? "Nothing to stop" : "Use Pull / Download Model",
                icon: "󰚩",
                entry: null
            }];
        }
        selectedIndex = -1;
    }

    function packageRowsToResults(rows) {
        const subtitle = packagesListFilter === "explicit" ? "Remove package" : "View package info";
        const icon = packagesListFilter === "explicit" ? "󰆴" : "󰋼";
        const out = [];
        for (let i = 0; i < rows.length; i++) {
            const r = rows[i];
            out.push({
                type: "package",
                name: r.name,
                label: r.name,
                pm: r.pm || packageManager,
                icon: icon,
                subtitle: subtitle
            });
        }
        return out;
    }

    function filterPackageRows() {
        const q = normalizeText(query);
        let rows = packageRows;
        if (q.length > 0) {
            rows = [];
            for (let i = 0; i < packageRows.length; i++) {
                if (normalizeText(packageRows[i].name).indexOf(q) >= 0)
                    rows.push(packageRows[i]);
            }
        }
        results = packageRowsToResults(rows);
        if (results.length === 0) {
            results = [{
                    type: "command",
                    label: q.length > 0 ? "No matching packages" : "No packages found",
                    subtitle: "Package list",
                    icon: "󰏖",
                    entry: null
                }];
        }
        selectedIndex = -1;
    }

    function loadPackageList(filter) {
        packagesListFilter = filter === "explicit" ? "explicit" : "all";
        packagesListMode = packagesListFilter;
        packageRows = [];
        pendingPackageName = "";
        query = "";
        results = [{
                type: "command",
                label: "Loading packages…",
                subtitle: packagesListFilter === "explicit" ? "Explicit installs" : "All installed packages",
                icon: "󰏖",
                entry: null
            }];
        selectedIndex = -1;
        packagesListProc.filter = packagesListFilter;
        packagesListProc.running = false;
        packagesListProc.running = true;
    }

    function isInCycleMenu() {
        const parentId = currentParentId();
        if (parentId === "appearance.cycle" || (parentId && parentId.indexOf("cycle.") === 0))
            return true;
        for (let i = 0; i < browseStack.length; i++) {
            const id = browseStack[i];
            if (id === "appearance.cycle" || id.indexOf("cycle.") === 0)
                return true;
        }
        return false;
    }

    function refreshDynamicState() {
        loadPowerProfile();
        if (isInLlamaServiceMenu())
            loadLlamaServiceStatus();
        if (isInAiChatMenu())
            loadOpenWebuiStatus();
        if (isInCycleMenu())
            loadCycleState();
    }

    function reloadCommandResults() {
        const q = query.trim();
        if (q.length > 0) {
            lastCommandHits = matchCommands(q);
            applySearchResults(lastCommandHits, searchExtras);
            return;
        }
        if (mode === "command")
            results = currentBrowseItems();
    }

    Process {
        id: powerProfileProc
        running: false
        command: ["powerprofilesctl", "get"]
        stdout: SplitParser {
            onRead: line => {
                const v = line.trim();
                // The root "Power" row shows this as live state (rule 2), and it
                // was built before this async read returned — rebuild on change
                // anywhere, not just inside the Power submenu.
                const changed = v.length > 0 && v !== svc.powerProfile;
                if (v.length > 0)
                    svc.powerProfile = v;
                if (svc.visible && (changed || svc.isInPowerMenu()))
                    svc.reloadCommandResults();
            }
        }
    }

    Process {
        id: llamaServiceStatusProc
        running: false
        command: ["bash", svc.llamaServiceScript, "status"]
        stdout: SplitParser {
            onRead: line => {
                const v = line.trim();
                if (v.length > 0)
                    svc.llamaServiceStatus = v;
                if (svc.visible && svc.isInLlamaServiceMenu())
                    svc.reloadCommandResults();
            }
        }
    }

    Process {
        id: llamaServiceProc
        property string op: ""
        property string arg: ""
        running: false
        command: arg ? ["bash", svc.llamaServiceScript, op, arg] : ["bash", svc.llamaServiceScript, op]
        stdout: SplitParser {
            onRead: line => {
                if (line.trim() === "TERMINAL")
                    svc.close();
            }
        }
        onRunningChanged: {
            if (!running && svc.visible && op !== "show-status")
                svc.loadLlamaServiceStatus();
        }
    }

    Process {
        id: openWebuiStatusProc
        running: false
        command: ["bash", svc.openWebuiMgmtScript, "status"]
        stdout: SplitParser {
            onRead: line => {
                const v = line.trim();
                if (v.length > 0)
                    svc.openWebuiStatus = v;
                if (svc.visible && svc.isInAiChatMenu())
                    svc.reloadCommandResults();
            }
        }
    }

    Process {
        id: openWebuiServiceProc
        property string op: ""
        running: false
        command: ["bash", svc.openWebuiMgmtScript, op]
        onRunningChanged: {
            if (!running && svc.visible)
                svc.loadOpenWebuiStatus();
        }
    }

    Process {
        id: cycleCtlProc
        running: false
        onRunningChanged: {
            if (!running)
                svc.loadCycleState();
        }
    }

    Process {
        id: cycleStateProc
        running: false
        property int epoch: 0
        command: ["bash", svc.cycleCtlScript, "state"]
        stdout: StdioCollector {
            id: cycleStateCollector
            onStreamFinished: {
                if (cycleStateProc.epoch !== svc.cycleStateEpoch)
                    return;
                const text = cycleStateCollector.text.trim();
                if (!text)
                    return;
                try {
                    svc.cycleState = JSON.parse(text);
                    if (svc.visible && svc.isInCycleMenu())
                        svc.reloadCommandResults();
                } catch (e) {
                    console.warn("spotlight: bad cycle state json", e);
                }
            }
        }
    }

    Process {
        id: packagesListProc
        property string filter: "all"
        running: false
        command: ["bash", svc.packagesCtlScript, "list", filter]
        stdout: StdioCollector {
            id: packagesListCollector
            onStreamFinished: {
                const lines = packagesListCollector.text.split("\n");
                const rows = [];
                for (let i = 0; i < lines.length; i++) {
                    const text = lines[i].trim();
                    if (!text)
                        continue;
                    try {
                        rows.push(JSON.parse(text));
                    } catch (e) {
                        console.warn("spotlight: bad package json", text);
                    }
                }
                svc.packageRows = rows;
                if (rows.length > 0 && rows[0].pm)
                    svc.packageManager = rows[0].pm;
                svc.filterPackageRows();
            }
        }
    }

    Process {
        id: llamaModelsProc
        running: false
        command: ["bash", svc.llamaServiceScript, "list"]
        stdout: StdioCollector {
            id: llamaModelsCollector
            onStreamFinished: {
                const lines = llamaModelsCollector.text.split("\n");
                const rows = [];
                for (let i = 0; i < lines.length; i++) {
                    const text = lines[i].trim();
                    if (!text)
                        continue;
                    try {
                        rows.push(JSON.parse(text));
                    } catch (e) {
                        console.warn("spotlight: bad llama model json", text);
                    }
                }
                if (rows.length === 0) {
                    svc.results = [{
                            type: "command",
                            label: "No models (add ~/models/<name>/run.sh)",
                            icon: "󰚩",
                            entry: null
                        }];
                } else {
                    svc.results = rows.map(m => ({
                            type: "llama_model",
                            name: m.name,
                            label: m.label || m.name,
                            icon: "󰚩",
                            state: m.state || "",
                            running: m.running === true
                        }));
                }
                svc.selectedIndex = 0;
            }
        }
    }

    Process {
        id: llamaModelsListProc
        property string filter: "installed"
        running: false
        command: ["bash", svc.llamaMgmtScript, filter === "running" ? "list-running" : "list-installed"]
        stdout: StdioCollector {
            id: llamaModelsListCollector
            onStreamFinished: {
                const lines = llamaModelsListCollector.text.split("\n");
                const rows = [];
                for (let i = 0; i < lines.length; i++) {
                    const text = lines[i].trim();
                    if (!text)
                        continue;
                    try {
                        rows.push(JSON.parse(text));
                    } catch (e) {
                        console.warn("spotlight: bad llama mgmt json", text);
                    }
                }
                svc.llamaModelRows = rows;
                svc.filterLlamaModelRows();
            }
        }
    }

    Process {
        id: clipboardListProc
        running: false
        command: ["cliphist", "list"]
        stdout: StdioCollector {
            id: clipboardListCollector
            onStreamFinished: {
                const lines = clipboardListCollector.text.split("\n");
                const rows = [];
                for (let i = 0; i < lines.length; i++) {
                    const line = lines[i];
                    const tab = line.indexOf("\t");
                    if (tab < 0)
                        continue;
                    const id = line.slice(0, tab).trim();
                    if (!id)
                        continue;
                    rows.push({ id: id, preview: line.slice(tab + 1) });
                }
                svc.clipboardRows = rows;
                if (svc.activeCategory === "clipboard")
                    svc.filterClipboardRows();
                const imageIds = rows.filter(r => r.preview.startsWith("[[ binary data")).map(r => r.id);
                if (imageIds.length > 0) {
                    clipboardThumbProc.command = ["bash", "-c", svc.clipboardThumbScript, "_", svc.clipboardThumbDir].concat(imageIds);
                    clipboardThumbProc.running = false;
                    clipboardThumbProc.running = true;
                }
            }
        }
    }

    // Thumbnails are made once per cliphist id (ids are never reused) and
    // cleared by the weekly cloudyy-cliphist-wipe timer. A failed decode
    // leaves an empty file so it isn't retried; the row falls back to the glyph.
    // The script prints every id with a usable thumbnail. Rows only point at
    // those: an Image built before its file exists stays failed even after
    // the file appears and the row is rebuilt.
    readonly property string clipboardThumbDir: homeDir + "/.cache/cloudyy/cliphist-thumbs"
    readonly property string clipboardThumbScript: 'dir=$1; shift; mkdir -p "$dir"; for id; do f="$dir/$id.png"; '
        + '[[ -e $f ]] || { cliphist decode "$id" | magick - -thumbnail 56x56^ -gravity center -extent 56x56 "png:$f.tmp" 2>/dev/null && mv "$f.tmp" "$f" || : > "$f"; }; '
        + '[[ -s $f ]] && echo "$id"; done'
    property var clipboardThumbIds: ({})

    Process {
        id: clipboardThumbProc
        running: false
        stdout: StdioCollector {
            id: clipboardThumbCollector
            // Only rebuild rows when the set changed, so reopening doesn't reset selection.
            onStreamFinished: {
                const ids = clipboardThumbCollector.text.trim().split("\n").filter(id => id !== "");
                const known = svc.clipboardThumbIds;
                if (ids.length === Object.keys(known).length && ids.every(id => known[id]))
                    return;
                const map = {};
                ids.forEach(id => map[id] = true);
                svc.clipboardThumbIds = map;
                if (svc.activeCategory === "clipboard")
                    svc.filterClipboardRows();
            }
        }
    }

    Process {
        id: emojiDataProc
        running: false
        command: ["bash", svc.emojiDataScript]
        stdout: SplitParser {
            onRead: line => {
                const text = line.trim();
                if (!text)
                    return;
                try {
                    svc.emojiRows = svc.emojiRows.concat([JSON.parse(text)]);
                } catch (e) {}
            }
        }
        onRunningChanged: {
            if (!running && svc.activeCategory === "emoji")
                svc.filterEmojiRows();
        }
    }

    Process {
        id: llamaMgmtProc
        running: false
        onRunningChanged: {
            if (!running && svc.llamaListMode === "stop" && svc.llamaListFilter === "running")
                svc.loadLlamaModelList("running", "stop");
        }
    }

    FileView {
        id: registryFile
        path: svc.commandsJson
        watchChanges: true
        onFileChanged: reload()
        onLoaded: {
            try {
                const data = svc.parseCommandsRegistry(text());
                if (Array.isArray(data))
                    svc.registry = data;
            } catch (e) {
                console.warn("spotlight: failed to parse commands.json", e);
            }
            svc.registryLoaded = true;
            if (svc.visible)
                svc.refreshDisplay();
        }
    }

    function loadSettingsCatalog() {
        if (settingsProc.running) {
            settingsRefreshPending = true;
            return;
        }
        settingsRefreshPending = false;
        settingsProc.running = true;
    }

    Process {
        id: settingsWatchProc
        running: true
        command: ["python3", svc.watchScript, svc.ccRoot + "/config.yaml",
            svc.ccRoot + "/lib/ccd/page_metadata.py"]
        stdout: SplitParser {
            onRead: line => svc.loadSettingsCatalog()
        }
    }

    Process {
        id: settingsProc
        command: ["python3", svc.ccRoot + "/scripts/search-catalog.py"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const rows = JSON.parse(text);
                    svc.settingsRegistry = rows.map(row => Object.assign({}, row, {
                        parent: null, action: { type: "exec", command: ["_cloud_center", "--page=" + row.page] }
                    }));
                } catch (e) {
                    console.warn("spotlight: invalid settings catalog", e);
                }
            }
        }
        onExited: (exitCode, exitStatus) => {
            if (exitCode !== 0)
                console.warn("spotlight: settings catalog failed", exitCode);
            if (svc.settingsRefreshPending)
                Qt.callLater(() => svc.loadSettingsCatalog());
        }
    }

    Process {
        id: searchProc
        objectName: "spotlightFileSearch"
        running: false
        property int activeEpoch: 0
        property string activeQuery: ""
        environment: ({
                MAX_FILE_RESULTS: svc.maxFileResults.toString()
            })
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: line => {
                if (line.trim().length === 0)
                    return;
                try {
                    svc.appendSearchResult(JSON.parse(line));
                } catch (_) {}
            }
        }
    }

    Process {
        id: keybindsProc
        running: false
        command: ["bash", svc.hyprbindsScript]
        stdout: SplitParser {
            onRead: line => {
                const text = line.trim();
                if (!text)
                    return;
                try {
                    svc.keybindRows = svc.keybindRows.concat([JSON.parse(text)]);
                    if (svc.showingKeybinds)
                        svc.refreshDisplay();
                } catch (e) {
                    console.warn("spotlight: bad keybind json", text);
                }
            }
        }
    }

    Process {
        id: anchorProc
        running: true
        command: ["bash", "-c",
            "f=\"$HOME/.config/cloud-center/settings/quickshell/spotlight_anchor\"; " +
            "if [ -f \"$f\" ]; then cat \"$f\"; else echo top; fi"]
        stdout: SplitParser {
            onRead: line => {
                const v = line.trim().toLowerCase();
                if (["top", "bottom", "left", "right"].includes(v))
                    svc.anchor = v;
            }
        }
    }

    Timer {
        id: fileResultFlush
        interval: 16
        onTriggered: svc.applySearchResults(svc.lastCommandHits, svc.searchExtras)
    }

    Timer {
        id: debounce
        // Let quick app launches finish without a whole-home traversal.
        interval: svc.searchExtras.some(row => row.type === "app") ? svc.appFileDelayMs : svc.debounceMs
        repeat: false
        onTriggered: {
            searchProc.command = ["bash", svc.searchScript, svc.query.trim()];
            searchProc.running = true;
        }
    }

    onQueryChanged: {
        if (!visible)
            return;
        if (query.trim().length > 0)
            showingKeybinds = false;
        if (llamaListMode) {
            if (llamaListMode !== "confirm")
                filterLlamaModelRows();
            return;
        }
        if (packagesListMode) {
            if (packagesListMode !== "confirm")
                filterPackageRows();
            return;
        }
        if (activeCategory === "clipboard") {
            filterClipboardRows();
            return;
        }
        if (activeCategory === "emoji") {
            filterEmojiRows();
            return;
        }
        if (query.trim().length === 0)
            refreshDisplay();
        else
            runSearch();
    }
}
