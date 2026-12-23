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

# Add a Voice button to the chat header.
$oldHeader = @'
        <button id="observe-window" class="secondary" type="button">Observe active window</button>
        <button id="settings-toggle" class="secondary" type="button">Settings</button>
'@

$newHeader = @'
        <button id="observe-window" class="secondary" type="button">Observe active window</button>
        <button id="voice-open" class="secondary" type="button">Voice audition</button>
        <button id="settings-toggle" class="secondary" type="button">Settings</button>
'@

Replace-Text "src\chat.html" $oldHeader $newHeader

# Add the voice audition dialog.
$voiceDialog = @'
    <dialog id="voice-dialog">
      <h2>Ember voice audition</h2>
      <p id="voice-privacy-note">Choose a model and voice, then play the same sample to compare them.</p>

      <label for="voice-model">Speech model</label>
      <select id="voice-model">
        <option value="tts-chatterbox-hd">Chatterbox HD — Private · expressive</option>
        <option value="tts-orpheus">Orpheus TTS — Private · emotive</option>
        <option value="tts-xai-v1">xAI TTS v1 — Private</option>
        <option value="tts-inworld-1-5-max">Inworld TTS-1.5 Max — Anonymized · companion-focused</option>
        <option value="elevenlabs-tts-v4-turbo">ElevenLabs TTS v4 Turbo — Anonymized · high quality</option>
      </select>

      <label for="voice-id">Voice</label>
      <select id="voice-id"></select>

      <label for="voice-speed">Speaking speed <output id="voice-speed-value">1.00×</output></label>
      <input id="voice-speed" type="range" min="0.85" max="1.15" step="0.05" value="1.00" />

      <label for="voice-sample">Audition text</label>
      <textarea id="voice-sample" rows="4" maxlength="1000">Hey, there you are. I was starting to worry. Come on, tell me what happened—and don't skip the interesting part.</textarea>

      <p class="voice-cost-note">Costs are per character. Anonymized providers may retain anonymized text. Only the audition text is sent for this preview.</p>
      <p id="voice-status" role="status"></p>

      <div class="voice-actions">
        <button id="voice-play" type="button">Play audition</button>
        <button id="voice-stop" class="secondary" type="button">Stop</button>
        <button id="voice-close" class="secondary" type="button">Close</button>
      </div>
      <audio id="voice-audio" controls hidden></audio>
    </dialog>
'@

Replace-Text "src\chat.html" "</body>" "$voiceDialog`n  </body>"

Append-File "src\chat.css" @'

