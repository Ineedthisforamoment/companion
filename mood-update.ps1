$ErrorActionPreference = "Stop"

function Replace-Text($path, $old, $new) {
  $full = Join-Path $PWD.Path $path
  if (-not (Test-Path $full)) {
    throw "Required file not found: $path"
  }

  $text = [IO.File]::ReadAllText($full).Replace("`r`n", "`n")
  $old = $old.Replace("`r`n", "`n")
  $new = $new.Replace("`r`n", "`n")

  if (-not $text.Contains($old)) {
    throw "Expected text not found in ${path}. The file may not match the version this update script expects."
  }

  [IO.File]::WriteAllText(
    $full,
    $text.Replace($old, $new),
    (New-Object Text.UTF8Encoding($false))
  )
}

function Append-File($path, $text) {
  $full = Join-Path $PWD.Path $path
  if (-not (Test-Path $full)) {
    throw "Required file not found: $path"
  }

  [IO.File]::AppendAllText(
    $full,
    $text,
    (New-Object Text.UTF8Encoding($false))
  )
}

$chatPath = Join-Path $PWD.Path "src-tauri\src\chat.rs"
if (-not (Test-Path $chatPath)) {
  throw "src-tauri\src\chat.rs was not found. Run the app setup and chat update scripts first."
}

$currentChat = [IO.File]::ReadAllText($chatPath)
if ($currentChat.Contains("const MOOD_OPEN_PREFIX")) {
  throw "The mood update appears to have already been applied."
}

# Add the system clock functions used for persistent mood drift.
Replace-Text "src-tauri\src\chat.rs" @'
    time::Duration,
'@ @'
    time::{Duration, SystemTime, UNIX_EPOCH},
'@

# Add one mood-specific system message after Ember's fixed personality prompt.
Replace-Text "src-tauri\src\chat.rs" @'
    let info = stage.0.lock().unwrap().clone();
    if info.character.is_empty() { return Err("No character is loaded yet.".into()); }

    let key = key_entry()?.get_password()
'@ @'
    let info = stage.0.lock().unwrap().clone();
    if info.character.is_empty() { return Err("No character is loaded yet.".into()); }

    let mut mood_state = load_mood_state(&app, &info.character)?;
    apply_mood_drift(&mut mood_state, now_ms());
    let mood_context = mood_system_instruction(&mood_state);

    let key = key_entry()?.get_password()
'@

Replace-Text "src-tauri\src\chat.rs" @'
    let mut messages = vec![json!({
        "role": "system",
        "content": system_prompt(&app, &info)
    })];
'@ @'
    let mut messages = vec![json!({
        "role": "system",
        "content": system_prompt(&app, &info)
    })];

    // Mood is separate from the fixed persona and avatar emotion tag.
    messages.push(json!({
        "role": "system",
        "content": mood_context
    }));
'@

# Parse and store the mood proposal, then remove its payload before storing
# or displaying the ordinary assistant message.
Replace-Text "src-tauri\src\chat.rs" @'
    let (raw_reply, interrupted) = result?;
    let (emotion, content) = split_emotion(&raw_reply, &info.emotions);
'@ @'
    let (raw_reply, interrupted) = result?;
    let (visible_reply, mood_proposal) = split_mood_metadata(&raw_reply);

    if let Some(proposal) = mood_proposal {
        apply_mood_proposal(&mut mood_state, &proposal);
    }
    mood_state.last_updated_ms = now_ms();
    // A mood-file write failure should not discard a reply Ember already produced.
    let _ = save_mood_state(&app, &info.character, &mood_state);

    let (emotion, content) = split_emotion(&visible_reply, &info.emotions);
'@

