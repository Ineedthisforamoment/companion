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
    throw "Required generated app file not found: $path"
  }
}

$jsNow = Read-Source "src\chat.js"
if ($jsNow.Contains("PROACTIVE_GAME_COMMENTS_V1")) {
  throw "The proactive game-comment update appears to have already run."
}

# The cooldown below applies only to the periodic watcher.
# User-requested analysis calls bypass it.
Replace-Text "src\chat.js" `
  'const SCREEN_ANALYSIS_COOLDOWN_MS = 5 * 60 * 1000;' `
  'const SCREEN_AUTONOMOUS_ANALYSIS_COOLDOWN_MS = 150 * 1000;'

# Track background analysis separately from all analyses.
Replace-Text "src\chat.js" `
  'lastAnalysisAt: 0,' `
  @'
lastAnalysisAt: 0,
  lastAutonomousAnalysisAt: 0,
'@

$oldCooldownCheck = @'
    const cooldownElapsed = !screenSessionMemory.lastAnalysisAt ||
      Date.now() - screenSessionMemory.lastAnalysisAt >= SCREEN_ANALYSIS_COOLDOWN_MS;
'@

$newCooldownCheck = @'
    const lastAutonomousAnalysisAt = getLastAutonomousScreenAnalysisAt();
    const cooldownElapsed = !lastAutonomousAnalysisAt ||
      Date.now() - lastAutonomousAnalysisAt >= SCREEN_AUTONOMOUS_ANALYSIS_COOLDOWN_MS;
'@

Replace-Text "src\chat.js" $oldCooldownCheck $newCooldownCheck

# Only the automatic watcher advances the autonomous-analysis clock.
$oldWatchAnalysis = @'
      const pending = screenWatch.pendingObservation;
      await analyzeSelectedObservation(pending);
      screenWatch.pendingObservation = null;
'@

$newWatchAnalysis = @'
      const pending = screenWatch.pendingObservation;
      const analysis = await analyzeSelectedObservation(pending);
      screenWatch.pendingObservation = null;
      recordAutonomousScreenAnalysis();
      queueProactiveGameComment(analysis, pending);
'@

Replace-Text "src\chat.js" $oldWatchAnalysis $newWatchAnalysis

# Add a persistent, user-controlled setting beside the Watch status.
Replace-Text "src\chat.html" @'
        <small id="screen-watch-status">Screen watch: Off</small>
'@ @'
        <small id="screen-watch-status">Screen watch: Off</small>
        <label id="proactive-game-comments-setting">
          <input id="proactive-game-comments-enabled" type="checkbox" checked />
          Allow Ember to chime in about the game
        </label>
        <small id="proactive-game-comments-status">
          Only while the conversation is about the game
        </small>
'@

# Mark proactive assistant messages in chat history and the UI.
Replace-Text "src-tauri\src\chat.rs" @'
    #[serde(default)]
    pub interrupted: bool,
'@ @'
    #[serde(default)]
    pub interrupted: bool,
    #[serde(default)]
    pub proactive: bool,
'@

$chatRust = Read-Source "src-tauri\src\chat.rs"
if (-not $chatRust.Contains("interrupted: false")) {
  throw "Could not find the normal chat-message constructors."
}
$chatRust = $chatRust.Replace(
  "interrupted: false",
  "interrupted: false, proactive: false"
)
Write-Source "src-tauri\src\chat.rs" $chatRust

Replace-Text "src-tauri\src\chat.rs" @'
        interrupted,
    };
'@ @'
        interrupted,
        proactive: false,
    };
'@

Replace-Text "src\chat.js" @'
  outer.className = `message ${message.role}${pending ? " pending" : ""}`;
'@ @'
  outer.className = `message ${message.role}${pending ? " pending" : ""}${message.proactive ? " proactive" : ""}`;
'@

# Register the two proactive-comment commands with Tauri.
Replace-Text "src-tauri\src\lib.rs" @'
            chat::send_message,
            chat::cancel_message,
'@ @'
            chat::send_message,
            chat::generate_proactive_game_comment,
            chat::save_proactive_game_comment,
            chat::cancel_message,
'@

Append-File "src-tauri\src\chat.rs" @'

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct ProactiveGameDecision {
    topic: String,
    should_chime: bool,
    #[serde(default)]
    comment: String,
    #[serde(default)]
    emotion: Option<String>,
}

