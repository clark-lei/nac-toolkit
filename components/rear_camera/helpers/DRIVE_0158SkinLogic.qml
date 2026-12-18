import QtQuick 2.2
import QtQuick.Layouts 1.1
import UiKit 1.0
import DriveApi 1.0
import QtQuick.Window 2.2   // NACU 08-camera bar

FullscreenContentScreen {
    id: idDrive_0158

    property bool showViewChoice: false
    property bool isWHDDisplay: ScreenInfo.displayCategory === ScreenInfo.WHD

    // >>> NACU 08-camera probe: the camera views of parkaid on the whole screen (cam-try.sh full-on)
    // NAC UNCHAINED, research (NAC_UNCHAINED_INVESTIGATIONS/reports/rear-camera/НОТАТКИ.md). The probe library
    // libnacu08cam.so in parkaid makes the camera window 1920 wide (full=1), draws everything of it 320 to the right
    // and writes /tmp/nacu08-cam-layout: "nacu08 2 win W H main X Y W H inner X Y W H panel X Y W H aas N" - the
    // places on that window of the main view, of its stock-size middle (the outline of the zoom view) and of the
    // panel; N > 0: the library draws the AAS group over the panel (session N). Version 1 of the line (the library
    // 3.2: no "aas N") is read as N = 0.
    // With the file this screen shows the window on the whole screen and opens the masks there; without it (or
    // with another text, or on another display) everything is as in the stock file. cam-try.sh full-off / stop
    // and a reboot put the stock file back.
    // The window is shown once, at its place: the HMI takes the place of a window only when it shows it (bench
    // 07.12: a second showSubsurface with the whole screen was logged, the window stayed at the stock place). This
    // screen is made anew each time the camera comes, so when it is shown before its first read of the layout,
    // the window waits for that read (about 0.3 s), at most 600 ms - then the stock place. A later change of the
    // layout hides the window and shows it again. Messages: "NACU08 ..." in the NAC log, as warnings
    // (DriveApplication passes only warnings to it).
    // The AAS group (N > 0): the HMI draws only between 320 and 1600 of the screen, the panel is at 1587..1920 -
    // so the library draws the pictures of the group over the panel itself. Every 100 ms this block writes what
    // the group shows to /tmp/nacu08-cam-aas when it changed ("nacu08aas 1 N SEQ", "panel X Y W H", "ctx
    // UNIVERSE CARLINE AMBIANCE", one "img X Y W H MIRROR OPACITY URL" a picture in painting order - X Y on the
    // panel -, "end SEQ"), and once a write of session N is done the group of this screen is hidden (opacity 0;
    // the first write of a screen is read back). The file holds only what the library takes - all of it is checked
    // here before it is written. N = 0, a write that fails, or what the file cannot carry (a picture of another
    // URL, fill mode or scale, or of a folder the HMI does not say; more than 24 pictures or 4096 bytes; a panel
    // not where the layout says, as in a layout from right to left): the group as in the stock file - and a state
    // of this screen the library already has is emptied, its pictures would stay over the panel otherwise. The
    // library in turn takes its pictures off for a file it does not take ("aas 0").
    // The folders of the image providers (universe, carline, ambiance) are read as the UiKit plugin reads them, and
    // said in the log when they change - with what the HMI gave for one not known (3.2.1, bench 08.12: the
    // ambiance is not in Style.ambiance but in configuration.prUniverseAmbiance).
    property bool nacu08Full: false
    property bool nacu08Showing: false
    property bool nacu08Read: false
    property bool nacu08Waiting: false
    property string nacu08Last: ""
    property real nacu08Dx: 320
    property real nacu08WinW: 1920
    property real nacu08MainX: 0
    property real nacu08MainW: 0
    property real nacu08MainH: 0
    property real nacu08InnerX: 0
    property real nacu08InnerW: 0
    property real nacu08PanelX: 0
    property real nacu08PanelY: 0
    property real nacu08PanelW: 0
    property real nacu08PanelH: 0
    property int nacu08Aas: 0
    property string nacu08AasUrl: "file:///tmp/nacu08-cam-aas"
    property int nacu08AasSeq: 0
    property int nacu08AasFor: 0
    property string nacu08AasSent: ""
    property bool nacu08AasBusy: false
    property bool nacu08AasChecked: false
    property bool nacu08AasFailed: false
    property string nacu08AasFolders: ""
    property bool nacu08AasHide: nacu08Full && nacu08Aas > 0 && nacu08AasFor === nacu08Aas && nacu08AasChecked &&
                                 !nacu08AasFailed
    function nacu08Log(text) {
        console.warn("NACU08 DRIVE_0158 " + text)
    }
    function nacu08Layout(text) {
        // the whole line or nothing: 20 words (version 1) or 22 (version 2: "aas N"), the names at their places,
        // whole numbers inside the window
        var w = String(text ? text : "").replace(/^\s+|\s+$/g, "").split(/\s+/)
        var n = []
        var i
        var v2 = w.length === 22 && w[1] === "2" && w[20] === "aas" && /^[0-9]{1,5}$/.test(w[21])
        if (!(v2 || (w.length === 20 && w[1] === "1")) || w[0] !== "nacu08" || w[2] !== "win" || w[5] !== "main" ||
                w[10] !== "inner" || w[15] !== "panel")
            return null
        for (i = 3; i < 20; i++) {
            if (i === 5 || i === 10 || i === 15)
                continue
            if (!/^-?[0-9]{1,5}$/.test(w[i]))
                return null
            n[i] = parseInt(w[i], 10)
        }
        if (n[3] !== 1920 || n[4] !== 720 || n[6] < 0 || n[8] < 1 || n[6] + n[8] > n[3] || n[9] < 1 ||
                n[11] < 0 || n[13] < 1 || n[11] + n[13] > n[8] || n[16] < 0 || n[18] < 1 || n[16] + n[18] > n[3] ||
                n[19] < 1)
            return null
        return { winW: n[3], mainX: n[6], mainW: n[8], mainH: n[9], innerX: n[11], innerW: n[13],
                 panelX: n[16], panelY: n[17], panelW: n[18], panelH: n[19], aas: v2 ? parseInt(w[21], 10) : 0 }
    }
    function nacu08Show() {
        var a = DriveApi.videoCamera.visibleArea
        if (nacu08Full) {
            screenManager.showSubsurface(thisScreenID, DriveApi.videoCamera.videoSurfaceName,
                                         a.x - nacu08Dx, a.y, nacu08WinW, a.height)
            nacu08Log("window at " + (a.x - nacu08Dx) + "," + a.y + " " + nacu08WinW + "x" + a.height +
                      " (the whole screen; stock " + a.x + "," + a.y + " " + a.width + "x" + a.height + ")")
        } else {
            screenManager.showSubsurface(thisScreenID, DriveApi.videoCamera.videoSurfaceName,
                                         a.x, a.y, a.width, a.height)
            nacu08Log("window at " + a.x + "," + a.y + " " + a.width + "x" + a.height + " (stock)")
        }
    }
    function nacu08Begin() {
        // screenManager.sgnShowing: the window at once when the layout is known, else after its first read
        nacu08Showing = true
        if (nacu08Read) {
            nacu08Show()
        } else {
            nacu08Waiting = true
            nacu08Wait.restart()
            nacu08Log("shown before the layout is read: the window waits for it")
        }
    }
    function nacu08EndWait(why) {
        // the first read of the layout came (why "") or 600 ms went by: a window that waits is shown now
        if (!nacu08Waiting)
            return
        nacu08Waiting = false
        nacu08Wait.stop()
        if (why !== "")
            nacu08Log(why)
        if (nacu08Showing)
            nacu08Show()
    }
    onNacu08FullChanged: {
        nacu08Log("full=" + nacu08Full +
                  (nacu08Showing && !nacu08Waiting ? " while shown: the window hidden and shown again" : ""))
        if (nacu08Showing && !nacu08Waiting) {
            screenManager.hideSubsurface(thisScreenID, DriveApi.videoCamera.videoSurfaceName)
            nacu08Show()
        }
    }
    onNacu08AasChanged: nacu08Log("aas " + nacu08Aas + (nacu08Aas > 0 ? ": the library draws the AAS group" :
                                                                          ": the AAS group of this screen"))
    onNacu08AasHideChanged: nacu08Log(nacu08AasHide ? "aas: the group of this screen hidden, drawn by the library" :
                                                      "aas: the group of this screen shown")
    function nacu08AasStop(why) {
        // a write that failed, or what the file cannot carry: the group as in the stock file, no more writes. A state
        // of this session the library has (its pictures over the panel) is emptied, once: the panel and the context
        // it took, no pictures (a write that fails then is only said)
        var clear = !nacu08AasFailed && !nacu08AasBusy && nacu08Aas > 0 && nacu08AasFor === nacu08Aas &&
                    nacu08AasSent !== ""
        nacu08AasFailed = true
        nacu08Log("aas: " + why + " - the group of this screen stays, the library is not given it" +
                  (clear ? "; the state the library has emptied" : ""))
        if (clear) {
            var head = nacu08AasSent.split("\n")
            var body = head[0] + "\n" + head[1] + "\n"
            nacu08AasSeq = nacu08AasSeq >= 999999 ? 1 : nacu08AasSeq + 1
            nacu08AasPut(nacu08Aas, "nacu08aas 1 " + nacu08Aas + " " + nacu08AasSeq + "\n" + body + "end " +
                         nacu08AasSeq + "\n", body)
        }
    }
    function nacu08Str(v) {
        return v === undefined || v === null ? "" : String(v)
    }
    function nacu08AasHmi() {
        // the folders of the image providers as the HMI gives them, read as the UiKit plugin reads them
        // (PsaProjectConfiguration of libuikit_platform_plugin.so): the universe and the carline of SystemInfo (the
        // plugin sets that carline from configuration.prUniverseProject.image_repository, its "/" cut), the ambiance
        // from the context property "configuration": prUniverseAmbiance.image_repository ("ambiance_1/"; bench
        // 08.12: Style.ambiance has none). What cannot be read: the error, in brackets
        var h = { u: "", c: "", a: "" }
        try { h.u = nacu08Str(SystemInfo.universeName) } catch (e1) { h.u = "(" + e1 + ")" }
        try { h.c = nacu08Str(SystemInfo.carlineNumber) } catch (e2) { h.c = "(" + e2 + ")" }
        try { h.a = nacu08Str(configuration.prUniverseAmbiance.image_repository) } catch (e3) { h.a = "(" + e3 + ")" }
        return h
    }
    function nacu08AasCtx(h) {
        // the folders as the library takes them: universe, carline, ambiance ("-": not known - a picture of that
        // folder then stops it all); "" when the universe is not known
        var c = /^carline_[0-9]{1,4}$/.test(h.c) ? h.c : "-"
        var a = /^[A-Za-z0-9_]{1,40}\/?$/.test(h.a) ? h.a : "-"
        return /^[A-Za-z0-9]{1,20}$/.test(h.u) ? h.u + " " + c + " " + a : ""
    }
    function nacu08AasSaid(h) {
        // the folders as the HMI gave them, for the log (printable, cut)
        return ("universe \"" + h.u + "\", carline \"" + h.c + "\", ambiance \"" + h.a + "\"").replace(/[^ -~]/g, "?")
                   .substring(0, 300)
    }
    function nacu08AasNum(v, d) {
        // as the library reads it: -?[0-9]{1,5}(.[0-9]{1,4})?, "" when it cannot be
        var s = Number(v).toFixed(d)
        return /^-?[0-9]{1,5}\.[0-9]+$/.test(s) ? s : ""
    }
    function nacu08AasWalk(item, op, r) {
        // the pictures under item in painting order (z, then the order of the children); the opacity is multiplied
        // down from below the group (whose own opacity hides it)
        var kids = []
        var i
        for (i = 0; i < item.children.length; i++)
            kids.push({ k: item.children[i], i: i })
        kids.sort(function(a, b) { return a.k.z !== b.k.z ? a.k.z - b.k.z : a.i - b.i })
        for (i = 0; i < kids.length && r.odd === ""; i++) {
            var c = kids[i].k
            var o = op * c.opacity
            if (!c.visible || o <= 0)
                continue
            if (typeof c.fillMode === "number" && typeof c.mirror === "boolean" && typeof c.status === "number" &&
                    c.source !== undefined) {
                var u = String(c.source)
                if (u !== "" && c.status === Image.Ready && c.width > 0 && c.height > 0) {
                    var p = c.mapToItem(nacu08AasPanel, 0, 0)
                    var t = [nacu08AasNum(p.x, 2), nacu08AasNum(p.y, 2), nacu08AasNum(c.width, 2),
                             nacu08AasNum(c.height, 2), nacu08AasNum(o, 3)]
                    if (c.fillMode !== Image.Stretch || c.scale !== 1 || c.rotation !== 0)
                        r.odd = "a picture not stretched as it is (" + u + ")"
                    else if (!/^image:\/\/(aas_images|carline|ambiance)\/[A-Za-z0-9_-]+(\/[A-Za-z0-9_-]+)*$/i.test(u) ||
                             u.length - u.indexOf("/", 8) - 1 > 120)
                        r.odd = "a picture of another kind (" + u + ")"
                    else if ((r.car === "-" && /^image:\/\/carline\//i.test(u)) ||
                             (r.amb === "-" && /^image:\/\/ambiance\//i.test(u)))
                        r.odd = "a picture of a folder the HMI does not say (" + u + ")"
                    else if (t.indexOf("") >= 0 || p.x < -2000 || p.x > 4000 || p.y < -2000 || p.y > 4000 ||
                             c.width > 4000 || c.height > 4000)
                        r.odd = "a picture far from the panel (" + u + " at " + p.x + "," + p.y + ")"
                    else if (r.lines.length >= 24)
                        r.odd = "more than 24 pictures"
                    else
                        r.lines.push("img " + t[0] + " " + t[1] + " " + t[2] + " " + t[3] + " " + (c.mirror ? 1 : 0) +
                                     " " + t[4] + " " + u + "\n")
                }
            }
            nacu08AasWalk(c, o, r)
        }
    }
    function nacu08AasTick() {
        // what the group shows, to the library, when it changed (or the session did) - only what the library takes
        if (nacu08AasBusy || nacu08AasFailed || !nacu08Full || nacu08Aas <= 0)
            return
        var hmi = nacu08AasHmi()
        var ctx = nacu08AasCtx(hmi)
        if (ctx === "") {
            nacu08AasStop("the universe of the HMI not known (" + nacu08AasSaid(hmi) + ")")
            return
        }
        if (ctx !== nacu08AasFolders) {
            // said when they change (once a screen, as a rule); a folder not known with what the HMI gave
            nacu08AasFolders = ctx
            nacu08Log("aas: the folders " + ctx + (/ -( |$)/.test(ctx) ? " (\"-\": not known - a picture of it stops " +
                      "the group; the HMI gives " + nacu08AasSaid(hmi) + ")" : ""))
        }
        // the panel of this screen where the layout says (the library takes no other); x: the screen's 320 is the
        // window's 0
        var px = nacu08AasPanel.x + nacu08Dx, py = nacu08AasPanel.y
        var pw = nacu08AasPanel.width, ph = nacu08AasPanel.height
        if (Math.abs(px - nacu08PanelX) > 0.5 || Math.abs(py - nacu08PanelY) > 0.5 || Math.abs(pw - nacu08PanelW) > 0.5 ||
                Math.abs(ph - nacu08PanelH) > 0.5) {
            nacu08AasStop("the panel of this screen is at " + px + "," + py + " " + pw + "x" + ph + ", the layout says " +
                          nacu08PanelX + "," + nacu08PanelY + " " + nacu08PanelW + "x" + nacu08PanelH)
            return
        }
        var cw = ctx.split(" ")
        var r = { lines: [], odd: "", car: cw[1], amb: cw[2] }
        nacu08AasWalk(nacu08AasGroup, 1, r)
        if (r.odd !== "") {
            nacu08AasStop(r.odd)
            return
        }
        var body = "panel " + nacu08AasNum(px, 2) + " " + nacu08AasNum(py, 2) + " " + nacu08AasNum(pw, 2) + " " +
                   nacu08AasNum(ph, 2) + "\n" + "ctx " + ctx + "\n" + r.lines.join("")
        if (body === nacu08AasSent && nacu08AasFor === nacu08Aas)
            return
        var seq = nacu08AasSeq >= 999999 ? 1 : nacu08AasSeq + 1
        var text = "nacu08aas 1 " + nacu08Aas + " " + seq + "\n" + body + "end " + seq + "\n"
        if (text.length > 4096) {
            nacu08AasStop("the state is longer than 4096 bytes (" + text.length + ")")
            return
        }
        nacu08AasSeq = seq
        nacu08AasPut(nacu08Aas, text, body)
    }
    function nacu08AasPut(session, text, body) {
        // written with PUT (Qt 5.5 writes file:// so); the first write of this screen is read back
        var put = new XMLHttpRequest()
        nacu08AasBusy = true
        put.onreadystatechange = function() {
            if (put.readyState !== XMLHttpRequest.DONE)
                return
            if (idDrive_0158.nacu08AasChecked) {
                idDrive_0158.nacu08AasDone(session, body, true)
                return
            }
            var back = new XMLHttpRequest()
            back.onreadystatechange = function() {
                if (back.readyState === XMLHttpRequest.DONE)
                    idDrive_0158.nacu08AasDone(session, body, String(back.responseText) === text)
            }
            back.open("GET", idDrive_0158.nacu08AasUrl)
            back.send()
        }
        try {
            put.open("PUT", nacu08AasUrl)
            put.send(text)
        } catch (e) {
            nacu08AasBusy = false
            nacu08AasStop(nacu08AasUrl + " not written (" + e + ")")
        }
    }
    function nacu08AasDone(session, body, ok) {
        nacu08AasBusy = false
        if (!ok) {
            nacu08AasStop(nacu08AasUrl + " not written (read back other text)")
            return
        }
        if (!nacu08AasChecked)
            nacu08Log("aas: " + nacu08AasUrl + " written and read back")
        nacu08AasChecked = true
        nacu08AasSent = body
        nacu08AasFor = session
    }
    Timer {
        id: nacu08Wait
        interval: 600
        repeat: false
        onTriggered: idDrive_0158.nacu08EndWait("the layout not read in 600 ms: the stock place")
    }
    Timer {
        interval: 100
        running: idDrive_0158.nacu08Full && idDrive_0158.nacu08Aas > 0 && !idDrive_0158.nacu08AasFailed
        repeat: true
        triggeredOnStart: true
        onTriggered: idDrive_0158.nacu08AasTick()
    }
    Timer {
        interval: 500
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            var nacuReq = new XMLHttpRequest()
            nacuReq.onreadystatechange = function() {
                if (nacuReq.readyState !== XMLHttpRequest.DONE)
                    return
                var nacuText = nacuReq.responseText
                var nacuL = idDrive_0158.isWHDDisplay ? idDrive_0158.nacu08Layout(nacuText) : null
                var nacuSeen = nacuL ? String(nacuText).replace(/\s+$/, "") :
                                       "stock (status " + nacuReq.status + ", " + (nacuText ? String(nacuText).length : 0) +
                                       " characters" + (idDrive_0158.isWHDDisplay ? "" : ", not the 1920x720 display") + ")"
                if (nacuSeen !== idDrive_0158.nacu08Last) {
                    idDrive_0158.nacu08Log("layout: " + nacuSeen)
                    idDrive_0158.nacu08Last = nacuSeen
                }
                if (nacuL) {
                    // the places first: nacu08Full = true shows the window with them
                    idDrive_0158.nacu08WinW = nacuL.winW
                    idDrive_0158.nacu08MainX = nacuL.mainX
                    idDrive_0158.nacu08MainW = nacuL.mainW
                    idDrive_0158.nacu08MainH = nacuL.mainH
                    idDrive_0158.nacu08InnerX = nacuL.innerX
                    idDrive_0158.nacu08InnerW = nacuL.innerW
                    idDrive_0158.nacu08PanelX = nacuL.panelX
                    idDrive_0158.nacu08PanelY = nacuL.panelY
                    idDrive_0158.nacu08PanelW = nacuL.panelW
                    idDrive_0158.nacu08PanelH = nacuL.panelH
                }
                idDrive_0158.nacu08Full = nacuL !== null
                idDrive_0158.nacu08Aas = nacuL ? nacuL.aas : 0
                // the first read: a window that waits for it is shown now, with these places
                idDrive_0158.nacu08Read = true
                idDrive_0158.nacu08EndWait("")
            }
            nacuReq.open("GET", "file:///tmp/nacu08-cam-layout")
            nacuReq.send()
        }
    }
    // <<< NACU 08-camera probe

    // >>> NACU 08-camera bar: the stock bottom bar and back arrow across the whole screen (version 2)
    // NAC UNCHAINED, research (NAC_UNCHAINED_INVESTIGATIONS/reports/rear-camera/НОТАТКИ.md, "Нижня смуга на всю
    // ширину"). The window of DriveApplication shows only x 320..1600 of the screen, so the stock bottom bar and the
    // back arrow of this screen stand in the middle of it. While the camera is shown on the whole screen (nacu08Full)
    // and feature 03 keeps the side panels hidden (/tmp/nacu-projection reads "1"), the STOCK items themselves - with
    // the colours of the NAC theme, the language, the icons and the touches - are moved into two windows of this QML:
    // the bar into one across the whole width at the bottom of the screen, the arrow into one at the top left corner.
    // The screen manager shows a window of a QML by its title anywhere on the screen, in front of DriveApplication
    // (showSubsurfaceFront; bench 11.12, the window probe). The titles are new each time (NACU08_BAR_<time>,
    // NACU08_BACK_<time>): a window that goes away never meets a new one of its name.
    // The windows are made when all that holds and shown 0.3 s later - the items moved into them then - and once
    // more at 1.5 s; the times by the clock (bench 11.12: the timers of DriveApplication may run fast while new
    // windows draw). The items go back to their stock places and the windows away when the screen hides, when 03
    // shows its panels, when the layout is no longer the whole screen, and on anything not as expected (then not
    // again on this screen; at most 5 times a screen). The word wins=0 in /tmp/nacu08-cam keeps them stock.
    // The windows follow the content of the stock screen: hidden with it (Screen hides its content when the screen
    // loses the focus), with its opacity and enabled state. While the menu of the views is open the bar hides itself
    // (showBottomBar false) and its window is all transparent: a touch there goes to the menu under it (the
    // compositor gives a touch to the top window only where that is not transparent, picking-alpha = 1).
    // Messages: "NACU08 DRIVE_0158 wins: ..." in the NAC log.
    property string nacu08WinsFlag: ""
    property bool nacu08WinsAllowed: true
    property var nacu08WinsSt: null
    property int nacu08WinsCount: 0
    property string nacu08WinsFailed: ""
    // (nacu08WinsFailed is not in it: it is set while nacu08WinsWant changes - a binding loop of Qt)
    property bool nacu08WinsWant: nacu08Showing && nacu08Full && isWHDDisplay && nacu08WinsFlag === "1" &&
                                  nacu08WinsAllowed
    onNacu08WinsWantChanged: nacu08WinsUpdate()
    function nacu08WinsLog(text) {
        nacu08Log("wins: " + text)
    }
    function nacu08WinsUpdate() {
        if (nacu08WinsWant && !nacu08WinsSt && nacu08WinsFailed === "")
            nacu08WinsUp()
        else if (!nacu08WinsWant && nacu08WinsSt)
            nacu08WinsDown(!nacu08Showing ? "the screen hides" :
                           !nacu08Full ? "the layout is not the whole screen" :
                           nacu08WinsFlag !== "1" ? "03 shows the side panels (/tmp/nacu-projection: " +
                                                    (nacu08WinsFlag === "" ? "nothing" :
                                                     nacu08WinsFlag.replace(/[^ -~]/g, "?")) + ")" :
                           !nacu08WinsAllowed ? "wins=0" : "stopped")
    }
    function nacu08WinsFind() {
        // the stock bar and back arrow as FullscreenContentScreen of UiKit (universe Pixel) makes them: the MouseArea
        // "mainContentArea" of Screen holds the BackButton, the content area and the bottom area, the bottom area the
        // row of bottomBar. Their places on the screen and in the holder, or why not (a string)
        var holder = idDrive_0158.contentArea ? idDrive_0158.contentArea.parent : null
        if (!holder || holder.objectName !== "mainContentArea")
            return "the content holder of the screen is not the stock one"
        var row = drive_2315_Button_VisioParkViewChoice.parent
        var bar = row ? row.parent : null
        if (!bar || bar.parent !== holder || bar === idDrive_0158.contentArea)
            return "the bottom bar is not where the stock screen has it"
        var back = null
        var n = 0
        for (var i = 0; i < holder.children.length; i++) {
            var c = holder.children[i]
            if (c !== bar && c !== idDrive_0158.contentArea && typeof c.showButtonBlackBackground === "boolean" &&
                    typeof c.clicked === "function") {
                back = c
                n++
            }
        }
        if (n !== 1)
            return n + " back buttons in the content holder, not 1"
        if (Math.abs(back.width - idDrive_0158.backButtonWidth) > 0.5)
            return "the back button is " + back.width + " wide, the screen says " + idDrive_0158.backButtonWidth
        var h = Math.round(bar.height)
        var bw = Math.round(back.width)
        var bh = Math.round(back.height)
        if (h < 20 || h > 300 || bw < 20 || bw > 400 || bh < 20 || bh > 300)
            return "sizes not as expected: the bar " + bar.width + "x" + bar.height + ", the back button " +
                   back.width + "x" + back.height
        if (ScreenInfo.width !== 1920 || ScreenInfo.height !== 720)
            return "the screen is " + ScreenInfo.width + "x" + ScreenInfo.height + ", not 1920x720"
        return { holder: holder, bar: bar, back: back, barRect: [0, 720 - h, 1920, h], backRect: [0, 0, bw, bh],
                 barX: bar.x, barY: bar.y, barW: bar.width, backX: back.x, backY: back.y }
    }
    function nacu08WinsUp() {
        // the windows for the stock items, made and shown by Qt; the screen manager shows them 0.3 s later
        if (nacu08WinsCount >= 5) {
            nacu08WinsFail("5 times on this screen already")
            return
        }
        var f
        try {
            f = nacu08WinsFind()
        } catch (e) {
            f = "the stock items not found (" + e + ")"
        }
        if (typeof f === "string") {
            nacu08WinsFail(f)
            return
        }
        nacu08WinsCount++
        var key = Qt.formatDateTime(new Date(), "hhmmsszzz")
        var st = { f: f, made: Date.now(), placed: 0, wins: [], shown: [false, false] }
        nacu08WinsSt = st
        var names = ["NACU08_BAR_" + key, "NACU08_BACK_" + key]
        var rects = [f.barRect, f.backRect]
        var i
        var w
        for (i = 0; i < 2; i++) {
            w = null
            try {
                w = nacu08WinsComp.createObject(nacu08WinsHolder, { title: names[i], width: rects[i][2],
                                                                    height: rects[i][3] })
            } catch (e1) {
                nacu08WinsFail("the window " + names[i] + " not made (" + e1 + ")")
                return
            }
            if (!w) {
                nacu08WinsFail("the window " + names[i] + " not made (" + nacu08WinsComp.errorString() + ")")
                return
            }
            st.wins.push(w)
        }
        try {
            for (i = 0; i < 2; i++) {
                w = st.wins[i]
                w.nacuShow = Qt.binding(function() { return f.holder.visible })
                w.nacuOpacity = Qt.binding(function() { return f.holder.opacity * idDrive_0158.opacity })
                w.nacuEnabled = Qt.binding(function() { return f.holder.enabled })
                w.visible = true
            }
        } catch (e2) {
            nacu08WinsFail("the windows not shown by Qt (" + e2 + ")")
            return
        }
        nacu08WinsLog("windows " + names[0] + " " + rects[0][2] + "x" + rects[0][3] + " and " + names[1] + " " +
                      rects[1][2] + "x" + rects[1][3] + " made")
        nacu08WinsTick.start()
    }
    function nacu08WinsStep() {
        // every 100 ms after the windows are made: shown and the items moved in at 0.3 s, shown again at 1.5 s
        var st = nacu08WinsSt
        if (!st) {
            nacu08WinsTick.stop()
            return
        }
        var t = Date.now() - st.made
        if (t < 0) {
            st.made = Date.now()   // the clock went back: counted from now
            return
        }
        if (st.placed === 0 && t >= 300) {
            if (nacu08WinsPlace(st, "0.3 s after made") && nacu08WinsIn(st))
                st.placed = 1
        } else if (st.placed === 1 && t >= 1500) {
            st.placed = 2
            nacu08WinsTick.stop()
            nacu08WinsPlace(st, "1.5 s after made, once more")
        }
    }
    function nacu08WinsPlace(st, why) {
        // both windows in front of DriveApplication at their places; false - and all taken back - when not
        var rects = [st.f.barRect, st.f.backRect]
        for (var i = 0; i < st.wins.length; i++) {
            var w = st.wins[i]
            if (w.visibility === 0) {   // Window.Hidden
                nacu08WinsFail(w.title + " not shown by Qt (visibility 0), " + why)
                return false
            }
            try {
                screenManager.showSubsurfaceFront(thisScreenID, w.title, rects[i][0], rects[i][1], rects[i][2],
                                                  rects[i][3])
            } catch (e) {
                nacu08WinsFail("showSubsurfaceFront(" + w.title + ") failed (" + e + "), " + why)
                return false
            }
            st.shown[i] = true
        }
        nacu08WinsLog("windows in front at " + rects[0].join(",") + " and " + rects[1].join(",") + ", " + why)
        return true
    }
    function nacu08WinsIn(st) {
        // the stock items into the windows: their stock anchors off, at 0,0 of the windows, the bar across the whole
        // width
        var f = st.f
        try {
            f.bar.anchors.left = undefined
            f.bar.anchors.right = undefined
            f.bar.anchors.bottom = undefined
            f.bar.parent = st.wins[0].nacuBox
            f.bar.x = 0
            f.bar.y = 0
            f.bar.width = f.barRect[2]
            f.back.anchors.top = undefined
            f.back.anchors.left = undefined
            f.back.parent = st.wins[1].nacuBox
            f.back.x = 0
            f.back.y = 0
        } catch (e) {
            nacu08WinsFail("the stock items not moved into the windows (" + e + ")")
            return false
        }
        nacu08WinsLog("the stock bar (" + f.bar.width + "x" + f.bar.height + ") and back arrow (" + f.back.width + "x" +
                      f.back.height + ") moved into the windows")
        return true
    }
    function nacu08WinsBack(f) {
        // the stock items back at their stock places, anchored as FullscreenContentScreen anchors them (the places
        // first: they hold if the anchors cannot be set); "" or what failed
        var bad = ""
        try {
            if (f.bar.parent !== f.holder) {
                f.bar.anchors.left = undefined
                f.bar.anchors.right = undefined
                f.bar.anchors.bottom = undefined
                f.bar.parent = f.holder
                f.bar.x = f.barX
                f.bar.y = f.barY
                f.bar.width = f.barW
                f.bar.anchors.bottom = f.holder.bottom
                f.bar.anchors.left = idDrive_0158.contentArea.left
                f.bar.anchors.right = idDrive_0158.contentArea.right
            }
        } catch (e1) {
            bad += "the bar: " + e1 + "; "
        }
        try {
            if (f.back.parent !== f.holder) {
                f.back.anchors.top = undefined
                f.back.anchors.left = undefined
                f.back.parent = f.holder
                f.back.x = f.backX
                f.back.y = f.backY
                f.back.anchors.top = f.holder.top
                f.back.anchors.left = idDrive_0158.contentArea.left
            }
        } catch (e2) {
            bad += "the back arrow: " + e2 + "; "
        }
        return bad
    }
    function nacu08WinsDown(why) {
        // the stock items back at their stock places, the windows away
        var st = nacu08WinsSt
        if (!st)
            return
        nacu08WinsSt = null
        nacu08WinsTick.stop()
        var bad = nacu08WinsBack(st.f)
        for (var i = 0; i < st.wins.length; i++) {
            var w = st.wins[i]
            if (st.shown[i]) {
                try {
                    screenManager.hideSubsurfaceFront(thisScreenID, w.title)
                } catch (e) {
                    bad += w.title + ": hideSubsurfaceFront failed (" + e + "); "
                }
            }
            w.visible = false
            w.destroy()
        }
        nacu08WinsLog("the bar and back arrow at the stock places, the windows taken away - " + why +
                      (bad !== "" ? " (" + bad + ")" : ""))
    }
    function nacu08WinsFail(why) {
        // anything not as expected: the stock bar and arrow, no windows on this screen any more
        nacu08WinsDown(why)
        if (nacu08WinsFailed === "") {
            nacu08WinsFailed = why
            nacu08WinsLog("not again on this screen: " + why)
        }
    }
    function nacu08WinsGone() {
        // the screen goes with the items still in the windows (it did not hide first): the items out of the windows
        // before the windows go with the screen
        var st = nacu08WinsSt
        if (!st)
            return
        nacu08WinsSt = null
        try {
            nacu08WinsTick.stop()
            st.f.bar.parent = null
            st.f.back.parent = null
        } catch (e) {
            console.warn("NACU08 DRIVE_0158 wins: the screen goes, the items not taken out of the windows (" + e + ")")
            return
        }
        console.warn("NACU08 DRIVE_0158 wins: the screen goes with the windows - the stock items taken out of them")
    }
    function nacu08WinsRead() {
        // the word wins= of the switch of 08 (its last wins=: on when its number is not 0, as full=; on when there
        // is none), then the flag of 03 (its first character)
        var a = new XMLHttpRequest()
        a.onreadystatechange = function() {
            if (a.readyState !== XMLHttpRequest.DONE)
                return
            var w = String(a.responseText ? a.responseText : "").split(/\s+/)
            var on = true
            for (var i = 0; i < w.length; i++) {
                if (w[i].indexOf("wins=") === 0)
                    on = /^[0-9]*[1-9]/.test(w[i].substring(5))
            }
            if (on !== idDrive_0158.nacu08WinsAllowed)
                idDrive_0158.nacu08WinsLog(on ? "/tmp/nacu08-cam: wins on" :
                                                "/tmp/nacu08-cam: wins=0 - the stock bar and arrow")
            idDrive_0158.nacu08WinsAllowed = on
            var b = new XMLHttpRequest()
            b.onreadystatechange = function() {
                if (b.readyState !== XMLHttpRequest.DONE)
                    return
                var t = b.responseText ? String(b.responseText) : ""
                var fl = t.length > 0 ? t.charAt(0) : ""
                if (fl !== idDrive_0158.nacu08WinsFlag)
                    idDrive_0158.nacu08WinsLog("/tmp/nacu-projection reads " +
                                               (fl === "" ? "nothing" : "\"" + fl.replace(/[^ -~]/g, "?") + "\""))
                idDrive_0158.nacu08WinsFlag = fl
            }
            b.open("GET", "file:///tmp/nacu-projection")
            b.send()
        }
        a.open("GET", "file:///tmp/nacu08-cam")
        a.send()
    }
    Timer {
        interval: 250
        running: idDrive_0158.nacu08Showing
        repeat: true
        triggeredOnStart: true
        onTriggered: idDrive_0158.nacu08WinsRead()
    }
    Timer {
        id: nacu08WinsTick
        interval: 100
        repeat: true
        onTriggered: idDrive_0158.nacu08WinsStep()
    }
    QtObject {
        id: nacu08WinsHolder
        // the parent of the windows: they go with the screen
        Component.onDestruction: idDrive_0158.nacu08WinsGone()
    }
    Component {
        id: nacu08WinsComp
        Window {
            property bool nacuShow: true
            property real nacuOpacity: 1
            property bool nacuEnabled: true
            property alias nacuBox: nacuWinsBox
            flags: Qt.FramelessWindowHint | Qt.WindowDoesNotAcceptFocus
            color: "transparent"
            visible: false
            onVisibilityChanged: idDrive_0158.nacu08WinsLog(title + ": visibility " + visibility)
            Item {
                id: nacuWinsBox
                anchors.fill: parent
                visible: nacuShow
                opacity: nacuOpacity
                enabled: nacuEnabled
            }
        }
    }
    // <<< NACU 08-camera bar

    context: "DRIVE_0158"
    showBottomBar: true
    showBackButtonSeparator: aas_group_sound_management.show_tooltip
    backgroundImage: ""

    onCloseClicked: {
        DriveApi.videoCamera.deactivateRendering()
    }


    // NACU 08-camera version 2: on the whole screen the mask of the main view is the whole window - the library
    // draws the 180 view on its whole width (full50), and clears the rest of its window black on every frame
    LayerWidget {
        layerMasks: [
            {
                x: idDrive_0158.nacu08Full ? contentArea.x - idDrive_0158.nacu08Dx :
                                             contentArea.x + ScreenInfo.dpiPx(25),   // NACU 08-camera probe
                y: contentArea.y + !isWHDDisplay ? ScreenInfo.dpiPx(15) : -3,
                width: idDrive_0158.nacu08Full ? idDrive_0158.nacu08WinW : ScreenInfo.dpiPx(512),   // NACU 08-camera probe
                height: idDrive_0158.nacu08Full ? idDrive_0158.nacu08MainH : ScreenInfo.dpiPx(390)   // NACU 08-camera probe
            },
            {
                x: idDrive_0158.nacu08Full ? contentArea.x - idDrive_0158.nacu08Dx + idDrive_0158.nacu08PanelX :
                                             contentArea.x + ScreenInfo.dpiPx(567),   // NACU 08-camera probe
                y: contentArea.y + !isWHDDisplay ? ScreenInfo.dpiPx(15) : -3,
                width: idDrive_0158.nacu08Full ? idDrive_0158.nacu08PanelW : ScreenInfo.dpiPx(208),   // NACU 08-camera probe
                height: idDrive_0158.nacu08Full ? idDrive_0158.nacu08PanelH : ScreenInfo.dpiPx(390)   // NACU 08-camera probe
            }
        ]
    }

    Item {
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.topMargin: !isWHDDisplay ? ScreenInfo.dpiPx(15) : -3
        id: nacu08AasPanel   // NACU 08-camera probe
        anchors.leftMargin: idDrive_0158.nacu08Full ? idDrive_0158.nacu08PanelX - idDrive_0158.nacu08Dx : ScreenInfo.dpiPx(567)   // NACU 08-camera probe

        width: idDrive_0158.nacu08Full ? idDrive_0158.nacu08PanelW : ScreenInfo.dpiPx(208)   // NACU 08-camera probe
        height: idDrive_0158.nacu08Full ? idDrive_0158.nacu08PanelH : ScreenInfo.dpiPx(390)   // NACU 08-camera probe

        DRIVE_1017_Group_AvrAAS_Visio_ACPK {
            id: nacu08AasGroup   // NACU 08-camera probe
            anchors.centerIn: parent
            opacity: idDrive_0158.nacu08AasHide ? 0 : 1   // NACU 08-camera probe: drawn by the library over the panel
            allwaysShowOutline: true
        }
    }

    // DRIVE_1821_Image_VisioParkVehicleOutlineZoom
    Item {
        id: drive_1821_Image_VisioParkVehicleOutlineZoom

        anchors.left: parent.left
        anchors.leftMargin: idDrive_0158.nacu08Full ?
                                idDrive_0158.nacu08MainX + idDrive_0158.nacu08InnerX - idDrive_0158.nacu08Dx :
                                ScreenInfo.dpiPx(25)   // NACU 08-camera probe
        anchors.top: parent.top
        anchors.topMargin: !isWHDDisplay ? ScreenInfo.dpiPx(15) : -3

        width: idDrive_0158.nacu08Full ? idDrive_0158.nacu08InnerW : ScreenInfo.dpiPx(512)   // NACU 08-camera probe
        height: idDrive_0158.nacu08Full ? idDrive_0158.nacu08MainH : ScreenInfo.dpiPx(390)   // NACU 08-camera probe

        clip: true

        Image {
            anchors.left: parent.left
            anchors.leftMargin: (drive_1821_Image_VisioParkVehicleOutlineZoom.width - width) / 2
            anchors.top: parent.top
            anchors.topMargin: DriveApi.cityPark.generation2VehicleOutlineZoom === DriveApiTypes.CityParkGeneration2VehicleOutlineZoom_Front ? drive_1821_Image_VisioParkVehicleOutlineZoom.height / 2 :
                                                                                                                                               drive_1821_Image_VisioParkVehicleOutlineZoom.height / 2 - height

            visible: DriveApi.cityPark.generation2VehicleOutlineZoom != DriveApiTypes.CityParkGeneration2VehicleOutlineZoom_No_Display
            source: "image://carline/Silhouette_VueDessus_CAM"
        }
    }

    Timer {
        id: cameraChoiceTimer

        interval: 3000
        running: false
        repeat: false

        onTriggered: {
            showViewChoice = false
            idDrive_0158.showBottomBar = true
        }
    }

    AAS_group_tooltip{
        id: aas_group_sound_management
        width: parent.width - backButtonWidth
        anchors.right: parent.right
    }

    // DRIVE_3487_ToolTip_VisioPark_ViewChoice
    Item {
        anchors.fill: parent

        visible: showViewChoice

        Rectangle {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: idCameraOptions.top

            opacity: 0.8
            color: Style.ambiance.global_content_background_color
        }

        Rectangle {
            anchors.top: idCameraOptions.top
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom

            color: Style.ambiance.global_content_background_color

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.top

                height: Style.ambiance.global_tab_top_line_height
                color: Style.ambiance.global_footer_top_line_color
            }
        }

        ColumnLayout {
            id: idCameraOptions

            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.bottomMargin: -Style.ambiance.global_tab_top_line_height

            height: ScreenInfo.dpiPx(85 * 4 - 1)

            Separator.delegate: HorizontalSeparator {
                anchors.left: parent.left
                anchors.leftMargin: Style.ambiance.global_margin_4
                anchors.right: parent.right
                anchors.rightMargin: Style.ambiance.global_margin_4
            }

            Repeater {
                model: [
                    {
                        iconSource: "1393_VisioparkStandardView_little",
                        label: "drive_1516_RadioButton_VisioParkStandardView",
                        cameraViewType: DriveApiTypes.CityParkGeneration2CameraView_Standard
                    },
                    {
                        iconSource: "1357_Visiopark180_little",
                        label: "drive_1517_RadioButton_VisioPark180View",
                        cameraViewType: DriveApiTypes.CityParkGeneration2CameraView_180
                    },
                    {
                        iconSource: "1359_VisioparkZoom_little",
                        label: "drive_1518_RadioButton_VisioParkZoomedView",
                        cameraViewType: DriveApiTypes.CityParkGeneration2CameraView_Zoomed
                    },
                    {
                        iconSource: "1358_VisioparkAuto_little",
                        label: "drive_1519_RadioButton_VisioParkAutoViewsManagement",
                        cameraViewType: DriveApiTypes.CityParkGeneration2CameraView_AutoManagement
                    }
                ]

                delegate: RadioButton {
                    anchors.left: parent.left
                    anchors.right: parent.right

                    Layout.fillWidth: true
                    Layout.fillHeight: true

                    text: modelData.label
                    checked: modelData.cameraViewType === DriveApi.videoCamera.cityParkGeneration2CameraView

                    Image {
                        anchors.right: parent.right
                        anchors.rightMargin: Style.ambiance.global_margin_4
                        anchors.verticalCenter: parent.verticalCenter

                        smooth: true
                        source: parent.pressed ? "image://iconclicked/" + modelData.iconSource :
                                                 !parent.enabled ? "image://icondisabled/" + modelData.iconSource :
                                                                   "image://icontactile/" + modelData.iconSource
                    }

                    onClicked: {
                        showViewChoice = false
                        idDrive_0158.showBottomBar = true

                        cameraChoiceTimer.stop()

                        DriveApi.videoCamera.cityParkGeneration2CameraView = modelData.cameraViewType
                    }
                }
            }
        }
    }

    bottomBar: [
    // DRIVE_2315_Button_VisioParkViewChoice
    IconLabelButton {
        id: drive_2315_Button_VisioParkViewChoice

        property var viewChoiceButtonData: initViewChoiceButtonData()

        function initViewChoiceButtonData() {
            var ar = {};

            ar[DriveApiTypes.CityParkGeneration2CameraViewType_No_Display] = {
                iconSource: "",
                label: ""
            };
            ar[DriveApiTypes.CityParkGeneration2CameraViewType_Auto] = {
                iconSource: "1358_VisioparkAuto_little",
                label: "drive_2315_Button_VisioParkViewChoice.Auto_FrontView"
            };
            ar[DriveApiTypes.CityParkGeneration2CameraViewType_Front] = {
                iconSource: "0091_J74FrontCamera_Little",
                label: "drive_2315_Button_VisioParkViewChoice.FrontView"
            };
            ar[DriveApiTypes.CityParkGeneration2CameraViewType_Rear] = {
                iconSource: "0090_J73RearCamera_Little",
                label: "drive_2315_Button_VisioParkViewChoice.RearView"
            };
            ar[DriveApiTypes.CityParkGeneration2CameraViewType_ZoomFront] = {
                iconSource: "1394_VisioparkZoomFront_little",
                label: "drive_2315_Button_VisioParkViewChoice.ZoomedFrontView"
            };
            ar[DriveApiTypes.CityParkGeneration2CameraViewType_ZoomRear] = {
                iconSource: "1395_VisioparkZoomRear_little",
                label: "drive_2315_Button_VisioParkViewChoice.ZoomedRearView"
            };
            ar[DriveApiTypes.CityParkGeneration2CameraViewType_LateralFront] = {
                iconSource: "1357_Visiopark180_little",
                label: "drive_2315_Button_VisioParkViewChoice.180FrontView"
            };
            ar[DriveApiTypes.CityParkGeneration2CameraViewType_LateralRear] = {
                iconSource: "1357_Visiopark180_little",
                label: "drive_2315_Button_VisioParkViewChoice.180RearView"
            };

            return ar;
        }

        Layout.fillHeight: true
        Layout.preferredWidth: ScreenInfo.dpiPx(312) //M. Phelipeau from PSA asked for this value, 15th of march 2017

        label.anchors.verticalCenterOffset: ScreenInfo.dpiPx(1)
        label.anchors.leftMargin: ScreenInfo.dpiPx(4)
        label.wrapMode: Text.WordWrap

        iconAreaWidth: ScreenInfo.dpiPx(44) //M. Phelipeau from PSA asked for this value, 15th of march 2017

        font.family: Style.ambiance.global_footer_font_family
        font.pixelSize: Style.ambiance.fcb_citypark_footer_font_size //M. Phelipeau from PSA asked for this value, 15th of march 2017
        label.lineHeight: Style.ambiance.fcb_citypark_footer_leading //M. Phelipeau from PSA asked for this value, 15th of march 2017

        maximumLineCount: 1

        iconSource: (DriveApiTypes.CityParkGeneration2CameraView_AutoManagement === DriveApi.videoCamera.cityParkGeneration2CameraView)
                    ? viewChoiceButtonData[DriveApiTypes.CityParkGeneration2CameraViewType_Auto].iconSource
                    : viewChoiceButtonData[DriveApi.videoCamera.cityParkGeneration2CameraViewType].iconSource
        text: viewChoiceButtonData[DriveApi.videoCamera.cityParkGeneration2CameraViewType].label

        onClicked: {
            showViewChoice = true
            idDrive_0158.showBottomBar = false

            cameraChoiceTimer.restart()
        }
    },

    Item {
        Layout.fillWidth: true
        Layout.fillHeight: true

        Label {
            visible: DriveApi.videoCamera.visioParkViewWarningAvailable

            anchors {
                fill: parent
                leftMargin: ScreenInfo.dpiPx(10)
                rightMargin: ScreenInfo.dpiPx(10)
            }

            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter

            font.family: Style.ambiance.global_footer_font_family
            font.pixelSize: Style.ambiance.fcb_citypark_footer_font_size
            lineHeight: Style.ambiance.fcb_citypark_footer_leading
            color: Style.ambiance.fcb_citypark_footer_font_color

            wrapMode: Style.ambiance.global_footer_font_wrapMode
            maximumLineCount: 2

            text: "drive_1148_Label_AVRWarningMessage"
        }
    }
    ]

    Connections {
        target: screenManager

        onSgnShowing: {
            DriveApi.checkVideoCameraSurfaceBound()
            // >>> NACU 08-camera probe: the window once, at its place - at once or after the first read (nacu08Begin)
            idDrive_0158.nacu08Begin()
            // <<< NACU 08-camera probe
        }
        // >>> NACU 08-camera probe
        onSgnHiding: {
            idDrive_0158.nacu08Showing = false
            idDrive_0158.nacu08Waiting = false
            nacu08Wait.stop()
        }
        // <<< NACU 08-camera probe
    }
}
