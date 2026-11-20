import QtQuick
import QtTest

Item {
    width: 304
    height: 120

    DemoOutput {
        id: first
        width: 100
        height: 100
    }

    DemoOutput {
        id: second
        x: 102
        width: 100
        height: 100
        wallpaperColor: "#554179"
    }

    DemoOutput {
        id: cold
        x: 204
        width: 100
        height: 100
        locked: true
    }

    TestCase {
        name: "WallpaperHandoff"
        when: windowShown

        function pixels(item, expectedLeft, expectedRight) {
            tryVerify(() => {
                const frame = grabImage(item)
                return frame.pixel(20, 20) === Qt.color(expectedLeft)
                    && frame.pixel(90, 80) === Qt.color(expectedRight)
            })
        }

        function test_handoff() {
            tryCompare(first, "wallpaperFrameReady", true)
            tryCompare(second, "wallpaperFrameReady", true)
            pixels(first, "#ce6b33", "#4e75a3")
            pixels(second, "#ce6b33", "#4e75a3")

            first.locked = true
            second.locked = true
            pixels(first, "#245687", "#4e75a3")
            pixels(second, "#554179", "#4e75a3")
            pixels(cold, "#000000", "#000000")

            // The pending output should keep the existing texture, not repaint the source.
            second.wallpaperColor = "#ff0000"
            first.greeterFrameReady = true
            pixels(first, "#356b48", "#356b48")
            pixels(second, "#554179", "#4e75a3")

            second.greeterFrameReady = true
            pixels(second, "#356b48", "#356b48")
            cold.greeterFrameReady = true
            pixels(cold, "#356b48", "#356b48")
        }
    }
}