#voice-dialog {
  width: min(620px, calc(100vw - 28px));
  max-height: 90vh;
  overflow: auto;
  border: 1px solid #6b5750;
  border-radius: 12px;
  padding: 16px;
  background: #211b1a;
  color: #f6ece4;
}
#voice-dialog::backdrop { background: rgba(0, 0, 0, .72); }
#voice-dialog label { display: block; margin: 10px 0 4px; }
#voice-model, #voice-id, #voice-sample { width: 100%; }
#voice-sample { resize: vertical; }
#voice-speed { width: 100%; }
#voice-speed-value { float: right; color: #c0aca0; }
.voice-cost-note { color: #c0aca0; font-size: 11px; }
.voice-actions { display: flex; flex-wrap: wrap; justify-content: flex-end; gap: 8px; }
#voice-status { min-height: 18px; color: #c0aca0; font-size: 12px; }
#voice-audio { display: block; width: 100%; margin-top: 10px; }
'@

# Register the voice preview command with Tauri.
$oldHandler = @'
            chat::analyze_screen_configurable,
            list_characters,
'@

$newHandler = @'
            chat::analyze_screen_configurable,
            chat::generate_voice_preview,
            list_characters,
'@

Replace-Text "src-tauri\src\lib.rs" $oldHandler $newHandler

# Add base64 encoding for the generated audio data URL.
$oldImport = @'
use futures_util::StreamExt;
'@

$newImport = @'
use base64::{engine::general_purpose::STANDARD, Engine as _};
use futures_util::StreamExt;
'@

Replace-Text "src-tauri\src\chat.rs" $oldImport $newImport

# Add the audition command. Models and voice IDs are restricted to the
# listed catalog entries; the ElevenLabs Turbo model uses Venice's queue API.
Append-File "src-tauri\src\chat.rs" @'

fn voice_is_allowed(model: &str, voice: &str) -> bool {
    match model {
        "tts-chatterbox-hd" => [
            "Aurora", "Blade", "Britney", "Carl", "Cliff",
            "Richard", "Rico", "Siobhan", "Vicky",
        ].contains(&voice),

        "tts-orpheus" => [
            "dan", "jess", "leah", "leo", "mia", "tara", "zac", "zoe",
        ].contains(&voice),

        "tts-xai-v1" => [
            "altair", "ara", "atlas", "carina", "castor", "celeste",
            "cosmo", "eve", "helios", "helix", "iris", "kepler",
            "leo", "lumen", "luna", "lux", "naksh", "orion",
            "perseus", "rex", "rigel", "sal", "sirius", "ursa",
            "zagan", "zenith",
        ].contains(&voice),

        "tts-inworld-1-5-max" => [
            "Alex", "Ashley", "Craig", "Edward", "Elizabeth", "Hades",
            "Luna", "Mark", "Olivia", "Pixie", "Priya", "Ronald",
            "Sarah", "Theodore",
        ].contains(&voice),

        "elevenlabs-tts-v4-turbo" => [
            "Aria", "Roger", "Sarah", "Laura", "Charlie", "George",
            "Callum", "River", "Liam", "Charlotte", "Alice", "Matilda",
            "Will", "Jessica", "Eric", "Chris", "Brian", "Daniel",
            "Lily", "Bill",
        ].contains(&voice),

        _ => false,
    }
}

async fn request_queued_elevenlabs_preview(
    client: &reqwest::Client,
    key: &str,
    voice: &str,
    text: &str,
    speed: f64,
) -> Result<(Vec<u8>, String), String> {
    let queue_response = client
        .post("https://api.venice.ai/api/v1/audio/queue")
        .bearer_auth(key)
        .json(&json!({
            "model": "elevenlabs-tts-v4-turbo",
            "prompt": text,
            "voice": voice,
            "speed": speed
        }))
        .send()
        .await
        .map_err(|_| "Could not submit the ElevenLabs audition.".to_string())?;

    let queue_status = queue_response.status();
    if !queue_status.is_success() {
        return Err(format!("ElevenLabs audition failed (HTTP {}).", queue_status));
    }

    let queue_result: Value = queue_response
        .json()
        .await
        .map_err(|_| "Venice returned an unreadable audition-queue response.".to_string())?;

    let queue_id = queue_result
        .get("queue_id")
        .and_then(Value::as_str)
        .ok_or_else(|| "Venice did not return an audio queue ID.".to_string())?;

    for _ in 0..60 {
        let response = client
            .post("https://api.venice.ai/api/v1/audio/retrieve")
            .bearer_auth(key)
            .json(&json!({
                "model": "elevenlabs-tts-v4-turbo",
                "queue_id": queue_id,
                "delete_media_on_completion": true
            }))
            .send()
            .await
            .map_err(|_| "Could not retrieve the ElevenLabs audition.".to_string())?;

        let status = response.status();
        if !status.is_success() {
            return Err(format!("Audio retrieval failed (HTTP {status})."));
        }

        let content_type = response
            .headers()
            .get("content-type")
            .and_then(|value| value.to_str().ok())
            .unwrap_or("application/json")
            .split(';')
            .next()
            .unwrap_or("application/json")
            .to_string();

        if content_type.starts_with("audio/") {
            let bytes = response
                .bytes()
                .await
                .map_err(|_| "Could not read the completed audio preview.".to_string())?;
            return Ok((bytes.to_vec(), content_type));
        }

        let status_payload: Value = response
            .json()
            .await
            .map_err(|_| "Venice returned an unreadable audio status.".to_string())?;

        let job_status = status_payload
            .get("status")
            .and_then(Value::as_str)
            .unwrap_or("");

        if ["FAILED", "ERROR", "CANCELLED"].contains(&job_status) {
            return Err("The ElevenLabs audio job did not complete.".into());
        }

        tokio::time::sleep(Duration::from_millis(900)).await;
    }

    Err("The ElevenLabs audition took too long. Try again.".into())
}

#[tauri::command]
pub async fn generate_voice_preview(
    model_id: String,
    voice: String,
    text: String,
    speed: f64,
) -> Result<String, String> {
    if !voice_is_allowed(&model_id, &voice) {
        return Err("Choose a voice listed for the selected speech model.".into());
    }

    let text = text.trim().to_string();
    if text.is_empty() {
        return Err("Enter a short audition line first.".into());
    }
    if text.chars().count() > 4096 {
        return Err("Keep audition text under 4,096 characters.".into());
    }
    if !(0.85..=1.15).contains(&speed) {
        return Err("Choose a speaking speed between 0.85× and 1.15×.".into());
    }

    let key = key_entry()?
        .get_password()
        .map_err(|_| "Add your Venice API key in Settings first.".to_string())?;

    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(90))
        .build()
        .map_err(|_| "Could not prepare the speech request.".to_string())?;

    let (audio_bytes, mime_type) = if model_id == "elevenlabs-tts-v4-turbo" {
        request_queued_elevenlabs_preview(&client, &key, &voice, &text, speed).await?
    } else {
        let (format, mime) = if model_id == "tts-xai-v1" {
            ("mp3", "audio/mpeg")
        } else {
            ("wav", "audio/wav")
        };

        let response = client
            .post("https://api.venice.ai/api/v1/audio/speech")
            .bearer_auth(&key)
            .json(&json!({
                "model": model_id,
                "input": text,
                "voice": voice,
                "response_format": format,
                "speed": speed,
                "streaming": false
            }))
            .send()
            .await
            .map_err(|_| "Could not reach Venice's speech service.".to_string())?;

        let status = response.status();
        if !status.is_success() {
            return Err(match status.as_u16() {
                401 => "Venice did not accept that API key.".into(),
                402 => "Your Venice API balance is too low.".into(),
                429 => "Venice is rate-limiting requests. Wait a moment and retry.".into(),
                code => format!("Speech preview failed (HTTP {code})."),
            });
        }

        let bytes = response
            .bytes()
            .await
            .map_err(|_| "Could not read the generated speech preview.".to_string())?;

        (bytes.to_vec(), mime.to_string())
    };

    Ok(format!(
        "data:{mime_type};base64,{}",
        STANDARD.encode(audio_bytes)
    ))
}
'@

