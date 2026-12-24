$ErrorActionPreference = "Stop"

function Write-File($path, $text) {
  $full = Join-Path $PWD.Path $path
  New-Item -ItemType Directory -Force (Split-Path $full) | Out-Null
  [IO.File]::WriteAllText($full, $text, (New-Object Text.UTF8Encoding($false)))
}

function Replace-Text($path, $old, $new) {
  $full = Join-Path $PWD.Path $path
  $text = [IO.File]::ReadAllText($full)
  if (-not $text.Contains($old)) {
    throw "Expected text not found in ${path}: $old"
  }
  [IO.File]::WriteAllText($full, $text.Replace($old, $new), (New-Object Text.UTF8Encoding($false)))
}

# Make the character-folder helpers visible to the chat Rust module.
Replace-Text "src-tauri\src\lib.rs" "struct ArtFolder(PathBuf);" "pub(crate) struct ArtFolder(pub(crate) PathBuf);"
Replace-Text "src-tauri\src\lib.rs" "fn inside(root:" "pub(crate) fn inside(root:"

# Register the chat module and its state.
Replace-Text "src-tauri\src\lib.rs" "const IMAGE_TYPES:" "mod chat;`n`nconst IMAGE_TYPES:"
Replace-Text "src-tauri\src\lib.rs" ".manage(Mask::default())" ".manage(Mask::default()).manage(chat::Stage::default()).manage(chat::ActiveRequest::default()).manage(chat::PreferencesState::default())"

Replace-Text "src-tauri\src\lib.rs" @'
            set_hit_mask,
            list_characters,
'@ @'
            set_hit_mask,
            chat::set_stage,
            chat::get_chat,
            chat::clear_chat,
            chat::set_api_key,
            chat::remove_api_key,
            chat::test_connection,
            chat::get_settings,
            chat::set_preferences,
            chat::send_message,
            chat::cancel_message,
            chat::open_chat,
            chat::edit_persona,
            list_characters,
'@

# Add "Open chat" to the tray menu.
Replace-Text "src-tauri\src\lib.rs" 'let toggle = item("toggle", "Show / hide")?;' 'let toggle = item("toggle", "Show / hide")?; let chat_item = item("chat", "Open chat")?;'
Replace-Text "src-tauri\src\lib.rs" '&[&toggle, &character,' '&[&chat_item, &toggle, &character,'
$chatMenuArm = @'
        "chat" => chat::open(app),
        "folder" => {
'@
Replace-Text "src-tauri\src\lib.rs" '        "folder" => {' $chatMenuArm
Replace-Text "src-tauri\src\lib.rs" "            watch_cursor(window);" "            watch_cursor(window);`n            chat::create(app.handle())?;"
Replace-Text "src\main.js" 'await listen("reload-art",' 'await listen("set-emotion", (e) => attempt(() => setEmotion(e.payload))); await listen("reload-art",'

# Give the character stage the currently loaded identity and available expressions.
Replace-Text "src\main.js" '  await setEmotion(emotion);' '  await setEmotion(emotion); await invoke("set_stage", { character, emotions: Object.keys(emotions()) });'
Replace-Text "src\main.js" '  setTalking(talkTimer === null);' '  invoke("open_chat");'

# Let the chat window use the same Tauri commands.
Replace-Text "src-tauri\capabilities\default.json" '"windows": ["main"]' '"windows": ["main", "chat"]'

Write-File "src-tauri\src\chat.rs" @'
use crate::{inside, ArtFolder};
use futures_util::StreamExt;
use keyring::Entry;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    fs,
    path::PathBuf,
    process::Command,
    sync::{Arc, Mutex},
    time::Duration,
};
use tauri::{
    AppHandle, Emitter, Manager, State, WebviewUrl, WebviewWindowBuilder, WindowEvent,
};
use tokio_util::sync::CancellationToken;

const API_URL: &str = "https://api.venice.ai/api/v1/chat/completions";
const MODELS_URL: &str = "https://api.venice.ai/api/v1/models";
const CONTEXT_MESSAGES: usize = 30;

