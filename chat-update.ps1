$ErrorActionPreference = "Stop"

function Write-File($path, $text) {
  $full = Join-Path $PWD.Path $path
  New-Item -ItemType Directory -Force (Split-Path $full) | Out-Null
  [IO.File]::WriteAllText($full, $text, (New-Object Text.UTF8Encoding($false)))
}

function Edit-File($path, $edits) {
  $text = [IO.File]::ReadAllText((Join-Path $PWD.Path $path))
  foreach ($edit in $edits) {
    if (-not $text.Contains($edit[0])) { throw "Could not find in ${path}: $($edit[0])" }
    $text = $text.Replace($edit[0], $edit[1])
  }
  Write-File $path $text
}

Edit-File "src-tauri\capabilities\default.json" @(
  , @('"windows": ["main"]', '"windows": ["main", "chat"]')
)

Edit-File "src-tauri\src\lib.rs" @(
  @('const IMAGE_TYPES:', "mod chat;`n`nconst IMAGE_TYPES:"),
  @('.manage(Mask::default())', '.manage(Mask::default()).manage(chat::Stage::default())'),
  @('            set_hit_mask,', '            set_hit_mask, chat::set_stage, chat::get_chat, chat::set_api_key, chat::send_message, chat::open_chat,'),
  @('let character = item("next-character", "Next character")?;', 'let character = item("next-character", "Next character")?; let chat_item = item("chat", "Open chat")?;'),
  @('&[&toggle, &character,', '&[&chat_item, &toggle, &character,'),
  @('        "folder" => {', "        `"chat`" => chat::open(app),`n        `"folder`" => {"),
  @('            watch_cursor(window);', "            watch_cursor(window);`n            chat::create(app.handle())?;")
)

