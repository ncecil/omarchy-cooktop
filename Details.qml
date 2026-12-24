import QtQuick
import qs.Commons
import qs.Commons as Commons

Column {
    id: panel
    required property var monitor
    required property var catalog
    property int metric: 0
    property var frozen: null
    property int cursor: -1
    readonly property var series: frozen || monitor.history
    readonly property int pos: cursor >= 0 ? Math.min(cursor, series.length - 1) : series.length - 1
    readonly property var sample: series[pos] || null
    readonly property var leaders: sample ? sample.ranks[metric] : []
    readonly property color ink: Commons.Color.popups.text
    readonly property color muted: Util.alpha(ink, .72)
    readonly property color tint: monitor.colors[metric]
    readonly property bool inspecting: !!frozen || cursor >= 0
    spacing: Style.space(10)

    function t(key) { return catalog.t(key) }
    function num(n, digits) { return I18n.formatNumber(n, digits) }
    function pct(n) { return n == null ? "—" : num(n, n < 10 && n > 0 ? 1 : 0) + "%" }
    function size(n) { return num(n/1024, 1) }
    function value(n) {
        if (metric === 1) return n >= 1024 ? size(n) + " GiB" : num(n, 0) + " MiB"
        if (metric === 3) return num(n, 1) + " MiB/s"
        return pct(n)
    }
    function info() {
        const s = sample
        if (!s) return t("warm")
        if (s.values[metric] == null) return t("missing")
        if (metric === 0) return t("cpuInfo").arg(num(s.cores,0)).arg(pct(s.wait[0]))
        if (metric === 1) return t("ramInfo").arg(size(s.ram[0])).arg(size(s.ram[1])).arg(pct(s.wait[1]))
        if (metric === 2) return s.vram[1] ? t("gpuInfo").arg(size(s.vram[0])).arg(size(s.vram[1])) : ""
        return t("ioInfo")
    }
    readonly property int peak: {
        let best = -1
        for (let i = 0; i < series.length; ++i) {
            const v = series[i].values[metric]
            if (v != null && (best < 0 || v >= series[best].values[metric])) best = i
        }
        return best
    }
    function holdPeak() {
        if (peak < 0) return
        cursor = peak
        frozen = series
    }
    function resume() { frozen = null; cursor = -1 }
    component Label: Text {
        textFormat: Text.PlainText
        color: panel.ink
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        elide: Text.ElideRight
        verticalAlignment: Text.AlignVCenter
    }
    Item {
        width: parent.width; height: Style.space(26)
        Label {
            text: panel.t("title")
            font.pixelSize: Style.font.heading; font.bold: true
            anchors.verticalCenter: parent.verticalCenter
        }
        Label {
            anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter
            color: panel.frozen ? panel.tint : panel.muted
            text: panel.inspecting && panel.sample
                ? new Date(panel.sample.at).toLocaleTimeString(Qt.locale(I18n.formatLocale), "HH:mm:ss") +
                    (panel.frozen ? "    " + panel.t("back") : "")
                : panel.t(panel.monitor.stale ? "down" : panel.sample ? "live" : "warm")
            font.bold: !!panel.frozen
            MouseArea {
                anchors.fill: parent; enabled: !!panel.frozen
                cursorShape: Qt.PointingHandCursor
                onClicked: panel.resume()
            }
        }
    }
    Row {
        width: parent.width; spacing: Style.space(5)
        Repeater {
            model: 4
            delegate: Rectangle {
                id: tab
                required property int index
                readonly property bool chosen: panel.metric === index
                readonly property color hue: panel.monitor.colors[index]
                width: (parent.width - parent.spacing * 3) / 4
                height: Style.space(63)
                color: Util.alpha(chosen ? hue : panel.ink, chosen ? .14 : hit.containsMouse ? .09 : .04)
                radius: Style.space(4)
                Column {
                    anchors.left: parent.left; anchors.leftMargin: Style.space(10)
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(2)
                    Label { text: panel.t(["cpu","ram","gpu","io"][tab.index]); color: tab.hue; font.bold: true }
                    Label {
                        text: panel.sample ? panel.pct(panel.sample.values[tab.index]) : "—"
                        font.pixelSize: Style.font.display; font.bold: true
                    }
                }
                Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: Style.space(2); color: tab.hue; visible: tab.chosen }
                MouseArea {
                    id: hit
                    anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                    onClicked: panel.metric = tab.index
                }
            }
        }
    }
    Label { width: parent.width; text: panel.info() }
    Item {
        id: plot
        width: parent.width; height: Style.space(76)
        Repeater {
            model: 3
            Rectangle {
                required property int index
                width: plot.width; height: 1; y: Math.floor((plot.height - 1) * index / 2)
                color: Util.alpha(panel.ink, .13)
            }
        }
        Repeater {
            model: 60
            delegate: Item {
                required property int index
                readonly property int offset: index + panel.series.length - 60
                readonly property var amount: offset < 0 ? null : panel.series[offset].values[panel.metric]
                readonly property bool selected: offset >= 0 && offset === panel.pos
                x: Math.round(index * plot.width / 60)
                width: Math.round((index+1) * plot.width / 60) - x - 1
                height: plot.height
                Rectangle { anchors.fill: parent; color: Util.alpha(panel.tint,.24); visible: parent.selected }
                Rectangle {
                    width: parent.width; anchors.bottom: parent.bottom
                    height: parent.amount == null ? 0 : Math.max(2, Math.round(parent.amount * plot.height / 100))
                    color: parent.selected ? panel.ink : panel.tint
                    opacity: parent.selected ? 1 : .65
                }
            }
        }
        MouseArea {
            anchors.fill: parent; hoverEnabled: true
            cursorShape: Qt.CrossCursor
            function inspect(mx) {
                if (panel.series.length) panel.cursor = Math.max(0, Math.min(panel.series.length-1, Math.floor(mx*60/width) + panel.series.length-60))
            }
            onPositionChanged: mouse => { if (!panel.frozen) inspect(mouse.x) }
            onExited: if (!panel.frozen) panel.cursor = -1
            onClicked: mouse => {
                if (panel.frozen) panel.resume()
                else if (panel.series.length) { inspect(mouse.x); panel.frozen = panel.series }
            }
        }
    }
    Item {
        width: parent.width; height: Style.space(18)
        Label {
            color: panel.muted; font.pixelSize: Style.font.bodySmall
            text: panel.t("span")
        }
        Label {
            x: Style.space(58)
            text: panel.peak < 0 ? "" : panel.t("peak").arg(panel.pct(panel.series[panel.peak].values[panel.metric]))
            color: panel.tint; font.pixelSize: Style.font.bodySmall
            font.underline: jump.containsMouse
            MouseArea {
                id: jump
                anchors.fill: parent; anchors.margins: -Style.space(4)
                hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                onClicked: panel.holdPeak()
            }
        }
        Label {
            anchors.right: parent.right; color: panel.muted; font.pixelSize: Style.font.bodySmall
            text: panel.t(panel.frozen ? "pinned" : "history")
        }
    }
    Rectangle { width: parent.width; height: 1; color: Util.alpha(panel.ink,.15) }
    Item {
        width: parent.width; height: Style.space(18)
        Label { text: panel.t("heading"); font.bold: true }
        Label { anchors.right: parent.right; text: panel.t(["cpuRank","ramRank","gpuRank","ioRank"][panel.metric]); color: panel.tint }
    }
    Item {
        width: parent.width; height: Style.space(5*42)
        Label {
            visible: !panel.leaders.length; color: panel.muted
            anchors.centerIn: parent; text: panel.t("noSamples")
        }
        Repeater {
            model: 5
            delegate: Item {
                id: entry
                required property int index
                readonly property var dataRow: panel.leaders[index] || ["","",0,0]
                visible: index < panel.leaders.length
                width: parent.width; height: Style.space(42); y: index*height
                Label {
                    width: parent.width - Style.space(128)
                    text: entry.dataRow[0]; font.bold: true; font.pixelSize: Style.font.subtitle
                }
                Label {
                    y: Style.space(18); color: panel.muted; font.pixelSize: Style.font.bodySmall
                    width: parent.width - Style.space(128)
                    readonly property string countLabel: panel.catalog.tn("procs", entry.dataRow[2]).arg(panel.num(entry.dataRow[2],0))
                    text: entry.dataRow[0] === entry.dataRow[1] ? countLabel : panel.t("task").arg(entry.dataRow[1]).arg(countLabel)
                }
                Label {
                    anchors.right: parent.right; text: panel.value(entry.dataRow[3])
                    font.bold: true; font.pixelSize: Style.font.subtitle
                }
                Rectangle {
                    anchors.right: parent.right; y: Style.space(24)
                    height: Style.space(3); width: Style.space(98); color: Util.alpha(panel.ink,.1)
                    Rectangle {
                        height: parent.height
                        width: parent.width * entry.dataRow[3] / Math.max(.1, panel.leaders[0]?.[3] || 0)
                        color: panel.tint
                    }
                }
            }
        }
    }
    Label {
        width: parent.width; color: panel.muted; font.pixelSize: Style.font.bodySmall
        text: panel.t(["cpuNote","ramNote","gpuNote","ioNote"][panel.metric])
    }
}
