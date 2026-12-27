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
  "src-tauri\src\lib.rs"
)) {
  if (-not (Test-Path (Join-Path $PWD.Path $path))) {
    throw "Required generated file not found: $path"
  }
}

$chatJs = Read-Source "src\chat.js"
if ($chatJs.Contains("LOCAL_VOICE_REPLY_REPLAY_V1")) {
  throw "Voice reply replay already appears to be installed."
}

# Give each saved message a stable ID and optional local audio metadata.
Replace-Text "src-tauri\src\chat.rs" @'
pub struct Message {
    pub role: String,
'@ @'
pub struct Message {
    #[serde(default)]
    pub id: String,
    #[serde(default)]
    pub audio_file: Option<String>,
    #[serde(default)]
    pub audio_mime_type: Option<String>,
    #[serde(default)]
    pub audio_playback_rate: Option<f64>,
    pub role: String,
'@

# Add local audio metadata to normal user messages.
Replace-Text "src-tauri\src\chat.rs" @'
    context.push(Message {
        role: "user".into(), content: text.clone(), emotion: None,
        estimated_cost_usd: None, interrupted: false, proactive: false
    });
'@ @'
    context.push(Message {
        id: format!("{request_id}:user"),
        audio_file: None,
        audio_mime_type: None,
        audio_playback_rate: None,
        role: "user".into(), content: text.clone(), emotion: None,
        estimated_cost_usd: None, interrupted: false, proactive: false
    });
'@

# Add the request ID and empty audio metadata to the ordinary Ember reply.
Replace-Text "src-tauri\src\chat.rs" @'
    let assistant = Message {
        role: "assistant".into(),
        content,
        emotion: emotion.clone(),
        estimated_cost_usd: Some(cost),
        interrupted,
        proactive: false,
    };
'@ @'
    let assistant = Message {
        id: request_id.clone(),
        audio_file: None,
        audio_mime_type: None,
        audio_playback_rate: None,
        role: "assistant".into(),
        content,
        emotion: emotion.clone(),
        estimated_cost_usd: Some(cost),
        interrupted,
        proactive: false,
    };
'@

# Give the saved user message the same stable ID used in request context.
Replace-Text "src-tauri\src\chat.rs" @'
    saved.push(Message {
        role: "user".into(), content: text, emotion: None,
        estimated_cost_usd: None, interrupted: false, proactive: false
    });
'@ @'
    saved.push(Message {
        id: format!("{request_id}:user"),
        audio_file: None,
        audio_mime_type: None,
        audio_playback_rate: None,
        role: "user".into(), content: text, emotion: None,
        estimated_cost_usd: None, interrupted: false, proactive: false
    });
'@

# Proactive Ember comments also need IDs so their spoken audio can be replayed.
Replace-Text "src-tauri\src\chat.rs" @'
    Ok(Some(Message {
        role: "assistant".into(),
        content,
        emotion,
        estimated_cost_usd: Some(estimated),
        interrupted: false,
        proactive: true,
    }))
'@ @'
    Ok(Some(Message {
        id: format!(
            "proactive-{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap_or_default()
                .as_nanos()
        ),
        audio_file: None,
        audio_mime_type: None,
        audio_playback_rate: None,
        role: "assistant".into(),
        content,
        emotion,
        estimated_cost_usd: Some(estimated),
        interrupted: false,
        proactive: true,
    }))
'@

# Remove saved audio when the user clears this character's chat.
Replace-Text "src-tauri\src\chat.rs" @'
    for file in [&path, &backup_path(&path), &path.with_extension("json.tmp")] {
        if file.exists() {
            fs::remove_file(file).map_err(|e| e.to_string())?;
        }
    }
    Ok(())
}
'@ @'
    for file in [&path, &backup_path(&path), &path.with_extension("json.tmp")] {
        if file.exists() {
            fs::remove_file(file).map_err(|e| e.to_string())?;
        }
    }

    let audio_dir = app_data(&app)?
        .join("voice-replies")
        .join(safe_name(&character));
    if audio_dir.exists() {
        fs::remove_dir_all(audio_dir).map_err(|e| e.to_string())?;
    }

    Ok(())
}
'@

