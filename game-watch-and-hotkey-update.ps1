$ErrorActionPreference = "Stop"

function Read-Source($path) {
  $full = Join-Path $PWD.Path $path
  if (-not (Test-Path $full)) { throw "Required file not found: $path" }
  return [IO.File]::ReadAllText($full).Replace("`r`n", "`n")
}

function Write-Source($path, $text) {
  $full = Join-Path $PWD.Path $path
  [IO.File]::WriteAllText($full, $text, (New-Object Text.UTF8Encoding($false)))
}

function Replace-Text($path, $old, $new) {
  $text = Read-Source $path
  $old = $old.Replace("`r`n", "`n")
  $new = $new.Replace("`r`n", "`n")
  if (-not $text.Contains($old)) {
    throw "Expected source text not found in ${path}: $old"
  }
  Write-Source $path $text.Replace($old, $new)
}

function Append-File($path, $text) {
  $full = Join-Path $PWD.Path $path
  [IO.File]::AppendAllText(
    $full,
    $text,
    (New-Object Text.UTF8Encoding($false))
  )
}

foreach ($path in @(
  "src\chat.html",
  "src\chat.js",
  "src\index.html",
  "src\main.js",
  "src\styles.css",
  "src-tauri\src\chat.rs",
  "src-tauri\src\lib.rs"
)) {
  if (-not (Test-Path (Join-Path $PWD.Path $path))) {
    throw "Required generated file not found: $path"
  }
}

$js = Read-Source "src\chat.js"
if ($js.Contains("GAME_WATCH_DRIFT_AND_ALT_S_V1")) {
  throw "The game-watch/hotkey update appears to have already run."
}

# Compare current captures with the last AI-analyzed frame, not the prior
# 15-second sample. This lets small changes accumulate until they are visible.
Replace-Text "src\chat.js" @'
  lastPixels: null,
  pendingObservation: null
'@ @'
  lastAnalyzedPixels: null,
  pendingPixels: null,
  pendingObservation: null
'@

Replace-Text "src\chat.js" @'
  screenWatch.lastPixels = null;
  screenWatch.pendingObservation = null;
'@ @'
  screenWatch.lastAnalyzedPixels = null;
  screenWatch.pendingPixels = null;
  screenWatch.pendingObservation = null;
'@

Replace-Text "src\chat.js" @'
    const changed = !screenWatch.lastPixels ||
      frameDifference(screenWatch.lastPixels, pixels) >= SCREEN_CHANGE_THRESHOLD;

    screenWatch.lastPixels = pixels;
    if (changed) screenWatch.pendingObservation = observation;
'@ @'
    const changed = !screenWatch.lastAnalyzedPixels ||
      frameDifference(screenWatch.lastAnalyzedPixels, pixels) >= SCREEN_CHANGE_THRESHOLD;

    if (changed) {
      screenWatch.pendingObservation = observation;
      screenWatch.pendingPixels = pixels;
    }
'@

Replace-Text "src\chat.js" @'
      const analysis = await analyzeSelectedObservation(pending);
      screenWatch.pendingObservation = null;
      recordAutonomousScreenAnalysis();
      queueProactiveGameComment(analysis, pending);
'@ @'
      const analysis = await analyzeSelectedObservation(pending);
      if (screenWatch.pendingPixels) {
        screenWatch.lastAnalyzedPixels = screenWatch.pendingPixels;
      }
      screenWatch.pendingPixels = null;
      screenWatch.pendingObservation = null;
      recordAutonomousScreenAnalysis();
      queueProactiveGameComment(analysis, pending);
'@

# Favor one of two outputs on a worthy event: a specific game question or a
# short observation. Never interrupt a conversation that isn't about the game.
Replace-Text "src-tauri\src\chat.rs" `
  'decide whether the change is genuinely worth a brief spontaneous remark.' `
  'Use a moderate bar: a clear new event, strategic choice, surprising outcome, funny moment, setback, or meaningful progress is enough. When it fits naturally, ask one concise game-specific question.'

Replace-Text "src-tauri\src\chat.rs" `
  'comment (one concise in-character line, at most' `
  'comment (prefer one concise, natural game-specific question when appropriate; a short observation is also fine; at most'

