function Write-File($path, $text) {
  $full = Join-Path $PWD.Path $path
  New-Item -ItemType Directory -Force (Split-Path $full) | Out-Null
  [IO.File]::WriteAllText($full, $text, (New-Object Text.UTF8Encoding($false)))
}

# Let the interface display images loaded from disk.
$conf = [IO.File]::ReadAllText((Join-Path $PWD.Path "src-tauri\tauri.conf.json"))
if (-not $conf.Contains("blob:")) {
  Write-File "src-tauri\tauri.conf.json" $conf.Replace("img-src 'self' data:", "img-src 'self' data: blob:")
}

Write-File "src-tauri\src\lib.rs" @'
use serde_json::{json, Map, Value};
use std::{
    error::Error,
    fs,
    path::{Path, PathBuf},
    sync::Mutex,
    thread,
    time::Duration,
};
use tauri::{
    ipc::Response,
    menu::{Menu, MenuItem},
    tray::TrayIconBuilder,
    AppHandle, Emitter, Manager, PhysicalPosition, State, WebviewWindow,
};

const IMAGE_TYPES: [&str; 6] = ["png", "webp", "jpg", "jpeg", "gif", "svg"];

macro_rules! starter_files {
    ($($file:literal),* $(,)?) => {
        &[$(($file, include_bytes!(concat!("../../src/characters/default/", $file)) as &[u8])),*]
    };
}

// Copied to the characters folder when it is empty.
const STARTER: &[(&str, &[u8])] = starter_files![
    "character.json",
    "body.svg",
    "outfits/hoodie.svg",
    "outfits/dress.svg",
    "faces/neutral.svg",
    "faces/neutral-talk.svg",
    "faces/happy.svg",
    "faces/happy-talk.svg",
    "faces/surprised.svg",
    "faces/surprised-talk.svg",
    "faces/annoyed.svg",
    "faces/annoyed-talk.svg",
];

struct ArtFolder(PathBuf);

fn subfolders(dir: &Path) -> Vec<String> {
    let Ok(entries) = fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut names: Vec<String> = entries
        .flatten()
        .filter(|entry| entry.path().is_dir())
        .filter_map(|entry| entry.file_name().into_string().ok())
        .collect();
    names.sort();
    names
}

fn prepare_art(app: &AppHandle) -> Result<PathBuf, Box<dyn Error>> {
    let beside_app = std::env::current_exe()?
        .parent()
        .map(|folder| folder.join("characters"));
    let dir = match beside_app {
        Some(dir) if fs::create_dir_all(&dir).is_ok() => dir,
        _ => {
            let dir = app.path().app_data_dir()?.join("characters");
            fs::create_dir_all(&dir)?;
            dir
        }
    };
    if subfolders(&dir).is_empty() {
        for (file, bytes) in STARTER {
            let path = dir.join("Placeholder").join(file);
            if let Some(parent) = path.parent() {
                fs::create_dir_all(parent)?;
            }
            fs::write(path, bytes)?;
        }
    }
    Ok(dir)
}

// Refuses paths that point outside the given folder.
fn inside(root: &Path, relative: &str) -> Result<PathBuf, String> {
    let root = root.canonicalize().map_err(|e| e.to_string())?;
    let path = root
        .join(relative)
        .canonicalize()
        .map_err(|_| format!("Not found: {relative}"))?;
    if path.starts_with(&root) {
        Ok(path)
    } else {
        Err(format!("Outside the character folder: {relative}"))
    }
}

// Uses file names as emotions: happy.png, happy-talk.png and so on.
fn emotion_set(dir: &Path, prefix: &str) -> Map<String, Value> {
    let mut set = Map::new();
    let Ok(entries) = fs::read_dir(dir) else {
        return set;
    };
    let mut files: Vec<(String, String)> = entries
        .flatten()
        .filter_map(|entry| {
            let path = entry.path();
            let ext = path.extension()?.to_str()?.to_lowercase();
            if !IMAGE_TYPES.contains(&ext.as_str()) {
                return None;
            }
            let stem = path.file_stem()?.to_str()?.to_lowercase();
            let name = path.file_name()?.to_str()?;
            Some((stem, format!("{prefix}{name}")))
        })
        .collect();
    files.sort();
    for (stem, file) in &files {
        if stem.ends_with("-talk") {
            continue;
        }
        let talk_name = format!("{stem}-talk");
        let talk = files
            .iter()
            .find(|entry| entry.0 == talk_name)
            .map(|entry| entry.1.clone());
        set.insert(stem.clone(), json!({ "face": file, "talk": talk }));
    }
    set
}