Append-File "src\chat.js" @'

const VOICE_CATALOG = {
  "tts-chatterbox-hd": {
    privacy: "Private",
    defaultVoice: "Aurora",
    voices: ["Aurora", "Blade", "Britney", "Carl", "Cliff", "Richard", "Rico", "Siobhan", "Vicky"]
  },
  "tts-orpheus": {
    privacy: "Private",
    defaultVoice: "tara",
    voices: ["dan", "jess", "leah", "leo", "mia", "tara", "zac", "zoe"]
  },
  "tts-xai-v1": {
    privacy: "Private",
    defaultVoice: "eve",
    voices: ["altair", "ara", "atlas", "carina", "castor", "celeste", "cosmo", "eve", "helios", "helix", "iris", "kepler", "leo", "lumen", "luna", "lux", "naksh", "orion", "perseus", "rex", "rigel", "sal", "sirius", "ursa", "zagan", "zenith"]
  },
  "tts-inworld-1-5-max": {
    privacy: "Anonymized",
    defaultVoice: "Luna",
    voices: ["Alex", "Ashley", "Craig", "Edward", "Elizabeth", "Hades", "Luna", "Mark", "Olivia", "Pixie", "Priya", "Ronald", "Sarah", "Theodore"]
  },
  "elevenlabs-tts-v4-turbo": {
    privacy: "Anonymized",
    defaultVoice: "Aria",
    voices: ["Aria", "Roger", "Sarah", "Laura", "Charlie", "George", "Callum", "River", "Liam", "Charlotte", "Alice", "Matilda", "Will", "Jessica", "Eric", "Chris", "Brian", "Daniel", "Lily", "Bill"]
  }
};

