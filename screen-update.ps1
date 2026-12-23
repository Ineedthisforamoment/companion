$ErrorActionPreference = "Stop"

function Write-File($path, $text) {
  $full = Join-Path $PWD.Path $path
  New-Item -ItemType Directory -Force (Split-Path $full) | Out-Null
  [IO.File]::WriteAllText($full, $text, (New-Object Text.UTF8Encoding($false)))
}

function Replace-Text($path, $old, $new) {
  $full = Join-Path $PWD.Path $path
  $text = [IO.File]::ReadAllText($full).Replace("`r`n", "`n")
  $old = $old.Replace("`r`n", "`n")
  $new = $new.Replace("`r`n", "`n")
  if (-not $text.Contains($old)) {
    throw "Expected text not found in ${path}: $old"
  }
  [IO.File]::WriteAllText($full, $text.Replace($old, $new), (New-Object Text.UTF8Encoding($false)))
}

function Append-File($path, $text) {
  $full = Join-Path $PWD.Path $path
  [IO.File]::AppendAllText($full, $text, (New-Object Text.UTF8Encoding($false)))
}

# Register the screen module and its state/command.
Replace-Text "src-tauri\src\lib.rs" "mod chat;`n`nconst IMAGE_TYPES:" "mod chat;`nmod screen;`n`nconst IMAGE_TYPES:"
Replace-Text "src-tauri\src\lib.rs" ".manage(chat::PreferencesState::default())" ".manage(chat::PreferencesState::default()).manage(screen::Target::default())"

$handlerOld = @'
            chat::edit_persona,
            list_characters,
'@
$handlerNew = @'
            chat::edit_persona,
            screen::capture_active_window,
            list_characters,
'@
Replace-Text "src-tauri\src\lib.rs" $handlerOld $handlerNew

Replace-Text "src-tauri\src\lib.rs" "            chat::create(app.handle())?;" "            chat::create(app.handle())?;`n            screen::start(app.handle());"

# Fix the message-list bug that caused the API-key save error.
$oldRender = @'
function renderMessages(messages) {
  const wasNear = nearBottom();
  $("messages").replaceChildren();
  $("empty-state").hidden = messages.length > 0;
  for (const message of messages) makeBubble(message);
  scrollIfFollowing(wasNear);
}
'@
$newRender = @'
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
'@
Replace-Text "src\chat.js" $oldRender $newRender

# Add the Observe button to the chat header.
$oldButton = @'
        <button id="settings-toggle" class="secondary" type="button">Settings</button>
'@
$newButton = @'
        <button id="observe-window" class="secondary" type="button">Observe active window</button>
        <button id="settings-toggle" class="secondary" type="button">Settings</button>
'@
Replace-Text "src\chat.html" $oldButton $newButton

$oldError = @'
    <p id="error" role="alert" hidden></p>
'@
$newPreview = @'
    <dialog id="observe-dialog">
      <h2>Active window preview</h2>
      <p id="observe-title"></p>
      <img id="observe-thumbnail" alt="Local screenshot preview" />
      <p id="observe-note">Text is extracted locally. Review it before adding it to chat.</p>
      <label for="observe-text">Recognized text — edit before using</label>
      <textarea id="observe-text" rows="8"></textarea>
      <div class="observe-actions">
        <button id="observe-cancel" class="secondary" type="button">Cancel</button>
        <button id="observe-use" type="button">Add text to chat</button>
      </div>
    </dialog>
    <p id="error" role="alert" hidden></p>
'@
Replace-Text "src\chat.html" $oldError $newPreview

Append-File "src\chat.css" @'

#observe-dialog {
  width: min(760px, calc(100vw - 28px));
  max-height: 90vh;
  overflow: auto;
  border: 1px solid #6b5750;
  border-radius: 12px;
  padding: 16px;
  background: #211b1a;
  color: #f6ece4;
}
#observe-dialog::backdrop { background: rgba(0, 0, 0, .72); }
#observe-thumbnail {
  display: block;
  width: 100%;
  max-height: 42vh;
  object-fit: contain;
  background: #100d0c;
  border-radius: 8px;
}
#observe-title, #observe-note { color: #c0aca0; font-size: 12px; }
#observe-text { width: 100%; resize: vertical; margin: 6px 0 10px; }
.observe-actions { display: flex; justify-content: flex-end; gap: 8px; }
'@

# The preview is local. "Add text to chat" only fills the composer; the user
# still presses Send to transmit that text to Venice.
Append-File "src\chat.js" @'

let observedWindowTitle = "";

function clearScreenPreview() {
  $("observe-thumbnail").removeAttribute("src");
  $("observe-text").value = "";
  $("observe-title").textContent = "";
  $("observe-note").textContent = "Text is extracted locally. Review it before adding it to chat.";
}

