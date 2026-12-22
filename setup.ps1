function Write-File($path, $text) {
  $full = Join-Path $PWD.Path $path
  New-Item -ItemType Directory -Force (Split-Path $full) | Out-Null
  [IO.File]::WriteAllText($full, $text, (New-Object Text.UTF8Encoding($false)))
}

Write-File "src-tauri\tauri.conf.json" @'
{
  "$schema": "https://schema.tauri.app/config/2",
  "productName": "companion",
  "version": "0.1.0",
  "identifier": "com.companion.desktop",
  "build": { "frontendDist": "../src" },
  "app": {
    "withGlobalTauri": true,
    "windows": [{
      "label": "main",
      "title": "Companion",
      "width": 300,
      "height": 420,
      "transparent": true,
      "decorations": false,
      "shadow": false,
      "alwaysOnTop": true,
      "skipTaskbar": true,
      "resizable": false,
      "focus": false,
      "visible": false
    }],
    "security": {
      "csp": "default-src 'self'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; connect-src 'self' ipc: http://ipc.localhost"
    }
  },
  "bundle": {
    "active": true,
    "targets": "all",
    "icon": [
      "icons/32x32.png",
      "icons/128x128.png",
      "icons/128x128@2x.png",
      "icons/icon.icns",
      "icons/icon.ico"
    ]
  }
}
'@

Write-File "src-tauri\capabilities\default.json" @'
{
  "identifier": "default",
  "description": "Overlay window permissions",
  "windows": ["main"],
  "permissions": ["core:default", "core:window:allow-start-dragging"]
}
'@

Write-File "src-tauri\src\lib.rs" @'
use std::{sync::Mutex, thread, time::Duration};
use tauri::{
    menu::{Menu, MenuItem},
    tray::TrayIconBuilder,
    Emitter, Manager, PhysicalPosition, State, WebviewWindow,
};

// Coarse grid marking which parts of the window contain the character.
#[derive(Default)]
struct HitMask {
    cols: usize,
    rows: usize,
    cells: Vec<bool>,
}

impl HitMask {
    // x and y are fractions of the window size.
    fn contains(&self, x: f64, y: f64) -> bool {
        if !(0.0..1.0).contains(&x) || !(0.0..1.0).contains(&y) {
            return false;
        }
        let col = (x * self.cols as f64) as usize;
        let row = (y * self.rows as f64) as usize;
        self.cells.get(row * self.cols + col).copied().unwrap_or(false)
    }
}

#[derive(Default)]
struct Mask(Mutex<HitMask>);

#[tauri::command]
fn set_hit_mask(cols: usize, rows: usize, cells: Vec<bool>, mask: State<'_, Mask>) {
    *mask.0.lock().unwrap() = HitMask { cols, rows, cells };
}

// Clicks pass through unless the cursor is over the character.
fn watch_cursor(window: WebviewWindow) {
    thread::spawn(move || {
        let mut last: Option<bool> = None;
        loop {
            thread::sleep(Duration::from_millis(40));
            let (Ok(cursor), Ok(pos), Ok(size)) = (
                window.cursor_position(),
                window.inner_position(),
                window.inner_size(),
            ) else {
                continue;
            };
            let x = (cursor.x - pos.x as f64) / size.width.max(1) as f64;
            let y = (cursor.y - pos.y as f64) / size.height.max(1) as f64;
            let hit = {
                let mask = window.state::<Mask>();
                let grid = mask.0.lock().unwrap();
                let inside = grid.contains(x, y);
                inside
            };
            if last != Some(!hit) && window.set_ignore_cursor_events(!hit).is_ok() {
                last = Some(!hit);
            }
        }
    });
}

