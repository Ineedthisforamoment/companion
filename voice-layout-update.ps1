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

Write-Host "Seraphina and live voice replies configured."

Write-Host "App-wide speech volume, ElevenLabs v4, and corner layout generated."
