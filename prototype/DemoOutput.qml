pragma ComponentBehavior: Bound

import QtQuick

HandoffOutput {
    id: output
    property color wallpaperColor: "#245687"
    property color accentColor: "#4e75a3"
    property bool annotate: false

    wallpaper: Rectangle {
        parent: output
        anchors.fill: parent
        color: output.wallpaperColor
        Rectangle {
            anchors.right: parent.right
            width: parent.width / 3
            height: parent.height
            color: output.accentColor
        }
    }

    desktopUi: Component {
        Item {
            Rectangle {
                x: 12
                y: 12
                width: parent.width / 2
                height: parent.height / 2
                color: "#ce6b33"
                Text {
                    anchors.centerIn: parent
                    visible: output.annotate
                    text: "Desktop UI"
                }
            }
        }
    }

    greeter: Component {
        Rectangle {
            color: "#356b48"
            Text {
                anchors.centerIn: parent
                visible: output.annotate
                text: "Greeter frame ready"
                color: "white"
            }
        }
    }
}
