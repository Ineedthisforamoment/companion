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

Write-Host "App-wide speech volume, ElevenLabs v4, and corner layout generated."