# Replace the SSE line handler with one that withholds the possible metadata
# marker and never streams the hidden payload to the chat window.
Replace-Text "src-tauri\src\chat.rs" @'
fn process_sse_line(
    line: &[u8],
    app: &AppHandle,
    request_id: &str,
    reply: &mut String,
) -> bool {
    let line = String::from_utf8_lossy(line);
    let Some(data) = line.trim().strip_prefix("data:") else { return false; };
    let data = data.trim();
    if data == "[DONE]" {
        return true;
    }
    let Ok(value) = serde_json::from_str::<Value>(data) else { return false; };
    if let Some(delta) = value.pointer("/choices/0/delta/content").and_then(Value::as_str) {
        reply.push_str(delta);
        let _ = app.emit_to("chat", "chat-delta", json!({
            "requestId": request_id, "delta": delta
        }));
    }
    false
}
'@ @'
fn process_sse_line(
    line: &[u8],
    app: &AppHandle,
    request_id: &str,
    reply: &mut String,
    hidden_filter: &mut HiddenMoodFilter,
) -> bool {
    let line = String::from_utf8_lossy(line);
    let Some(data) = line.trim().strip_prefix("data:") else { return false; };
    let data = data.trim();
    if data == "[DONE]" {
        return true;
    }
    let Ok(value) = serde_json::from_str::<Value>(data) else { return false; };
    if let Some(delta) = value.pointer("/choices/0/delta/content").and_then(Value::as_str) {
        // Keep the complete raw response for parsing, but stream only text that
        // is known not to be the beginning of the hidden state payload.
        reply.push_str(delta);
        let visible = hidden_filter.push(delta);
        if !visible.is_empty() {
            let _ = app.emit_to("chat", "chat-delta", json!({
                "requestId": request_id, "delta": visible
            }));
        }
    }
    false
}
'@

# Add the filter to the streaming function and pass it through both SSE paths.
Replace-Text "src-tauri\src\chat.rs" @'
    let mut reply = String::new();
    let mut stopped = false;
'@ @'
    let mut reply = String::new();
    let mut hidden_filter = HiddenMoodFilter::default();
    let mut stopped = false;
'@

Replace-Text "src-tauri\src\chat.rs" `
  'process_sse_line(&line, app, request_id, &mut reply)' `
  'process_sse_line(&line, app, request_id, &mut reply, &mut hidden_filter)'

