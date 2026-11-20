import QtQuick

// Visual prototype only; lock and frame readiness are simulated by the caller.
Item {
    id: output

    required property Item wallpaper
    required property Component desktopUi
    required property Component greeter
    property bool locked: false
    property bool greeterFrameReady: false
    readonly property alias wallpaperFrameReady: retained.ready

    Rectangle {
        anchors.fill: parent
        color: "black"
    }

    ShaderEffectSource {
        id: retained
        anchors.fill: parent
        sourceItem: output.wallpaper
        hideSource: true
        live: !output.locked
        visible: (!output.locked || ready)
                 && !(output.locked && output.greeterFrameReady)

        property bool ready: false
        onScheduledUpdateCompleted: ready = true
    }

    // Prime the texture while unlocked, not in response to the lock request.
    Component.onCompleted: {
        if (!locked)
            retained.scheduleUpdate()
    }

    Loader {
        anchors.fill: parent
        sourceComponent: output.desktopUi
        visible: !output.locked
    }

    Loader {
        anchors.fill: parent
        sourceComponent: output.greeter
        visible: output.locked && output.greeterFrameReady
    }
}