#[tauri::command]
pub async fn generate_proactive_game_comment(
    window_title: String,
    screen_summary: String,
    screen_delta: String,
    milestones: Vec<String>,
    app: AppHandle,
    stage: State<'_, Stage>,
    prefs_state: State<'_, PreferencesState>,
) -> Result<Option<Message>, String> {
    let info = stage.0.lock().unwrap().clone();
    if info.character.is_empty() {
        return Ok(None);
    }

    let history = load_history(&app, &info.character)?;
    if !history.iter().any(|message| message.role == "user") {
        return Ok(None);
    }

    let key = key_entry()?
        .get_password()
        .map_err(|_| "Add your Venice API key in Settings first.".to_string())?;
    let prefs = get_preferences(&app, &prefs_state);

    let mut messages = vec![json!({
        "role": "system",
        "content": system_prompt(&app, &info)
    })];

    // Give the topic check only recent chat, not the entire saved conversation.
    for message in history
        .iter()
        .skip(history.len().saturating_sub(10))
    {
        let content = match &message.emotion {
            Some(emotion) => format!("[{emotion}] {}", message.content),
            None => message.content.clone(),
        };
        messages.push(json!({
            "role": message.role,
            "content": content
        }));
    }

    let summary: String = screen_summary.chars().take(1200).collect();
    let delta: String = screen_delta.chars().take(800).collect();
    let milestone_text = milestones
        .into_iter()
        .take(4)
        .map(|item| item.chars().take(300).collect::<String>())
        .collect::<Vec<_>>()
        .join("\n");

    messages.push(json!({
        "role": "system",
        "content": format!(
            "AUTONOMOUS GAME-COMMENT DECISION. The screen observation is a recent \
             summary from the selected window, not raw live pixels. First decide whether \
             the current conversation is clearly about this game. Judge from the recent \
             user/assistant conversation, not from the screen event itself. If the most \
             recent user topic is unrelated or the topic is ambiguous, set topic to \
             other or uncertain and shouldChime to false. A later clear return to game \
             talk should resume eligibility automatically. If the topic is game-related, \
             decide whether the change is genuinely worth a brief spontaneous remark. \
             Skip routine, repetitive, uncertain, or low-value changes. Never inject a \
             game comment into an unrelated conversation. Do not claim to see raw live \
             frames. Return strict JSON only, with keys topic (game, other, or uncertain), \
             shouldChime (boolean), comment (one concise in-character line, at most \
             30 words, or empty), and emotion (one allowed emotion or empty). Do not put \
             prose or an emotion tag outside the JSON.\n\
             Selected window: {window_title}\n\
             Latest screen summary: {summary}\n\
             Material change: {delta}\n\
             Visible milestone evidence: {milestone_text}\n\
             Allowed emotions: {}",
            info.emotions.join(", ")
        )
    }));

    let prompt_chars = serde_json::to_string(&messages)
        .map(|text| text.chars().count())
        .unwrap_or(0);

    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(60))
        .build()
        .map_err(|_| "Could not prepare the proactive-comment request.".to_string())?;

    let response = client
        .post(API_URL)
        .bearer_auth(&key)
        .json(&json!({
            "model": prefs.model,
            "messages": messages,
            "stream": false,
            "temperature": 0.55,
            "max_completion_tokens": 180,
            "venice_parameters": {
                "include_venice_system_prompt": false,
                "disable_thinking": true,
                "strip_thinking_response": true
            }
        }))
        .send()
        .await
        .map_err(|_| "Could not reach Venice for the game-comment check.".to_string())?;

    let status = response.status();
    if !status.is_success() {
        let detail = response.text().await.unwrap_or_default();
        return Err(format!(
            "Proactive game-comment check failed (HTTP {status}): {}",
            detail.chars().take(180).collect::<String>()
        ));
    }

    let payload: Value = response
        .json()
        .await
        .map_err(|_| "Venice returned an unreadable proactive-comment response.".to_string())?;

    let raw_reply = match payload.pointer("/choices/0/message/content") {
        Some(Value::String(text)) => text.clone(),
        Some(Value::Array(parts)) => parts
            .iter()
            .filter_map(|part| part.get("text").and_then(Value::as_str))
            .collect::<Vec<_>>()
            .join("\n"),
        _ => String::new(),
    };

    // This topic-check request is billed as Chat, even when it decides to stay silent.
    let usage = payload.get("usage");
    let input_tokens = usage
        .and_then(|value| value.get("prompt_tokens"))
        .and_then(Value::as_i64)
        .unwrap_or_else(|| (prompt_chars as f64 / 4.0).ceil() as i64);
    let cached_tokens = usage
        .and_then(|value| value.pointer("/prompt_tokens_details/cached_tokens"))
        .and_then(Value::as_i64)
        .unwrap_or(0);
    let output_tokens = usage
        .and_then(|value| value.get("completion_tokens"))
        .and_then(Value::as_i64)
        .unwrap_or_else(|| (raw_reply.chars().count() as f64 / 4.0).ceil() as i64);

    crate::memory::record_token_usage_event(
        &app,
        &info.character,
        "chat",
        &prefs.model,
        input_tokens,
        cached_tokens,
        output_tokens,
    );

    let start = raw_reply.find('{')
        .ok_or_else(|| "Venice returned no JSON for the proactive-comment decision.".to_string())?;
    let end = raw_reply.rfind('}')
        .ok_or_else(|| "Venice returned incomplete JSON for the proactive-comment decision.".to_string())?;

    let decision: ProactiveGameDecision = serde_json::from_str(&raw_reply[start..=end])
        .map_err(|_| "Venice returned invalid JSON for the proactive-comment decision.".to_string())?;

    if decision.topic != "game" || !decision.should_chime {
        return Ok(None);
    }

    let comment = decision.comment.trim();
    if comment.is_empty() || comment.chars().count() > 240 {
        return Ok(None);
    }

    let (tagged_emotion, content) = split_emotion(comment, &info.emotions);
    let emotion = tagged_emotion.or_else(|| {
        decision.emotion
            .as_deref()
            .map(str::trim)
            .filter(|candidate| {
                info.emotions.iter().any(|allowed| {
                    allowed.eq_ignore_ascii_case(candidate)
                })
            })
            .map(str::to_lowercase)
    });

    if content.trim().is_empty() {
        return Ok(None);
    }

    let estimated = estimated_cost(&prefs.model, prompt_chars, raw_reply.chars().count());
    Ok(Some(Message {
        role: "assistant".into(),
        content,
        emotion,
        estimated_cost_usd: Some(estimated),
        interrupted: false,
        proactive: true,
    }))
}