const MODEL_LIST: &[(&str, &str, f64, f64)] = &[
    ("z-ai-glm-5-3-flash", "GLM 5.3 Flash", 0.15, 0.50),
    ("deepseek-v4-1-flash-1214", "DeepSeek V4.1 Flash", 0.15, 0.60),
    ("venice-uncensored-1-2", "Venice Uncensored 1.2", 0.10, 0.45),
    ("grok-4-7", "Grok 4.7", 2.27, 6.80),
    ("obliteratus-kimi-k3-1-pro", "Obliteratus Kimi K3.1 Pro", 1.00, 5.00),
];

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Message {
    pub role: String,
    pub content: String,
    #[serde(default)]
    pub emotion: Option<String>,
    #[serde(default)]
    pub estimated_cost_usd: Option<f64>,
    #[serde(default)]
    pub interrupted: bool,
}

#[derive(Clone, Default)]
struct StageInfo {
    character: String,
    emotions: Vec<String>,
}

#[derive(Default)]
pub struct Stage(Mutex<StageInfo>);

#[derive(Default)]
pub struct ActiveRequest(Mutex<Option<(String, CancellationToken)>>);

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Preferences {
    pub model: String,
    pub max_tokens: u32,
}

impl Default for Preferences {
    fn default() -> Self {
        Self { model: MODEL_LIST[0].0.into(), max_tokens: 256 }
    }
}

#[derive(Default)]
pub struct PreferencesState(Mutex<Preferences>);

fn key_entry() -> Result<Entry, String> {
    Entry::new("companion", "venice-api-key").map_err(|e| e.to_string())
}

fn app_data(app: &AppHandle) -> Result<PathBuf, String> {
    app.path().app_data_dir().map_err(|e| e.to_string())
}

fn safe_name(name: &str) -> String {
    let cleaned: String = name.chars()
        .map(|c| if c.is_ascii_alphanumeric() || c == '-' || c == '_' { c } else { '_' })
        .collect();
    if cleaned.is_empty() { "character".into() } else { cleaned }
}

fn history_path(app: &AppHandle, character: &str) -> Result<PathBuf, String> {
    let dir = app_data(app)?.join("chats");
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    Ok(dir.join(format!("{}.json", safe_name(character))))
}

fn backup_path(path: &PathBuf) -> PathBuf {
    path.with_extension("json.bak")
}

