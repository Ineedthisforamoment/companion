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
  "src\chat.css",
  "src-tauri\src\chat.rs",
  "src-tauri\src\lib.rs",
  "src-tauri\src\memory.rs"
)) {
  if (-not (Test-Path (Join-Path $PWD.Path $path))) {
    throw "Required generated file not found: $path"
  }
}

$chatJs = Read-Source "src\chat.js"
if ($chatJs.Contains("VOICE_INPUT_TRANSCRIPTION_V1")) {
  throw "Voice input appears to have already been added."
}

# Add the microphone, cancel, and retry controls to the composer.
Replace-Text "src\chat.html" @'
      <textarea id="message-input" rows="1" placeholder="Message Ember…" aria-label="Message Ember"></textarea>
'@ @'
      <textarea id="message-input" rows="1" placeholder="Message Ember…" aria-label="Message Ember"></textarea>
      <button id="voice-input-toggle" class="secondary" type="button">Mic</button>
      <button id="voice-input-cancel" class="secondary" type="button" hidden>Cancel</button>
      <button id="voice-input-retry" class="secondary" type="button" hidden>Retry</button>
'@

Replace-Text "src\chat.html" @'
    </form>
    <footer>Enter to send · Shift+Enter for a new line</footer>
'@ @'
    </form>
    <small id="voice-input-status" role="status" aria-live="polite" hidden></small>
    <footer>Enter to send · Shift+Enter for a new line</footer>
'@

# Add the STT audio-duration field to the existing monthly usage summary.
Replace-Text "src-tauri\src\memory.rs" @'
    pub characters: i64,
    pub cost_usd: f64,
'@ @'
    pub characters: i64,
    pub audio_seconds: f64,
    pub cost_usd: f64,
'@

Replace-Text "src-tauri\src\memory.rs" @'
    pub total_characters: i64,
    pub categories: Vec<CategoryUsageSummary>,
'@ @'
    pub total_characters: i64,
    pub total_audio_seconds: f64,
    pub categories: Vec<CategoryUsageSummary>,
'@

Replace-Text "src-tauri\src\memory.rs" @'
        "memory" => "Memory extraction",
        _ => "Other API",
'@ @'
        "memory" => "Memory extraction",
        "speech_to_text" => "Speech-to-text",
        _ => "Other API",
'@

Replace-Text "src-tauri\src\memory.rs" @'
                    COALESCE(SUM(cost_usd), 0.0)
'@ @'
                    COALESCE(SUM(cost_usd), 0.0),
                    COALESCE(SUM(audio_seconds), 0.0)
'@

