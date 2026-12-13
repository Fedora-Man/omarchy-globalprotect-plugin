import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

Panel {
  id: root
  moduleName: "fedoraman.globalprotect"
  ipcTarget: "fedoraman.globalprotect"
  manageIpc: false

  property bool cursorActive: false
  property string focusSection: "header"
  // Ticks the uptime while the panel is open and connected.
  property double now: Date.now()

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property color hoverFill: bar ? Style.hoverFillFor(bar.foreground, Commons.Color.accent) : "transparent"

  readonly property string stateLabel: Model.statusLabel(gp.vpnState)
  readonly property string heroTitle: gp.active
      ? (gp.gatewayServer !== "" ? gp.gatewayServer : gp.portal)
      : "GlobalProtect"
  readonly property string heroMeta: {
    if (gp.vpnState === "offline") return "gpclient is not installed"
    if (gp.portalMissing && !gp.active) return "Set a portal server to connect"
    if (gp.active) {
      var parts = []
      if (gp.connectedIp !== "") parts.push(gp.connectedIp)
      if (gp.connectedUsername !== "") parts.push(gp.connectedUsername)
      var up = uptimeText()
      if (up !== "") parts.push(up)
      return parts.join(" · ")
    }
    return stateLabel
  }

  function uptimeText() {
    if (!gp.active || gp.connectedAtMs === 0) return ""
    var secs = Math.max(0, Math.floor((root.now - gp.connectedAtMs) / 1000))
    return Model.humanDuration(secs)
  }

  function persistSetting(key, value) {
    if (!root.bar || !root.bar.shell || typeof root.bar.shell.updateEntryInline !== "function") return
    var entry = { id: root.moduleName }
    for (var k in settings) if (k !== "id") entry[k] = settings[k]
    entry[key] = value
    root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  // Rows the keyboard cursor visits, top to bottom.
  readonly property var cursorRows: {
    var rows = ["header"]
    if (!gp.installed) return rows
    if (gp.active) rows.push("copyIp")
    rows.push("portal", "useBrowser", "asGateway", "fixOpenssl", "useHip")
    return rows
  }

  function moveCursor(dy) {
    cursorActive = true
    var rows = cursorRows
    var i = rows.indexOf(focusSection)
    if (i < 0) i = 0
    else i = Math.max(0, Math.min(rows.length - 1, i + (dy > 0 ? 1 : -1)))
    focusSection = rows[i]
  }

  function activateCursor() {
    switch (focusSection) {
      case "header": gp.toggle(); break
      case "copyIp": copyIp(); break
      case "portal": portalField.forceActiveFocus(); break
      case "asGateway": persistSetting("asGateway", !gp.asGateway); break
      case "fixOpenssl": persistSetting("fixOpenssl", !gp.fixOpenssl); break
      case "useBrowser": persistSetting("useBrowser", !gp.useBrowser); break
      case "useHip": persistSetting("useHip", !gp.useHip); break
    }
  }

  function cursorTo(section) { cursorActive = true; focusSection = section }

  function copyIp() {
    if (gp.connectedIp !== "") Quickshell.execDetached(["wl-copy", "--", gp.connectedIp])
  }

  function returnToKeys() { Qt.callLater(function() { keyCatcher.forceActiveFocus() }) }

  Timer {
    interval: 1000
    repeat: true
    running: root.opened && gp.active
    onTriggered: root.now = Date.now()
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: if (opened) {
    cursorActive = false
    focusSection = "header"
    now = Date.now()
    portalField.text = gp.portal
    gp.refresh()
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  // The bar builds one copy of this widget per monitor. They all share the
  // single service instance the shell creates from the manifest (which also
  // owns the IPC handler), so there is one poller and one connection state.
  readonly property var sharedService: root.bar && root.bar.shell
      && typeof root.bar.shell.serviceFor === "function"
      ? root.bar.shell.serviceFor(root.moduleName) : null
  readonly property var gp: sharedService || placeholder

  // Feed this entry's settings to the shared service. Every copy reads the
  // same shell.json entry, so whichever copy writes last writes the same value.
  Binding {
    target: root.sharedService
    property: "settings"
    value: root.settings
    when: root.sharedService !== null
  }

  // Stand-in until the shell has created the service, so bindings never
  // dereference null.
  QtObject {
    id: placeholder
    property string vpnState: "offline"
    property bool installed: false
    property bool active: false
    property bool transitional: false
    property bool busy: false
    property bool portalMissing: false
    property string portal: ""
    property bool asGateway: false
    property bool useHip: false
    property bool fixOpenssl: false
    property bool useBrowser: false
    property string connectedIp: ""
    property string connectedInterface: ""
    property string gatewayServer: ""
    property double connectedAtMs: 0
    property string connectedUsername: ""
    property string lastError: ""
    property string actionStatus: ""
    function refresh() {}
    function toggle() {}
    function connect() {}
    function disconnect() {}
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) gp.toggle()
      else if (buttonCode === Qt.MiddleButton) gp.refresh()
      else root.toggle()
    }

    iconComponent: Component {
      Item {
        Text {
          textFormat: Text.PlainText
          id: glyph
          anchors.centerIn: parent
          text: "󰒃"
          color: gp.active ? button.foreground : Qt.darker(button.foreground, 1.55)
          font.family: root.fontFamily
          font.pixelSize: Style.bar.iconFont

          SequentialAnimation on opacity {
            // Constant pulse while signing in / connecting; off when the user
            // has turned animations off.
            running: gp.transitional && Style.duration(500) > 0
            loops: Animation.Infinite
            NumberAnimation { to: 1.0; duration: Style.duration(500); easing.type: Easing.InOutQuad }
            NumberAnimation { to: 0.45; duration: Style.duration(500); easing.type: Easing.InOutQuad }
            onStopped: glyph.opacity = 1.0
          }
        }
      }
    }

    tooltipText: "GlobalProtect: " + Model.statusLabel(gp.vpnState) + (gp.active && gp.connectedIp !== "" ? " (" + gp.connectedIp + ")" : "")
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(620))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onMoveRequested: function(dx, dy) {
        if (dy !== 0) {
          if (!root.cursorActive) { root.cursorActive = true; return }
          root.moveCursor(dy)
        }
      }
      onActivateRequested: if (root.cursorActive) root.activateCursor()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "t" || t === "T") gp.toggle()
        else if (t === "r" || t === "R") gp.refresh()
        else if (t === "c" || t === "C") gp.connect()
        else if (t === "d" || t === "D") gp.disconnect()
      }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: panelFlick.width
          spacing: Style.space(12)

          // ---------- hero ----------
          Item {
            id: header
            width: parent.width
            implicitHeight: hero.implicitHeight
            readonly property bool ringVisible: root.cursorActive && root.focusSection === "header"

            PanelHero {
              id: hero
              width: parent.width
              title: root.heroTitle
              meta: root.heroMeta
              foreground: root.foreground
              fontFamily: root.fontFamily
              iconOpacity: gp.active ? 1.0 : (gp.transitional ? 0.75 : 0.5)
              iconComponent: Component {
                Text {
                  textFormat: Text.PlainText
                  text: gp.active ? "󰒃" : "󰌾"
                  color: gp.active ? root.foreground : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.display
                }
              }

              trailingControl: Component {
                ToggleSwitch {
                  id: powerSwitch
                  visible: gp.installed
                  checked: gp.active
                  // Sign-in is cancellable (disconnect() closes gpauth), so the
                  // switch must stay clickable while authenticating.
                  busy: (gp.busy || gp.transitional) && gp.vpnState !== "authenticating"
                  hasCursor: header.ringVisible
                  foreground: hero.foreground
                  onHovered: function(on) { if (on) { root.cursorActive = true; root.focusSection = "header" } }
                  onToggled: gp.toggle()

                  PanelToolTip {
                    visible: powerSwitch.containsMouse
                    text: gp.active ? "Disconnect" : "Connect"
                    fontFamily: hero.fontFamily
                  }
                }
              }
            }
          }

          // ---------- status / error line ----------
          Text {
            textFormat: Text.PlainText
            visible: gp.actionStatus !== "" || gp.lastError !== ""
            width: parent.width
            text: gp.actionStatus !== "" ? gp.actionStatus : gp.lastError
            color: gp.lastError !== "" && gp.actionStatus === "" ? root.urgent : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          // ---------- cancel a pending sign-in ----------
          Button {
            visible: gp.vpnState === "authenticating"
            text: "Cancel sign-in"
            iconText: "󰅖"
            foreground: root.foreground
            bordered: true
            onClicked: gp.disconnect()
          }

          // ---------- not installed ----------
          CursorSurface {
            visible: gp.vpnState === "offline"
            width: parent.width
            implicitHeight: missingText.implicitHeight + Style.spacing.rowPaddingX
            foreground: root.foreground

            Text {
              textFormat: Text.PlainText
              id: missingText
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.margins: Style.space(12)
              text: "gpclient / gpauth (globalprotect-openconnect) is not installed or not on PATH. Install it with: omarchy pkg aur add globalprotect-openconnect"
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              wrapMode: Text.WordWrap
            }
          }

          // ---------- connection details ----------
          Column {
            visible: gp.installed && gp.active
            width: parent.width
            spacing: Style.space(10)

            PanelSeparator { foreground: root.foreground }
            PanelSectionHeader {
              text: "CONNECTION"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            DetailRow { label: "State"; value: root.stateLabel }
            DetailRow { visible: gp.connectedIp !== ""; label: "VPN IP"; value: gp.connectedIp }
            DetailRow { visible: gp.connectedInterface !== ""; label: "Interface"; value: gp.connectedInterface }
            DetailRow { visible: gp.gatewayServer !== ""; label: "Gateway"; value: gp.gatewayServer }
            DetailRow { visible: gp.connectedUsername !== ""; label: "User"; value: gp.connectedUsername }
            DetailRow { label: "Portal"; value: gp.portal }

            Row {
              width: parent.width
              spacing: Style.space(8)

              Button {
                text: "Disconnect"
                iconText: "󰅖"
                foreground: root.foreground
                bordered: true
                onClicked: gp.disconnect()
              }

              Button {
                text: "Copy IP"
                iconText: "󰆏"
                foreground: root.foreground
                bordered: true
                hasCursor: root.cursorActive && root.focusSection === "copyIp"
                onHovered: function(on) { if (on) root.cursorTo("copyIp") }
                onClicked: root.copyIp()
              }
            }
          }

          // ---------- settings ----------
          Column {
            visible: gp.installed
            width: parent.width
            spacing: Style.space(10)

            PanelSeparator { foreground: root.foreground }
            PanelSectionHeader {
              text: "SETTINGS"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Column {
              width: parent.width
              spacing: Style.space(4)

              Text {
                textFormat: Text.PlainText
                text: "Portal server"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
              TextField {
                id: portalField
                width: parent.width
                foreground: root.foreground
                placeholderText: "vpn.example.com"
                text: gp.portal
                hasCursor: root.cursorActive && root.focusSection === "portal"
                onEditingFinished: if (text.trim() !== gp.portal) root.persistSetting("portal", text.trim())
                onAccepted: root.returnToKeys()
                Keys.onEscapePressed: function(event) { text = gp.portal; root.returnToKeys(); event.accepted = true }
              }
            }

            Toggle {
              width: parent.width
              label: "Sign in with your browser"
              description: "Use your default browser, so password managers like Bitwarden can fill the sign-in"
              checked: gp.useBrowser
              foreground: root.foreground
              hasCursor: root.cursorActive && root.focusSection === "useBrowser"
              onHovered: function(on) { if (on) root.cursorTo("useBrowser") }
              onClicked: root.persistSetting("useBrowser", !gp.useBrowser)
            }

            Toggle {
              width: parent.width
              label: "Connect as gateway"
              description: "Authenticate against the portal host treated as a gateway"
              checked: gp.asGateway
              foreground: root.foreground
              hasCursor: root.cursorActive && root.focusSection === "asGateway"
              onHovered: function(on) { if (on) root.cursorTo("asGateway") }
              onClicked: root.persistSetting("asGateway", !gp.asGateway)
            }

            Toggle {
              width: parent.width
              label: "OpenSSL legacy compatibility"
              description: "--fix-openssl: allow legacy TLS renegotiation required by some gateways"
              checked: gp.fixOpenssl
              foreground: root.foreground
              hasCursor: root.cursorActive && root.focusSection === "fixOpenssl"
              onHovered: function(on) { if (on) root.cursorTo("fixOpenssl") }
              onClicked: root.persistSetting("fixOpenssl", !gp.fixOpenssl)
            }

            Toggle {
              width: parent.width
              label: "Send HIP report"
              description: "Host Integrity Protection report, required by some portals"
              checked: gp.useHip
              foreground: root.foreground
              hasCursor: root.cursorActive && root.focusSection === "useHip"
              onHovered: function(on) { if (on) root.cursorTo("useHip") }
              onClicked: root.persistSetting("useHip", !gp.useHip)
            }

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: "Connect opens a sign-in window (or your browser) for SSO/SAML, then asks for your password to start the tunnel. The tunnel keeps running if the shell restarts."
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
          }
        }
      }
    }
  }

  component DetailRow: Item {
    property string label: ""
    property string value: ""
    width: parent.width
    implicitHeight: Math.max(labelText.implicitHeight, valueText.implicitHeight)

    Text {
      textFormat: Text.PlainText
      id: labelText
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      text: label
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
    }
    Text {
      textFormat: Text.PlainText
      id: valueText
      anchors.left: parent.left
      anchors.leftMargin: Style.space(96)
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      text: value
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      elide: Text.ElideRight
    }
  }
}
