import QtQuick
import Quickshell
import Quickshell.Io
import "Actions.js" as Actions
import qs.Commons
import qs.Commons as Commons
import qs.Ui as Ui

Ui.BarWidget {
    id: root
    moduleName: "ncecil.cooktop"
    implicitWidth: button.implicitWidth
    implicitHeight: button.implicitHeight
    readonly property bool linking: setting("agentLinks", true) !== false && setting("agentLinks", true) !== "false"
    readonly property string sampler: decodeURIComponent(String(Qt.resolvedUrl("cooktop-sampler")).replace(/^file:\/\//, ""))
    readonly property string home: Quickshell.env("HOME")
    property bool popupOpen: false
    property bool stale: false
    property var history: []
    readonly property var latest: history.length ? history[history.length-1] : null
    readonly property bool stalled: !!latest && !stale && latest.values[3] >= 10
    readonly property var colors: [Commons.Color.accent, tone("cyan", "#85dacc"),
                                   tone("magenta", "#b3aded"), Commons.Color.warning]
    Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }
    WatchedFile { id: paletteFile; path: Commons.Color.currentThemePath + "/colors.toml" }
    function tone(key, fallback) {
        const m = paletteFile.text.match(new RegExp("^" + key + "\\s*=\\s*\"(#[a-fA-F0-9]{6})\"", "m"))
        return Qt.color(m ? m[1] : fallback)
    }
    function action(link, copy) {
        return linking ? Actions.command(link, home, copy) : []
    }
    function activate(link, copy) {
        const argv = action(link, copy)
        if (!argv.length) return
        Quickshell.execDetached(argv)
        if (argv[0] !== "wl-copy") close()
    }
    function close() { popupOpen = false }
    function percent(n) { return n == null ? "—" : I18n.formatNumber(n, 0) + "%" }
    function safe(text) { return String(text).replace(/[<>&\x00-\x1f]/g, "_").slice(0, 100) }
    function summary() {
        const s = latest
        if (stale || !s) return strings.t(stale ? "down" : "warm")
        let line = strings.t("summary").arg(percent(s.values[0])).arg(percent(s.values[1])).arg(percent(s.values[2]))
        const top = s.ranks[0][0]
        if (top) {
            const task = top[0] === top[1] ? "" : safe(top[1])
            line += "\n" + (task ? strings.t("lead").arg(safe(top[0])).arg(task).arg(percent(top[3]))
                                 : strings.t("appLead").arg(safe(top[0])).arg(percent(top[3])))
        }
        if (linking && top && top[4]) {
            const link = top[4]
            line += "\n" + strings.t("traceSummary").arg(safe(link[0])).arg(safe(link[1])).arg(strings.t(link[3]))
        }
        if (stalled) line += "\n" + strings.t("ioWarn").arg(percent(s.values[3]))
        return line
    }
    function accept(line) {
        if (line.length > 32768) return
        try {
            const s = JSON.parse(line)
            if (!(s.at > 0) || s.values.length !== 4 || s.ranks.length !== 4) return
            if (!linking && s.ranks.some(list => list.some(row => row.length > 4))) return
            history = (latest && (s.at - latest.at > 7000 || s.at <= latest.at) ? [] : history.slice(-59)).concat([s])
            stale = false
            watchdog.restart()
        } catch(e) { console.warn("Cooktop: invalid sample") }
    }
    onLinkingChanged: {
        close()
        history = []
        if (probe.running) {
            probe.reconfiguring = true
            probe.running = false
        }
    }
    Process {
        id: probe
        property bool reconfiguring: false
        command: root.linking ? [root.sampler] : [root.sampler, "--no-links"]
        running: true
        stdout: SplitParser { onRead: line => root.accept(line) }
        onExited: {
            if (reconfiguring) {
                reconfiguring = false
                Qt.callLater(() => { probe.running = true })
            } else {
                root.stale = true
                retry.restart()
            }
        }
    }
    Timer { id: retry; interval: 10000; onTriggered: probe.running = true }
    Timer { id: watchdog; interval: 7000; running: true; onTriggered: root.stale = true }

    Ui.WidgetButton {
        id: button
        anchors.fill: parent
        bar: root.bar
        hasVisualContent: true
        fixedWidth: root.vertical ? root.barSize : Style.space(154)
        fixedHeight: root.vertical ? Style.space(154) : root.barSize
        tooltipText: root.popupOpen ? "" : root.summary()
        onTooltipTextChanged: if (bar && tooltipHovered && !root.popupOpen) bar.showTooltip(button, tooltipText)
        onPressed: mouseButton => { if (mouseButton === Qt.LeftButton) root.popupOpen = !root.popupOpen }
        Row {
            anchors.centerIn: parent
            rotation: root.vertical ? 90 : 0
            scale: button.pressScale
            spacing: Style.space(9)
            Repeater {
                model: 3
                delegate: Row {
                    id: meter
                    required property int index
                    spacing: Style.space(4)
                    Text {
                        textFormat: Text.PlainText
                        text: ["C","R","G"][meter.index]
                        font.family: Style.font.family
                        font.bold: true
                        font.pixelSize: Style.font.bodySmall
                        color: button.foreground
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Row {
                        height: Style.space(14)
                        spacing: Style.space(1)
                        Repeater {
                            model: 10
                            delegate: Rectangle {
                                required property int index
                                readonly property var sample: root.history[root.history.length - 10 + index]
                                readonly property var value: sample && !root.stale ? sample.values[meter.index] : null
                                width: Style.space(2)
                                height: parent.height
                                color: Util.alpha(button.foreground, .12)
                                Rectangle {
                                    anchors.bottom: parent.bottom
                                    width: parent.width
                                    height: parent.value == null ? 0 : Math.max(Style.space(2), Math.round(parent.height * parent.value / 100))
                                    color: root.colors[meter.index]
                                    opacity: .66 + parent.index * .037
                                }
                            }
                        }
                    }
                }
            }
        }
        Rectangle {
            visible: root.stalled || root.stale
            color: root.stale ? Commons.Color.urgent : Commons.Color.warning
            width: Style.space(5); height: width; radius: width/2
            anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter
        }
    }

    Ui.PopupCard {
        id: popup
        anchorItem: root
        bar: root.bar
        owner: root
        open: root.popupOpen
        contentWidth: fittedContentWidth(Style.space(490))
        contentHeight: fittedContentHeight(detail.implicitHeight)
        Loader {
            id: detail
            width: parent.width
            active: popup.visible || root.popupOpen
            sourceComponent: Details { monitor: root; catalog: strings }
        }
    }
}