# Show which gate kept the watcher silent.
Replace-Text "src\chat.js" @'
  if (!screenWatch.active ||
      !$("proactive-game-comments-enabled").checked ||
      !analysis) {
    return;
  }
'@ @'
  const status = $("proactive-game-comments-status");
  if (!screenWatch.active) {
    status.textContent = "Turn on Watch screen to enable game comments.";
    return;
  }
  if (!$("proactive-game-comments-enabled").checked) {
    status.textContent = "Game comments are off.";
    return;
  }
  if (!analysis) {
    status.textContent = "Waiting for a screen analysis.";
    return;
  }
'@

Replace-Text "src\chat.js" `
  '  if (!delta && milestones.length === 0) return;' `
  @'
  if (!delta && milestones.length === 0) {
    status.textContent = "Latest screen check found no material change; staying quiet.";
    return;
  }
'@

Replace-Text "src\chat.js" `
  '  if (!proactiveCommentAllowedNow(characterId)) return;' `
  @'
  if (!proactiveCommentAllowedNow(characterId)) {
    status.textContent = "Game-comment cooldown or hourly cap is active.";
    return;
  }
'@

Replace-Text "src\chat.js" @'
  setTimeout(() => {
    void flushPendingProactiveGameComment();
  }, 0);
'@ @'
  status.textContent = "New game moment detected; checking the conversation topic…";
  setTimeout(() => {
    void flushPendingProactiveGameComment();
  }, 0);
'@

Replace-Text "src\chat.js" @'
    // If the user spoke, changed characters, or turned Watch off while this
    // request was in flight, discard it instead of interrupting the new topic.
    if (!message ||
        revisionAtStart !== proactiveConversationRevision ||
        busy ||
        $("message-input").value.trim() ||
        !screenWatch.active ||
        !$("proactive-game-comments-enabled").checked ||
        pending.characterId !== $("character-name").textContent.trim() ||
        proactiveAudioIsPlaying()) {
      return;
    }
'@ @'
    const status = $("proactive-game-comments-status");
    if (message === null) {
      status.textContent =
        "Stayed quiet: the conversation was not clearly about this game, or the moment did not call for a question.";
      return;
    }

    // If the user spoke, changed characters, or turned Watch off while this
    // request was in flight, discard it instead of interrupting the new topic.
    if (!message ||
        revisionAtStart !== proactiveConversationRevision ||
        busy ||
        $("message-input").value.trim() ||
        !screenWatch.active ||
        !$("proactive-game-comments-enabled").checked ||
        pending.characterId !== $("character-name").textContent.trim() ||
        proactiveAudioIsPlaying()) {
      status.textContent = "Comment canceled because chat activity changed.";
      return;
    }
'@

# Install the global Alt+S shortcut. Pressing toggles recording; the existing
# voice-input flow stops, transcribes, and submits when pressed again.
$lib = Read-Source "src-tauri\src\lib.rs"
if ($lib.Contains("VOICE_INPUT_ALT_S_HOTKEY_V1")) {
  throw "The Alt+S hotkey is already installed."
}

$hotkeySetup = @'
            // VOICE_INPUT_ALT_S_HOTKEY_V1
            {
                use tauri_plugin_global_shortcut::{
                    Code, GlobalShortcutExt, Modifiers, Shortcut, ShortcutState,
                };

                let voice_hotkey = Shortcut::new(
                    Some(Modifiers::ALT),
                    Code::KeyS,
                );
                let handler_hotkey = voice_hotkey.clone();
                let key_down = std::sync::Arc::new(std::sync::Mutex::new(false));
                let key_down_handler = key_down.clone();

                app.handle().plugin(
                    tauri_plugin_global_shortcut::Builder::new()
                        .with_handler(move |app_handle, registered, event| {
                            if registered != &handler_hotkey {
                                return;
                            }

                            let Ok(mut down) = key_down_handler.lock() else {
                                return;
                            };

                            match event.state() {
                                ShortcutState::Pressed => {
                                    if !*down {
                                        *down = true;
                                        let _ = app_handle.emit_to(
                                            "chat",
                                            "voice-input-hotkey-toggle",
                                            (),
                                        );
                                    }
                                }
                                ShortcutState::Released => {
                                    *down = false;
                                }
                            }
                        })
                        .build(),
                )?;

                if let Err(error) = app.global_shortcut().register(voice_hotkey) {
                    let _ = app.emit_to(
                        "chat",
                        "voice-input-hotkey-error",
                        error.to_string(),
                    );
                }
            }