fn load_history(app: &AppHandle, character: &str) -> Result<Vec<Message>, String> {
    if character.is_empty() {
        return Ok(Vec::new());
    }
    let path = history_path(app, character)?;
    let backup = backup_path(&path);

    for candidate in [&path, &backup] {
        match fs::read_to_string(candidate) {
            Ok(text) => {
                if let Ok(messages) = serde_json::from_str::<Vec<Message>>(&text) {
                    return Ok(messages);
                }
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(e.to_string()),
        }
    }

    if path.exists() || backup.exists() {
        return Err("Chat history could not be read. The backup file was checked too.".into());
    }
    Ok(Vec::new())
}

fn save_history(app: &AppHandle, character: &str, messages: &[Message]) -> Result<(), String> {
    let path = history_path(app, character)?;
    let temp = path.with_extension("json.tmp");
    let backup = backup_path(&path);
    let contents = serde_json::to_vec_pretty(messages).map_err(|e| e.to_string())?;

    fs::write(&temp, contents).map_err(|e| e.to_string())?;
    if path.exists() {
        let _ = fs::remove_file(&backup);
        fs::rename(&path, &backup).map_err(|e| e.to_string())?;
    }
    fs::rename(&temp, &path).map_err(|e| e.to_string())
}

fn preferences_path(app: &AppHandle) -> Result<PathBuf, String> {
    Ok(app_data(app)?.join("chat-settings.json"))
}

fn get_preferences(app: &AppHandle, state: &PreferencesState) -> Preferences {
    if let Ok(path) = preferences_path(app) {
        if let Ok(text) = fs::read_to_string(path) {
            if let Ok(prefs) = serde_json::from_str::<Preferences>(&text) {
                if MODEL_LIST.iter().any(|m| m.0 == prefs.model) {
                    *state.0.lock().unwrap() = prefs.clone();
                    return prefs;
                }
            }
        }
    }
    state.0.lock().unwrap().clone()
}

fn save_preferences(app: &AppHandle, prefs: &Preferences) -> Result<(), String> {
    let path = preferences_path(app)?;
    let text = serde_json::to_vec_pretty(prefs).map_err(|e| e.to_string())?;
    fs::write(path, text).map_err(|e| e.to_string())
}

pub fn create(app: &AppHandle) -> tauri::Result<()> {
    let window = WebviewWindowBuilder::new(app, "chat", WebviewUrl::App("chat.html".into()))
        .title("Ember — Chat")
        .inner_size(420.0, 620.0)
        .min_inner_size(320.0, 400.0)
        .visible(false)
        .build()?;
    let handle = window.clone();
    window.on_window_event(move |event| {
        if let WindowEvent::CloseRequested { api, .. } = event {
            api.prevent_close();
            let _ = handle.hide();
        }
    });
    Ok(())
}

pub fn open(app: &AppHandle) {
    if let Some(window) = app.get_webview_window("chat") {
        let _ = window.show();
        let _ = window.unminimize();
        let _ = window.set_focus();
    }
}

#[tauri::command]
pub fn open_chat(app: AppHandle) {
    open(&app);
}

#[tauri::command]
pub fn set_stage(
    character: String,
    emotions: Vec<String>,
    app: AppHandle,
    stage: State<'_, Stage>,
    active: State<'_, ActiveRequest>,
) {
    let changed = {
        let mut info = stage.0.lock().unwrap();
        let changed = info.character != character;
        *info = StageInfo { character, emotions };
        changed
    };
    if changed {
        if let Some((_, token)) = active.0.lock().unwrap().as_ref() {
            token.cancel();
        }
        let _ = app.emit("character-changed", ());
    }
}

#[tauri::command]
pub fn set_api_key(key: String) -> Result<(), String> {
    let key = key.trim();
    if key.is_empty() {
        return Err("Paste your Venice API key first.".into());
    }
    key_entry()?.set_password(key).map_err(|e| e.to_string())
}

#[tauri::command]
pub fn remove_api_key() -> Result<(), String> {
    let entry = key_entry()?;
    if entry.get_password().is_ok() {
        entry.delete_credential().map_err(|e| e.to_string())?;
    }
    Ok(())
}

#[tauri::command]
pub async fn test_connection() -> Result<(), String> {
    let key = key_entry()?.get_password()
        .map_err(|_| "Add your Venice API key first.".to_string())?;
    let response = reqwest::Client::new()
        .get(MODELS_URL)
        .bearer_auth(key)
        .timeout(Duration::from_secs(20))
        .send().await.map_err(|_| "Could not reach Venice. Check your internet connection.".to_string())?;
    match response.status().as_u16() {
        200..=299 => Ok(()),
        401 => Err("Venice did not accept that API key.".into()),
        402 => Err("Your Venice API balance is too low.".into()),
        429 => Err("Venice is rate-limiting requests. Wait a moment and retry.".into()),
        code => Err(format!("Venice connection test failed (HTTP {code}).")),
    }
}

#[tauri::command]
pub fn get_settings(
    app: AppHandle,
    state: State<'_, PreferencesState>,
) -> Result<Value, String> {
    let prefs = get_preferences(&app, &state);
    let has_key = key_entry()?.get_password().is_ok();
    let models: Vec<Value> = MODEL_LIST.iter().map(|(id, name, input, output)| {
        json!({
            "id": id, "name": name, "privacy": "Private",
            "inputPerMillion": input, "outputPerMillion": output
        })
    }).collect();
    Ok(json!({
        "model": prefs.model,
        "maxTokens": prefs.max_tokens,
        "hasKey": has_key,
        "models": models
    }))
}

#[tauri::command]
pub fn set_preferences(
    model: String,
    max_tokens: u32,
    app: AppHandle,
    state: State<'_, PreferencesState>,
) -> Result<(), String> {
    if !MODEL_LIST.iter().any(|m| m.0 == model) {
        return Err("That model is not in the approved Private model list.".into());
    }
    if ![128, 256, 512].contains(&max_tokens) {
        return Err("Choose a reply length of 128, 256, or 512 tokens.".into());
    }
    let prefs = Preferences { model, max_tokens };
    save_preferences(&app, &prefs)?;
    *state.0.lock().unwrap() = prefs;
    Ok(())
}

fn system_prompt(app: &AppHandle, info: &StageInfo) -> String {
    let art = app.state::<ArtFolder>();
    let persona = inside(&art.0, &info.character)
        .ok()
        .and_then(|dir| fs::read_to_string(dir.join("persona.txt")).ok())
        .map(|s| s.trim_start_matches('\u{feff}').trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| format!(
            "You are {}, a warm, witty desktop companion.", info.character
        ));

    format!(
        "{persona}\n\nStay in character. Keep replies casual and concise. \
         You cannot see the user's screen yet, so never pretend that you can. \
         Start every reply with one emotion tag in square brackets, choosing only from: {}.",
        info.emotions.join(", ")
    )
}

fn split_emotion(reply: &str, emotions: &[String]) -> (Option<String>, String) {
    let reply = reply.trim();
    if let Some((tag, text)) = reply.strip_prefix('[').and_then(|r| r.split_once(']')) {
        let tag = tag.trim().to_lowercase();
        if emotions.iter().any(|e| e.eq_ignore_ascii_case(&tag)) {
            return (Some(tag), text.trim().to_string());
        }
    }
    (None, reply.to_string())
}

fn rate(model: &str) -> (f64, f64) {
    MODEL_LIST.iter().find(|m| m.0 == model)
        .map(|m| (m.2, m.3)).unwrap_or((0.15, 0.50))
}

fn estimated_cost(model: &str, prompt_chars: usize, reply_chars: usize) -> f64 {
    let (input_rate, output_rate) = rate(model);
    let input_tokens = (prompt_chars as f64 / 4.0).ceil();
    let output_tokens = (reply_chars as f64 / 4.0).ceil();
    (input_tokens * input_rate + output_tokens * output_rate) / 1_000_000.0
}

#[tauri::command]
pub fn get_chat(
    app: AppHandle,
    stage: State<'_, Stage>,
) -> Result<Value, String> {
    let info = stage.0.lock().unwrap().clone();
    let messages = load_history(&app, &info.character)?;
    let cost: f64 = messages.iter()
        .filter_map(|m| m.estimated_cost_usd)
        .sum();
    Ok(json!({
        "character": info.character,
        "emotions": info.emotions,
        "messages": messages,
        "estimatedCostUsd": cost,
        "hasKey": key_entry()?.get_password().is_ok()
    }))
}

#[tauri::command]
pub fn clear_chat(app: AppHandle, stage: State<'_, Stage>) -> Result<(), String> {
    let character = stage.0.lock().unwrap().character.clone();
    if character.is_empty() {
        return Ok(());
    }
    let path = history_path(&app, &character)?;
    for file in [&path, &backup_path(&path), &path.with_extension("json.tmp")] {
        if file.exists() {
            fs::remove_file(file).map_err(|e| e.to_string())?;
        }
    }
    Ok(())
}

#[tauri::command]
pub fn edit_persona(app: AppHandle, stage: State<'_, Stage>) -> Result<(), String> {
    let character = stage.0.lock().unwrap().character.clone();
    let art = app.state::<ArtFolder>();
    let dir = inside(&art.0, &character)?;
    let path = dir.join("persona.txt");
    if !path.exists() {
        fs::write(&path, format!(
            "You are {}, a warm, witty desktop companion. Be casual, curious, playful, and kind.",
            character
        )).map_err(|e| e.to_string())?;
    }
    Command::new("notepad.exe").arg(path).spawn()
        .map_err(|e| format!("Could not open the personality file: {e}"))?;
    Ok(())
}

#[tauri::command]
pub fn cancel_message(
    request_id: String,
    active: State<'_, ActiveRequest>,
) -> Result<(), String> {
    let guard = active.0.lock().unwrap();
    match guard.as_ref() {
        Some((id, token)) if id == &request_id => {
            token.cancel();
            Ok(())
        }
        _ => Err("There is no matching reply to stop.".into()),
    }
}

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

async fn stream_reply(
    app: &AppHandle,
    request_id: &str,
    key: &str,
    model: &str,
    max_tokens: u32,
    messages: Vec<Value>,
    cancel: CancellationToken,
) -> Result<(String, bool), String> {
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(90))
        .build().map_err(|_| "Could not prepare the Venice request.".to_string())?;
    let response = client.post(API_URL)
        .bearer_auth(key)
        .json(&json!({
            "model": model,
            "messages": messages,
            "stream": true,
            "max_completion_tokens": max_tokens,
            "venice_parameters": {
                "include_venice_system_prompt": false,
                "disable_thinking": true,
                "strip_thinking_response": true
            }
        }))
        .send().await
        .map_err(|_| "Could not reach Venice. Check your internet connection and retry.".to_string())?;

    if !response.status().is_success() {
        return Err(match response.status().as_u16() {
            401 => "Venice did not accept that API key.".into(),
            402 => "Your Venice API balance is too low.".into(),
            429 => "Venice is rate-limiting requests. Wait a moment and retry.".into(),
            code => format!("Venice returned HTTP {code}. Check the model setting and try again."),
        });
    }

    let mut stream = response.bytes_stream();
    let mut buffer = Vec::<u8>::new();
    let mut reply = String::new();
    let mut stopped = false;
    let mut done = false;

    loop {
        let next = tokio::select! {
            _ = cancel.cancelled() => {
                stopped = true;
                break;
            }
            item = stream.next() => item,
        };

        match next {
            Some(Ok(bytes)) => {
                buffer.extend_from_slice(&bytes);
                while let Some(index) = buffer.iter().position(|b| *b == b'\n') {
                    let line: Vec<u8> = buffer.drain(..=index).collect();
                    if process_sse_line(&line, app, request_id, &mut reply) {
                        done = true;
                        break;
                    }
                }
                if done { break; }
            }
            Some(Err(_)) => {
                if reply.is_empty() {
                    return Err("The connection dropped before Ember could reply.".into());
                }
                stopped = true;
                break;
            }
            None => break,
        }
    }

    if !buffer.is_empty() {
        let _ = process_sse_line(&buffer, app, request_id, &mut reply);
    }
    if reply.trim().is_empty() {
        return Err("Stopped before a reply arrived. Your draft is still available to resend.".into());
    }
    Ok((reply, stopped))
}