const VOICE_MODEL_STORAGE_KEY = "companion.voiceModel";
const VOICE_ID_STORAGE_KEY = "companion.voiceId";
const VOICE_SPEED_STORAGE_KEY = "companion.voiceSpeed";

function saveVoiceSettings() {
  try {
    localStorage.setItem(VOICE_MODEL_STORAGE_KEY, $("voice-model").value);
    localStorage.setItem(VOICE_ID_STORAGE_KEY, $("voice-id").value);
    localStorage.setItem(VOICE_SPEED_STORAGE_KEY, $("voice-speed").value);
  } catch {}
}

function updateVoiceList(preferredVoice = "") {
  const modelId = $("voice-model").value;
  const config = VOICE_CATALOG[modelId];
  const select = $("voice-id");
  select.replaceChildren();

  for (const voice of config.voices) {
    const option = document.createElement("option");
    option.value = voice;
    option.textContent = voice;
    select.append(option);
  }

  const validPreferred = config.voices.includes(preferredVoice);
  select.value = validPreferred ? preferredVoice : config.defaultVoice;

  $("voice-privacy-note").textContent = modelId === "elevenlabs-tts-v4-turbo"
    ? "Anonymized model: Venice removes identifying metadata, but the provider may retain anonymized audition text. Preview text is sent only when you click Play audition."
    : (config.privacy === "Anonymized"
        ? "Anonymized model: the provider may retain anonymized audition text. Preview text is sent only when you click Play audition."
        : "Private model: audition text is sent to Venice's Private speech model only when you click Play audition.");

  saveVoiceSettings();
}

function initializeVoiceAudition() {
  let savedModel = "";
  let savedVoice = "";
  let savedSpeed = "";

  try {
    savedModel = localStorage.getItem(VOICE_MODEL_STORAGE_KEY) || "";
    savedVoice = localStorage.getItem(VOICE_ID_STORAGE_KEY) || "";
    savedSpeed = localStorage.getItem(VOICE_SPEED_STORAGE_KEY) || "";
  } catch {}

  if (VOICE_CATALOG[savedModel]) {
    $("voice-model").value = savedModel;
  }

  $("voice-speed").value = savedSpeed || "1.00";
  updateVoiceList(savedVoice);

  $("voice-model").addEventListener("change", () => {
    updateVoiceList("");
  });

  $("voice-id").addEventListener("change", saveVoiceSettings);

  $("voice-speed").addEventListener("input", () => {
    $("voice-speed-value").textContent = `${Number($("voice-speed").value).toFixed(2)}×`;
    saveVoiceSettings();
  });

  $("voice-speed-value").textContent = `${Number($("voice-speed").value).toFixed(2)}×`;

  $("voice-open").addEventListener("click", () => {
    $("voice-status").textContent = "";
    $("voice-dialog").showModal();
  });

  $("voice-close").addEventListener("click", () => {
    $("voice-audio").pause();
    $("voice-dialog").close();
  });

  $("voice-stop").addEventListener("click", () => {
    $("voice-audio").pause();
    $("voice-audio").currentTime = 0;
  });

  $("voice-dialog").addEventListener("close", () => {
    $("voice-audio").pause();
    $("voice-audio").removeAttribute("src");
    $("voice-audio").hidden = true;
  });

  $("voice-play").addEventListener("click", async () => {
    const button = $("voice-play");
    button.disabled = true;
    button.textContent = "Generating…";
    $("voice-status").textContent = "Generating the audition sample…";

    try {
      const audioDataUrl = await invoke("generate_voice_preview", {
        modelId: $("voice-model").value,
        voice: $("voice-id").value,
        text: $("voice-sample").value.trim(),
        speed: Number($("voice-speed").value)
      });

      const audio = $("voice-audio");
      audio.src = audioDataUrl;
      audio.hidden = false;
      $("voice-status").textContent = "Preview ready. Use the audio controls to play or replay it.";
      try { await audio.play(); } catch {}
    } catch (error) {
      $("voice-status").textContent = String(error?.message ?? error);
    } finally {
      button.disabled = false;
      button.textContent = "Play audition";
    }
  });
}

initializeVoiceAudition();
'@

Write-Host "Voice audition panel generated."