'@

Replace-Text "src-tauri\src\lib.rs" `
  '            chat::open(app.handle());' `
  ("            chat::open(app.handle());`n" + $hotkeySetup)

# Add a visible REC indicator to Ember's always-on-top overlay.
Replace-Text "src\index.html" @'
      <img id="talk" alt="" hidden />
'@ @'
      <img id="talk" alt="" hidden />
      <div id="voice-recording-indicator" hidden>
        <span></span> REC
      </div>
'@

Append-File "src\styles.css" @'

#voice-recording-indicator {
  position: absolute;
  z-index: 10;
  top: 8px;
  left: 8px;
  display: flex;
  align-items: center;
  gap: 6px;
  padding: 5px 8px;
  border-radius: 999px;
  background: rgba(120, 24, 24, .94);
  color: white;
  font: 700 11px/1 "Segoe UI", sans-serif;
  letter-spacing: .08em;
  pointer-events: none;
}
#voice-recording-indicator[hidden] { display: none; }
#voice-recording-indicator span {
  width: 8px;
  height: 8px;
  border-radius: 50%;
  background: #ff4b4b;
}
'@

Replace-Text "src\chat.js" `
  'const { listen } = window.__TAURI__.event;' `
  @'
const { listen, emitTo } = window.__TAURI__.event;
'@

Replace-Text "src\chat.js" @'
function setVoiceInputStatus(text, show = true) {
  $("voice-input-status").textContent = text;
  $("voice-input-status").hidden = !show;
}
'@ @'
function setVoiceInputStatus(text, show = true) {
  $("voice-input-status").textContent = text;
  $("voice-input-status").hidden = !show;
  void emitTo("main", "voice-input-recording-state", {
    recording: voiceInputRecorder?.state === "recording"
  }).catch(() => {});
}
'@

Replace-Text "src\chat.js" @'
    voiceInputRecorder.start(250);
'@ @'
    voiceInputRecorder.start(250);
    void emitTo("main", "voice-input-recording-state", {
      recording: true
    }).catch(() => {});
'@

Replace-Text "src\chat.js" @'
  voiceInputCancelRequested = cancel;
  clearTimeout(window.voiceInputMaxDurationTimer);
'@ @'
  voiceInputCancelRequested = cancel;
  void emitTo("main", "voice-input-recording-state", {
    recording: false
  }).catch(() => {});
  clearTimeout(window.voiceInputMaxDurationTimer);
'@

Append-File "src\main.js" @'

await listen("voice-input-recording-state", (event) => {
  const indicator = document.getElementById("voice-recording-indicator");
  if (!indicator) return;
  indicator.hidden = !event.payload?.recording;
});

await listen("voice-input-hotkey-error", (event) => {
  console.warn("Alt+S could not be registered:", event.payload);
});
'@

Append-File "src\chat.js" @'

/* Global Alt+S toggles the existing record -> stop -> transcribe -> send flow. */
let voiceHotkeyStartPending = false;
let voiceHotkeyStopAfterStart = false;

async function toggleVoiceInputFromHotkey() {
  if (voiceInputRecorder?.state === "recording") {
    stopVoiceInputRecording(false);
    return;
  }

  if (voiceHotkeyStartPending) {
    voiceHotkeyStopAfterStart = true;
    return;
  }

  voiceHotkeyStartPending = true;
  voiceHotkeyStopAfterStart = false;
  try {
    await startVoiceInputRecording();
    if (voiceHotkeyStopAfterStart &&
        voiceInputRecorder?.state === "recording") {
      stopVoiceInputRecording(false);
    }
  } finally {
    voiceHotkeyStartPending = false;
    voiceHotkeyStopAfterStart = false;
  }
}

await listen("voice-input-hotkey-toggle", () => {
  void toggleVoiceInputFromHotkey();
});

await listen("voice-input-hotkey-error", (event) => {
  setVoiceInputStatus(
    `Alt+S is unavailable: ${String(event.payload || "shortcut registration failed")}`
  );
});
'@

Write-Host "Alt+S, cumulative screen-change detection, and chime diagnostics added."