$("observe-window").addEventListener("click", async () => {
  const button = $("observe-window");
  button.disabled = true;
  button.textContent = "Capturing…";
  showError(null);
  try {
    const result = await invoke("capture_active_window");
    observedWindowTitle = result.title || result.appName || "Active window";
    $("observe-title").textContent =
      `${result.appName || "Application"} — ${observedWindowTitle}`;
    $("observe-thumbnail").src = result.thumbnailDataUrl;
    $("observe-text").value = result.ocrText || "";
    $("observe-note").textContent = result.ocrError
      ? `Local OCR could not read this window: ${result.ocrError}. You can type a short description instead.`
      : (result.ocrText
          ? "OCR was run locally. Edit or remove anything you don't want to share."
          : "No readable text found. You can type a short description instead.");
    $("observe-dialog").showModal();
  } catch (error) {
    showError(error);
  } finally {
    button.disabled = false;
    button.textContent = "Observe active window";
  }
});

$("observe-cancel").addEventListener("click", () => {
  $("observe-dialog").close();
});

$("observe-dialog").addEventListener("close", clearScreenPreview);

$("observe-use").addEventListener("click", () => {
  const screenText = $("observe-text").value.trim();
  if (!screenText) {
    $("observe-note").textContent = "Add a description or recognized text before using this context.";
    return;
  }
  const input = $("message-input");
  const previous = input.value.trim();
  const context = `[Local screen text from ${observedWindowTitle}]\n${screenText}`;
  input.value = previous ? `${context}\n\n${previous}` : `${context}\n\nWhat should Ember notice?`;
  $("observe-dialog").close();
  input.dispatchEvent(new Event("input"));
  input.focus();
});
'@

Write-File "src\screen_ocr.ps1" @'
param([Parameter(Mandatory=$true)][string]$Path)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
Add-Type -AssemblyName System.Runtime.WindowsRuntime