#[tauri::command]
pub async fn send_message(
    text: String,
    request_id: String,
    app: AppHandle,
    stage: State<'_, Stage>,
    active: State<'_, ActiveRequest>,
    prefs_state: State<'_, PreferencesState>,
) -> Result<Message, String> {
    let text = text.trim().to_string();
    if text.is_empty() { return Err("Write a message first.".into()); }
    if text.chars().count() > 10_000 {
        return Err("That message is too long. Keep it under 10,000 characters.".into());
    }

    let info = stage.0.lock().unwrap().clone();
    if info.character.is_empty() { return Err("No character is loaded yet.".into()); }

    let key = key_entry()?.get_password()
        .map_err(|_| "Add your Venice API key in Settings first.".to_string())?;
    let prefs = get_preferences(&app, &prefs_state);
    let history = load_history(&app, &info.character)?;

    let mut context = history.clone();
    context.push(Message {
        role: "user".into(), content: text.clone(), emotion: None,
        estimated_cost_usd: None, interrupted: false
    });

    let mut messages = vec![json!({
        "role": "system",
        "content": system_prompt(&app, &info)
    })];
    for message in context.iter().skip(context.len().saturating_sub(CONTEXT_MESSAGES)) {
        let content = match &message.emotion {
            Some(emotion) => format!("[{emotion}] {}", message.content),
            None => message.content.clone(),
        };
        messages.push(json!({ "role": message.role, "content": content }));
    }

    let prompt_chars = serde_json::to_string(&messages)
        .map(|s| s.chars().count()).unwrap_or(0);

    let cancel = CancellationToken::new();
    {
        let mut slot = active.0.lock().unwrap();
        if slot.is_some() {
            return Err("Ember is already replying.".into());
        }
        *slot = Some((request_id.clone(), cancel.clone()));
    }

    let result = stream_reply(
        &app, &request_id, &key, &prefs.model, prefs.max_tokens, messages, cancel
    ).await;

    {
        let mut slot = active.0.lock().unwrap();
        if slot.as_ref().map(|(id, _)| id == &request_id).unwrap_or(false) {
            *slot = None;
        }
    }

    let (raw_reply, interrupted) = result?;
    let (emotion, content) = split_emotion(&raw_reply, &info.emotions);
    if content.trim().is_empty() { return Err("Venice returned an empty reply.".into()); }

    let cost = estimated_cost(&prefs.model, prompt_chars, content.chars().count());
    let assistant = Message {
        role: "assistant".into(),
        content,
        emotion: emotion.clone(),
        estimated_cost_usd: Some(cost),
        interrupted,
    };

    let mut saved = history;
    saved.push(Message {
        role: "user".into(), content: text, emotion: None,
        estimated_cost_usd: None, interrupted: false
    });
    saved.push(assistant.clone());
    save_history(&app, &info.character, &saved)?;

    if let Some(emotion) = emotion {
        if stage.0.lock().unwrap().character == info.character {
            let _ = app.emit("set-emotion", emotion);
        }
    }
    Ok(assistant)
}
'@

