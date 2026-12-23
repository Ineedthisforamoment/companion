$ErrorActionPreference = "Stop"

function Replace-Text($path, $old, $new) {
  $full = Join-Path $PWD.Path $path
  $text = [IO.File]::ReadAllText($full).Replace("`r`n", "`n")
  $old = $old.Replace("`r`n", "`n")
  $new = $new.Replace("`r`n", "`n")

  if (-not $text.Contains($old)) {
    throw "Expected text not found in ${path}: $old"
  }

  [IO.File]::WriteAllText(
    $full,
    $text.Replace($old, $new),
    (New-Object Text.UTF8Encoding($false))
  )
}

function Append-File($path, $text) {
  $full = Join-Path $PWD.Path $path
  [IO.File]::AppendAllText(
    $full,
    $text,
    (New-Object Text.UTF8Encoding($false))
  )
}

# Allow the Tauri WebView to play audio from the preview Blob URL.
$configPath = Join-Path $PWD.Path "src-tauri\tauri.conf.json"
$configObject = Get-Content -Raw -Path $configPath | ConvertFrom-Json

if ($null -eq $configObject.app.security) {
  throw "The Tauri security settings are missing from src-tauri\tauri.conf.json."
}

$csp = [string]$configObject.app.security.csp

if ([string]::IsNullOrWhiteSpace($csp)) {
  $csp = "default-src 'self'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; connect-src 'self' ipc: http://ipc.localhost"
}

$directives = @(
  $csp -split ";" |
    ForEach-Object { $_.Trim() } |
    Where-Object { $_ }
)

$mediaIndex = -1
for ($i = 0; $i -lt $directives.Count; $i++) {
  if ($directives[$i] -match "^media-src(\s|$)") {
    $mediaIndex = $i
    break
  }
}

if ($mediaIndex -ge 0) {
  $existingSources = $directives[$mediaIndex] -replace "^media-src\s*", ""
  $sources = @($existingSources -split "\s+" | Where-Object { $_ })

  foreach ($requiredSource in @("'self'", "blob:", "data:")) {
    if ($sources -notcontains $requiredSource) {
      $sources += $requiredSource
    }
  }

  $directives[$mediaIndex] = "media-src " + ($sources -join " ")
} else {
  $directives += "media-src 'self' blob: data:"
}

$configObject.app.security.csp = $directives -join "; "

[IO.File]::WriteAllText(
  $configPath,
  ($configObject | ConvertTo-Json -Depth 100),
  (New-Object Text.UTF8Encoding($false))
)

# Replace ElevenLabs Turbo with the regular, higher-quality ElevenLabs v4.
# Keep the model's saved voice selection when upgrading from Turbo.
foreach ($path in @("src\chat.html", "src\chat.js", "src-tauri\src\chat.rs")) {
  $full = Join-Path $PWD.Path $path
  $text = [IO.File]::ReadAllText($full).Replace("`r`n", "`n")
  $oldModelId = "elevenlabs-tts-v4-turbo"
  $newModelId = "elevenlabs-tts-v4"

  if (-not $text.Contains($oldModelId)) {
    throw "Expected ElevenLabs Turbo model ID not found in ${path}."
  }

  [IO.File]::WriteAllText(
    $full,
    $text.Replace($oldModelId, $newModelId),
    (New-Object Text.UTF8Encoding($false))
  )
}

Replace-Text "src\chat.html" `
  'ElevenLabs TTS v4 Turbo — Anonymized · high quality' `
  'ElevenLabs TTS v4 — Anonymized · high quality · $92/M characters'

$oldSavedModelCheck = @'
  if (VOICE_CATALOG[savedModel]) {
    $("voice-model").value = savedModel;
  }
'@

$newSavedModelCheck = @'
  if (savedModel === "elevenlabs-tts-v4-turbo") {
    savedModel = "elevenlabs-tts-v4";
  }

  if (VOICE_CATALOG[savedModel]) {
    $("voice-model").value = savedModel;
  }
'@

Replace-Text "src\chat.js" $oldSavedModelCheck $newSavedModelCheck

# Add a persistent app-wide speech-volume control.
$oldSpeedBlock = @'
      <label for="voice-speed">Speaking speed <output id="voice-speed-value">1.00×</output></label>
      <input id="voice-speed" type="range" min="0.85" max="1.15" step="0.05" value="1.00" />

      <label for="voice-sample">Audition text</label>
'@

$newSpeedBlock = @'
      <label for="voice-speed">Speaking speed <output id="voice-speed-value">1.00×</output></label>
      <input id="voice-speed" type="range" min="0.85" max="1.15" step="0.05" value="1.00" />

      <label for="voice-volume">App speech volume <output id="voice-volume-value">80%</output></label>
      <input id="voice-volume" type="range" min="0" max="100" step="5" value="80" />

      <label for="voice-sample">Audition text</label>
'@

Replace-Text "src\chat.html" $oldSpeedBlock $newSpeedBlock

Append-File "src\chat.css" @'

#voice-volume { width: 100%; }
#voice-volume-value { float: right; color: #c0aca0; }
'@

Replace-Text "src\chat.js" `
  'const VOICE_SPEED_STORAGE_KEY = "companion.voiceSpeed";' `
  @'
const VOICE_SPEED_STORAGE_KEY = "companion.voiceSpeed";
const VOICE_VOLUME_STORAGE_KEY = "companion.voiceVolume";
'@

Replace-Text "src\chat.js" `
  '    localStorage.setItem(VOICE_SPEED_STORAGE_KEY, $("voice-speed").value);' `
  @'
    localStorage.setItem(VOICE_SPEED_STORAGE_KEY, $("voice-speed").value);
    localStorage.setItem(VOICE_VOLUME_STORAGE_KEY, $("voice-volume").value);
'@

Replace-Text "src\chat.js" `
  '  let savedSpeed = "";' `
  @'
  let savedSpeed = "";
  let savedVolume = "";
'@

Replace-Text "src\chat.js" `
  '    savedSpeed = localStorage.getItem(VOICE_SPEED_STORAGE_KEY) || "";' `
  @'
    savedSpeed = localStorage.getItem(VOICE_SPEED_STORAGE_KEY) || "";
    savedVolume = localStorage.getItem(VOICE_VOLUME_STORAGE_KEY) || "";
'@

Replace-Text "src\chat.js" `
  '  $("voice-speed").value = savedSpeed || "1.00";' `
  @'
  $("voice-speed").value = savedSpeed || "1.00";
  $("voice-volume").value = savedVolume || "80";
'@

$oldSpeedListener = @'
  $("voice-speed").addEventListener("input", () => {
    $("voice-speed-value").textContent = `${Number($("voice-speed").value).toFixed(2)}×`;
    saveVoiceSettings();
  });
'@

$newSpeedListener = @'
  $("voice-speed").addEventListener("input", () => {
    $("voice-speed-value").textContent = `${Number($("voice-speed").value).toFixed(2)}×`;
    saveVoiceSettings();
  });

  $("voice-volume").addEventListener("input", () => {
    const volume = Number($("voice-volume").value);
    $("voice-volume-value").textContent = `${volume}%`;
    $("voice-audio").volume = volume / 100;
    saveVoiceSettings();
  });