$null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
$null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
$null = [Windows.Foundation.IAsyncOperation`1, Windows.Foundation, ContentType = WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics.Imaging, ContentType = WindowsRuntime]
$null = [Windows.Graphics.Imaging.SoftwareBitmap, Windows.Graphics.Imaging, ContentType = WindowsRuntime]
$null = [Windows.Storage.Streams.IRandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
$null = [WindowsRuntimeSystemExtensions]

$script:awaiter = [WindowsRuntimeSystemExtensions]::GetMember(
  "GetAwaiter", "Method", "Public,Static"
) | Where-Object {
  $_.GetParameters()[0].ParameterType.Name -eq "IAsyncOperation``1"
} | Select-Object -First 1

function Wait-WinRT($operation, [Type]$resultType) {
  $script:awaiter.MakeGenericMethod($resultType).Invoke($null, @($operation)).GetResult()
}

$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
if ($null -eq $engine) {
  throw "Windows has no OCR language available. Install an OCR language pack, or type the description manually."
}

$fileOperation = [Windows.Storage.StorageFile]::GetFileFromPathAsync($Path)
$file = Wait-WinRT $fileOperation ([Windows.Storage.StorageFile])

$streamOperation = $file.OpenAsync([Windows.Storage.FileAccessMode]::Read)
$stream = Wait-WinRT $streamOperation ([Windows.Storage.Streams.IRandomAccessStream])

$decoderOperation = [Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)
$decoder = Wait-WinRT $decoderOperation ([Windows.Graphics.Imaging.BitmapDecoder])

$bitmapOperation = $decoder.GetSoftwareBitmapAsync()
$bitmap = Wait-WinRT $bitmapOperation ([Windows.Graphics.Imaging.SoftwareBitmap])

$ocrOperation = $engine.RecognizeAsync($bitmap)
$result = Wait-WinRT $ocrOperation ([Windows.Media.Ocr.OcrResult])
$lines = @($result.Lines | ForEach-Object { $_.Text })
[Console]::Write(($lines -join [Environment]::NewLine))
'@

Write-File "src-tauri\src\screen.rs" @'
use base64::{engine::general_purpose::STANDARD, Engine as _};
use image::{DynamicImage, ImageFormat};
use serde::Serialize;
use std::{
    fs,
    io::Cursor,
    path::PathBuf,
    process::Command,
    sync::Mutex,
    thread,
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use tauri::{AppHandle, Manager, State};
use xcap::Window;

#[derive(Clone)]
struct TargetInfo {
    id: u32,
    pid: u32,
    title: String,
    app_name: String,
}

#[derive(Default)]
pub struct Target(Mutex<Option<TargetInfo>>);

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Observation {
    title: String,
    app_name: String,
    thumbnail_data_url: String,
    ocr_text: String,
    ocr_error: Option<String>,
}

fn remember_focused_window(app: &AppHandle, own_pid: u32) {
    let Ok(windows) = Window::all() else { return; };

    for window in windows {
        if window.pid().ok() == Some(own_pid) || !window.is_focused().unwrap_or(false) {
            continue;
        }
        if let Ok(id) = window.id() {
            let title = window.title().unwrap_or_default();
            let app_name = window.app_name().unwrap_or_default();
            *app.state::<Target>().0.lock().unwrap() = Some(TargetInfo {
                id, pid: own_pid_for_window(&window), title, app_name
            });
        }
        break;
    }
}

// Read the PID again so a stale or unavailable value can't be mistaken for ours.
fn own_pid_for_window(window: &Window) -> u32 {
    window.pid().unwrap_or(0)
}

pub fn start(app: &AppHandle) {
    let app = app.clone();
    let own_pid = std::process::id();
    remember_focused_window(&app, own_pid);

    thread::spawn(move || loop {
        remember_focused_window(&app, own_pid);
        thread::sleep(Duration::from_millis(700));
    });
}

fn unique_temp(extension: &str) -> PathBuf {
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    std::env::temp_dir().join(format!(
        "companion-observe-{}-{stamp}.{extension}",
        std::process::id()
    ))
}

fn run_local_ocr(image_path: &std::path::Path) -> Result<String, String> {
    let script_path = unique_temp("ps1");
    fs::write(&script_path, include_str!("../../src/screen_ocr.ps1"))
        .map_err(|e| format!("Could not prepare local OCR: {e}"))?;

    let root = std::env::var_os("SystemRoot").unwrap_or_else(|| "C:\\Windows".into());
    let powershell = PathBuf::from(root)
        .join("System32")
        .join("WindowsPowerShell")
        .join("v1.0")
        .join("powershell.exe");

    let mut command = Command::new(powershell);
    command.args(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File"])
        .arg(&script_path)
        .arg("-Path")
        .arg(image_path);

    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        command.creation_flags(0x08000000);
    }

    let output = command.output();
    let _ = fs::remove_file(&script_path);
    let output = output.map_err(|e| format!("Could not start Windows OCR: {e}"))?;

    if !output.status.success() {
        let detail = String::from_utf8_lossy(&output.stderr).trim().to_string();
        return Err(if detail.is_empty() {
            "Windows OCR could not read this window.".into()
        } else {
            detail
        });
    }
    Ok(String::from_utf8_lossy(&output.stdout).trim().to_string())
}

#[tauri::command]
pub fn capture_active_window(
    app: AppHandle,
    target: State<'_, Target>,
) -> Result<Observation, String> {
    let saved = target.0.lock().unwrap().clone()
        .ok_or_else(|| "No other app window has been detected yet. Switch to the app, wait a second, then reopen chat.".to_string())?;

    let windows = Window::all().map_err(|e| format!("Could not list windows: {e}"))?;
    let window = windows.into_iter()
        .find(|w| w.id().ok() == Some(saved.id) && w.pid().ok() == Some(saved.pid))
        .ok_or_else(|| "That window has closed. Switch to it and try again.".to_string())?;

    let frame = window.capture_image()
        .map_err(|e| format!("Could not capture that window: {e}"))?;
    let image_path = unique_temp("png");
    frame.save(&image_path).map_err(|e| format!("Could not prepare screenshot: {e}"))?;

    let ocr_result = run_local_ocr(&image_path);
    let _ = fs::remove_file(&image_path);
    let (ocr_text, ocr_error) = match ocr_result {
        Ok(text) => (text, None),
        Err(error) => (String::new(), Some(error)),
    };

    let thumbnail = DynamicImage::ImageRgba8(frame).thumbnail(720, 480);
    let mut bytes = Cursor::new(Vec::new());
    thumbnail.write_to(&mut bytes, ImageFormat::Png)
        .map_err(|e| format!("Could not create preview thumbnail: {e}"))?;

    Ok(Observation {
        title: saved.title,
        app_name: saved.app_name,
        thumbnail_data_url: format!(
            "data:image/png;base64,{}",
            STANDARD.encode(bytes.into_inner())
        ),
        ocr_text,
        ocr_error,
    })
}
'@

Write-File "src\screen_ocr.ps1" @'
param([Parameter(Mandatory=$true)][string]$Path)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
Add-Type -AssemblyName System.Runtime.WindowsRuntime

$null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
$null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
$null = [Windows.Foundation.IAsyncOperation`1, Windows.Foundation, ContentType = WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics.Imaging, ContentType = WindowsRuntime]
$null = [Windows.Graphics.Imaging.SoftwareBitmap, Windows.Graphics.Imaging, ContentType = WindowsRuntime]
$null = [Windows.Storage.Streams.IRandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
$null = [WindowsRuntimeSystemExtensions]

$script:awaiter = [WindowsRuntimeSystemExtensions]::GetMember(
  "GetAwaiter", "Method", "Public,Static"
) | Where-Object {
  $_.GetParameters()[0].ParameterType.Name -eq "IAsyncOperation``1"
} | Select-Object -First 1

function Wait-WinRT($operation, [Type]$resultType) {
  $script:awaiter.MakeGenericMethod($resultType).Invoke($null, @($operation)).GetResult()
}

$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
if ($null -eq $engine) {
  throw "Windows has no OCR language available."
}

$file = Wait-WinRT ([Windows.Storage.StorageFile]::GetFileFromPathAsync($Path)) ([Windows.Storage.StorageFile])
$stream = Wait-WinRT ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
$decoder = Wait-WinRT ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
$bitmap = Wait-WinRT ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
$result = Wait-WinRT ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
$lines = @($result.Lines | ForEach-Object { $_.Text })
[Console]::Write(($lines -join [Environment]::NewLine))
'@

# Add observer button.
$headerOld = @'
        <button id="settings-toggle" class="secondary" type="button">Settings</button>
'@
$headerNew = @'
        <button id="observe-window" class="secondary" type="button">Observe active window</button>
        <button id="settings-toggle" class="secondary" type="button">Settings</button>
'@
Replace-Text "src\chat.html" $headerOld $headerNew

$errOld = @'
    <p id="error" role="alert" hidden></p>
'@
$previewMarkup = @'
    <dialog id="observe-dialog">
      <h2>Active window preview</h2>
      <p id="observe-title"></p>
      <img id="observe-thumbnail" alt="Local screenshot preview" />
      <p id="observe-note">Text is extracted locally. Review it before adding it to chat.</p>
      <label for="observe-text">Recognized text — edit before using</label>
      <textarea id="observe-text" rows="8"></textarea>
      <div class="observe-actions">
        <button id="observe-cancel" class="secondary" type="button">Cancel</button>
        <button id="observe-use" type="button">Add text to chat</button>
      </div>
    </dialog>
    <p id="error" role="alert" hidden></p>
'@
Replace-Text "src\chat.html" $errOld $previewMarkup

Append-File "src\chat.css" @'

#observe-dialog {
  width: min(760px, calc(100vw - 28px));
  max-height: 90vh;
  overflow: auto;
  border: 1px solid #6b5750;
  border-radius: 12px;
  padding: 16px;
  background: #211b1a;
  color: #f6ece4;
}
#observe-dialog::backdrop { background: rgba(0, 0, 0, .72); }
#observe-thumbnail {
  display: block;
  width: 100%;
  max-height: 42vh;
  object-fit: contain;
  background: #100d0c;
  border-radius: 8px;
}
#observe-title, #observe-note { color: #c0aca0; font-size: 12px; }
#observe-text { width: 100%; resize: vertical; margin: 6px 0 10px; }
.observe-actions { display: flex; justify-content: flex-end; gap: 8px; }
'@

