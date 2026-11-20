pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

ApplicationWindow {
    id: demo
    visible: true
    width: 760
    height: 420
    title: "Wallpaper handoff — simulation only"

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 12
        Label { text: "Simulated outputs (this does not lock the session)" }
        RowLayout {
            Repeater {
                model: ["#245687", "#554179"]
                DemoOutput {
                    required property int index
                    required property string modelData
                    annotate: true
                    Layout.fillHeight: true
                    Layout.fillWidth: true
                    wallpaperColor: modelData
                    locked: lockButton.checked
                    greeterFrameReady: index === 0 ? firstReady.checked : secondReady.checked
                }
            }
        }
        RowLayout {
            Button {
                id: lockButton
                checkable: true
                text: checked ? "Reset simulation" : "Simulate lock"
                onToggled: if (!checked) {
                    firstReady.checked = false
                    secondReady.checked = false
                }
            }
            CheckBox {
                id: firstReady
                text: "Output 1 greeter ready"
                enabled: lockButton.checked
            }
            CheckBox {
                id: secondReady
                text: "Output 2 greeter ready"
                enabled: lockButton.checked
            }
        }
    }
}