fn place_bottom_right(window: &WebviewWindow) -> tauri::Result<()> {
    if let Some(monitor) = window.primary_monitor()? {
        let size = window.outer_size()?;
        let taskbar = (48.0 * monitor.scale_factor()) as i32;
        let x = monitor.position().x + monitor.size().width as i32 - size.width as i32 - 24;
        let y = monitor.position().y + monitor.size().height as i32 - size.height as i32 - taskbar;
        window.set_position(PhysicalPosition::new(x, y))?;
    }
    Ok(())
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .manage(Mask::default())
        .invoke_handler(tauri::generate_handler![set_hit_mask])
        .setup(|app| {
            let toggle = MenuItem::with_id(app, "toggle", "Show / hide", true, None::<&str>)?;
            let outfit = MenuItem::with_id(app, "outfit", "Next outfit", true, None::<&str>)?;
            let quit = MenuItem::with_id(app, "quit", "Quit", true, None::<&str>)?;
            let menu = Menu::with_items(app, &[&toggle, &outfit, &quit])?;

            TrayIconBuilder::new()
                .icon(app.default_window_icon().unwrap().clone())
                .tooltip("Companion")
                .menu(&menu)
                .on_menu_event(|app, event| match event.id.as_ref() {
                    "toggle" => {
                        if let Some(window) = app.get_webview_window("main") {
                            if window.is_visible().unwrap_or(false) {
                                let _ = window.hide();
                            } else {
                                let _ = window.show();
                            }
                        }
                    }
                    "outfit" => {
                        let _ = app.emit("next-outfit", ());
                    }
                    "quit" => app.exit(0),
                    _ => {}
                })
                .build(app)?;

            let window = app.get_webview_window("main").unwrap();
            place_bottom_right(&window)?;
            window.show()?;
            watch_cursor(window);
            Ok(())
        })
        .run(tauri::generate_context!())
        .expect("error while running companion");
}
'@

Write-File "src\index.html" @'
<!doctype html>
<html lang="en">
  <head>
    <meta charset="UTF-8" />
    <title>Companion</title>
    <link rel="stylesheet" href="styles.css" />
    <script type="module" src="main.js"></script>
  </head>
  <body>
    <div id="stage">
      <img id="body" alt="" />
      <img id="outfit" alt="" />
      <img id="face" alt="" />
      <img id="talk" alt="" hidden />
    </div>
  </body>
</html>
'@

Write-File "src\styles.css" @'
html, body {
  margin: 0;
  height: 100%;
  overflow: hidden;
  background: transparent;
  user-select: none;
}
#stage {
  position: relative;
  width: 100vw;
  height: 100vh;
  cursor: grab;
  animation: breathe 4s ease-in-out infinite;
}
#stage img {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  pointer-events: none;
}
#stage img[hidden] { display: none; }
@keyframes breathe {
  50% { transform: translateY(-4px); }
}
'@

Write-File "src\main.js" @'
const { invoke } = window.__TAURI__.core;
const { getCurrentWindow } = window.__TAURI__.window;
const { listen } = window.__TAURI__.event;

const ROOT = "characters/default/";
const COLS = 30;
const ROWS = 42;

const stage = document.getElementById("stage");
const layers = Object.fromEntries(
  ["body", "outfit", "face", "talk"].map((id) => [id, document.getElementById(id)])
);
const pack = await (await fetch(ROOT + "character.json")).json();

let emotion = pack.defaultEmotion;
let outfit = pack.defaultOutfit;
let talkTimer = null;

function loadImage(img, file) {
  return new Promise((resolve, reject) => {
    img.onload = resolve;
    img.onerror = () => reject(new Error("Missing image: " + file));
    img.src = ROOT + file;
  });
}

async function updateHitMask() {
  const canvas = document.createElement("canvas");
  canvas.width = COLS;
  canvas.height = ROWS;
  const ctx = canvas.getContext("2d");
  for (const name of ["body", "outfit", "face"]) {
    ctx.drawImage(layers[name], 0, 0, COLS, ROWS);
  }
  const pixels = ctx.getImageData(0, 0, COLS, ROWS).data;
  const cells = Array.from({ length: COLS * ROWS }, (_, i) => pixels[i * 4 + 3] > 20);
  await invoke("set_hit_mask", { cols: COLS, rows: ROWS, cells });
}

async function setEmotion(name) {
  emotion = pack.emotions[name] ? name : pack.defaultEmotion;
  const files = pack.emotions[emotion];
  await Promise.all([
    loadImage(layers.face, files.face),
    loadImage(layers.talk, files.talk ?? files.face),
  ]);
  await updateHitMask();
}

async function setOutfit(name) {
  outfit = pack.outfits[name] ? name : pack.defaultOutfit;
  await loadImage(layers.outfit, pack.outfits[outfit]);
  await updateHitMask();
}

function showMouthOpen(open) {
  layers.face.hidden = open;
  layers.talk.hidden = !open;
}

function setTalking(on) {
  clearInterval(talkTimer);
  talkTimer = on ? setInterval(() => showMouthOpen(layers.talk.hidden), 140) : null;
  showMouthOpen(false);
}

function next(options, current) {
  const names = Object.keys(options);
  return names[(names.indexOf(current) + 1) % names.length];
}