Append-File "src\chat.js" @'

let observedWindowTitle = "";

function clearScreenPreview() {
  $("observe-thumbnail").removeAttribute("src");
  $("observe-text").value = "";
  $("observe-title").textContent = "";
  $("observe-note").textContent = "Text is extracted locally. Review it before adding it to chat.";
}

$("observe-window").addEventListener("click", async () => {
  const button = $("observe-window");
  button.disabled = true;
  button.textContent = "Capturing…";
  showError(null);
  try {
    const result = await invoke("capture_active_window");
    observedWindowTitle = result.title || result.appName || "Active window";
    $("observe-title").textContent =
      `${result.appName || "Application"} — ${observedWindowTitle}`;
    $("observe-thumbnail").src = result.thumbnailDataUrl;
    $("observe-text").value = result.ocrText || "";
    $("observe-note").textContent = result.ocrError
      ? `Local OCR could not read this window: ${result.ocrError}. You can type a short description instead.`
      : (result.ocrText
          ? "OCR was run locally. Edit or remove anything you don't want to share."
          : "No readable text found. You can type a short description instead.");
    $("observe-dialog").showModal();
  } catch (error) {
    showError(error);
  } finally {
    button.disabled = false;
    button.textContent = "Observe active window";
  }
});

$("observe-cancel").addEventListener("click", () => {
  $("observe-dialog").close();
});

$("observe-dialog").addEventListener("close", clearScreenPreview);

$("observe-use").addEventListener("click", () => {
  const screenText = $("observe-text").value.trim();
  if (!screenText) {
    $("observe-note").textContent = "Add a description or recognized text before using this context.";
    return;
  }
  const input = $("message-input");
  const previous = input.value.trim();
  const context = `[Local screen text from ${observedWindowTitle}]\n${screenText}`;
  input.value = previous ? `${context}\n\n${previous}` : `${context}\n\nWhat should Ember notice?`;
  $("observe-dialog").close();
  input.dispatchEvent(new Event("input"));
  input.focus();
});
'@

Write-Host "Screen preview files generated."