Edit-File "src\main.js" @(
  @('  await setEmotion(emotion);', '  await setEmotion(emotion); await invoke("set_stage", { character, emotions: Object.keys(emotions()) });'),
  @('await listen("reload-art",', "await listen(`"set-emotion`", (e) => attempt(() => setEmotion(e.payload)));`nawait listen(`"reload-art`","),
  @('  setTalking(talkTimer === null);', '  invoke("open_chat");')
)

Write-File "src-tauri\src\chat.rs" @'
use crate::{inside, ArtFolder};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{fs, io::ErrorKind, path::PathBuf, sync::Mutex, time::Duration};
use tauri::{
    AppHandle, Emitter, Manager, State, WebviewUrl, WebviewWindowBuilder, WindowEvent,
};

const API_URL: &str = "https://api.venice.ai/api/v1/chat/completions";
const MODEL: &str = "z-ai-glm-5-3-flash";
const CONTEXT_MESSAGES: usize = 30;

#[derive(Serialize, Deserialize)]
struct Message {
    role: String,
    content: String,
    #[serde(default)]
    emotion: Option<String>,
}

#[derive(Default, Clone)]
struct StageInfo {
    character: String,
    emotions: Vec<String>,
}

#[derive(Default)]
pub struct Stage(Mutex<StageInfo>);

pub fn create(app: &AppHandle) -> tauri::Result<()> {
    let window = WebviewWindowBuilder::new(app, "chat", WebviewUrl::App("chat.html".into()))
        .title("Chat")
        .inner_size(380.0, 520.0)
        .min_inner_size(300.0, 320.0)
        .visible(false)
        .build()?;
    let handle = window.clone();
    // Closing the chat only hides it.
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
) {
    let changed = {
        let mut info = stage.0.lock().unwrap();
        let changed = info.character != character;
        *info = StageInfo { character, emotions };
        changed
    };
    if changed {
        let _ = app.emit("character-changed", ());
    }
}

// The key is kept in Windows Credential Manager.
fn key_entry() -> Result<keyring::Entry, String> {
    keyring::Entry::new("companion", "venice-api-key").map_err(|e| e.to_string())
}

#[tauri::command]
pub fn set_api_key(key: String) -> Result<(), String> {
    let key = key.trim();
    if key.is_empty() {
        return Err("Paste a key first.".into());
    }
    key_entry()?.set_password(key).map_err(|e| e.to_string())
}

fn history_path(app: &AppHandle, character: &str) -> Result<PathBuf, String> {
    let dir = app
        .path()
        .app_data_dir()
        .map_err(|e| e.to_string())?
        .join("chats");
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    Ok(dir.join(format!("{character}.json")))
}

fn load_history(app: &AppHandle, character: &str) -> Result<Vec<Message>, String> {
    if character.is_empty() {
        return Ok(Vec::new());
    }
    match fs::read_to_string(history_path(app, character)?) {
        Ok(text) => {
            serde_json::from_str(&text).map_err(|e| format!("Chat history is damaged: {e}"))
        }
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(Vec::new()),
        Err(e) => Err(e.to_string()),
    }
}

#[tauri::command]
pub fn get_chat(app: AppHandle, stage: State<'_, Stage>) -> Result<Value, String> {
    let character = stage.0.lock().unwrap().character.clone();
    let messages = load_history(&app, &character)?;
    let has_key = key_entry()?.get_password().is_ok();
    Ok(json!({ "character": character, "messages": messages, "hasKey": has_key }))
}

fn system_prompt(app: &AppHandle, info: &StageInfo) -> String {
    let art = app.state::<ArtFolder>();
    let persona = inside(&art.0, &info.character)
        .ok()
        .and_then(|dir| fs::read_to_string(dir.join("persona.txt")).ok())
        .map(|text| text.trim_start_matches('\u{feff}').trim().to_string())
        .filter(|text| !text.is_empty())
        .unwrap_or_else(|| {
            format!(
                "You are {}, a warm, witty companion who lives on the user's desktop.",
                info.character
            )
        });
    format!(
        "{persona}\n\nStay in character. Reply in one to three short, conversational sentences. \
         You cannot see the user's screen yet, so never pretend that you can. \
         Start every reply with one emotion in square brackets, chosen from: {}.",
        info.emotions.join(", ")
    )
}

fn split_emotion(reply: &str, emotions: &[String]) -> (Option<String>, String) {
    let reply = reply.trim();
    if let Some((tag, text)) = reply.strip_prefix('[').and_then(|r| r.split_once(']')) {
        let tag = tag.trim().to_lowercase();
        if emotions.contains(&tag) {
            return (Some(tag), text.trim().to_string());
        }
    }
    (None, reply.to_string())
}

#[tauri::command]
pub async fn send_message(text: String, app: AppHandle) -> Result<(), String> {
    let text = text.trim().to_string();
    if text.is_empty() {
        return Err("Write a message first.".into());
    }
    let info = app.state::<Stage>().0.lock().unwrap().clone();
    if info.character.is_empty() {
        return Err("No character is loaded.".into());
    }
    let key = key_entry()?
        .get_password()
        .map_err(|_| "Add your Venice API key first.".to_string())?;

    let mut history = load_history(&app, &info.character)?;
    history.push(Message {
        role: "user".into(),
        content: text,
        emotion: None,
    });

    let mut messages = vec![json!({ "role": "system", "content": system_prompt(&app, &info) })];
    let start = history.len().saturating_sub(CONTEXT_MESSAGES);
    for message in &history[start..] {
        let content = match &message.emotion {
            Some(emotion) => format!("[{emotion}] {}", message.content),
            None => message.content.clone(),
        };
        messages.push(json!({ "role": message.role, "content": content }));
    }

    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(60))
        .build()
        .map_err(|e| e.to_string())?;
    let response = client
        .post(API_URL)
        .bearer_auth(key)
        .json(&json!({
            "model": MODEL,
            "messages": messages,
            "max_completion_tokens": 600,
            "venice_parameters": {
                "include_venice_system_prompt": false,
                "disable_thinking": true,
                "strip_thinking_response": true
            }
        }))
        .send()
        .await
        .map_err(|e| format!("Could not reach Venice: {e}"))?;

    let status = response.status();
    let body = response.text().await.map_err(|e| e.to_string())?;
    if !status.is_success() {
        return Err(match status.as_u16() {
            401 => "Venice did not accept the API key.".into(),
            402 => "Your Venice API balance is too low.".into(),
            429 => "Too many requests. Wait a moment and try again.".into(),
            code => format!("Venice error {code}: {body}"),
        });
    }

    let data: Value = serde_json::from_str(&body).map_err(|e| e.to_string())?;
    let reply = data["choices"][0]["message"]["content"]
        .as_str()
        .unwrap_or_default();
    let (emotion, content) = split_emotion(reply, &info.emotions);
    if content.is_empty() {
        return Err("Venice sent an empty reply. Try again.".into());
    }

    history.push(Message {
        role: "assistant".into(),
        content,
        emotion: emotion.clone(),
    });
    let saved = serde_json::to_string_pretty(&history).map_err(|e| e.to_string())?;
    fs::write(history_path(&app, &info.character)?, saved).map_err(|e| e.to_string())?;
    if let Some(emotion) = emotion {
        let _ = app.emit("set-emotion", emotion);
    }
    Ok(())
}
'@