#[tauri::command]
pub fn save_proactive_game_comment(
    message: Message,
    app: AppHandle,
    stage: State<'_, Stage>,
) -> Result<(), String> {
    if message.role != "assistant"
        || !message.proactive
        || message.content.trim().is_empty()
        || message.content.chars().count() > 240
    {
        return Err("That proactive game comment was not valid.".into());
    }

    let character = stage.0.lock().unwrap().character.clone();
    if character.is_empty() {
        return Err("No character is loaded.".into());
    }

    let mut history = load_history(&app, &character)?;
    history.push(message);
    save_history(&app, &character, &history)
}
'@

Append-File "src\chat.js" @'

/* PROACTIVE_GAME_COMMENTS_V1 */
const PROACTIVE_COMMENT_COOLDOWN_MS = 150 * 1000;
const PROACTIVE_COMMENT_WINDOW_MS = 60 * 60 * 1000;
const PROACTIVE_COMMENT_MAX_PER_HOUR = 24;
const PROACTIVE_PENDING_TTL_MS = 2 * 60 * 1000;
const PROACTIVE_COMMENT_LOG_PREFIX = "companion.proactiveGameComments.v1.";

let pendingProactiveGameComment = null;
let proactiveCommentRequestBusy = false;
let proactiveConversationRevision = 0;
let proactiveCommentFallbackLog = [];

function autonomousAnalysisStorageKey() {
  const target = selectedScreenWindow
    ? `${selectedScreenWindow.pid}:${selectedScreenWindow.id}`
    : "no-target";
  return `companion.autonomousScreenAnalysisAt.v1.${encodeURIComponent(target)}`;
}