# Save an Ember reply's already-generated TTS audio in the local app-data folder.
Append-File "src-tauri\src\chat.rs" @'

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SavedVoiceReplyAudio {
    pub audio_file: String,
    pub audio_mime_type: String,
    pub audio_playback_rate: f64,
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VoiceReplyAudioData {
    pub data_url: String,
    pub audio_playback_rate: f64,
}

fn voice_reply_audio_extension(mime_type: &str) -> Result<&'static str, String> {
    match mime_type.split(';').next().unwrap_or("").trim() {
        "audio/mpeg" | "audio/mp3" => Ok("mp3"),
        "audio/wav" | "audio/x-wav" => Ok("wav"),
        "audio/ogg" => Ok("ogg"),
        "audio/mp4" | "audio/m4a" => Ok("m4a"),
        "audio/webm" => Ok("webm"),
        _ => Err(format!("Unsupported reply audio type: {mime_type}")),
    }
}

#[tauri::command]
pub fn save_voice_reply_audio(
    message_id: String,
    audio_base64: String,
    mime_type: String,
    playback_rate: f64,
    app: AppHandle,
    stage: State<'_, Stage>,
) -> Result<SavedVoiceReplyAudio, String> {
    if message_id.trim().is_empty() || audio_base64.len() > 35_000_000 {
        return Err("The reply audio is empty or too large to save.".into());
    }

    let extension = voice_reply_audio_extension(&mime_type)?;
    let normalized_mime = mime_type.split(';').next().unwrap_or("").trim().to_string();
    let bytes = STANDARD
        .decode(audio_base64)
        .map_err(|_| "The reply audio could not be decoded.".to_string())?;

    if bytes.is_empty() || bytes.len() > 25_000_000 {
        return Err("The reply audio must be under 25 MB.".into());
    }

    let character = stage.0.lock().unwrap().character.clone();
    if character.is_empty() {
        return Err("No character is loaded.".into());
    }

    let stem = safe_name(&message_id);
    let audio_dir = app_data(&app)?
        .join("voice-replies")
        .join(safe_name(&character));
    fs::create_dir_all(&audio_dir).map_err(|e| e.to_string())?;

    let filename = format!("{stem}.{extension}");
    fs::write(audio_dir.join(&filename), bytes).map_err(|e| e.to_string())?;

    let mut history = load_history(&app, &character)?;
    let Some(message) = history.iter_mut().rev().find(|message| {
        message.id == message_id && message.role == "assistant"
    }) else {
        let _ = fs::remove_file(audio_dir.join(&filename));
        return Err("The chat reply was not found; its audio was not saved.".into());
    };

    message.audio_file = Some(stem.clone());
    message.audio_mime_type = Some(normalized_mime.clone());
    message.audio_playback_rate = Some(
        if playback_rate.is_finite() {
            playback_rate.clamp(0.5, 2.0)
        } else {
            1.0
        }
    );

    save_history(&app, &character, &history)?;

    Ok(SavedVoiceReplyAudio {
        audio_file: stem,
        audio_mime_type: normalized_mime,
        audio_playback_rate: message.audio_playback_rate.unwrap_or(1.0),
    })
}

#[tauri::command]
pub fn read_voice_reply_audio(
    message_id: String,
    app: AppHandle,
    stage: State<'_, Stage>,
) -> Result<VoiceReplyAudioData, String> {
    let character = stage.0.lock().unwrap().character.clone();
    let history = load_history(&app, &character)?;
    let message = history
        .iter()
        .rev()
        .find(|message| message.id == message_id && message.role == "assistant")
        .ok_or_else(|| "That saved reply was not found.".to_string())?;

    let stem = message.audio_file.as_deref()
        .ok_or_else(|| "No saved voice audio is attached to that reply.".to_string())?;
    if stem.is_empty() || safe_name(stem) != stem {
        return Err("The saved voice audio reference is invalid.".into());
    }

    let mime_type = message.audio_mime_type.as_deref()
        .ok_or_else(|| "The saved voice audio type is missing.".to_string())?;
    let extension = voice_reply_audio_extension(mime_type)?;
    let audio_path = app_data(&app)?
        .join("voice-replies")
        .join(safe_name(&character))
        .join(format!("{stem}.{extension}"));
    let bytes = fs::read(audio_path)
        .map_err(|_| "The saved voice audio file could not be read.".to_string())?;

    Ok(VoiceReplyAudioData {
        data_url: format!(
            "data:{mime_type};base64,{}",
            STANDARD.encode(bytes)
        ),
        audio_playback_rate: message.audio_playback_rate.unwrap_or(1.0),
    })
}
'@

Replace-Text "src-tauri\src\lib.rs" `
  '            chat::generate_voice_preview,' `
  @'
            chat::generate_voice_preview,
            chat::save_voice_reply_audio,
            chat::read_voice_reply_audio,
