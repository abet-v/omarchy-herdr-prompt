import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Ui

// A centered overlay in the spirit of Omarchy's reminder flow: one line to
// type in, and under it the row of Herdr workspaces. The focused workspace is
// preselected, Tab moves along the row, Enter sends. Everything on the Herdr
// side is done by prompt.sh, launched detached — including resolving which
// agent to start, which the overlay only learns in order to name it.
Item {
  id: root

  readonly property string home: Quickshell.env("HOME")
  readonly property string pluginDir: home + "/.config/omarchy/plugins/io.github.abet-v.herdr-prompt"
  readonly property string scriptPath: pluginDir + "/prompt.sh"
  readonly property string pluginId: (manifest && manifest.id) || "io.github.abet-v.herdr-prompt"

  property var shell: null
  property var manifest: null

  property bool opened: false
  property string fontFamily: Style.font.menuFamily

  // Optional per-machine label overrides, so one install can speak a language
  // other than the English shipped here without forking the plugin. Absent by
  // default, and watched so edits land without restarting the shell.
  property var strings: ({})

  // Named by prompt.sh from `omarchy default agent`. Kept across opens so the
  // placeholder does not flicker through the shipped default on every summon;
  // only the very first open of a session can show it.
  property string agentName: "Claude"

  function label(key, fallback) {
    var value = strings[key]
    var text = (typeof value === "string" && value.length > 0) ? value : fallback
    return String(text).replace(/\{agent\}/g, root.agentName)
  }

  // Each entry: { id, label, number, focused }. The last one is always the
  // "new" pseudo-target, so the row is never empty — not even when the Herdr
  // server is down and there are no workspaces to list.
  readonly property var newSpace: ({ id: "new", label: "", number: 0, focused: false })
  property var spaces: [newSpace]
  property int selectedIndex: 0

  property color background: Color.menu.background
  property color foreground: Color.menu.text
  property color border: Color.menu.border
  property color scrim: Color.menu.scrim
  property var borderSpec: Border.surfaceSpec("menu", "border", border, Math.max(1, Style.space(2)))

  readonly property int contentMargin: Style.spacing.panelPadding
  readonly property int cardWidth: Math.min(Style.space(560), panel.width - Style.gapsOut * 2)

  function open(payloadJson) {
    var payload = ({})
    try { payload = JSON.parse(payloadJson || "{}") } catch (e) { payload = ({}) }
    if (payload.fontFamily) root.fontFamily = payload.fontFamily

    root.opened = true
    input.text = ""
    root.spaces = [root.newSpace]
    root.selectedIndex = 0
    spacesProcess.running = true

    Qt.callLater(function() { input.forceActiveFocus() })
  }

  function close() {
    root.opened = false
  }

  function dismiss() {
    root.opened = false
    if (root.shell && typeof root.shell.hide === "function")
      root.shell.hide(root.pluginId)
  }

  function toggle() {
    if (root.opened) root.dismiss()
    else root.open("{}")
  }

  function applyStrings(raw) {
    try {
      var parsed = JSON.parse(String(raw || "{}"))
      root.strings = (parsed && typeof parsed === "object") ? parsed : ({})
    } catch (e) {
      console.warn("io.github.abet-v.herdr-prompt: strings.local.json is not valid JSON", e)
      root.strings = ({})
    }
  }

  function applySpaces(raw) {
    var list = []
    try {
      var parsed = JSON.parse(String(raw || ""))
      if (parsed && Array.isArray(parsed.spaces)) list = parsed.spaces
      if (parsed && typeof parsed.agentName === "string" && parsed.agentName.length > 0)
        root.agentName = parsed.agentName
    } catch (e) {
      console.warn("io.github.abet-v.herdr-prompt: could not read the workspace list", e)
    }

    var next = []
    var focused = 0
    for (var i = 0; i < list.length; i++) {
      next.push(list[i])
      if (list[i].focused === true) focused = i
    }
    next.push(root.newSpace)

    root.spaces = next
    root.selectedIndex = Math.min(focused, next.length - 1)
  }

  function cycle(step) {
    var count = root.spaces.length
    if (count < 2) return
    root.selectedIndex = (root.selectedIndex + step + count) % count
  }

  function submit() {
    var text = input.text.trim()
    if (!text) {
      root.dismiss()
      return
    }

    var target = root.spaces[root.selectedIndex]
    if (!target) return

    root.dismiss()
    Quickshell.execDetached([root.scriptPath, String(target.id), text])
  }

  Process {
    id: spacesProcess
    command: [root.scriptPath, "--spaces"]
    running: false

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applySpaces(text)
    }
  }

  // text() is stale inside the change signal itself, so both the first load and
  // every later edit are routed through reload() -> onLoaded to parse fresh
  // content.
  FileView {
    id: stringsFile
    path: root.pluginDir + "/strings.local.json"
    watchChanges: true
    printErrors: false
    onLoaded: root.applyStrings(text())
    onLoadFailed: root.applyStrings("{}")
    onFileChanged: reload()
  }

  PanelWindow {
    id: panel
    visible: root.opened
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    WlrLayershell.namespace: "herdr-prompt"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    exclusionMode: ExclusionMode.Ignore

    Rectangle {
      anchors.fill: parent
      color: root.scrim
    }

    MouseArea {
      anchors.fill: parent
      onClicked: root.dismiss()
    }

    BorderSurface {
      id: card
      width: root.cardWidth
      height: content.implicitHeight + contentTopInset + contentBottomInset
      radius: Style.cornerRadius
      anchors.centerIn: parent
      color: root.background
      borderSpec: root.borderSpec
      padding: root.contentMargin

      MouseArea { anchors.fill: parent; onClicked: {} }

      Column {
        id: content
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.topMargin: card.contentTopInset
        anchors.leftMargin: card.contentLeftInset
        anchors.rightMargin: card.contentRightInset
        spacing: root.contentMargin

        Item {
          width: parent.width
          height: Math.max(Style.space(30), Style.font.heading + Style.spacing.controlPaddingY * 2)

          Text {
            anchors.fill: parent
            verticalAlignment: Text.AlignVCenter
            visible: input.text.length === 0
            text: root.label("placeholder", "Prompt for {agent}...")
            color: root.foreground
            opacity: 0.58
            font.family: root.fontFamily
            font.pixelSize: Style.font.heading
            elide: Text.ElideRight
          }

          TextInput {
            id: input
            anchors.fill: parent
            verticalAlignment: Text.AlignVCenter
            color: root.foreground
            selectionColor: Style.selectionFillFor(root.foreground, Color.accent)
            selectedTextColor: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.heading
            focus: true
            selectByMouse: true
            clip: true

            // Tab belongs to the workspace row, not to focus traversal: this
            // field is the only focusable item on the card.
            //
            // The arrows are shared with the caret, which has the first claim
            // on them: they move along the row only once the caret has nowhere
            // left to go that way, so an empty field switches on the first
            // press and a typed one still edits. Modified presses (Shift to
            // select, Ctrl to jump a word) are left to the field entirely.
            readonly property bool caretAtStart: cursorPosition === 0 && selectedText.length === 0
            readonly property bool caretAtEnd: cursorPosition === text.length && selectedText.length === 0

            Keys.priority: Keys.BeforeItem
            Keys.onPressed: function(event) {
              var plain = event.modifiers === Qt.NoModifier

              if (event.key === Qt.Key_Escape) {
                root.dismiss()
                event.accepted = true
              } else if (event.key === Qt.Key_Tab) {
                root.cycle(1)
                event.accepted = true
              } else if (event.key === Qt.Key_Backtab) {
                root.cycle(-1)
                event.accepted = true
              } else if (event.key === Qt.Key_Right && plain && input.caretAtEnd) {
                root.cycle(1)
                event.accepted = true
              } else if (event.key === Qt.Key_Left && plain && input.caretAtStart) {
                root.cycle(-1)
                event.accepted = true
              } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                root.submit()
                event.accepted = true
              }
            }
          }
        }

        Rectangle {
          width: parent.width
          height: Math.max(1, Style.space(1))
          color: root.foreground
          opacity: 0.16
        }

        Flow {
          width: parent.width
          spacing: Style.spacing.controlGap

          Repeater {
            model: root.spaces

            delegate: Rectangle {
              required property var modelData
              required property int index

              readonly property bool selected: index === root.selectedIndex
              readonly property bool isNew: String(modelData.id) === "new"

              radius: Style.cornerRadius
              implicitWidth: chipLabel.implicitWidth + Style.spacing.rowPaddingX * 2
              implicitHeight: Style.spacing.controlHeight
              color: selected ? Color.menu.selectedBackground : "transparent"
              border.width: selected ? Math.max(1, Style.space(1)) : 0
              border.color: Color.accent

              Text {
                id: chipLabel
                anchors.centerIn: parent
                text: parent.isNew
                  ? "+ " + root.label("newSpace", "new space")
                  : (modelData.number > 0 ? modelData.number + " " : "") + modelData.label
                color: parent.selected ? Color.menu.selectedText : root.foreground
                opacity: parent.selected ? 1 : 0.66
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }

              MouseArea {
                anchors.fill: parent
                onClicked: root.selectedIndex = index
              }
            }
          }
        }

        Text {
          width: parent.width
          text: root.label("hint", "Enter send · ←/→ or Tab switch space · Esc cancel")
          color: root.foreground
          opacity: 0.42
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }
    }
  }
}
