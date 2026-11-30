import QtQuick

Rectangle {
    id: root
    property real value: 0
    property bool indeterminate: true
    property bool active: true
    property color ink: Theme.accent
    readonly property real clamped: Math.max(0, Math.min(1, value))
    implicitHeight: 6
    radius: height / 2
    clip: true
    color: Qt.rgba(Theme.background.r, Theme.background.g, Theme.background.b, 0.55)

    Rectangle {
        id: fill
        property real shown: root.clamped
        Behavior on shown { enabled: root.visible && fill.shown > 0; NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
        visible: !root.indeterminate && shown > 0
        height: parent.height
        width: parent.width * shown
        radius: parent.radius
        color: root.ink
    }

    Rectangle {
        id: pulse
        property real sweep: 0
        visible: root.active && (root.indeterminate || root.clamped < 1)
        height: parent.height
        width: Math.max(56, root.width * 0.28)
        x: -width + (root.width + width) * sweep
        radius: parent.radius
        color: root.indeterminate ? root.ink : Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.55)
        NumberAnimation on sweep {
            from: 0
            to: 1
            duration: 1350
            easing.type: Easing.InOutSine
            loops: Animation.Infinite
            running: pulse.visible && root.visible
        }
    }
}