'@

# Add a Replay button when a saved Ember voice clip exists in chat history.
Replace-Text "src\chat.js" @'
  outer.append(body);
'@ @'
  outer.append(body);
  if (message.audioFile && message.id) {
    addVoiceReplayButton(outer, message.id);
  }
'@

# Save the TTS response locally inside presentLiveReply, without regenerating it.
$chatJs = Read-Source "src\chat.js"
$presentStart = $chatJs.IndexOf("async function presentLiveReply")
$presentEnd = if ($presentStart -ge 0) {
  $chatJs.IndexOf("function initializeMuteToggle", $presentStart)
} else {
  -1
}
if ($presentStart -lt 0 -or $presentEnd -lt 0) {
  throw "Could not locate presentLiveReply in src\chat.js."
}

$presentFunction = $chatJs.Substring($presentStart, $presentEnd - $presentStart)
$saveMarker = '    liveSpeechObjectUrl = URL.createObjectURL(blob);'
$saveBlock = @'
    if (message.id) {
      try {
        const playbackRate = $("voice-model").value === "elevenlabs-tts-v4"
          ? Number($("voice-speed").value)
          : 1;
        const savedAudio = await invoke("save_voice_reply_audio", {
          messageId: message.id,
          audioBase64: audioDataUrl.slice(comma + 1),
          mimeType,
          playbackRate
        });
        message.audioFile = savedAudio.audioFile;
        message.audioMimeType = savedAudio.audioMimeType;
        message.audioPlaybackRate = savedAudio.audioPlaybackRate;
        addVoiceReplayButton(bubbleRef.outer, message.id);
      } catch (error) {
        console.warn("Could not save Ember's reply audio for replay:", error);
      }
    }

'@

if (-not $presentFunction.Contains("save_voice_reply_audio")) {
  if (-not $presentFunction.Contains($saveMarker)) {
    throw "Could not find the TTS playback point in presentLiveReply."
  }
  $presentFunction = $presentFunction.Replace($saveMarker, $saveBlock + $saveMarker)
  $chatJs = $chatJs.Substring(0, $presentStart) +
            $presentFunction +
            $chatJs.Substring($presentEnd)
  Write-Source "src\chat.js" $chatJs
}

Append-File "src\chat.js" @'

function addVoiceReplayButton(container, messageId) {
  for (const existing of container.querySelectorAll(".voice-replay-button")) {
    if (existing.dataset.messageId === messageId) return;
  }

  const button = document.createElement("button");
  button.className = "secondary voice-replay-button";
  button.type = "button";
  button.textContent = "Replay voice";
  button.dataset.messageId = messageId;
  button.addEventListener("click", () => {
    void replaySavedVoiceMessage(messageId, button);
  });
  container.append(button);
}

async function replaySavedVoiceMessage(messageId, button) {
  if (busy) return;

  button.disabled = true;
  try {
    stopLiveSpeech();

    const saved = await invoke("read_voice_reply_audio", { messageId });
    const comma = saved.dataUrl.indexOf(",");
    if (comma < 0) throw new Error("The saved audio could not be opened.");

    const mimeType = saved.dataUrl.slice(5, comma).split(";")[0] || "audio/mpeg";
    const binary = atob(saved.dataUrl.slice(comma + 1));
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) {
      bytes[i] = binary.charCodeAt(i);
    }

    const blob = new Blob([bytes], { type: mimeType });
    if (!blob.size) throw new Error("The saved audio file is empty.");

    liveSpeechObjectUrl = URL.createObjectURL(blob);
    const audio = $("voice-reply-audio");
    audio.src = liveSpeechObjectUrl;
    audio.volume = Number($("voice-volume").value) / 100;
    audio.playbackRate = Number(saved.audioPlaybackRate || 1);
    audio.hidden = false;
    $("voice-stop-reply").hidden = false;
    $("live-voice-status").hidden = false;
    $("live-voice-status").textContent = "Replaying Ember’s saved voice reply…";

    await audio.play();
  } catch (error) {
    $("live-voice-status").hidden = false;
    $("live-voice-status").textContent =
      `Could not replay this voice reply: ${String(error?.message ?? error)}`;
  } finally {
    button.disabled = false;
  }
}
'@

Append-File "src\chat.css" @'

.voice-replay-button {
  display: block;
  margin-top: 7px;
  padding: 5px 9px;
  font-size: 11px;
}
'@

Write-Host "Local replay buttons for Ember's spoken replies generated."