function getLastAutonomousScreenAnalysisAt() {
  const memoryTime = Number(screenSessionMemory.lastAutonomousAnalysisAt || 0);
  let storedTime = 0;
  try {
    storedTime = Number(localStorage.getItem(autonomousAnalysisStorageKey())) || 0;
  } catch {}
  return Math.max(memoryTime, storedTime);
}

function recordAutonomousScreenAnalysis() {
  const now = Date.now();
  screenSessionMemory.lastAutonomousAnalysisAt = now;
  try {
    localStorage.setItem(autonomousAnalysisStorageKey(), String(now));
  } catch {}
}

function proactiveCommentLogKey(characterId) {
  return PROACTIVE_COMMENT_LOG_PREFIX + encodeURIComponent(characterId);
}

function loadProactiveCommentTimes(characterId) {
  const cutoff = Date.now() - PROACTIVE_COMMENT_WINDOW_MS;
  let times = proactiveCommentFallbackLog;

  try {
    const parsed = JSON.parse(
      localStorage.getItem(proactiveCommentLogKey(characterId)) || "[]"
    );
    if (Array.isArray(parsed)) {
      times = parsed.filter((value) =>
        Number.isFinite(Number(value)) && Number(value) > cutoff
      ).map(Number);
      proactiveCommentFallbackLog = times;
    }
  } catch {
    times = times.filter((value) => value > cutoff);
    proactiveCommentFallbackLog = times;
  }

  return times;
}

function proactiveCommentAllowedNow(characterId) {
  const now = Date.now();
  const times = loadProactiveCommentTimes(characterId);
  if (times.length >= PROACTIVE_COMMENT_MAX_PER_HOUR) return false;
  const last = times.at(-1) || 0;
  return !last || now - last >= PROACTIVE_COMMENT_COOLDOWN_MS;
}

function recordProactiveComment(characterId) {
  const times = loadProactiveCommentTimes(characterId);
  times.push(Date.now());
  proactiveCommentFallbackLog = times.slice(-PROACTIVE_COMMENT_MAX_PER_HOUR);
  try {
    localStorage.setItem(
      proactiveCommentLogKey(characterId),
      JSON.stringify(proactiveCommentFallbackLog)
    );
  } catch {}
}

function initializeProactiveGameComments() {
  const checkbox = $("proactive-game-comments-enabled");
  const control = $("proactive-game-comments-setting");
  const status = $("proactive-game-comments-status");
  const controlsArea = $("settings-main-actions");

  if (controlsArea && control) controlsArea.append(control);

  try {
    const saved = localStorage.getItem("companion.proactiveGameCommentsEnabled");
    checkbox.checked = saved === null ? true : saved === "true";
  } catch {
    checkbox.checked = true;
  }

  checkbox.addEventListener("change", () => {
    try {
      localStorage.setItem(
        "companion.proactiveGameCommentsEnabled",
        String(checkbox.checked)
      );
    } catch {}

    if (!checkbox.checked) pendingProactiveGameComment = null;
    status.textContent = checkbox.checked
      ? "Only while the conversation is about the game"
      : "Game comments are off";
  });
}

function queueProactiveGameComment(analysis, observation) {
  if (!screenWatch.active ||
      !$("proactive-game-comments-enabled").checked ||
      !analysis) {
    return;
  }

  const delta = String(analysis.delta || "").trim();
  const milestones = Array.isArray(analysis.milestone_candidates)
    ? analysis.milestone_candidates
        .map((item) => {
          const label = String(item?.label || "").trim();
          const evidence = String(item?.evidence || "").trim();
          return label && evidence ? `${label} — ${evidence}` : "";
        })
        .filter(Boolean)
    : [];

  // No meaningful visual change means no topic-check or chat-model request.
  if (!delta && milestones.length === 0) return;

  const characterId = $("character-name").textContent.trim();
  if (!proactiveCommentAllowedNow(characterId)) return;

  pendingProactiveGameComment = {
    createdAt: Date.now(),
    characterId,
    windowTitle: observation.title || selectedScreenWindow?.title || "Game window",
    screenSummary: String(analysis.current_summary || analysis.summary || "").trim(),
    screenDelta: delta,
    milestones
  };

  setTimeout(() => {
    void flushPendingProactiveGameComment();
  }, 0);
}

