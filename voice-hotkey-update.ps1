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
  "src\chat.js",
  "src\index.html",
  "src\main.js",
  "src\styles.css",
  "src-tauri\src\lib.rs"
)) {
  if (-not (Test-Path (Join-Path $PWD.Path $path))) {
    throw "Required generated file not found: $path"
  }
}

$lib = Read-Source "src-tauri\src\lib.rs"
if ($lib.Contains("VOICE_INPUT_ALT_S_HOTKEY_V1")) {
  throw "The Alt+S hotkey update appears to have already run."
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
                                    // Ignore key repeat while Alt+S is held down.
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

# Add the recording indicator to Ember's always-on-top window.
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

# Send recording-state changes to the overlay so the indicator stays visible
# while the chat window is behind a game.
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
  setVoiceInputStatus(`Alt+S is unavailable: ${String(event.payload || "shortcut registration failed")}`);
});
'@

Write-Host "Global Alt+S push-to-talk and visible recording indicator added."