#[tauri::command]
fn list_characters(art: State<'_, ArtFolder>) -> Vec<String> {
    subfolders(&art.0)
}

#[tauri::command]
fn load_character(name: String, art: State<'_, ArtFolder>) -> Result<Value, String> {
    let dir = inside(&art.0, &name)?;
    let config = dir.join("character.json");
    if config.exists() {
        let text = fs::read_to_string(config).map_err(|e| e.to_string())?;
        return serde_json::from_str(text.trim_start_matches('\u{feff}'))
            .map_err(|e| format!("Problem in character.json: {e}"));
    }

    let mut sets = Map::new();
    let main_set = emotion_set(&dir, "");
    if !main_set.is_empty() {
        sets.insert("default".into(), Value::Object(main_set));
    }
    for outfit in subfolders(&dir) {
        let set = emotion_set(&dir.join(&outfit), &format!("{outfit}/"));
        if !set.is_empty() {
            sets.insert(outfit, Value::Object(set));
        }
    }
    if sets.is_empty() {
        return Err(format!("No pictures found in {name}"));
    }
    Ok(json!({ "sets": sets }))
}

#[tauri::command]
fn read_image(name: String, file: String, art: State<'_, ArtFolder>) -> Result<Response, String> {
    let path = inside(&inside(&art.0, &name)?, &file)?;
    fs::read(path).map(Response::new).map_err(|e| e.to_string())
}

// Coarse grid marking which parts of the window contain the character.
#[derive(Default)]
struct HitMask {
    cols: usize,
    rows: usize,
    cells: Vec<bool>,
}