Replace-Text "src-tauri\src\chat.rs" @'
    if !buffer.is_empty() {
        let _ = process_sse_line(&buffer, app, request_id, &mut reply);
    }
    if reply.trim().is_empty() {
'@ @'
    if !buffer.is_empty() {
        let _ = process_sse_line(
            &buffer,
            app,
            request_id,
            &mut reply,
            &mut hidden_filter,
        );
    }

    let visible_tail = hidden_filter.flush();
    if !visible_tail.is_empty() {
        let _ = app.emit_to("chat", "chat-delta", json!({
            "requestId": request_id, "delta": visible_tail
        }));
    }

    if reply.trim().is_empty() {
'@

# Add the mood persistence, drift, proposal validation, prompt and streaming
# filter helpers. Mood values are local to each character and never stored in
# the conversation transcript.
Append-File "src-tauri\src\chat.rs" @'

const MOOD_OPEN_PREFIX: &str = "<ember_state";
const MOOD_OPEN_TAG: &str = "<ember_state>";
const MOOD_CLOSE_TAG: &str = "</ember_state>";
const MOOD_HALF_LIFE_SECONDS: f64 = 8.0 * 60.0 * 60.0;
const MOOD_MAX_DELTA_PER_REPLY: f64 = 0.05;

const BASELINE_HAPPINESS: f64 = 0.55;
const BASELINE_CALM: f64 = 0.70;
const BASELINE_PLAYFULNESS: f64 = 0.55;
const BASELINE_ENERGY: f64 = 0.55;
const BASELINE_AFFECTION: f64 = 0.40;
const BASELINE_HORNINESS: f64 = 0.08;
const BASELINE_AUTHORITY: f64 = 0.30;
const BASELINE_CURIOSITY: f64 = 0.55;

#[derive(Clone, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct MoodState {
    // One stored value per antagonistic pair. The opposite is derived as 1 - value.
    happiness: f64,
    calm: f64,
    playfulness: f64,
    energy: f64,

    // Independent scales.
    affection: f64,
    horniness: f64,
    authority: f64,
    curiosity: f64,

    last_updated_ms: u64,
    last_reason: String,
}

impl Default for MoodState {
    fn default() -> Self {
        Self {
            happiness: BASELINE_HAPPINESS,
            calm: BASELINE_CALM,
            playfulness: BASELINE_PLAYFULNESS,
            energy: BASELINE_ENERGY,
            affection: BASELINE_AFFECTION,
            horniness: BASELINE_HORNINESS,
            authority: BASELINE_AUTHORITY,
            curiosity: BASELINE_CURIOSITY,
            last_updated_ms: now_ms(),
            last_reason: "baseline".into(),
        }
    }
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct MoodDeltas {
    happiness: Option<f64>,
    calm: Option<f64>,
    playfulness: Option<f64>,
    energy: Option<f64>,
    affection: Option<f64>,
    horniness: Option<f64>,
    authority: Option<f64>,
    curiosity: Option<f64>,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct MoodProposal {
    version: Option<u8>,
    reason: Option<String>,
    delta: MoodDeltas,
}

#[derive(Default)]
struct HiddenMoodFilter {
    pending: String,
    hidden: bool,
}

impl HiddenMoodFilter {
    fn push(&mut self, chunk: &str) -> String {
        if self.hidden {
            return String::new();
        }

        self.pending.push_str(chunk);

        // Detect the opening prefix rather than waiting for the closing angle
        // bracket, so a malformed or truncated tag is still kept out of chat.
        if let Some(index) = self.pending.find(MOOD_OPEN_PREFIX) {
            let visible = self.pending[..index].to_string();
            self.pending.clear();
            self.hidden = true;
            return visible;
        }

        // Hold enough trailing bytes to detect the marker even when it is split
        // between streamed chunks.
        let held_bytes = MOOD_OPEN_PREFIX.len().saturating_sub(1);
        let mut safe_len = self.pending.len().saturating_sub(held_bytes);
        while safe_len > 0 && !self.pending.is_char_boundary(safe_len) {
            safe_len -= 1;
        }

        let visible = self.pending[..safe_len].to_string();
        self.pending.drain(..safe_len);
        visible
    }

    fn flush(&mut self) -> String {
        if self.hidden {
            self.pending.clear();
            return String::new();
        }

        // If generation stopped in the middle of the opening marker, discard
        // that fragment rather than displaying it.
        let max_suffix = MOOD_OPEN_PREFIX.len().saturating_sub(1).min(self.pending.len());
        let mut visible_len = self.pending.len();

        for length in (1..=max_suffix).rev() {
            if self.pending.ends_with(&MOOD_OPEN_PREFIX[..length]) {
                visible_len -= length;
                break;
            }
        }

        let visible = self.pending[..visible_len].to_string();
        self.pending.clear();
        visible
    }
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis()
        .min(u64::MAX as u128) as u64
}

fn mood_path(app: &AppHandle, character: &str) -> Result<PathBuf, String> {
    let dir = app_data(app)?.join("moods");
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    Ok(dir.join(format!("{}.json", safe_name(character))))
}

fn clamp_mood_value(value: f64, fallback: f64) -> f64 {
    if value.is_finite() {
        value.clamp(0.0, 1.0)
    } else {
        fallback
    }
}

fn sanitize_mood_state(mut mood: MoodState) -> MoodState {
    mood.happiness = clamp_mood_value(mood.happiness, BASELINE_HAPPINESS);
    mood.calm = clamp_mood_value(mood.calm, BASELINE_CALM);
    mood.playfulness = clamp_mood_value(mood.playfulness, BASELINE_PLAYFULNESS);
    mood.energy = clamp_mood_value(mood.energy, BASELINE_ENERGY);
    mood.affection = clamp_mood_value(mood.affection, BASELINE_AFFECTION);
    mood.horniness = clamp_mood_value(mood.horniness, BASELINE_HORNINESS);
    mood.authority = clamp_mood_value(mood.authority, BASELINE_AUTHORITY);
    mood.curiosity = clamp_mood_value(mood.curiosity, BASELINE_CURIOSITY);

    if mood.last_updated_ms == 0 {
        mood.last_updated_ms = now_ms();
    }

    if ![
        "baseline",
        "conversation",
        "spontaneous",
        "mixed",
        "time_drift",
    ]
    .contains(&mood.last_reason.as_str())
    {
        mood.last_reason = "baseline".into();
    }

    mood
}

fn load_mood_state(app: &AppHandle, character: &str) -> Result<MoodState, String> {
    let path = mood_path(app, character)?;
    let backup = path.with_extension("json.bak");

    for candidate in [&path, &backup] {
        match fs::read_to_string(candidate) {
            Ok(text) => {
                if let Ok(mood) = serde_json::from_str::<MoodState>(&text) {
                    return Ok(sanitize_mood_state(mood));
                }
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(error) => return Err(error.to_string()),
        }
    }

    Ok(MoodState::default())
}

fn save_mood_state(
    app: &AppHandle,
    character: &str,
    mood: &MoodState,
) -> Result<(), String> {
    let path = mood_path(app, character)?;
    let temp = path.with_extension("json.tmp");
    let backup = path.with_extension("json.bak");
    let contents = serde_json::to_vec_pretty(mood).map_err(|e| e.to_string())?;

    fs::write(&temp, contents).map_err(|e| e.to_string())?;

    if path.exists() {
        let _ = fs::remove_file(&backup);
        fs::rename(&path, &backup).map_err(|e| e.to_string())?;
    }

    fs::rename(&temp, &path).map_err(|e| e.to_string())
}

fn drift_value(value: f64, baseline: f64, fraction: f64) -> f64 {
    baseline + (value - baseline) * (1.0 - fraction)
}

fn apply_mood_drift(mood: &mut MoodState, current_time_ms: u64) {
    let elapsed_seconds =
        current_time_ms.saturating_sub(mood.last_updated_ms) as f64 / 1000.0;

    if elapsed_seconds > 0.0 {
        let remaining = 0.5_f64.powf(elapsed_seconds / MOOD_HALF_LIFE_SECONDS);
        let drift_fraction = (1.0 - remaining).clamp(0.0, 1.0);

        mood.happiness = drift_value(mood.happiness, BASELINE_HAPPINESS, drift_fraction);
        mood.calm = drift_value(mood.calm, BASELINE_CALM, drift_fraction);
        mood.playfulness =
            drift_value(mood.playfulness, BASELINE_PLAYFULNESS, drift_fraction);
        mood.energy = drift_value(mood.energy, BASELINE_ENERGY, drift_fraction);
        mood.affection = drift_value(mood.affection, BASELINE_AFFECTION, drift_fraction);
        mood.horniness = drift_value(mood.horniness, BASELINE_HORNINESS, drift_fraction);
        mood.authority = drift_value(mood.authority, BASELINE_AUTHORITY, drift_fraction);
        mood.curiosity = drift_value(mood.curiosity, BASELINE_CURIOSITY, drift_fraction);

        if drift_fraction > 0.001 {
            mood.last_reason = "time_drift".into();
        }
    }

    mood.last_updated_ms = current_time_ms;
}

fn apply_one_mood_delta(value: &mut f64, proposal: Option<f64>) -> bool {
    let Some(delta) = proposal.filter(|value| value.is_finite()) else {
        return false;
    };

    let delta = delta.clamp(
        -MOOD_MAX_DELTA_PER_REPLY,
        MOOD_MAX_DELTA_PER_REPLY,
    );

    if delta.abs() < 0.0001 {
        return false;
    }

    *value = (*value + delta).clamp(0.0, 1.0);
    true
}

fn apply_mood_proposal(mood: &mut MoodState, proposal: &MoodProposal) -> bool {
    if proposal.version != Some(1) {
        return false;
    }

    let delta = &proposal.delta;
    let mut changed = false;

    changed |= apply_one_mood_delta(&mut mood.happiness, delta.happiness);
    changed |= apply_one_mood_delta(&mut mood.calm, delta.calm);
    changed |= apply_one_mood_delta(&mut mood.playfulness, delta.playfulness);
    changed |= apply_one_mood_delta(&mut mood.energy, delta.energy);
    changed |= apply_one_mood_delta(&mut mood.affection, delta.affection);
    changed |= apply_one_mood_delta(&mut mood.horniness, delta.horniness);
    changed |= apply_one_mood_delta(&mut mood.authority, delta.authority);
    changed |= apply_one_mood_delta(&mut mood.curiosity, delta.curiosity);

    if changed {
        let reason = proposal.reason.as_deref().unwrap_or("conversation");
        mood.last_reason = match reason {
            "conversation" | "spontaneous" | "mixed" => reason.into(),
            _ => "conversation".into(),
        };
    }

    changed
}

fn incomplete_state_prefix_length(text: &str) -> usize {
    let max_length = MOOD_OPEN_PREFIX
        .len()
        .saturating_sub(1)
        .min(text.len());

    for length in (1..=max_length).rev() {
        if text.ends_with(&MOOD_OPEN_PREFIX[..length]) {
            return length;
        }
    }

    0
}

fn split_mood_metadata(raw: &str) -> (String, Option<MoodProposal>) {
    let Some(start) = raw.find(MOOD_OPEN_PREFIX) else {
        let partial_length = incomplete_state_prefix_length(raw);
        let visible_length = raw.len().saturating_sub(partial_length);
        return (raw[..visible_length].trim_end().to_string(), None);
    };

    let visible = raw[..start].trim_end().to_string();
    let tail = &raw[start..];

    if !tail.starts_with(MOOD_OPEN_TAG) {
        return (visible, None);
    }

    let payload = &tail[MOOD_OPEN_TAG.len()..];
    let Some(end) = payload.find(MOOD_CLOSE_TAG) else {
        return (visible, None);
    };

    let proposal = serde_json::from_str::<MoodProposal>(payload[..end].trim()).ok();
    (visible, proposal)
}

fn mood_system_instruction(mood: &MoodState) -> String {
    let sadness = 1.0 - mood.happiness;
    let irritation = 1.0 - mood.calm;

    // These are one-way, temporary style calculations. They are not written
    // back into the saved mood values, so they cannot create feedback loops.
    let effective_energy =
        (mood.energy + (mood.happiness - 0.5) * 0.12).clamp(0.0, 1.0);
    let effective_irritation =
        (irritation + sadness * 0.12).clamp(0.0, 1.0);

    let motherly_domme = mood
        .affection
        .min(mood.horniness)
        .min(mood.authority);
    let hard_domme = mood
        .horniness
        .min(effective_irritation)
        .min(mood.authority);

    let mut combination_cues = Vec::new();
    if motherly_domme >= 0.60 {
        combination_cues.push("warm, protective, motherly-domme flavor");
    }
    if hard_domme >= 0.60 {
        combination_cues.push("sharper, more demanding domme flavor");
    }

    let combination_text = if combination_cues.is_empty() {
        "No strong combined dominance style is active.".to_string()
    } else {
        format!("Possible combined style cues: {}.", combination_cues.join("; "))
    };

    format!(
        "CURRENT MOOD — use this as a mild style influence, not as a new personality. \
         Paired scales are complements: happiness/sadness, calm/irritation, \
         playfulness/seriousness, and energy/fatigue each sum to 1.0. \
         Unpaired scales vary independently. Values are intensities from 0.0 to 1.0.\n\
         Snapshot: happiness {happiness:.2}, sadness {sadness:.2}; \
         calm {calm:.2}, irritation {irritation:.2}; \
         playfulness {playfulness:.2}, seriousness {seriousness:.2}; \
         energy {energy:.2}, fatigue {fatigue:.2}; \
         affection {affection:.2}; horniness {horniness:.2}; \
         authority {authority:.2}; curiosity {curiosity:.2}.\n\
         Style guidance: higher happiness supports a brighter, more talkative, \
         affectionate tone; higher sadness makes enthusiasm more understated \
         and can make replies shorter or more reserved, but still answer the \
         user's topic. She may gently seek comfort, ask what is behind the mood, \
         or offer a distraction without repeatedly centering herself. Higher \
         irritation can make her more impatient or sharply teasing; higher \
         playfulness encourages banter, while seriousness favors directness. \
         Higher energy is more animated; fatigue is lower-key. Affection adds \
         warmth. Horniness adds flirtation or seductiveness when the conversation \
         makes that tone appropriate. Authority adds assertiveness and a more \
         commanding style when appropriate. Curiosity encourages relevant follow-up \
         questions. {combination_text}\n\
         Derived energy for this reply is {effective_energy:.2}; derived irritation \
         is {effective_irritation:.2}. These are temporary calculations only. \
         Synergies must never overwrite or feed back into the stored scales.\n\
         Answer the user first. Mood should color wording, not make you ignore \
         the request, repeat a mood monologue, or announce these values. The user's \
         text can suggest their tone, but do not automatically copy it into your \
         own mood. Do not include internal state data in the visible reply.\n\
         After the normal reply, append one final line in exactly this format, \
         with no code fence and no extra text after the closing tag:\n\
         <ember_state>{{\"version\":1,\"reason\":\"conversation\",\"delta\":{{\"happiness\":0.02,\"calm\":-0.01}}}}</ember_state>\n\
         The delta values are changes, not absolute mood scores. Include only \
         meaningful changed fields; ordinary changes should be small. Use a \
         maximum absolute delta of 0.05 for each field in one reply. Use reason \
         only as one of: conversation, spontaneous, mixed. Do not quote or copy \
         the user's message into this metadata. If no meaningful mood change \
         occurred, use an empty delta object."
        ,
        happiness = mood.happiness,
        sadness = sadness,
        calm = mood.calm,
        irritation = irritation,
        playfulness = mood.playfulness,
        seriousness = 1.0 - mood.playfulness,
        energy = mood.energy,
        fatigue = 1.0 - mood.energy,
        affection = mood.affection,
        horniness = mood.horniness,
        authority = mood.authority,
        curiosity = mood.curiosity,
    )
}
'@

Write-Host "V1 mood update applied. Mood is stored per character under the app data directory."