Replace-Text "src-tauri\src\memory.rs" @'
            let cost_usd: f64 = row.get(6)?;
            Ok(CategoryUsageSummary {
'@ @'
            let cost_usd: f64 = row.get(6)?;
            let audio_seconds: f64 = row.get(7)?;
            Ok(CategoryUsageSummary {
'@

Replace-Text "src-tauri\src\memory.rs" @'
                characters,
                cost_usd,
'@ @'
                characters,
                audio_seconds,
                cost_usd,
'@

Replace-Text "src-tauri\src\memory.rs" @'
    for default_cat in ["chat", "tts", "screen", "memory"] {
'@ @'
    for default_cat in ["chat", "tts", "screen", "memory", "speech_to_text"] {
'@

Replace-Text "src-tauri\src\memory.rs" @'
                characters: 0,
                cost_usd: 0.0,
'@ @'
                characters: 0,
                audio_seconds: 0.0,
                cost_usd: 0.0,
'@

Replace-Text "src-tauri\src\memory.rs" @'
    let total_characters: i64 = categories.iter().map(|c| c.characters).sum();

    Ok(MonthlyUsageSummary {
'@ @'
    let total_characters: i64 = categories.iter().map(|c| c.characters).sum();
    let total_audio_seconds: f64 = categories.iter().map(|c| c.audio_seconds).sum();

    Ok(MonthlyUsageSummary {
'@

Replace-Text "src-tauri\src\memory.rs" @'
        total_characters,
        categories,
'@ @'
        total_characters,
        total_audio_seconds,
        categories,
'@

# Migrate existing usage databases without deleting any saved cost history.
Append-File "src-tauri\src\memory.rs" @'

fn ensure_audio_seconds_column(conn: &Connection) -> Result<(), String> {
    let has_column = {
        let mut statement = conn
            .prepare("PRAGMA table_info(api_usage_events)")
            .map_err(|error| error.to_string())?;
        let rows = statement
            .query_map([], |row| row.get::<_, String>(1))
            .map_err(|error| error.to_string())?;
        let mut found = false;
        for row in rows {
            if row.map_err(|error| error.to_string())? == "audio_seconds" {
                found = true;
                break;
            }
        }
        found
    };

    if !has_column {
        conn.execute(
            "ALTER TABLE api_usage_events
             ADD COLUMN audio_seconds REAL NOT NULL DEFAULT 0.0",
            [],
        )
        .map_err(|error| error.to_string())?;
    }

    Ok(())
}

pub(crate) fn record_speech_to_text_usage_event(
    app: &AppHandle,
    character_id: &str,
    model: &str,
    audio_seconds: f64,
) -> Result<(), String> {
    let safe_seconds = if audio_seconds.is_finite() {
        audio_seconds.clamp(0.0, 3600.0)
    } else {
        0.0
    };
    let cost_usd = safe_seconds * 0.00003148;
    let conn = open_database(app)?;
    ensure_usage_events_table(&conn)?;
    ensure_audio_seconds_column(&conn)?;

    let character = if character_id.trim().is_empty() {
        "Ember"
    } else {
        character_id.trim()
    };

    conn.execute(
        "INSERT INTO api_usage_events
         (character_id, category, model, input_tokens, cached_tokens,
          output_tokens, characters, cost_usd, created_at, audio_seconds)
         VALUES (?1, 'speech_to_text', ?2, 0, 0, 0, 0, ?3, ?4, ?5)",
        params![character, model, cost_usd, now_ms(), safe_seconds],
    )
    .map_err(|error| error.to_string())?;

    Ok(())
}
'@

# Ensure old databases have the new column before monthly summaries query it.
Replace-Text "src-tauri\src\memory.rs" @'
    ensure_usage_events_table(conn)?;

    let mut statement = conn
'@ @'
    ensure_usage_events_table(conn)?;
    ensure_audio_seconds_column(conn)?;

    let mut statement = conn
'@

# Extend the monthly cost display with total STT audio seconds.
Replace-Text "src\chat.js" @'
  $("monthly-cost-totals-meta").textContent =
    `${formatCount(summary.totalTokens)} tokens${cachedNote} · ` +
    `${formatCount(summary.totalCharacters)} TTS chars · ` +
    `${formatCount(summary.totalRequests)} calls`;
'@ @'
  $("monthly-cost-totals-meta").textContent =
    `${formatCount(summary.totalTokens)} tokens${cachedNote} · ` +
    `${formatCount(summary.totalCharacters)} TTS chars · ` +
    `${Number(summary.totalAudioSeconds || 0).toFixed(1)} sec speech input · ` +
    `${formatCount(summary.totalRequests)} calls`;
'@

Replace-Text "src\chat.js" @'
    if (item.category === "tts") {
      sub.textContent =
        `${formatCount(item.characters)} chars · ${formatCount(item.requests)} voice calls`;
    } else {
'@ @'
    if (item.category === "tts") {
      sub.textContent =
        `${formatCount(item.characters)} chars · ${formatCount(item.requests)} voice calls`;
    } else if (item.category === "speech_to_text") {
      sub.textContent =
        `${Number(item.audioSeconds || 0).toFixed(1)} sec audio · ${formatCount(item.requests)} recordings`;
    } else {
'@

# Add the microphone-only permission handler to the chat WebView.
Replace-Text "src-tauri\src\chat.rs" @'
use crate::{inside, ArtFolder};
'@ @'
use crate::{inside, ArtFolder};
use base64::{engine::general_purpose::STANDARD, Engine as _};
'@

Replace-Text "src-tauri\src\chat.rs" @'
        .visible(false)
        .build()?;
'@ @'
        .on_permission_request(|_webview, permission| {
            if permission == tauri::webview::PermissionKind::Microphone {
                tauri::webview::PermissionResponse::Allow
            } else {
                tauri::webview::PermissionResponse::Default
            }
        })
        .visible(false)
        .build()?;
'@

# Keep the API key in Windows Credential Manager; send a real multipart file.
Append-File "src-tauri\src\chat.rs" @'

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VoiceTranscription {
    pub text: String,
    pub audio_seconds: f64,
    pub model: String,
    pub cost_usd: f64,
}

#[tauri::command]
pub async fn transcribe_voice_input(
    audio_base64: String,
    mime_type: String,
    recorded_duration_seconds: f64,
    app: AppHandle,
    stage: State<'_, Stage>,
) -> Result<VoiceTranscription, String> {
    const MODEL_ID: &str = "stt-xai-v1";

    if audio_base64.is_empty() || audio_base64.len() > 35_000_000 {
        return Err("The recording is empty or too large to transcribe.".into());
    }

    let mime = mime_type
        .split(';')
        .next()
        .unwrap_or("")
        .trim()
        .to_lowercase();

    let (mime, extension) = match mime.as_str() {
        "audio/webm" => ("audio/webm", "webm"),
        "audio/mp4" | "audio/m4a" => ("audio/mp4", "m4a"),
        "audio/wav" | "audio/x-wav" => ("audio/wav", "wav"),
        "audio/ogg" => ("audio/ogg", "ogg"),
        "audio/mpeg" | "audio/mp3" => ("audio/mpeg", "mp3"),
        _ => return Err(format!("Unsupported recording type: {mime}")),
    };

    let audio_bytes = STANDARD
        .decode(audio_base64)
        .map_err(|_| "The recorded audio could not be decoded.".to_string())?;

    if audio_bytes.is_empty() || audio_bytes.len() > 25_000_000 {
        return Err("The recording must be under 25 MB.".into());
    }

    let key = key_entry()?
        .get_password()
        .map_err(|_| "Add your Venice API key in Settings first.".to_string())?;

    let part = reqwest::multipart::Part::bytes(audio_bytes)
        .file_name(format!("ember-voice-input.{extension}"))
        .mime_str(mime)
        .map_err(|_| "Could not prepare the audio recording for Venice.".to_string())?;

    let form = reqwest::multipart::Form::new()
        .part("file", part)
        .text("model", MODEL_ID)
        .text("response_format", "json");

    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(120))
        .build()
        .map_err(|_| "Could not prepare the Venice transcription request.".to_string())?;

    let response = client
        .post("https://api.venice.ai/api/v1/audio/transcriptions")
        .bearer_auth(key)
        .multipart(form)
        .send()
        .await
        .map_err(|_| "Could not reach Venice for transcription. Check your connection.".to_string())?;

    let status = response.status();
    if !status.is_success() {
        let detail = response.text().await.unwrap_or_default();
        return Err(format!(
            "Venice transcription failed (HTTP {status}): {}",
            detail.chars().take(240).collect::<String>()
        ));
    }

    let payload: Value = response
        .json()
        .await
        .map_err(|_| "Venice returned an unreadable transcription response.".to_string())?;

    let text = payload
        .get("text")
        .and_then(Value::as_str)
        .unwrap_or("")
        .trim()
        .to_string();

    if text.is_empty() {
        return Err("No speech was recognized. The recording was not sent to Ember.".into());
    }

    let audio_seconds = payload
        .get("duration")
        .and_then(Value::as_f64)
        .filter(|seconds| seconds.is_finite() && *seconds > 0.0)
        .unwrap_or(recorded_duration_seconds.clamp(0.0, 300.0));

    let character_id = stage.0.lock().unwrap().character.clone();
    let _ = crate::memory::record_speech_to_text_usage_event(
        &app,
        &character_id,
        MODEL_ID,
        audio_seconds,
    );

    Ok(VoiceTranscription {
        text,
        audio_seconds,
        model: MODEL_ID.to_string(),
        cost_usd: audio_seconds * 0.00003148,
    })
}
'@

Replace-Text "src-tauri\src\lib.rs" `
  '            chat::generate_voice_preview,' `
  @'
            chat::generate_voice_preview,
            chat::transcribe_voice_input,
'@

Append-File "src\chat.js" @'

/* VOICE_INPUT_TRANSCRIPTION_V1 */
let voiceInputStream = null;
let voiceInputRecorder = null;
let voiceInputChunks = [];
let voiceInputStartTime = 0;
let voiceInputCancelRequested = false;
let lastVoiceRecordingBlob = null;
let lastVoiceRecordingDuration = 0;
const MAX_VOICE_RECORDING_MS = 5 * 60 * 1000;

function setVoiceInputStatus(text, show = true) {
  $("voice-input-status").textContent = text;
  $("voice-input-status").hidden = !show;
}

function releaseVoiceInputStream() {
  if (voiceInputStream) {
    for (const track of voiceInputStream.getTracks()) track.stop();
    voiceInputStream = null;
  }
}

function blobAsBase64(blob) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onerror = () => reject(new Error("Could not read the voice recording."));
    reader.onload = () => {
      const result = String(reader.result || "");
      const comma = result.indexOf(",");
      if (comma < 0) return reject(new Error("The recording was not in a supported format."));
      resolve(result.slice(comma + 1));
    };
    reader.readAsDataURL(blob);
  });
}

async function transcribeAndSendVoice(blob, durationSeconds) {
  if (!blob || !blob.size) {
    setVoiceInputStatus("The recording was empty. Nothing was sent.");
    return;
  }
  if (blob.size > 25_000_000) {
    setVoiceInputStatus("The recording is over 25 MB. Record a shorter message.");
    $("voice-input-retry").hidden = true;
    return;
  }

  $("voice-input-toggle").disabled = true;
  $("voice-input-cancel").hidden = true;
  $("voice-input-retry").hidden = true;
  $("message-input").disabled = true;
  setVoiceInputStatus("Transcribing with Venice Private STT…");

  try {
    const audioBase64 = await blobAsBase64(blob);
    const result = await invoke("transcribe_voice_input", {
      audioBase64,
      mimeType: blob.type || "audio/webm",
      recordedDurationSeconds: durationSeconds
    });

    const transcript = String(result?.text || "").trim();
    if (!transcript) {
      throw new Error("No speech was recognized. Nothing was sent.");
    }

    $("message-input").disabled = false;
    $("message-input").value = transcript;
    $("message-input").dispatchEvent(new Event("input"));
    lastVoiceRecordingBlob = null;
    $("voice-input-retry").hidden = true;
    setVoiceInputStatus("Transcript ready — sending to Ember…");
    $("composer").requestSubmit();
    setVoiceInputStatus("", false);
  } catch (error) {
    $("message-input").disabled = false;
    $("voice-input-toggle").disabled = false;
    $("voice-input-retry").hidden = !lastVoiceRecordingBlob;
    setVoiceInputStatus(String(error?.message ?? error));
  } finally {
    $("voice-input-toggle").disabled = false;
  }
}

async function startVoiceInputRecording() {
  if (busy) {
    setVoiceInputStatus("Wait for Ember’s current reply to finish first.");
    return;
  }
  if ($("message-input").value.trim()) {
    setVoiceInputStatus("Send or clear the typed draft before recording.");
    return;
  }
  if (!navigator.mediaDevices?.getUserMedia || !window.MediaRecorder) {
    setVoiceInputStatus("Microphone recording is not available in this WebView.");
    return;
  }

  try {
    voiceInputStream = await navigator.mediaDevices.getUserMedia({
      audio: {
        echoCancellation: true,
        noiseSuppression: true,
        autoGainControl: true
      }
    });

    const mimeChoices = [
      "audio/webm;codecs=opus",
      "audio/webm",
      "audio/mp4"
    ];
    const mimeType = mimeChoices.find((type) =>
      MediaRecorder.isTypeSupported(type)
    );
    voiceInputRecorder = mimeType
      ? new MediaRecorder(voiceInputStream, { mimeType })
      : new MediaRecorder(voiceInputStream);

    voiceInputChunks = [];
    voiceInputCancelRequested = false;
    voiceInputStartTime = Date.now();
    $("message-input").disabled = true;
    $("voice-input-toggle").textContent = "Stop & send";
    $("voice-input-toggle").classList.add("is-recording");
    $("voice-input-cancel").hidden = false;
    $("voice-input-retry").hidden = true;
    setVoiceInputStatus("Recording… click Stop & send when you’re done.");

    voiceInputRecorder.addEventListener("dataavailable", (event) => {
      if (event.data?.size) voiceInputChunks.push(event.data);
    });

    voiceInputRecorder.addEventListener("error", (event) => {
      setVoiceInputStatus(
        `Recording failed: ${String(event.error?.message || "microphone error")}`
      );
    });

    voiceInputRecorder.addEventListener("stop", async () => {
      releaseVoiceInputStream();
      $("voice-input-toggle").textContent = "Mic";
      $("voice-input-toggle").classList.remove("is-recording");
      $("voice-input-cancel").hidden = true;

      if (voiceInputCancelRequested) {
        voiceInputChunks = [];
        $("message-input").disabled = false;
        setVoiceInputStatus("Recording canceled; nothing was sent.");
        return;
      }

      const durationSeconds = Math.max(
        0.1,
        (Date.now() - voiceInputStartTime) / 1000
      );
      const blob = new Blob(voiceInputChunks, {
        type: voiceInputRecorder?.mimeType || "audio/webm"
      });
      voiceInputChunks = [];
      lastVoiceRecordingBlob = blob;
      lastVoiceRecordingDuration = durationSeconds;
      await transcribeAndSendVoice(blob, durationSeconds);
    });

    voiceInputRecorder.start(250);
    window.voiceInputMaxDurationTimer = setTimeout(() => {
      if (voiceInputRecorder?.state === "recording") {
        setVoiceInputStatus("Five-minute recording limit reached; transcribing…");
        voiceInputRecorder.stop();
      }
    }, MAX_VOICE_RECORDING_MS);
  } catch (error) {
    releaseVoiceInputStream();
    $("message-input").disabled = false;
    $("voice-input-toggle").textContent = "Mic";
    $("voice-input-toggle").classList.remove("is-recording");
    $("voice-input-cancel").hidden = true;
    setVoiceInputStatus(
      `Could not start microphone recording: ${String(error?.message ?? error)}`
    );
  }
}

function stopVoiceInputRecording(cancel = false) {
  if (!voiceInputRecorder || voiceInputRecorder.state !== "recording") return;
  voiceInputCancelRequested = cancel;
  clearTimeout(window.voiceInputMaxDurationTimer);
  voiceInputRecorder.stop();
}

$("voice-input-toggle").addEventListener("click", () => {
  if (voiceInputRecorder?.state === "recording") {
    stopVoiceInputRecording(false);
  } else {
    void startVoiceInputRecording();
  }
});

$("voice-input-cancel").addEventListener("click", () => {
  stopVoiceInputRecording(true);
});

$("voice-input-retry").addEventListener("click", () => {
  if (lastVoiceRecordingBlob) {
    void transcribeAndSendVoice(lastVoiceRecordingBlob, lastVoiceRecordingDuration);
  }
});
'@

Append-File "src\chat.css" @'

#voice-input-status {
  display: block;
  padding: 0 14px 6px;
  color: #b5bac1;
  font-size: 11px;
}
#voice-input-toggle.is-recording {
  background: #b8322a;
  border-color: #ff8b82;
  color: #fff;
}
#voice-input-cancel, #voice-input-retry {
  white-space: nowrap;
}
'@

Write-Host "Voice input and Venice Private STT generated."