function proactiveAudioIsPlaying() {
  return ["voice-reply-audio", "voice-audio"].some((id) => {
    const audio = $(id);
    return audio && !audio.paused && !audio.ended;
  });
}

async function flushPendingProactiveGameComment() {
  const pending = pendingProactiveGameComment;
  if (!pending || proactiveCommentRequestBusy) return;

  if (Date.now() - pending.createdAt > PROACTIVE_PENDING_TTL_MS) {
    pendingProactiveGameComment = null;
    return;
  }

  if (!screenWatch.active ||
      !$("proactive-game-comments-enabled").checked ||
      pending.characterId !== $("character-name").textContent.trim()) {
    pendingProactiveGameComment = null;
    return;
  }

  // Never interrupt a reply, voice playback, or a draft the user is composing.
  if (busy || $("message-input").value.trim() || proactiveAudioIsPlaying()) return;
  if (!proactiveCommentAllowedNow(pending.characterId)) {
    pendingProactiveGameComment = null;
    return;
  }

  pendingProactiveGameComment = null;
  proactiveCommentRequestBusy = true;
  const revisionAtStart = proactiveConversationRevision;

  try {
    const message = await invoke("generate_proactive_game_comment", {
      windowTitle: pending.windowTitle,
      screenSummary: pending.screenSummary,
      screenDelta: pending.screenDelta,
      milestones: pending.milestones
    });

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

    if (!proactiveCommentAllowedNow(pending.characterId)) return;

    await invoke("save_proactive_game_comment", { message });
    recordProactiveComment(pending.characterId);

    const bubble = makeBubble(message);
    bubble.outer.classList.add("proactive");
    $("proactive-game-comments-status").textContent =
      `Ember chimed in at ${new Date().toLocaleTimeString([], {
        hour: "numeric", minute: "2-digit"
      })}`;

    await presentLiveReply(message, bubble);
  } catch (error) {
    $("proactive-game-comments-status").textContent =
      `Game comment skipped: ${String(error?.message ?? error)}`;
  } finally {
    proactiveCommentRequestBusy = false;
    if (pendingProactiveGameComment) {
      setTimeout(() => {
        void flushPendingProactiveGameComment();
      }, 0);
    }
  }
}

initializeProactiveGameComments();

// A user turn makes the topic gate re-evaluate the latest conversation.
// New chat also invalidates any in-flight autonomous comment.
$("composer").addEventListener("submit", (event) => {
  if ($("message-input").value.trim()) proactiveConversationRevision += 1;
}, true);

$("new-chat").addEventListener("click", () => {
  proactiveConversationRevision += 1;
  pendingProactiveGameComment = null;
}, true);

$("message-input").addEventListener("input", () => {
  if (!$("message-input").value.trim() && pendingProactiveGameComment) {
    void flushPendingProactiveGameComment();
  }
});

// Wait until normal chat replies finish before considering a queued comment.
const setBusyBeforeProactiveComments = setBusy;
setBusy = function(value) {
  setBusyBeforeProactiveComments(value);
  if (!value && pendingProactiveGameComment) {
    setTimeout(() => {
      void flushPendingProactiveGameComment();
    }, 0);
  }
};

for (const audioId of ["voice-reply-audio", "voice-audio"]) {
  const audio = $(audioId);
  if (audio) {
    audio.addEventListener("ended", () => {
      if (pendingProactiveGameComment) {
        void flushPendingProactiveGameComment();
      }
    });
  }
}
'@

Append-File "src\chat.css" @'

#proactive-game-comments-setting {
  display: flex;
  align-items: center;
  gap: 7px;
  color: #f2f3f5;
  font-size: 12px;
}
#proactive-game-comments-setting input {
  accent-color: #5865f2;
}
#proactive-game-comments-status {
  display: block;
  color: #b5bac1;
  font-size: 11px;
}
.message.assistant.proactive {
  border: 1px solid rgba(88, 101, 242, .45);
}
.message.assistant.proactive::before {
  content: "GAME CHIME";
  display: block;
  margin-bottom: 4px;
  color: #aeb5ff;
  font-size: 9px;
  font-weight: 700;
  letter-spacing: .08em;
}
'@

Write-Host "Autonomous game comments, topic gating, separate on-demand cooldown, and rate limits added."