'@

Replace-Text "src\chat.js" $oldSpeedListener $newSpeedListener

Replace-Text "src\chat.js" `
  '$("voice-speed-value").textContent = `${Number($("voice-speed").value).toFixed(2)}×`;' `
  @'
$("voice-speed-value").textContent = `${Number($("voice-speed").value).toFixed(2)}×`;
  $("voice-volume-value").textContent = `${Number($("voice-volume").value)}%`;
'@

Replace-Text "src\chat.js" `
  '      audio.src = window.voicePreviewObjectUrl;' `
  @'
      audio.src = window.voicePreviewObjectUrl;
      audio.volume = Number($("voice-volume").value) / 100;
'@

# Position Ember on the left and the chat window on the right, as one group.
Replace-Text "src-tauri\src\chat.rs" @'
use tauri::{
    AppHandle, Emitter, Manager, State, WebviewUrl, WebviewWindowBuilder, WindowEvent,
};
'@ @'
use tauri::{
    AppHandle, Emitter, Manager, PhysicalPosition, State, WebviewUrl, WebviewWindowBuilder, WindowEvent,
};
'@

$oldCreateMarker = @'
pub fn create(app: &AppHandle) -> tauri::Result<()> {
'@

$newCreateMarker = @'
fn position_chat_beside_companion(app: &AppHandle, chat: &tauri::WebviewWindow) {
    let Some(main) = app.get_webview_window("main") else {
        return;
    };

    let (Ok(main_position), Ok(main_size), Ok(chat_size)) = (
        main.outer_position(),
        main.outer_size(),
        chat.outer_size(),
    ) else {
        return;
    };

    let monitor = main
        .current_monitor()
        .ok()
        .flatten()
        .or_else(|| chat.current_monitor().ok().flatten())
        .or_else(|| app.primary_monitor().ok().flatten());

    let Some(monitor) = monitor else {
        return;
    };

    let monitor_position = monitor.position();
    let monitor_size = monitor.size();
    let gap = 14;
    let margin = 24;
    let group_width = main_size.width as i32 + gap + chat_size.width as i32;
    let monitor_right = monitor_position.x + monitor_size.width as i32;

    let main_x = (monitor_right - margin - group_width).max(monitor_position.x);
    let chat_x = main_x + main_size.width as i32 + gap;
    let bottom = main_position.y + main_size.height as i32;
    let chat_y = (bottom - chat_size.height as i32).max(monitor_position.y);

    let _ = main.set_position(PhysicalPosition::new(main_x, main_position.y));
    let _ = chat.set_position(PhysicalPosition::new(chat_x, chat_y));
}

pub fn create(app: &AppHandle) -> tauri::Result<()> {
'@

Replace-Text "src-tauri\src\chat.rs" $oldCreateMarker $newCreateMarker

# Add Seraphina to the ElevenLabs v4 voice selector and server allowlist.
$oldElevenVoices = @'
    voices: ["Aria", "Roger", "Sarah", "Laura", "Charlie", "George", "Callum", "River", "Liam", "Charlotte", "Alice", "Matilda", "Will", "Jessica", "Eric", "Chris", "Brian", "Daniel", "Lily", "Bill"]
'@

$newElevenVoices = @'
    voices: ["Aria", "Roger", "Sarah", "Laura", "Charlie", "George", "Callum", "River", "Liam", "Charlotte", "Alice", "Matilda", "Will", "Jessica", "Eric", "Chris", "Brian", "Daniel", "Lily", "Bill", "mJiaxdei54CMciYXeCtS"],
    voiceLabels: { "mJiaxdei54CMciYXeCtS": "Seraphina" }
'@

Replace-Text "src\chat.js" $oldElevenVoices $newElevenVoices
Replace-Text "src\chat.js" `
  '    option.textContent = voice;' `
  '    option.textContent = config.voiceLabels?.[voice] || voice;'
Replace-Text "src-tauri\src\chat.rs" `
  '            "Lily", "Bill",' `
  '            "Lily", "Bill", "mJiaxdei54CMciYXeCtS",'

# Add a persistent automatic-speech control.
$oldPrivacyNote = @'
      <p class="voice-cost-note">Costs are per character. Anonymized providers may retain anonymized text. Only the audition text is sent for this preview.</p>
'@

$newPrivacyNote = @'
      <p class="voice-cost-note">Costs are per character. Anonymized providers may retain anonymized text. The selected model and voice are also used for live replies.</p>
      <label class="voice-reply-setting"><input id="voice-replies-enabled" type="checkbox" checked /> Speak Ember's replies automatically</label>
'@

Replace-Text "src\chat.html" $oldPrivacyNote $newPrivacyNote

$oldStopButton = @'
      <button id="stop" class="secondary" type="button" hidden>Stop</button>
'@

$newStopButton = @'
      <button id="stop" class="secondary" type="button" hidden>Stop</button>
      <button id="voice-stop-reply" class="secondary" type="button" hidden>Stop voice</button>
'@

Replace-Text "src\chat.html" $oldStopButton $newStopButton

$oldBodyEnd = @'
  </body>
'@

$newBodyEnd = @'
    <p id="live-voice-status" aria-live="polite" hidden></p>
    <audio id="voice-reply-audio" controls hidden></audio>
  </body>
'@

Replace-Text "src\chat.html" $oldBodyEnd $newBodyEnd

Append-File "src\chat.css" @'

.voice-reply-setting { display: flex; align-items: center; gap: 7px; }
#live-voice-status { margin: 0 14px 6px; color: #c0aca0; font-size: 11px; }
#voice-reply-audio { width: calc(100% - 28px); margin: 4px 14px 8px; }
'@

# Pass spoken mode to Ember so replies stay speech-friendly when enabled.
$oldSendSignature = @'
pub async fn send_message(
    text: String,
    request_id: String,
    app: AppHandle,
'@

$newSendSignature = @'
pub async fn send_message(
    text: String,
    request_id: String,
    voice_mode: bool,
    app: AppHandle,
'@

Replace-Text "src-tauri\src\chat.rs" $oldSendSignature $newSendSignature

$oldSystemBlock = @'
    let mut messages = vec![json!({
        "role": "system",
        "content": system_prompt(&app, &info)
    })];
'@

$newSystemBlock = @'
    let mut system_content = system_prompt(&app, &info);
    if voice_mode {
        system_content.push_str(
            "\n\nSpoken mode is enabled. Usually answer in one to three natural sentences, \
             around 60 words or fewer unless the user asks for detail. Avoid filler, repetition, \
             long preambles, and stage directions. Use conversational phrasing and punctuation."
        );
    }

    let mut messages = vec![json!({
        "role": "system",
        "content": system_content
    })];
'@

Replace-Text "src-tauri\src\chat.rs" $oldSystemBlock $newSystemBlock

Replace-Text "src\chat.js" `
  '  const result = await invoke("send_message", { text: draft, requestId: thisRequest });' `
  '  const result = await invoke("send_message", { text: draft, requestId: thisRequest, voiceMode: $("voice-replies-enabled").checked });'

Replace-Text "src\chat.js" `
  '  if (!text || busy) return;' `
  '  if (!text || busy) return;`n  stopLiveSpeech();'

Replace-Text "src\chat.js" `
  '    finishBubble(assistantBubble, result);' `
  '    finishBubble(assistantBubble, result);`n    if ($("voice-replies-enabled").checked) void speakEmberReply(result.content);'

Append-File "src\chat.js" @'

const VOICE_REPLIES_ENABLED_KEY = "companion.voiceRepliesEnabled";
let liveSpeechGeneration = 0;
let liveSpeechObjectUrl = "";

function stopLiveSpeech() {
  liveSpeechGeneration += 1;

  const audio = $("voice-reply-audio");
  audio.pause();
  audio.removeAttribute("src");
  audio.load();

  if (liveSpeechObjectUrl) {
    URL.revokeObjectURL(liveSpeechObjectUrl);
    liveSpeechObjectUrl = "";
  }

  audio.hidden = true;
  $("voice-stop-reply").hidden = true;
}

function initializeLiveVoiceReplies() {
  let savedSetting = null;
  try {
    savedSetting = localStorage.getItem(VOICE_REPLIES_ENABLED_KEY);
  } catch {}

  $("voice-replies-enabled").checked =
    savedSetting === null ? true : savedSetting === "true";

  $("voice-replies-enabled").addEventListener("change", () => {
    try {
      localStorage.setItem(
        VOICE_REPLIES_ENABLED_KEY,
        String($("voice-replies-enabled").checked)
      );
    } catch {}

    if (!$("voice-replies-enabled").checked) stopLiveSpeech();
  });

  $("voice-stop-reply").addEventListener("click", stopLiveSpeech);

  $("voice-reply-audio").addEventListener("ended", () => {
    $("voice-stop-reply").hidden = true;
    $("live-voice-status").textContent = "Ember finished speaking.";
  });

  $("voice-reply-audio").addEventListener("error", () => {
    const code = $("voice-reply-audio").error?.code || "unknown";
    $("live-voice-status").textContent = `Audio playback failed (media error ${code}).`;
  });
}

async function speakEmberReply(text) {
  if (!$("voice-replies-enabled").checked) return;

  stopLiveSpeech();
  const generation = liveSpeechGeneration;
  const spokenText = String(text || "").trim();

  if (!spokenText || spokenText.length > 4096) {
    $("live-voice-status").hidden = false;
    $("live-voice-status").textContent =
      "This reply is too long for one speech request; the text reply is still available.";
    return;
  }

  const modelId = $("voice-model").value;
  const voice = $("voice-id").value;
  const speed = Number($("voice-speed").value);
  const volume = Number($("voice-volume").value) / 100;

  $("voice-stop-reply").hidden = false;
  $("live-voice-status").hidden = false;
  $("live-voice-status").textContent =
    `Preparing speech with the selected model (${modelId})…`;

  try {
    const audioDataUrl = await invoke("generate_voice_preview", {
      modelId,
      voice,
      text: spokenText,
      speed
    });

    if (generation !== liveSpeechGeneration || !$("voice-replies-enabled").checked) return;

    const comma = audioDataUrl.indexOf(",");
    if (comma < 0) throw new Error("The speech response was not a valid audio data URL.");

    const metadata = audioDataUrl.slice(0, comma);
    const mimeType = metadata.slice(5).split(";")[0] || "audio/wav";
    const binary = atob(audioDataUrl.slice(comma + 1));
    const bytes = new Uint8Array(binary.length);

    for (let i = 0; i < binary.length; i++) {
      bytes[i] = binary.charCodeAt(i);
    }

    const blob = new Blob([bytes], { type: mimeType });
    if (!blob.size) throw new Error("The speech model returned an empty audio file.");

    liveSpeechObjectUrl = URL.createObjectURL(blob);

    const audio = $("voice-reply-audio");
    audio.src = liveSpeechObjectUrl;
    audio.volume = volume;
    audio.hidden = false;
    $("live-voice-status").textContent =
      "Speech is ready. If it does not start automatically, press Play below.";

    try {
      await audio.play();
    } catch {
      $("live-voice-status").textContent =
        "Speech is ready. Press Play below to listen.";
    }
  } catch (error) {
    if (generation === liveSpeechGeneration) {
      $("live-voice-status").textContent = String(error?.message ?? error);
      $("voice-stop-reply").hidden = true;
    }
  }
}

initializeLiveVoiceReplies();
'@

# --- Live reply timing, thinking banner, and persistent Mute toggle ---

# Fix the earlier literal `n replacements in the generated JavaScript.
$badGuard = @'
  if (!text || busy) return;`n  stopLiveSpeech();
'@
$goodGuard = @'
  if (!text || busy) return;
  stopLiveSpeech();
'@
Replace-Text "src\chat.js" $badGuard $goodGuard

$badReplyHook = @'
    finishBubble(assistantBubble, result);`n    if ($("voice-replies-enabled").checked) void speakEmberReply(result.content);
'@
$goodReplyHook = @'
    await presentLiveReply(result, assistantBubble);
'@
Replace-Text "src\chat.js" $badReplyHook $goodReplyHook

# Add a persistent Mute button beside Voice audition.
$oldVoiceButton = @'
        <button id="voice-open" class="secondary" type="button">Voice audition</button>
'@
$newVoiceButton = @'
        <button id="voice-open" class="secondary" type="button">Voice audition</button>
        <button id="mute-toggle" class="secondary" type="button" aria-pressed="false">Mute</button>
'@
Replace-Text "src\chat.html" $oldVoiceButton $newVoiceButton

# Keep the existing saved speech preference internally, but replace its
# settings checkbox with the visible Mute button.
$oldSpeechCheckbox = @'
      <label class="voice-reply-setting"><input id="voice-replies-enabled" type="checkbox" checked /> Speak Ember's replies automatically</label>
'@
$newSpeechCheckbox = @'
      <input id="voice-replies-enabled" type="checkbox" checked hidden aria-hidden="true" />
'@
Replace-Text "src\chat.html" $oldSpeechCheckbox $newSpeechCheckbox

# Add the animated thinking banner directly above the composer.
$oldComposer = @'
    <form id="composer">
'@
$newComposer = @'
    <div id="thinking-banner" hidden role="status" aria-live="polite">
      <span id="thinking-label">Ember is thinking</span>
      <span class="thinking-dots" aria-hidden="true"><span></span><span></span><span></span></span>
    </div>
    <form id="composer">
'@
Replace-Text "src\chat.html" $oldComposer $newComposer

Append-File "src\chat.css" @'

#thinking-banner {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 8px;
  min-height: 27px;
  padding: 3px 12px;
  color: var(--muted);
  font-size: 12px;
}
.thinking-dots { display: inline-flex; align-items: center; gap: 4px; }
.thinking-dots span {
  width: 5px;
  height: 5px;
  border-radius: 50%;
  background: #d5a18d;
  animation: thinking-wave 1s ease-in-out infinite;
}
.thinking-dots span:nth-child(2) { animation-delay: .15s; }
.thinking-dots span:nth-child(3) { animation-delay: .3s; }
@keyframes thinking-wave {
  0%, 60%, 100% { transform: translateY(0); opacity: .45; }
  30% { transform: translateY(-5px); opacity: 1; }
}
button.secondary.muted {
  background: #8b3e36;
  border: 1px solid #d18375;
}
'@

# Keep streamed reply chunks hidden while Ember is thinking and her voice
# is being generated. The completed reply will be typed after audio is ready.
$oldDeltaHandler = @'
await listen("chat-delta", (event) => {
  if (!requestId || event.payload?.requestId !== requestId || !activeBubble) return;
  const wasNear = nearBottom();
  const current = activeBubble.body.textContent === "Thinking…" ? "" : activeBubble.body.textContent;
  activeBubble.body.textContent = current + (event.payload.delta || "");
  scrollIfFollowing(wasNear);
});
'@
$newDeltaHandler = @'
await listen("chat-delta", (event) => {
  if (!requestId || event.payload?.requestId !== requestId) return;
  $("thinking-banner").hidden = false;
});
'@
Replace-Text "src\chat.js" $oldDeltaHandler $newDeltaHandler

# Show the thinking banner as soon as a new message is submitted.
$oldBusyStart = @'
  activeBubble = assistantBubble;
  setBusy(true);
'@
$newBusyStart = @'
  activeBubble = assistantBubble;
  setBusy(true);
  $("thinking-label").textContent = "Ember is thinking";
  $("thinking-banner").hidden = false;
'@
Replace-Text "src\chat.js" $oldBusyStart $newBusyStart

# Cancel any in-progress speech generation when audio is stopped or muted.
# Also stop both the live-reply player and the audition player.
$oldStopFunction = @'
function stopLiveSpeech() {
  liveSpeechGeneration += 1;

  const audio = $("voice-reply-audio");
  audio.pause();
  audio.removeAttribute("src");
  audio.load();

  if (liveSpeechObjectUrl) {
    URL.revokeObjectURL(liveSpeechObjectUrl);
    liveSpeechObjectUrl = "";
  }

  audio.hidden = true;
  $("voice-stop-reply").hidden = true;
}
'@
$newStopFunction = @'
function stopLiveSpeech() {
  liveSpeechGeneration += 1;

  for (const audio of document.querySelectorAll("audio")) {
    audio.pause();
    try { audio.currentTime = 0; } catch {}
    audio.removeAttribute("src");
    audio.load();
  }

  if (liveSpeechObjectUrl) {
    URL.revokeObjectURL(liveSpeechObjectUrl);
    liveSpeechObjectUrl = "";
  }

  if (window.voicePreviewObjectUrl) {
    URL.revokeObjectURL(window.voicePreviewObjectUrl);
    window.voicePreviewObjectUrl = "";
  }

  $("voice-reply-audio").hidden = true;
  $("voice-audio").hidden = true;
  $("voice-stop-reply").hidden = true;

  if (pendingReplyTypingStart) {
    const startTyping = pendingReplyTypingStart;
    pendingReplyTypingStart = null;
    startTyping();
  }

  void invoke("cancel_voice_generation").catch(() => {});
}
'@
Replace-Text "src\chat.js" $oldStopFunction $newStopFunction

# Register and manage a cancellable TTS generation state in Tauri.
Replace-Text "src-tauri\src\chat.rs" `
  '    sync::{Arc, Mutex},' `
  '    sync::{atomic::{AtomicU64, Ordering}, Arc, Mutex},'

$oldVoiceCommand = @'
#[tauri::command]
pub async fn generate_voice_preview(
    model_id: String,
    voice: String,
    text: String,
    speed: f64,
) -> Result<String, String> {
'@
$newVoiceCommand = @'
async fn generate_voice_preview_inner(
    model_id: String,
    voice: String,
    text: String,
    speed: f64,
) -> Result<String, String> {
'@
Replace-Text "src-tauri\src\chat.rs" $oldVoiceCommand $newVoiceCommand

Replace-Text "src-tauri\src\lib.rs" `
  '.manage(chat::PreferencesState::default())' `
  '.manage(chat::PreferencesState::default()).manage(chat::VoiceGenerationState::default())'

Replace-Text "src-tauri\src\lib.rs" `
  '            chat::generate_voice_preview,' `
  '            chat::generate_voice_preview,`n            chat::cancel_voice_generation,'

Append-File "src-tauri\src\chat.rs" @'

#[derive(Default)]
pub struct VoiceGenerationState(Mutex<Option<(u64, CancellationToken)>>);

static NEXT_VOICE_GENERATION_ID: AtomicU64 = AtomicU64::new(1);

#[tauri::command]
pub async fn generate_voice_preview(
    model_id: String,
    voice: String,
    text: String,
    speed: f64,
    state: State<'_, VoiceGenerationState>,
) -> Result<String, String> {
    let generation_id = NEXT_VOICE_GENERATION_ID.fetch_add(1, Ordering::Relaxed);
    let cancel = CancellationToken::new();

    {
        let mut active = state.0.lock().unwrap();
        if let Some((_, previous)) = active.take() {
            previous.cancel();
        }
        *active = Some((generation_id, cancel.clone()));
    }

    let result = tokio::select! {
        _ = cancel.cancelled() => Err("Speech generation was cancelled.".to_string()),
        result = generate_voice_preview_inner(model_id, voice, text, speed) => result,
    };

    {
        let mut active = state.0.lock().unwrap();
        if active.as_ref().map(|(id, _)| *id) == Some(generation_id) {
            *active = None;
        }
    }

    result
}

#[tauri::command]
pub fn cancel_voice_generation(state: State<'_, VoiceGenerationState>) {
    if let Some((_, token)) = state.0.lock().unwrap().as_ref() {
        token.cancel();
    }
}
'@

Append-File "src\chat.js" @'

let pendingReplyTypingStart = null;
const pendingMuteResolvers = new Set();

async function animateReplyText(message, bubbleRef, audioDurationSeconds = 0) {
  const text = String(message.content || "");
  const characters = Array.from(text);
  const startedAt = performance.now();
  const totalMs = audioDurationSeconds > 0
    ? Math.max(700, audioDurationSeconds * 1000)
    : Math.max(700, characters.length * 20);

  bubbleRef.body.textContent = "";
  $("thinking-banner").hidden = true;

  for (let i = 0; i < characters.length; i++) {
    const wasNear = nearBottom();
    bubbleRef.body.textContent += characters[i];
    scrollIfFollowing(wasNear);

    const targetTime = startedAt + totalMs * (i + 1) / characters.length;
    const delay = Math.max(0, targetTime - performance.now());
    if (delay > 0) {
      await new Promise(resolve => setTimeout(resolve, delay));
    }
  }

  finishBubble(bubbleRef, message);
}

async function presentLiveReply(message, bubbleRef) {
  stopLiveSpeech();
  const generation = liveSpeechGeneration;

  if (!$("voice-replies-enabled").checked) {
    $("live-voice-status").hidden = true;
    await animateReplyText(message, bubbleRef);
    return;
  }

  $("thinking-label").textContent = "Preparing Ember's voice";
  $("thinking-banner").hidden = false;
  $("live-voice-status").hidden = false;
  $("live-voice-status").textContent = "Generating speech with the selected voice…";

  let resolveMute;
  const mutedPromise = new Promise(resolve => {
    resolveMute = () => resolve(null);
    pendingMuteResolvers.add(resolveMute);
  });

  let audioDataUrl;
  try {
    audioDataUrl = await Promise.race([
      invoke("generate_voice_preview", {
        modelId: $("voice-model").value,
        voice: $("voice-id").value,
        text: String(message.content || "").trim(),
        speed: Number($("voice-speed").value)
      }),
      mutedPromise
    ]);
  } catch (error) {
    if (generation === liveSpeechGeneration && $("voice-replies-enabled").checked) {
      $("live-voice-status").textContent =
        `Voice unavailable; showing the text reply. ${String(error?.message ?? error)}`;
    }
    await animateReplyText(message, bubbleRef);
    return;
  } finally {
    if (resolveMute) pendingMuteResolvers.delete(resolveMute);
  }

  if (!audioDataUrl || generation !== liveSpeechGeneration ||
      !$("voice-replies-enabled").checked) {
    $("live-voice-status").hidden = true;
    await animateReplyText(message, bubbleRef);
    return;
  }

  try {
    const comma = audioDataUrl.indexOf(",");
    if (comma < 0) throw new Error("The speech response was not a valid audio file.");

    const mimeType = audioDataUrl.slice(5, comma).split(";")[0] || "audio/wav";
    const binary = atob(audioDataUrl.slice(comma + 1));
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);

    const blob = new Blob([bytes], { type: mimeType });
    if (!blob.size) throw new Error("The speech model returned an empty audio file.");

    liveSpeechObjectUrl = URL.createObjectURL(blob);
    const audio = $("voice-reply-audio");
    audio.src = liveSpeechObjectUrl;
    audio.volume = Number($("voice-volume").value) / 100;
    audio.hidden = false;
    audio.load();

    $("voice-stop-reply").hidden = false;
    $("live-voice-status").textContent = "Ember is speaking.";

    await new Promise(resolve => {
      let started = false;

      const startTyping = () => {
        if (started) return;
        started = true;
        audio.removeEventListener("playing", startTyping);
        if (pendingReplyTypingStart === startTyping) {
          pendingReplyTypingStart = null;
        }

        const duration = Number.isFinite(audio.duration) ? audio.duration : 0;
        $("thinking-banner").hidden = true;
        animateReplyText(message, bubbleRef, duration).then(resolve, resolve);
      };

      pendingReplyTypingStart = startTyping;
      audio.addEventListener("playing", startTyping, { once: true });

      try {
        const playback = audio.play();
        if (playback && typeof playback.then === "function") {
          playback.then(startTyping).catch(() => {
            $("live-voice-status").textContent =
              "Audio is ready; text is appearing while you can use the player controls.";
            startTyping();
          });
        }
      } catch {
        $("live-voice-status").textContent =
          "Audio is ready; text is appearing while you can use the player controls.";
        startTyping();
      }
    });
  } catch (error) {
    $("live-voice-status").textContent =
      `Voice unavailable; showing the text reply. ${String(error?.message ?? error)}`;
    await animateReplyText(message, bubbleRef);
  }
}

function initializeMuteToggle() {
  const button = $("mute-toggle");
  const enabledSetting = $("voice-replies-enabled");

  const updateButton = () => {
    const muted = !enabledSetting.checked;
    button.setAttribute("aria-pressed", String(muted));
    button.classList.toggle("muted", muted);
    button.title = muted ? "Speech is muted" : "Mute Ember's speech";
  };

  button.addEventListener("click", () => {
    enabledSetting.checked = !enabledSetting.checked;
    const muted = !enabledSetting.checked;

    try {
      localStorage.setItem(VOICE_REPLIES_ENABLED_KEY, String(enabledSetting.checked));
    } catch {}

    updateButton();

    if (muted) {
      for (const resolve of Array.from(pendingMuteResolvers)) resolve(null);
      stopLiveSpeech();
    }
  });

  updateButton();
}

initializeMuteToggle();
'@

$oldThinkingLabel = @'
  $("thinking-label").textContent = "Preparing Ember's voice";
'@
$newThinkingLabel = @'
  $("thinking-label").textContent = "Ember is thinking...";
'@
Replace-Text "src\chat.js" $oldThinkingLabel $newThinkingLabel

$oldTypingStart = @'
  bubbleRef.body.textContent = "";
  $("thinking-banner").hidden = true;
'@
$newTypingStart = @'
  bubbleRef.body.textContent = "";
  bubbleRef.outer.classList.remove("pending");
  $("thinking-banner").hidden = true;
'@
Replace-Text "src\chat.js" $oldTypingStart $newTypingStart

Append-File "src\chat.css" @'

.message.assistant.pending { display: none !important; }
'@

# Correct the literal backtick-n inserted into the Tauri handler list.
$badHandlerLine = @'
            chat::generate_voice_preview,`n            chat::cancel_voice_generation,
'@
$goodHandlerLines = @'
            chat::generate_voice_preview,
            chat::cancel_voice_generation,
'@
Replace-Text "src-tauri\src\lib.rs" $badHandlerLine $goodHandlerLines

$oldElevenLabsHelperSignature = @'
    voice: &str,
    text: &str,
    speed: f64,
) -> Result<(Vec<u8>, String), String> {
'@
$newElevenLabsHelperSignature = @'
    voice: &str,
    text: &str,
    _speed: f64,
) -> Result<(Vec<u8>, String), String> {
'@
Replace-Text "src-tauri\src\chat.rs" $oldElevenLabsHelperSignature $newElevenLabsHelperSignature

$oldElevenLabsQueuePayload = @'
            "prompt": text,
            "voice": voice,
            "speed": speed
'@
$newElevenLabsQueuePayload = @'
            "prompt": text,
            "voice": voice
'@
Replace-Text "src-tauri\src\chat.rs" $oldElevenLabsQueuePayload $newElevenLabsQueuePayload

$oldElevenLabsQueueError = @'
    if !queue_status.is_success() {
        return Err(format!("ElevenLabs audition failed (HTTP {}).", queue_status));
    }
'@
$newElevenLabsQueueError = @'
    if !queue_status.is_success() {
        let error_body = queue_response.text().await.unwrap_or_default();
        return Err(format!(
            "ElevenLabs audition failed (HTTP {queue_status}): {error_body}"
        ));
    }
'@
Replace-Text "src-tauri\src\chat.rs" $oldElevenLabsQueueError $newElevenLabsQueueError

# ElevenLabs v4 has no server-side speed parameter; apply the slider
# to playback for ElevenLabs only, without double-speeding other models.
$oldAuditionVolumeLine = @'
      audio.volume = Number($("voice-volume").value) / 100;
'@
$newAuditionVolumeLine = @'
      audio.volume = Number($("voice-volume").value) / 100;
      audio.playbackRate = $("voice-model").value === "elevenlabs-tts-v4"
        ? Number($("voice-speed").value)
        : 1;
'@
Replace-Text "src\chat.js" $oldAuditionVolumeLine $newAuditionVolumeLine

$oldLiveReplyVolume = @'
    audio.volume = Number($("voice-volume").value) / 100;
'@
$newLiveReplyVolume = @'
    audio.volume = Number($("voice-volume").value) / 100;
    audio.playbackRate = $("voice-model").value === "elevenlabs-tts-v4"
      ? Number($("voice-speed").value)
      : 1;
'@
Replace-Text "src\chat.js" $oldLiveReplyVolume $newLiveReplyVolume

# Open the chat window automatically when Ember starts.
$oldCreateChat = @'
            chat::create(app.handle())?;
'@
$newCreateChat = @'
            chat::create(app.handle())?;
            chat::open(app.handle());
'@
Replace-Text "src-tauri\src\lib.rs" $oldCreateChat $newCreateChat

# Add a tray-menu item that toggles the same Mute button used in chat.
Replace-Text "src-tauri\src\lib.rs" `
  'let chat_item = item("chat", "Open chat")?;' `
  'let chat_item = item("chat", "Open chat")?; let mute_item = item("mute", "Mute / unmute speech")?;'

Replace-Text "src-tauri\src\lib.rs" `
  '&[&chat_item, &toggle, &character,' `
  '&[&chat_item, &toggle, &mute_item, &character,'

$oldTrayHandler = @'
        "chat" => chat::open(app),
        "folder" => {
'@
$newTrayHandler = @'
        "chat" => chat::open(app),
        "mute" => {
            let _ = app.emit_to("chat", "tray-toggle-mute", ());
        },
        "folder" => {
'@
Replace-Text "src-tauri\src\lib.rs" $oldTrayHandler $newTrayHandler

# Route the tray-menu action through the existing chat-window Mute button.
Append-File "src\chat.js" @'

await listen("tray-toggle-mute", () => {
  $("mute-toggle").click();
});
'@

# --- Chat window redesign: frameless shell, Settings gear, Pin, opacity ---

# Replace the text Settings button with a compact gear button.
$oldSettingsButton = @'
        <button id="settings-toggle" class="secondary" type="button">Settings</button>
'@
$newSettingsButton = @'
        <button id="settings-toggle" class="secondary icon-button" type="button"
                aria-label="Settings" title="Settings">
          <svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true"
               fill="none" stroke="currentColor" stroke-width="1.8"
               stroke-linecap="round" stroke-linejoin="round">
            <circle cx="12" cy="12" r="3"></circle>
            <path d="M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33h-.09a1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4 0v-.09a1.65 1.65 0 0 0-1-1.51h-.09a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82v-.09a1.65 1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09a1.65 1.65 0 0 0 1.51-1v-.09a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33h.09a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51h.09a1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82v.09a1.65 1.65 0 0 0 1.51 1H21a2 2 0 1 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z"></path>
          </svg>
        </button>
'@
Replace-Text "src\chat.html" $oldSettingsButton $newSettingsButton

# Put a shared controls area inside the existing Settings panel.
$oldSettingsStart = @'
    <section id="settings" hidden>
'@
$newSettingsStart = @'
    <section id="settings" hidden>
      <h3 class="settings-section-title">Companion controls</h3>
      <div id="settings-main-actions" class="settings-main-actions"></div>
      <button id="hide-chat" class="secondary" type="button">Hide chat</button>
      <h3 class="settings-section-title">Chat and account settings</h3>
'@
Replace-Text "src\chat.html" $oldSettingsStart $newSettingsStart

# Add the Pin button. It will be moved into Settings with the other controls.
$oldMuteButton = @'
        <button id="mute-toggle" class="secondary" type="button" aria-pressed="false">Mute</button>
'@
$newMuteButton = @'
        <button id="mute-toggle" class="secondary" type="button" aria-pressed="false">Mute</button>
        <button id="pin-window" class="secondary" type="button" aria-pressed="false">Pin</button>
'@
Replace-Text "src\chat.html" $oldMuteButton $newMuteButton

# Add the opacity slider to Settings. The minimum is 20%, never zero.
$oldUsageLine = @'
      <small id="usage">Approximate API use this chat: $0.00000</small>
'@
$newUsageLine = @'
      <div class="settings-row window-opacity-row">
        <label for="window-opacity">Window opacity <output id="window-opacity-value">100%</output></label>
        <input id="window-opacity" type="range" min="20" max="100" step="5" value="100" />
      </div>
      <small>Lower opacity lets the desktop show through. Ember's avatar is unaffected.</small>
      <small id="usage">Approximate API use this chat: $0.00000</small>
'@
Replace-Text "src\chat.html" $oldUsageLine $newUsageLine

# Remove the native Windows title bar. The custom header becomes the drag area.
Replace-Text "src\chat.html" `
  '<header>' `
  '<header data-tauri-drag-region>'

$oldChatWindowSettings = @'
        .min_inner_size(320.0, 400.0)
        .visible(false)
'@
$newChatWindowSettings = @'
        .min_inner_size(320.0, 400.0)
        .decorations(false)
        .transparent(true)
        .visible(false)
'@
Replace-Text "src-tauri\src\chat.rs" $oldChatWindowSettings $newChatWindowSettings

# Allow the chat window's Pin button to set always-on-top.
Replace-Text "src-tauri\capabilities\default.json" `
  '"core:window:allow-start-dragging"' `
  '"core:window:allow-start-dragging", "core:window:allow-set-always-on-top"'

# Use Tauri's current-window API for Pin and Hide chat.
Replace-Text "src\chat.js" `
  'const { listen } = window.__TAURI__.event;' `
  @'
const { listen } = window.__TAURI__.event;
const { getCurrentWindow } = window.__TAURI__.window;
'@

Append-File "src\chat.css" @'

/* Discord-inspired surfaces and accent */
:root {
  color-scheme: dark;
  --bg: #313338;
  --surface: #2b2d31;
  --surface-2: #383a40;
  --text: #f2f3f5;
  --muted: #b5bac1;
  --accent: #5865f2;
}
html { background: transparent; }
body {
  border: 1px solid #45474e;
  border-radius: 14px;
  box-shadow: 0 12px 32px rgba(0, 0, 0, .38), inset 0 1px rgba(255, 255, 255, .06);
  overflow: hidden;
}
header {
  background: #2b2d31;
  border-bottom-color: #232428;
}
#settings {
  background: #2b2d31;
  border-bottom-color: #232428;
}
select, input, textarea {
  background: #1e1f22;
  border-color: #3f4147;
}
button {
  background: #5865f2;
  transition: background-color .15s ease, border-color .15s ease;
}
button:hover { background: #4752c4; }
button.secondary {
  background: #383a40;
  border: 1px solid #45474e;
  color: #dbdee1;
}
button.secondary:hover { background: #45474e; }
button.secondary.is-pinned {
  background: #4752c4;
  border-color: #7983ff;
  color: #fff;
}
button.icon-button {
  width: 36px;
  height: 36px;
  display: grid;
  place-items: center;
  padding: 0;
}
.settings-section-title {
  margin: 4px 0;
  color: #f2f3f5;
  font-size: 13px;
}
.settings-main-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 7px;
}
#hide-chat { align-self: flex-start; }
.window-opacity-row { align-items: center; }
#window-opacity { width: 100%; }
#window-opacity-value { float: right; color: #b5bac1; }
.message.user { background: #5865f2; }
.message.assistant { background: #2b2d31; }
#message-input:focus, select:focus, input:focus, textarea:focus {
  outline: 2px solid rgba(88, 101, 242, .65);
  outline-offset: 1px;
}
'@

Append-File "src\chat.js" @'

const CHAT_PIN_STORAGE_KEY = "companion.chatPinned";
const CHAT_OPACITY_STORAGE_KEY = "companion.chatOpacity";

async function initializeChatWindowRedesign() {
  const chatWindow = getCurrentWindow();
  const pinButton = $("pin-window");
  const controlsArea = $("settings-main-actions");

  // Relocate the existing header controls into the Settings panel.
  for (const id of [
    "new-chat",
    "observe-window",
    "voice-open",
    "mute-toggle",
    "pin-window"
  ]) {
    const button = $(id);
    if (button && controlsArea) controlsArea.append(button);
  }

  $("hide-chat").addEventListener("click", async () => {
    await chatWindow.hide();
  });

  let pinned = false;
  try {
    pinned = localStorage.getItem(CHAT_PIN_STORAGE_KEY) === "true";
  } catch {}

  const updatePinButton = () => {
    pinButton.textContent = pinned ? "Pinned" : "Pin";
    pinButton.setAttribute("aria-pressed", String(pinned));
    pinButton.classList.toggle("is-pinned", pinned);
  };

  try {
    await chatWindow.setAlwaysOnTop(pinned);
    updatePinButton();
  } catch (error) {
    showError(error);
  }

  pinButton.addEventListener("click", async () => {
    const nextPinned = !pinned;
    try {
      await chatWindow.setAlwaysOnTop(nextPinned);
      pinned = nextPinned;
      try {
        localStorage.setItem(CHAT_PIN_STORAGE_KEY, String(pinned));
      } catch {}
      updatePinButton();
    } catch (error) {
      showError(error);
    }
  });

  const opacitySlider = $("window-opacity");
  const opacityValue = $("window-opacity-value");
  let savedOpacity = 100;

  try {
    const stored = Number(localStorage.getItem(CHAT_OPACITY_STORAGE_KEY));
    if (Number.isFinite(stored)) {
      savedOpacity = Math.max(20, Math.min(100, stored));
    }
  } catch {}

  const applyOpacity = () => {
    const parsed = Number(opacitySlider.value);
    const opacity = Number.isFinite(parsed)
      ? Math.max(20, Math.min(100, parsed))
      : 100;

    opacitySlider.value = String(opacity);
    opacityValue.textContent = `${opacity}%`;
    document.documentElement.style.opacity = String(opacity / 100);

    try {
      localStorage.setItem(CHAT_OPACITY_STORAGE_KEY, String(opacity));
    } catch {}
  };

  opacitySlider.value = String(savedOpacity);
  applyOpacity();
  opacitySlider.addEventListener("input", applyOpacity);
}

await initializeChatWindowRedesign();
'@

# --- Floating phone-style chat surface and Exit button ---

# Put the X button at the top-right. It exits the app rather than hiding it.
$oldHeaderEnd = @'
    </header>
'@
$newHeaderEnd = @'
    </header>
    <button id="exit-chat" class="floating-exit" type="button"
            aria-label="Exit Ember" title="Exit">×</button>
'@
Replace-Text "src\chat.html" $oldHeaderEnd $newHeaderEnd

# Move Hide beside the Settings gear; add a true app-exit command for the X.
$oldHideHandler = @'
  $("hide-chat").addEventListener("click", async () => {
    await chatWindow.hide();
  });
'@
$newHideHandler = @'
  const headerActions = document.querySelector(".header-actions");
  headerActions.insertBefore($("hide-chat"), $("settings-toggle"));

  $("hide-chat").addEventListener("click", async () => {
    await chatWindow.hide();
  });

  $("exit-chat").addEventListener("click", async () => {
    try {
      await invoke("exit_app");
    } catch (error) {
      showError(error);
    }
  });
'@
Replace-Text "src\chat.js" $oldHideHandler $newHideHandler

# Register the app-exit command with Tauri.
$oldExitHandler = @'
            chat::cancel_voice_generation,
'@
$newExitHandler = @'
            chat::cancel_voice_generation,
            chat::exit_app,
'@
Replace-Text "src-tauri\src\lib.rs" $oldExitHandler $newExitHandler

Append-File "src-tauri\src\chat.rs" @'

#[tauri::command]
pub fn exit_app(app: AppHandle) {
    app.exit(0);
}
'@

Append-File "src\chat.css" @'

/* Transparent canvas: show only the floating controls, bubbles and composer. */
html, body {
  background: transparent !important;
}
body {
  position: relative;
  border: 0 !important;
  border-radius: 0 !important;
  box-shadow: none !important;
  overflow: hidden;
}
header {
  position: relative;
  flex: 0 0 44px;
  height: 44px;
  justify-content: flex-start;
  padding: 7px 48px 7px 8px;
  background: transparent !important;
  border: 0 !important;
}
header .title-block { display: none; }
header .header-actions {
  display: flex;
  align-items: center;
  gap: 7px;
  margin: 0;
}
#exit-chat {
  position: absolute;
  z-index: 30;
  top: 7px;
  right: 8px;
  display: grid;
  place-items: center;
  width: 34px;
  height: 34px;
  padding: 0 0 2px;
  border: 1px solid rgba(255,255,255,.12);
  border-radius: 11px;
  background: rgba(43,45,49,.94);
  color: #f2f3f5;
  box-shadow: 0 3px 10px rgba(0,0,0,.35), inset 0 1px rgba(255,255,255,.1);
  font-size: 24px;
  line-height: 1;
}
#exit-chat:hover { background: #ed4245; }
#messages, #composer { background: transparent !important; }
#messages { padding-top: 6px; }
.message {
  border: 1px solid rgba(255,255,255,.09);
  box-shadow: 0 3px 12px rgba(0,0,0,.28), inset 0 1px rgba(255,255,255,.08);
}
.message.user {
  border-radius: 18px 18px 5px 18px;
}
.message.assistant {
  border-radius: 18px 18px 18px 5px;
}
#message-input {
  border: 1px solid rgba(255,255,255,.12);
  border-radius: 18px;
  background: rgba(43,45,49,.94);
  box-shadow: 0 3px 12px rgba(0,0,0,.3), inset 0 1px rgba(255,255,255,.08);
}
#composer button, .header-actions button {
  border-radius: 12px;
  box-shadow: 0 3px 10px rgba(0,0,0,.28), inset 0 1px rgba(255,255,255,.08);
}
#settings {
  margin: 4px 8px;
  border: 1px solid rgba(255,255,255,.12);
  border-radius: 15px;
  background: rgba(43,45,49,.96);
  box-shadow: 0 8px 24px rgba(0,0,0,.35), inset 0 1px rgba(255,255,255,.08);
}
footer, #live-voice-status, #voice-reply-audio, #empty-state {
  display: none !important;
}
'@

# --- Make the chat transparent as soon as it opens ---

# Remove the thin outline Windows draws around frameless windows.
$oldTransparentLine = @'
        .transparent(true)
'@
$newTransparentLine = @'
        .transparent(true)
        .shadow(false)
'@
Replace-Text "src-tauri\src\chat.rs" $oldTransparentLine $newTransparentLine

# Refresh the window each time the chat is opened.
$oldOpenChat = @'
pub fn open(app: &AppHandle) {
'@
$newOpenChat = @'
pub fn open(app: &AppHandle) {
    refresh_chat_transparency(app.clone());
'@
Replace-Text "src-tauri\src\chat.rs" $oldOpenChat $newOpenChat

Append-File "src-tauri\src\chat.rs" @'

// Resizes the chat by one pixel and back so Windows drops the white background.
fn refresh_chat_transparency(app: AppHandle) {
    std::thread::spawn(move || {
        for delay in [250u64, 900] {
            std::thread::sleep(Duration::from_millis(delay));
            let Some(window) = app.get_webview_window("chat") else {
                return;
            };
            let Ok(size) = window.inner_size() else {
                continue;
            };
            if size.width == 0 || size.height == 0 {
                continue;
            }
            let _ = window.set_size(tauri::PhysicalSize::new(size.width + 1, size.height));
            std::thread::sleep(Duration::from_millis(50));
            let _ = window.set_size(tauri::PhysicalSize::new(size.width, size.height));
        }
    });
}
'@

# --- Floating controls and transparent phone-style chat ---

# Add the cross button after the chat header.
$oldChatHeaderEnd = @'
    </header>
'@
$newChatHeaderEnd = @'
    </header>
    <button id="exit-chat" class="floating-exit" type="button"
            aria-label="Exit Ember" title="Exit">×</button>
'@
Replace-Text "src\chat.html" $oldChatHeaderEnd $newChatHeaderEnd

# Make the cross quit the app, rather than hide the chat window to the tray.
$oldExitCommand = @'
            chat::cancel_voice_generation,
'@
$newExitCommand = @'
            chat::cancel_voice_generation,
            chat::exit_app,
'@
Replace-Text "src-tauri\src\lib.rs" $oldExitCommand $newExitCommand

Append-File "src-tauri\src\chat.rs" @'

#[tauri::command]
pub fn exit_app(app: AppHandle) {
    app.exit(0);
}
'@

# Move Hide beside the gear and wire the cross to the new exit command.
Append-File "src\chat.js" @'

const headerControls = document.querySelector(".header-actions");
if (headerControls && $("hide-chat") && $("settings-toggle")) {
  headerControls.insertBefore($("hide-chat"), $("settings-toggle"));
}

$("exit-chat").addEventListener("click", async () => {
  try {
    await invoke("exit_app");
  } catch (error) {
    showError(error);
  }
});
'@

Append-File "src\chat.css" @'

/* No opaque window-sized panel: only the chat elements receive surfaces. */
html, body {
  background: transparent !important;
}
body {
  position: relative;
  border: 0 !important;
  border-radius: 0 !important;
  box-shadow: none !important;
  overflow: hidden;
}

/* Compact floating controls: Hide and Settings at left, Exit at right. */
header {
  position: relative;
  flex: 0 0 44px;
  height: 44px;
  justify-content: flex-start;
  padding: 7px 48px 7px 8px;
  background: transparent !important;
  border: 0 !important;
}
header .title-block { display: none !important; }
header .header-actions {
  display: flex;
  align-items: center;
  gap: 7px;
  margin: 0;
}
#exit-chat {
  position: absolute;
  z-index: 30;
  top: 7px;
  right: 8px;
  display: grid;
  place-items: center;
  width: 34px;
  height: 34px;
  padding: 0 0 2px;
  border: 1px solid rgba(255,255,255,.15);
  border-radius: 11px;
  background: rgba(43,45,49,.94);
  color: #f2f3f5;
  box-shadow: 0 3px 10px rgba(0,0,0,.35), inset 0 1px rgba(255,255,255,.1);
  font-size: 24px;
  line-height: 1;
}
#exit-chat:hover { background: #ed4245; }

#messages, #composer { background: transparent !important; }
#messages { padding: 8px 12px 10px; gap: 10px; }
.message {
  border: 1px solid rgba(255,255,255,.1);
  box-shadow: 0 3px 12px rgba(0,0,0,.3), inset 0 1px rgba(255,255,255,.08);
  backdrop-filter: blur(8px);
}
.message.user {
  border-radius: 18px 18px 5px 18px;
  background: rgba(88,101,242,.94);
}
.message.assistant {
  border-radius: 18px 18px 18px 5px;
  background: rgba(43,45,49,.94);
}
#composer { padding: 8px 12px 10px; }
#message-input {
  border: 1px solid rgba(255,255,255,.14);
  border-radius: 18px;
  background: rgba(43,45,49,.94);
  box-shadow: 0 3px 12px rgba(0,0,0,.3), inset 0 1px rgba(255,255,255,.08);
}
#composer button, .header-actions button {
  border-radius: 12px;
  box-shadow: 0 3px 10px rgba(0,0,0,.28), inset 0 1px rgba(255,255,255,.08);
}
#settings {
  position: absolute;
  z-index: 25;
  top: 50px;
  left: 8px;
  right: 8px;
  max-height: calc(100vh - 60px);
  overflow-y: auto;
  border: 1px solid rgba(255,255,255,.13);
  border-radius: 15px;
  background: rgba(43,45,49,.97);
  box-shadow: 0 8px 24px rgba(0,0,0,.4), inset 0 1px rgba(255,255,255,.08);
}
footer, #empty-state { display: none !important; }
'@

Write-Host "Floating controls and transparent chat surfaces generated."

Write-Host "Transparent chat surfaces and floating Exit control generated."

Write-Host "Discord-style chat window, Pin, opacity, and compact Settings controls generated."

Write-Host "Chat theme, Pin, and opacity controls added."

Write-Host "Seraphina and live voice replies configured."

Write-Host "App-wide speech volume, ElevenLabs v4, and corner layout generated."