Write-File "src\chat.html" @'
<!doctype html>
<html lang="en">
  <head>
    <meta charset="UTF-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <title>Ember — Chat</title>
    <link rel="stylesheet" href="chat.css" />
    <script type="module" src="chat.js"></script>
  </head>
  <body>
    <header>
      <div class="title-block">
        <strong id="character-name">Ember</strong>
        <small id="privacy-label">Venice API · Private model</small>
      </div>
      <div class="header-actions">
        <button id="new-chat" class="secondary" type="button">New chat</button>
        <button id="settings-toggle" class="secondary" type="button">Settings</button>
      </div>
    </header>

    <section id="settings" hidden>
      <div class="settings-row">
        <label for="model">Model</label>
        <select id="model"></select>
      </div>
      <div class="settings-row">
        <label for="reply-length">Reply length</label>
        <select id="reply-length">
          <option value="128">Short</option>
          <option value="256">Standard</option>
          <option value="512">Longer</option>
        </select>
      </div>
      <div class="key-row">
        <input id="api-key" type="password" placeholder="Venice API key" autocomplete="off" />
        <button id="save-key" type="button">Save key</button>
      </div>
      <div class="settings-actions">
        <button id="test-key" class="secondary" type="button">Test connection</button>
        <button id="remove-key" class="secondary" type="button">Remove key</button>
        <button id="edit-persona" class="secondary" type="button">Edit personality</button>
      </div>
      <small id="usage">Approximate API use this chat: $0.00000</small>
      <small class="privacy-note">The API key is stored in Windows Credential Manager. Chat history is stored on this PC.</small>
    </section>

    <main id="messages" aria-live="polite">
      <div id="empty-state">
        <strong>Say hello to Ember.</strong>
        <span>Your messages and her replies will appear here.</span>
      </div>
    </main>

    <p id="error" role="alert" hidden></p>

    <form id="composer">
      <textarea id="message-input" rows="1" placeholder="Message Ember…" aria-label="Message Ember"></textarea>
      <button id="send" type="submit">Send</button>
      <button id="stop" class="secondary" type="button" hidden>Stop</button>
    </form>
    <footer>Enter to send · Shift+Enter for a new line</footer>
  </body>
