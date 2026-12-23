    // >>> NACU 03-fullscreen: side panel hidden while Android Auto fills the screen (3.5)
    // NAC UNCHAINED. nacu-projection-watch.service keeps /tmp/nacu-projection = 1 while the
    // Android Auto picture is on screen. The panel then hides its content and lets touches
    // through to Android Auto (screenManager.allowClickThrough, as the NAC's own picture and
    // speech screens do); with 0 everything is put back. Messages: "NACU03 ..." in the NAC log.
    // 2 (version 3.5): the NAC shows something of its own (its menu) over a full-width
    // projection picture that is still under the panels. The panel is shown and draws a copy
    // of the NAC background - the colour and FOND_trame_whd of HMI_2121_BackgroundPanelLogic,
    // under the same condition - so the picture does not show through around the icons.
    // Qt 5.5: a Binding with "when" does not give a plain value back when it switches off,
    // so the values are set here and the ones seen at start-up restored.
    // The uninstaller removes this block.
    property bool nacu03Hidden: false
    property bool nacu03Through: false
    property bool nacu03Under: false
    property bool nacu03BgImage: false
    property real nacu03KeepOpacity: 1
    property bool nacu03KeepEnabled: true
    property string nacu03Last: ""
    function nacu03Log(text) {
        console.log("NACU03 idLWHDScreenUILogicZ5 " + text)
    }
    function nacu03BgWanted() {
        // the condition of the stock background (HMI_2121_BackgroundPanelLogic.qml)
        try {
            var nacuU = configuration.prUniverseID
            return (nacuU === 1 || nacuU === 2 || nacuU === 3 || nacuU === 5) && ScreenInfo.displayCategory === ScreenInfo.WHD
        } catch (nacuErr) {
            nacu03Log("background condition not readable: " + nacuErr)
            return false
        }
    }
    onNacu03HiddenChanged: {
        if (nacu03Hidden) {
            opacity = 0
            enabled = false
        } else {
            opacity = nacu03KeepOpacity
            enabled = nacu03KeepEnabled
        }
        nacu03Log("hidden=" + nacu03Hidden + " (opacity " + opacity + ", enabled " + enabled + ")")
        if (nacu03Through === nacu03Hidden)
            return
        try {
            screenManager.allowClickThrough(thisScreenID, nacu03Hidden)
            nacu03Through = nacu03Hidden
            nacu03Log("allowClickThrough(" + nacu03Hidden + ") called")
        } catch (nacuErr) {
            nacu03Log("allowClickThrough failed: " + nacuErr)
        }
    }
    onNacu03UnderChanged: {
        if (nacu03Under)
            nacu03BgImage = nacu03BgWanted()
        nacu03Log("under=" + nacu03Under + " (own background " + (nacu03Under ? (nacu03BgImage ? "colour + image" : "colour") : "off") + ")")
    }
    Item {
        // copy of the NAC background, only while a projection picture is under the panel
        z: -1
        anchors.fill: parent
        clip: true
        visible: idLWHDScreenUILogicZ5.nacu03Under && !idLWHDScreenUILogicZ5.nacu03Hidden
        Rectangle {
            anchors.fill: parent
            color: Style.ambiance.global_content_background_color
        }
        Image {
            x: ("idLWHDScreenUILogicZ5".indexOf("RWHD") >= 0) ? idLWHDScreenUILogicZ5.width - ScreenInfo.width : 0
            y: 0
            width: ScreenInfo.width
            height: ScreenInfo.height
            source: idLWHDScreenUILogicZ5.nacu03BgImage ? "image://ambiance/FOND_trame_whd" : ""
        }
    }
    Timer {
        interval: 250
        running: true
        repeat: true
        Component.onCompleted: {
            idLWHDScreenUILogicZ5.nacu03KeepOpacity = idLWHDScreenUILogicZ5.opacity
            idLWHDScreenUILogicZ5.nacu03KeepEnabled = idLWHDScreenUILogicZ5.enabled
            idLWHDScreenUILogicZ5.nacu03Log("block loaded; opacity " + idLWHDScreenUILogicZ5.opacity + ", enabled " + idLWHDScreenUILogicZ5.enabled + ", screenManager " + typeof screenManager + ", thisScreenID " + typeof thisScreenID)
        }
        onTriggered: {
            var nacuReq = new XMLHttpRequest()
            nacuReq.onreadystatechange = function() {
                if (nacuReq.readyState !== XMLHttpRequest.DONE)
                    return
                var nacuText = nacuReq.responseText
                var nacuSeen = "status " + nacuReq.status + ", text '" + (nacuText ? nacuText.charAt(0) : "") + "'"
                if (nacuSeen !== idLWHDScreenUILogicZ5.nacu03Last) {
                    idLWHDScreenUILogicZ5.nacu03Log("flag file: " + nacuSeen)
                    idLWHDScreenUILogicZ5.nacu03Last = nacuSeen
                }
                idLWHDScreenUILogicZ5.nacu03Hidden = (nacuText ? nacuText.charAt(0) === "1" : false)
                idLWHDScreenUILogicZ5.nacu03Under = (nacuText ? nacuText.charAt(0) === "2" : false)
            }
            nacuReq.open("GET", "file:///tmp/nacu-projection")
            nacuReq.send()
        }
    }
    // <<< NACU 03-fullscreen
