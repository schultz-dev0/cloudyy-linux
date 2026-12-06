pragma Singleton

import QtQuick
import Quickshell.Hyprland

QtObject {
    id: root

    // Listen once for the whole shell, not once per monitor/bar. Hyprland emits
    // one start/stop per capture client; stopping one must not hide another.
    // IPC has no session snapshot: captures predating shell startup are unknown.
    property int captureCount: 0
    readonly property bool active: captureCount > 0 || releaseDelay.running

    function handleEvent(name, data) {
        // Use only the original event: v2 is emitted alongside it.
        if (name !== "screencast")
            return;
        const state = String(data).split(",")[0];
        if (state === "1") {
            captureCount++;
            releaseDelay.stop();
        } else if (state === "0") {
            if (captureCount <= 1)
                releaseDelay.restart();
            captureCount = Math.max(0, captureCount - 1);
        }
    }

    property Connections captureEvents: Connections {
        target: Hyprland
        function onRawEvent(event) {
            root.handleEvent(event.name, event.data);
        }
    }

    // Keep short captures visible and bridge Hyprland's idle-frame timeout.
    property Timer releaseDelay: Timer {
        interval: 1500
    }
}