impl HitMask {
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

fn on_menu(app: &AppHandle, id: &str) {
    match id {
        "toggle" => {
            if let Some(window) = app.get_webview_window("main") {
                if window.is_visible().unwrap_or(false) {
                    let _ = window.hide();
                } else {
                    let _ = window.show();
                }
            }
        }
        "folder" => {
            let art = app.state::<ArtFolder>();
            let _ = std::process::Command::new("explorer").arg(&art.0).spawn();
        }
        "quit" => app.exit(0),
        // The interface handles these.
        "next-character" | "next-outfit" | "reload-art" => {
            let _ = app.emit(id, ());
        }
        _ => {}
    }
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .manage(Mask::default())
        .invoke_handler(tauri::generate_handler![
            set_hit_mask,
            list_characters,
            load_character,
            read_image
        ])
        .setup(|app| {
            let art = prepare_art(app.handle())?;
            app.manage(ArtFolder(art));

            let item = |id: &str, label: &str| {
                MenuItem::with_id(app, id, label, true, None::<&str>)
            };
            let toggle = item("toggle", "Show / hide")?;
            let character = item("next-character", "Next character")?;
            let outfit = item("next-outfit", "Next outfit")?;
            let folder = item("folder", "Open characters folder")?;
            let reload = item("reload-art", "Reload art")?;
            let quit = item("quit", "Quit")?;
            let menu = Menu::with_items(
                app,
                &[&toggle, &character, &outfit, &folder, &reload, &quit],
            )?;

            TrayIconBuilder::new()
                .icon(app.default_window_icon().unwrap().clone())
                .tooltip("Companion")
                .menu(&menu)
                .on_menu_event(|app, event| on_menu(app, event.id.as_ref()))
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
  object-fit: contain;
  object-position: center bottom;
  pointer-events: none;
}
#stage img[hidden], #problem[hidden] { display: none; }
#problem {
  position: absolute;
  inset: auto 12px 12px;
  padding: 12px;
  border-radius: 8px;
  background: #2b2038;
  color: #fff;
  font: 14px/1.4 "Segoe UI", sans-serif;
}
@keyframes breathe {
  50% { transform: translateY(-4px); }
}
'@

Write-File "src\main.js" @'
const { invoke } = window.__TAURI__.core;
const { getCurrentWindow } = window.__TAURI__.window;
const { listen } = window.__TAURI__.event;

const COLS = 30;
const ROWS = 42;
const MIME = {
  png: "image/png", webp: "image/webp", jpg: "image/jpeg",
  jpeg: "image/jpeg", gif: "image/gif", svg: "image/svg+xml",
};

const stage = document.getElementById("stage");
const layers = Object.fromEntries(
  ["body", "outfit", "face", "talk"].map((id) => [id, document.getElementById(id)])
);
const problem = document.createElement("div");
problem.id = "problem";
problem.hidden = true;
document.body.append(problem);

let character = localStorage.getItem("character");
let pack = null;
let emotion = "neutral";
let outfit = null;
let talkTimer = null;
const imageUrls = new Map();

const outfits = () => pack.sets ?? pack.outfits ?? {};
const emotions = () => (pack.sets ? pack.sets[outfit] : pack.emotions);

function pick(options, ...wanted) {
  return wanted.find((name) => name && options[name]) ?? Object.keys(options)[0];
}

function next(names, current) {
  return names[(names.indexOf(current) + 1) % names.length];
}

async function imageUrl(file) {
  if (!imageUrls.has(file)) {
    const data = await invoke("read_image", { name: character, file });
    const type = MIME[file.split(".").pop().toLowerCase()];
    imageUrls.set(file, URL.createObjectURL(new Blob([new Uint8Array(data)], { type })));
  }
  return imageUrls.get(file);
}

async function loadLayer(name, file) {
  const img = layers[name];
  if (!file) {
    img.removeAttribute("src");
    if (name === "body" || name === "outfit") img.hidden = true;
    return;
  }
  const url = await imageUrl(file);
  await new Promise((resolve, reject) => {
    img.onload = resolve;
    img.onerror = () => reject(new Error("Could not open " + file));
    img.src = url;
  });
  if (name === "body" || name === "outfit") img.hidden = false;
}

async function updateHitMask() {
  const canvas = document.createElement("canvas");
  canvas.width = COLS;
  canvas.height = ROWS;
  const ctx = canvas.getContext("2d");
  for (const name of ["body", "outfit", "face"]) {
    const img = layers[name];
    if (!img.hasAttribute("src") || !img.naturalWidth) continue;
    const scale = Math.min(COLS / img.naturalWidth, ROWS / img.naturalHeight);
    const width = img.naturalWidth * scale;
    const height = img.naturalHeight * scale;
    ctx.drawImage(img, (COLS - width) / 2, ROWS - height, width, height);
  }
  const pixels = ctx.getImageData(0, 0, COLS, ROWS).data;
  const cells = Array.from({ length: COLS * ROWS }, (_, i) => pixels[i * 4 + 3] > 20);
  await invoke("set_hit_mask", { cols: COLS, rows: ROWS, cells });
}

async function setEmotion(name) {
  emotion = pick(emotions(), name, pack.defaultEmotion, "neutral");
  const files = emotions()[emotion];
  await Promise.all([
    loadLayer("face", files.face),
    loadLayer("talk", files.talk ?? files.face),
  ]);
  await updateHitMask();
}

async function setOutfit(name) {
  outfit = pick(outfits(), name, pack.defaultOutfit);
  if (!pack.sets) await loadLayer("outfit", pack.outfits?.[outfit]);
  await setEmotion(emotion);
}

async function setCharacter(name) {
  const names = await invoke("list_characters");
  if (!names.length) throw new Error("The characters folder is empty.");
  setTalking(false);
  character = names.includes(name) ? name : names[0];
  localStorage.setItem("character", character);
  for (const url of imageUrls.values()) URL.revokeObjectURL(url);
  imageUrls.clear();
  pack = await invoke("load_character", { name: character });
  await loadLayer("body", pack.body);
  if (pack.sets) await loadLayer("outfit", null);
  await setOutfit(outfit);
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

// Shows art problems on screen instead of failing silently.
async function attempt(action) {
  try {
    await action();
    problem.hidden = true;
  } catch (error) {
    problem.textContent = `${character ?? "Character"}: ${error.message ?? error}`;
    problem.hidden = false;
  }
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
  attempt(() => setEmotion(next(Object.keys(emotions()), emotion)));
});
window.addEventListener("contextmenu", (e) => {
  e.preventDefault();
  setTalking(talkTimer === null);
});

await listen("next-outfit", () =>
  attempt(() => setOutfit(next(Object.keys(outfits()), outfit))));
await listen("reload-art", () => attempt(() => setCharacter(character)));
await listen("next-character", () =>
  attempt(async () => setCharacter(next(await invoke("list_characters"), character))));

await attempt(() => setCharacter(character));

// The brain and voice will use these later.
window.companion = { setCharacter, setEmotion, setOutfit, setTalking };
'@

Write-Host "Art update written."
