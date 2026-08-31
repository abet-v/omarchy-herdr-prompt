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
//
// Nothing enters this file unbounded. The two helper reads have a byte cap and
// a deadline, every field they carry is re-checked here before it is shown,
// and the labels they produce are rendered as plain text.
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

  // Limits, kept in step with the ones in prompt.sh. The helper already caps
  // what it emits; these bound what this file is willing to accept from it, so
  // a helper wedged or replaced on the way here changes nothing on screen.
  readonly property int maxPayloadChars: 65536
  readonly property int maxSpaces: 64
  readonly property int maxLabelChars: 64
  readonly property int maxStringChars: 200
  readonly property int maxPromptChars: 4000
  readonly property int helperTimeoutMs: 6000

  readonly property var idPattern: /^[A-Za-z0-9_-]{1,64}$/
  readonly property var controlPattern: /[\x00-\x1f\x7f-\x9f]/g

  // Optional per-machine label overrides, so one install can speak a language
  // other than the English shipped here without forking the plugin. Read
  // through prompt.sh --strings rather than straight off the path: the helper
  // opens the file once and checks that same descriptor is a regular file the
  // user owns and small enough to read, which a path-based read cannot do.
  // Re-read on every open, so an edit lands on the next summon.
  property var strings: ({})

  // Named by prompt.sh from `omarchy default agent`. Kept across opens so the
  // placeholder does not flicker through the shipped default on every summon;
  // only the very first open of a session can show it.
  property string agentName: "Claude"

  function clean(value, limit) {
    if (typeof value !== "string") return ""
    return value.replace(root.controlPattern, " ").slice(0, limit)
  }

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
    if (typeof payload.fontFamily === "string")
      root.fontFamily = root.clean(payload.fontFamily, root.maxLabelChars)

    root.opened = true
    input.text = ""
    root.spaces = [root.newSpace]
    root.selectedIndex = 0
    spacesProcess.running = true
    stringsProcess.running = true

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

  // A helper reply is only ever read once it is known to be small enough; an
  // oversized one is dropped whole rather than parsed and truncated.
  function payload(raw) {
    var text = String(raw || "")
    if (text.length > root.maxPayloadChars) {
      console.warn("io.github.abet-v.herdr-prompt: helper reply over the size cap, ignored")
      return null
    }
    try {
      var parsed = JSON.parse(text)
      return (parsed && typeof parsed === "object") ? parsed : null
    } catch (e) {
      return null
    }
  }

  function applyStrings(raw) {
    var parsed = root.payload(raw)
    var next = ({})
    if (parsed) {
      var keys = Object.keys(parsed)
      for (var i = 0; i < keys.length && i < 64; i++) {
        var value = root.clean(parsed[keys[i]], root.maxStringChars)
        if (value.length > 0) next[keys[i]] = value
      }
    } else {
      console.warn("io.github.abet-v.herdr-prompt: could not read the label overrides")
    }
    root.strings = next
  }

  function applySpaces(raw) {
    var parsed = root.payload(raw)
    if (!parsed) {
      console.warn("io.github.abet-v.herdr-prompt: could not read the workspace list")
      root.spaces = [root.newSpace]
      root.selectedIndex = 0
      return
    }

    if (typeof parsed.agentName === "string") {
      var name = root.clean(parsed.agentName, 32)
      if (name.length > 0) root.agentName = name
    }

    var list = Array.isArray(parsed.spaces) ? parsed.spaces : []
    var next = []
    var focused = 0
    for (var i = 0; i < list.length && next.length < root.maxSpaces; i++) {
      var space = list[i]
      if (!space || typeof space !== "object") continue

      var id = String(space.id || "")
      if (!root.idPattern.test(id)) continue

      var number = Number(space.number)
      if (!isFinite(number) || number < 0 || number > 9999) number = 0

      if (space.focused === true) focused = next.length
      next.push({
        id: id,
        label: root.clean(space.label, root.maxLabelChars) || id,
        number: Math.floor(number),
        focused: space.focused === true
      })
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
    // The field already caps its own length; this is the check that decides
    // what reaches the helper's argv.
    if (text.length > root.maxPromptChars) text = text.slice(0, root.maxPromptChars)

    var target = root.spaces[root.selectedIndex]
    if (!target) return
    var id = String(target.id || "")
    if (id !== "new" && !root.idPattern.test(id)) return

    root.dismiss()
    Quickshell.execDetached([root.scriptPath, id, text])
  }

  function armDeadline() {
    if (spacesProcess.running || stringsProcess.running) {
      if (!helperDeadline.running) helperDeadline.restart()
    } else {
      helperDeadline.stop()
    }
  }

  Process {
    id: spacesProcess
    command: [root.scriptPath, "--spaces"]
    running: false

    onRunningChanged: root.armDeadline()

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applySpaces(text)
    }
  }

  Process {
    id: stringsProcess
    command: [root.scriptPath, "--strings"]
    running: false

    onRunningChanged: root.armDeadline()

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyStrings(text)
    }
  }

  // The helpers run under deadlines of their own, so this only fires if one is
  // wedged in a way its internal timeouts cannot see. The overlay stays usable
  // either way: it just keeps the row it already has.
  Timer {
    id: helperDeadline
    interval: root.helperTimeoutMs
    repeat: false
    onTriggered: {
      if (spacesProcess.running) spacesProcess.signal(15)
      if (stringsProcess.running) stringsProcess.signal(15)
    }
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
            textFormat: Text.PlainText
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
            // A prompt is a line, not a file: the field refuses more than the
            // helper is willing to take, so nothing is silently cut at send.
            maximumLength: root.maxPromptChars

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
                // A workspace label is text the user typed into Herdr: shown
                // as plain text, and already capped by the time it gets here.
                text: parent.isNew
                  ? "+ " + root.label("newSpace", "new space")
                  : (modelData.number > 0 ? modelData.number + " " : "") + modelData.label
                textFormat: Text.PlainText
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
          textFormat: Text.PlainText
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