</html>
'@

Write-File "src\chat.css" @'
* { box-sizing: border-box; }
[hidden] { display: none !important; }
:root {
  color-scheme: dark;
  --bg: #211b1a;
  --surface: #2d2422;
  --surface-2: #40332e;
  --text: #f6ece4;
  --muted: #c0aca0;
  --accent: #b8322a;
}
body {
  margin: 0;
  height: 100vh;
  display: flex;
  flex-direction: column;
  background: var(--bg);
  color: var(--text);
  font: 14px/1.45 "Segoe UI", sans-serif;
}
header {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  padding: 12px 14px;
  background: var(--surface);
  border-bottom: 1px solid #493a35;
}
.title-block { display: flex; flex-direction: column; min-width: 0; }
.title-block strong { font-size: 16px; }
small, footer { color: var(--muted); font-size: 11px; }
.header-actions, .settings-actions { display: flex; flex-wrap: wrap; gap: 6px; }
button, select, input, textarea { font: inherit; }
button {
  border: 0;
  border-radius: 8px;
  padding: 9px 13px;
  background: var(--accent);
  color: white;
  cursor: pointer;
}
button:hover { filter: brightness(1.12); }
button:disabled { opacity: .55; cursor: default; }
button.secondary {
  background: #514039;
  padding: 8px 10px;
}
#settings {
  padding: 10px 14px;
  background: #302623;
  border-bottom: 1px solid #493a35;
  display: flex;
  flex-direction: column;
  gap: 8px;
}
.settings-row { display: grid; grid-template-columns: 95px 1fr; align-items: center; gap: 8px; }
.settings-row label { color: var(--muted); }
select, input, textarea {
  min-width: 0;
  border: 1px solid #6b5750;
  border-radius: 8px;
  padding: 9px 10px;
  background: #161211;
  color: var(--text);
}
.key-row { display: flex; gap: 8px; }
.key-row input { flex: 1; }
.privacy-note { line-height: 1.4; }
#messages {
  flex: 1;
  min-height: 0;
  overflow-y: auto;
  padding: 14px;
  display: flex;
  flex-direction: column;
  gap: 10px;
}
#empty-state {
  margin: auto;
  display: flex;
  flex-direction: column;
  gap: 5px;
  text-align: center;
  color: var(--muted);
}
#empty-state strong { color: var(--text); font-size: 16px; }
.message {
  max-width: 86%;
  padding: 9px 12px;
  border-radius: 12px;
  overflow-wrap: anywhere;
  white-space: pre-wrap;
}
.message.user { align-self: flex-end; background: #8c2b25; }
.message.assistant { align-self: flex-start; background: var(--surface-2); }
.message-body { white-space: pre-wrap; }
.message-meta { display: flex; gap: 8px; margin-top: 4px; color: #d3bcae; font-size: 10px; }
.message.pending .message-body { color: #e3cfc2; }
#error { margin: 0 14px 6px; color: #ffb4a8; overflow-wrap: anywhere; }
#composer { display: flex; align-items: flex-end; gap: 8px; padding: 10px 12px 6px; }
#message-input { flex: 1; resize: none; max-height: 140px; line-height: 1.4; }
footer { padding: 0 14px 9px; text-align: right; }
'@

Write-File "src\chat.js" @'
const { invoke } = window.__TAURI__.core;
const { listen } = window.__TAURI__.event;
const $ = (id) => document.getElementById(id);

let busy = false;
let requestId = null;
let activeBubble = null;
let currentSettings = null;

function errorText(error) {
  return String(error?.message ?? error ?? "Something went wrong.");
}

function showError(error) {
  $("error").textContent = error ? errorText(error) : "";
  $("error").hidden = !error;
}

function nearBottom() {
  const el = $("messages");
  return el.scrollHeight - el.scrollTop - el.clientHeight < 90;
}

function scrollIfFollowing(wasNearBottom) {
  if (wasNearBottom) $("messages").scrollTop = $("messages").scrollHeight;
}

function makeBubble(message, pending = false) {
  const wasNear = nearBottom();
  const outer = document.createElement("article");
  outer.className = `message ${message.role}${pending ? " pending" : ""}`;

  const body = document.createElement("div");
  body.className = "message-body";
  body.textContent = message.content ?? "";
  outer.append(body);

  if (message.emotion || message.interrupted) {
    const meta = document.createElement("div");
    meta.className = "message-meta";
    if (message.emotion) {
      const emotion = document.createElement("span");
      emotion.textContent = message.emotion;
      meta.append(emotion);
    }
    if (message.interrupted) {
      const stopped = document.createElement("span");
      stopped.textContent = "Stopped";
      meta.append(stopped);
    }
    outer.append(meta);
  }

  $("messages").append(outer);
  $("empty-state").hidden = true;
  scrollIfFollowing(wasNear);
  return { outer, body };
}

function finishBubble(ref, message) {
  ref.body.textContent = message.content ?? "";
  ref.outer.classList.remove("pending");
  const meta = document.createElement("div");
  meta.className = "message-meta";
  if (message.emotion) {
    const emotion = document.createElement("span");
    emotion.textContent = message.emotion;
    meta.append(emotion);
  }
  if (message.interrupted) {
    const stopped = document.createElement("span");
    stopped.textContent = "Stopped";
    meta.append(stopped);
  }
  if (meta.childNodes.length) ref.outer.append(meta);
}

function renderMessages(messages) {
  const wasNear = nearBottom();
  const list = $("messages");
  const emptyState = $("empty-state");
  list.replaceChildren();
  list.append(emptyState);
  emptyState.hidden = messages.length > 0;
  for (const message of messages) makeBubble(message);
  scrollIfFollowing(wasNear);
}

async function refresh() {
  try {
    const [chat, settings] = await Promise.all([
      invoke("get_chat"),
      invoke("get_settings")
    ]);
    currentSettings = settings;
    $("character-name").textContent = chat.character || "Companion";
    document.title = `${chat.character || "Companion"} — Chat`;
    $("privacy-label").textContent = "Venice API · Private model";
    $("usage").textContent = `Approximate API use this chat: $${Number(chat.estimatedCostUsd || 0).toFixed(5)}`;
    renderMessages(chat.messages || []);
    populateSettings(settings);
    if (!settings.hasKey) {
      $("settings").hidden = false;
      $("settings-toggle").textContent = "Settings";
    }
  } catch (error) {
    showError(error);
  }
}

function populateSettings(settings) {
  const select = $("model");
  const selected = settings.model;
  select.replaceChildren();
  for (const model of settings.models || []) {
    const option = document.createElement("option");
    option.value = model.id;
    option.textContent = `${model.name} · ${model.privacy}`;
    select.append(option);
  }
  select.value = selected;
  $("reply-length").value = String(settings.maxTokens || 256);
  $("remove-key").disabled = !settings.hasKey;
}

async function savePreferences() {
  try {
    await invoke("set_preferences", {
      model: $("model").value,
      maxTokens: Number($("reply-length").value)
    });
    showError(null);
  } catch (error) {
    showError(error);
  }
}

$("settings-toggle").addEventListener("click", () => {
  $("settings").hidden = !$("settings").hidden;
});

$("model").addEventListener("change", savePreferences);
$("reply-length").addEventListener("change", savePreferences);

$("save-key").addEventListener("click", async () => {
  try {
    await invoke("set_api_key", { key: $("api-key").value });
    $("api-key").value = "";
    showError(null);
    await refresh();
    $("settings").hidden = true;
  } catch (error) {
    showError(error);
  }
});

$("test-key").addEventListener("click", async () => {
  $("test-key").disabled = true;
  $("test-key").textContent = "Testing…";
  try {
    await invoke("test_connection");
    showError(null);
    $("usage").textContent = "Connection test succeeded.";
  } catch (error) {
    showError(error);
  } finally {
    $("test-key").disabled = false;
    $("test-key").textContent = "Test connection";
  }
});

$("remove-key").addEventListener("click", async () => {
  if (!window.confirm("Remove the saved Venice API key from this PC?")) return;
  try {
    await invoke("remove_api_key");
    showError(null);
    await refresh();
    $("settings").hidden = false;
  } catch (error) {
    showError(error);
  }
});

$("edit-persona").addEventListener("click", async () => {
  try {
    await invoke("edit_persona");
    showError(null);
  } catch (error) {
    showError(error);
  }
});

$("new-chat").addEventListener("click", async () => {
  if (busy) return;
  const name = $("character-name").textContent;
  if (!window.confirm(`Clear ${name}'s saved chat history on this PC?`)) return;
  try {
    await invoke("clear_chat");
    showError(null);
    await refresh();
  } catch (error) {
    showError(error);
  }
});

function setBusy(value) {
  busy = value;
  $("send").hidden = value;
  $("stop").hidden = !value;
  $("new-chat").disabled = value;
}

$("stop").addEventListener("click", async () => {
  if (!requestId) return;
  $("stop").disabled = true;
  try {
    await invoke("cancel_message", { requestId });
  } catch (error) {
    showError(error);
  }
});

$("composer").addEventListener("submit", async (event) => {
  event.preventDefault();
  const text = $("message-input").value.trim();
  if (!text || busy) return;

  const draft = text;
  requestId = crypto.randomUUID();
  const thisRequest = requestId;
  showError(null);
  $("message-input").value = "";
  $("message-input").style.height = "auto";
  const userBubble = makeBubble({ role: "user", content: draft });
  const assistantBubble = makeBubble({ role: "assistant", content: "Thinking…" }, true);
  activeBubble = assistantBubble;
  setBusy(true);

  try {
    const result = await invoke("send_message", { text: draft, requestId: thisRequest });
    finishBubble(assistantBubble, result);
    await refresh();
  } catch (error) {
    userBubble.outer.remove();
    assistantBubble.outer.remove();
    if (!$("message-input").value.trim()) $("message-input").value = draft;
    showError(error);
    if (!$("messages").querySelector(".message")) $("empty-state").hidden = false;
  } finally {
    if (requestId === thisRequest) requestId = null;
    activeBubble = null;
    $("stop").disabled = false;
    setBusy(false);
    $("message-input").focus();
  }
});

$("message-input").addEventListener("keydown", (event) => {
  if (event.key === "Enter" && !event.shiftKey && !event.isComposing) {
    event.preventDefault();
    $("composer").requestSubmit();
  }
});

$("message-input").addEventListener("input", () => {
  const el = $("message-input");
  el.style.height = "auto";
  el.style.height = `${Math.min(el.scrollHeight, 140)}px`;
});

await listen("chat-delta", (event) => {
  if (!requestId || event.payload?.requestId !== requestId || !activeBubble) return;
  const wasNear = nearBottom();
  const current = activeBubble.body.textContent === "Thinking…" ? "" : activeBubble.body.textContent;
  activeBubble.body.textContent = current + (event.payload.delta || "");
  scrollIfFollowing(wasNear);
});

await listen("character-changed", refresh);
await refresh();
'@

Write-Host "Enhanced chat files generated."