// Left-click changes emotion. Dragging moves her. Right-click tests talking.
let press = null;
stage.addEventListener("pointerdown", (e) => {
  if (e.button === 0) press = { x: e.clientX, y: e.clientY };
});
stage.addEventListener("pointermove", (e) => {
  if (press && Math.hypot(e.clientX - press.x, e.clientY - press.y) > 4) {
    press = null;
    getCurrentWindow().startDragging();
  }
});
stage.addEventListener("pointerup", () => {
  if (!press) return;
  press = null;
  setEmotion(next(pack.emotions, emotion));
});
window.addEventListener("contextmenu", (e) => {
  e.preventDefault();
  setTalking(talkTimer === null);
});

await loadImage(layers.body, pack.body);
await setOutfit(outfit);
await setEmotion(emotion);
await listen("next-outfit", () => setOutfit(next(pack.outfits, outfit)));

// The brain and voice will use these later.
window.companion = { setEmotion, setOutfit, setTalking };
'@

Write-File "src\characters\default\character.json" @'
{
  "name": "Placeholder",
  "defaultEmotion": "neutral",
  "defaultOutfit": "hoodie",
  "body": "body.svg",
  "outfits": {
    "hoodie": "outfits/hoodie.svg",
    "dress": "outfits/dress.svg"
  },
  "emotions": {
    "neutral": { "face": "faces/neutral.svg", "talk": "faces/neutral-talk.svg" },
    "happy": { "face": "faces/happy.svg", "talk": "faces/happy-talk.svg" },
    "surprised": { "face": "faces/surprised.svg", "talk": "faces/surprised-talk.svg" },
    "annoyed": { "face": "faces/annoyed.svg", "talk": "faces/annoyed-talk.svg" }
  }
}
'@

# Placeholder art
$char = "src\characters\default"
function Write-Svg($path, $shapes) {
  Write-File "$char\$path" ('<svg xmlns="http://www.w3.org/2000/svg" width="300" height="420" viewBox="0 0 300 420">' + $shapes + '</svg>')
}

Write-Svg "body.svg" '<path d="M62 130Q60 30 150 30T238 130V235H62Z" fill="#5b3f8c"/><rect x="132" y="200" width="36" height="50" fill="#f3c9ae"/><ellipse cx="150" cy="140" rx="72" ry="78" fill="#ffdcc4"/><path d="M78 125Q85 50 150 50T222 125Q180 105 160 75Q130 115 78 125Z" fill="#6f4fa8"/><rect x="112" y="340" width="28" height="75" rx="12" fill="#ffdcc4"/><rect x="160" y="340" width="28" height="75" rx="12" fill="#ffdcc4"/>'
Write-Svg "outfits\hoodie.svg" '<path d="M105 235Q150 262 195 235L238 345L210 356L200 320V375H100V320L90 356L62 345Z" fill="#2fa79b"/><path d="M120 315H180L188 350H112Z" fill="#248379"/>'
Write-Svg "outfits\dress.svg" '<path d="M112 238Q150 262 188 238L195 295L235 385H65L105 295Z" fill="#d94f70"/><rect x="104" y="290" width="92" height="12" fill="#8f2944"/>'

$dots = '<circle cx="122" cy="145" r="8" fill="#33264d"/><circle cx="178" cy="145" r="8" fill="#33264d"/>'
$line = 'fill="none" stroke="#33264d" stroke-width="5" stroke-linecap="round"'
$open = '<ellipse cx="150" cy="184" rx="13" ry="10" fill="#8f2944"/>'
$faces = @{
  neutral   = @($dots, "<path d='M138 183H162' $line/>")
  happy     = @("<path d='M112 148Q122 134 132 148M168 148Q178 134 188 148' $line/>", "<path d='M132 178Q150 197 168 178' $line/>")
  surprised = @('<circle cx="122" cy="143" r="12" fill="#33264d"/><circle cx="178" cy="143" r="12" fill="#33264d"/>', '<circle cx="150" cy="185" r="7" fill="#8f2944"/>')
  annoyed   = @("$dots<path d='M108 126L134 134M192 126L166 134' $line/>", "<path d='M134 188Q150 176 166 188' $line/>")
}
foreach ($name in $faces.Keys) {
  Write-Svg "faces\$name.svg" ($faces[$name][0] + $faces[$name][1])
  Write-Svg "faces\$name-talk.svg" ($faces[$name][0] + $open)
}

Write-Host "Prototype files written."