Write-File "src\chat.html" @'
<!doctype html>
<html lang="en">
  <head>
    <meta charset="UTF-8" />
    <title>Chat</title>
    <link rel="stylesheet" href="chat.css" />
    <script type="module" src="chat.js"></script>
  </head>
  <body>
    <header>
      <strong id="name">Companion</strong>
      <button id="key-button" type="button">API key</button>
    </header>
    <form id="key-form" hidden>
      <input id="key" type="password" placeholder="Venice API key" aria-label="Venice API key" autocomplete="off" />
      <button>Save</button>
    </form>
    <main id="messages" aria-live="polite"></main>
    <p id="error" role="alert" hidden></p>
    <form id="chat-form">
      <input id="text" placeholder="Say something..." aria-label="Message" autocomplete="off" />
      <button id="send">Send</button>
    </form>
  </body>
</html>
'@

Write-File "src\chat.css" @'
* { box-sizing: border-box; }
[hidden] { display: none !important; }
body {
  margin: 0;
  height: 100vh;
  display: flex;
  flex-direction: column;
  background: #211b1a;
  color: #f6ece4;
  font: 15px/1.45 "Segoe UI", sans-serif;
}
header, form { display: flex; gap: 8px; padding: 12px; }
header { justify-content: space-between; align-items: center; background: #2d2422; }
input {
  flex: 1;
  min-width: 0;
  padding: 10px 12px;
  border: 1px solid #6b5750;
  border-radius: 8px;
  background: #161211;
  color: inherit;
  font: inherit;
}
button {
  padding: 10px 16px;
  border: 0;
  border-radius: 8px;
  background: #b8322a;
  color: #fff;
  font: inherit;
  cursor: pointer;
}
button:disabled { opacity: 0.5; cursor: default; }
#key-button { padding: 5px 10px; background: #514039; }
#messages {
  flex: 1;
  overflow-y: auto;
  padding: 12px;
  display: flex;
  flex-direction: column;
  gap: 8px;
}
.message {
  max-width: 85%;
  padding: 8px 12px;
  border-radius: 12px;
  white-space: pre-wrap;
  overflow-wrap: anywhere;
}
.user { align-self: flex-end; background: #8c2b25; }
.assistant { align-self: flex-start; background: #40332e; }
#error { margin: 0 12px; color: #ffb4a8; overflow-wrap: anywhere; }
'@

Write-File "src\chat.js" @'
const { invoke } = window.__TAURI__.core;
const { listen } = window.__TAURI__.event;
const $ = (id) => document.getElementById(id);

let busy = false;

function showError(error) {
  $("error").textContent = error ? String(error.message ?? error) : "";
  $("error").hidden = !error;
}

function addMessage(role, content) {
  const bubble = document.createElement("div");
  bubble.className = "message " + role;
  bubble.textContent = content;
  $("messages").append(bubble);
  $("messages").scrollTop = $("messages").scrollHeight;
}

async function refresh() {
  try {
    const chat = await invoke("get_chat");
    $("name").textContent = chat.character || "Companion";
    $("messages").replaceChildren();
    for (const message of chat.messages) addMessage(message.role, message.content);
    if (!chat.hasKey) $("key-form").hidden = false;
  } catch (error) {
    showError(error);
  }
}

$("key-button").addEventListener("click", () => {
  $("key-form").hidden = !$("key-form").hidden;
});

$("key-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  try {
    await invoke("set_api_key", { key: $("key").value });
    $("key").value = "";
    $("key-form").hidden = true;
    showError(null);
    $("text").focus();
  } catch (error) {
    showError(error);
  }
});

$("chat-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const text = $("text").value.trim();
  if (!text || busy) return;
  busy = true;
  $("send").disabled = true;
  $("text").value = "";
  showError(null);
  addMessage("user", text);
  addMessage("assistant", "...");
  try {
    await invoke("send_message", { text });
  } catch (error) {
    showError(error);
    // Give the message back so it can be sent again.
    if (!$("text").value) $("text").value = text;
  }
  await refresh();
  busy = false;
  $("send").disabled = false;
  $("text").focus();
});

await listen("character-changed", refresh);
await refresh();
'@

Write-Host "Chat update written."
