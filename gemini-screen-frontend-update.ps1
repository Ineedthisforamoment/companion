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
    throw "Expected source text not found in ${path}. No later steps were applied."
  }
  Write-Source $path $text.Replace($old, $new)
}

foreach ($path in @("src\chat.html", "src\chat.js", "src-tauri\src\chat.rs", "src\chat.css")) {
  if (-not (Test-Path (Join-Path $PWD.Path $path))) {
    throw "Missing generated app file: $path. The screen/Gemini backend update must run first."
  }
}

$js = Read-Source "src\chat.js"
if ($js.Contains("GEMINI_SCREEN_FRONTEND_WIRING_V1")) {
  throw "The frontend wiring already appears to be installed."
}

# Keep only one copy of the picker dialog if the backend updater inserted it twice.
$html = Read-Source "src\chat.html"
$dialogMatches = [regex]::Matches($html, '(?s)<dialog id="screen-window-dialog">.*?</dialog>')
for ($i = $dialogMatches.Count - 1; $i -ge 1; $i--) {
  $m = $dialogMatches[$i]
  $html = $html.Remove($m.Index, $m.Length)
}
if ($dialogMatches.Count -eq 0) {
  throw "The window-picker dialog is missing from chat.html. Run the backend updater first."
}
Write-Source "src\chat.html" $html

# A selected, pinned window is required for both one-shot observation and Watch.
$chatPath = "src\chat.js"
$chatText = Read-Source $chatPath

if (-not $chatText.Contains('await openScreenWindowPicker("observe");')) {
  $pattern = '(?m)^([ \t]*)\$\("observe-window"\)\.addEventListener\("click", async \(\) => \{$'
  $matches = [regex]::Matches($chatText, $pattern)

  if ($matches.Count -ne 1) {
    throw "Expected one observe-window click handler; found $($matches.Count)."
  }

  $match = $matches[0]
  $indent = $match.Groups[1].Value
  $guard = $match.Value +
    "`n" + $indent + '  if (!selectedScreenWindow) {' +
    "`n" + $indent + '    await openScreenWindowPicker("observe");' +
    "`n" + $indent + '    return;' +
    "`n" + $indent + '  }'

  $chatText = $chatText.Substring(0, $match.Index) +
    $guard +
    $chatText.Substring($match.Index + $match.Length)

  Write-Source $chatPath $chatText
}

# Manual observation must capture the pinned target, never whichever window
# Use the pinned window. Skip this replacement if it is already done.
$chatText = Read-Source "src\chat.js"
$oldCapture = 'const result = await invoke("capture_active_window");'
$newCapture = 'const result = await invoke("capture_selected_window");'

if ($chatText.Contains($oldCapture)) {
  $chatText = $chatText.Replace($oldCapture, $newCapture)
}
elseif (-not $chatText.Contains($newCapture)) {
  throw "Could not find the screen-observation capture call in src\chat.js."
}

Write-Source "src\chat.js" $chatText

# The existing Analyze button must use the burst-aware Gemini helper.
Replace-Text "src\chat.js" @'
    const description = await invoke("analyze_screen_configurable", {
      imageDataUrl: observedImageDataUrl,
      windowTitle: observedWindowTitle,
      ocrText: $("observe-text").value.trim(),
      modelId: $("observe-model").value,
      instructions: $("observe-instructions").value.trim()
    });
'@ @'
    const description = await analyzeSelectedObservation({
      imageDataUrl: observedImageDataUrl,
      windowTitle: observedWindowTitle,
      ocrText: $("observe-text").value.trim()
    });
'@

Replace-Text "src\chat.js" @'
    $("observe-text").value = String(description || "").trim();
'@ @'
    $("observe-text").value = [
      description.current_summary || "",
      description.delta ? `Changes: ${description.delta}` : "",
      Array.isArray(description.milestone_candidates) && description.milestone_candidates.length
        ? `Milestones: ${description.milestone_candidates.map((m) => m.label).filter(Boolean).join("; ")}`
        : ""
    ].filter(Boolean).join("\n").trim();
'@

# Pass recent visual context to the conversation request. The Rust half must
# accept this optional screen_context field as well.
Replace-Text "src\chat.js" @'
    const result = await invoke("send_message", { text: draft, requestId: thisRequest });
'@ @'
    let screenContext = makeScreenContextForChat(draft);

    if (isExplicitScreenQuestion(draft) && selectedScreenWindow) {
      try {
        const freshObservation = await invoke("capture_selected_window");
        await analyzeSelectedObservation(freshObservation);
        screenContext = makeScreenContextForChat(draft);
      } catch {
        // Continue the conversation with the latest still-valid summary.
      }
    }

    const result = await invoke("send_message", {
      text: draft,
      requestId: thisRequest,
      screenContext
    });
'@

$frontendJs = @'

// GEMINI_SCREEN_FRONTEND_WIRING_V1
async function openScreenWindowPicker(action) {
  screenPickerAction = action;

  const list = $("screen-window-list");
  const status = $("screen-window-picker-status");
  list.replaceChildren();
  status.textContent = "Loading open windows…";

  try {
    const windows = await invoke("list_screen_windows");
    for (const window of windows || []) {
      const option = document.createElement("option");
      option.value = `${window.id}:${window.pid}`;
      option.dataset.id = String(window.id);
      option.dataset.pid = String(window.pid);
      option.textContent = `${window.appName || "App"} — ${window.title}`;
      list.append(option);
    }
    status.textContent = windows?.length
      ? "Select the game window. Companion windows are filtered out."
      : "No eligible external windows were found.";
    $("screen-window-confirm").disabled = !windows?.length;
    $("screen-window-dialog").showModal();
  } catch (error) {
    status.textContent = String(error?.message ?? error);
  }
}

$("screen-window-refresh").addEventListener("click", () =>
  openScreenWindowPicker(screenPickerAction)
);

$("screen-window-cancel").addEventListener("click", () =>
  $("screen-window-dialog").close()
);

$("screen-window-confirm").addEventListener("click", async () => {
  const option = $("screen-window-list").selectedOptions[0];
  if (!option) {
    $("screen-window-picker-status").textContent = "Select a window first.";
    return;
  }

  try {
    selectedScreenWindow = await invoke("select_screen_window", {
      id: Number(option.dataset.id),
      pid: Number(option.dataset.pid)
    });

    // A new target starts a new burst: old game notes and milestones are dropped.
    beginScreenSession(selectedScreenWindow);
    $("screen-window-dialog").close();

    if (screenPickerAction === "watch") {
      startPinnedScreenWatch();
    } else {
      $("observe-window").click();
    }
  } catch (error) {
    $("screen-window-picker-status").textContent =
      String(error?.message ?? error);
  }
});

function stopPinnedScreenWatch(message = "Off") {
  screenWatch.active = false;
  clearTimeout(screenWatch.timer);
  screenWatch.pendingObservation = null;
  $("screen-watch-toggle").textContent = "Watch screen";
  $("screen-watch-toggle").setAttribute("aria-pressed", "false");
  $("screen-watch-status").textContent = message;
}

function startPinnedScreenWatch() {
  if (!selectedScreenWindow) return;
  screenWatch.active = true;
  screenWatch.busy = false;
  screenWatch.lastPixels = null;
  screenWatch.pendingObservation = null;
  $("screen-watch-toggle").textContent = "Stop screen watch";
  $("screen-watch-toggle").setAttribute("aria-pressed", "true");
  $("screen-watch-status").textContent =
    "Watching the selected window. Summaries are silent; no chat or TTS is generated.";
  runPinnedScreenWatchTick();
}

async function runPinnedScreenWatchTick() {
  if (!screenWatch.active || screenWatch.busy) return;
  screenWatch.busy = true;

  try {
    // This endpoint is pinned by window ID + PID; it never follows focus.
    const observation = await invoke("capture_selected_window");
    const pixels = await grayThumbnail(observation.thumbnailDataUrl);
    const changed = !screenWatch.lastPixels ||
      frameDifference(screenWatch.lastPixels, pixels) >= SCREEN_CHANGE_THRESHOLD;

    screenWatch.lastPixels = pixels;
    if (changed) screenWatch.pendingObservation = observation;

    const cooldownElapsed = !screenSessionMemory.lastAnalysisAt ||
      Date.now() - screenSessionMemory.lastAnalysisAt >= SCREEN_ANALYSIS_COOLDOWN_MS;

    if (screenWatch.pendingObservation && cooldownElapsed) {
      const pending = screenWatch.pendingObservation;
      await analyzeSelectedObservation(pending);
      screenWatch.pendingObservation = null;
      $("screen-watch-status").textContent =
        "Watching the selected window. Last visual summary updated silently.";
    }
  } catch (error) {
    // Closed or minimized target: pause. Never fall back to another window.
    stopPinnedScreenWatch(
      `Paused: ${String(error?.message ?? error)}. Restore/select the game window to resume.`
    );
  } finally {
    screenWatch.busy = false;
    if (screenWatch.active) {
      screenWatch.timer = setTimeout(
        runPinnedScreenWatchTick,
        SCREEN_WATCH_SAMPLE_MS
      );
    }
  }
}

$("screen-watch-toggle").addEventListener("click", () => {
  if (screenWatch.active) {
    stopPinnedScreenWatch();
  } else {
    // Every start requires an explicit window choice.
    openScreenWindowPicker("watch");
  }
});
'@

[IO.File]::AppendAllText(
  (Join-Path $PWD.Path "src\chat.js"),
  $frontendJs,
  (New-Object Text.UTF8Encoding($false))
)

# Add minimal picker styling.
[IO.File]::AppendAllText(
  (Join-Path $PWD.Path "src\chat.css"),
  @'

#screen-window-dialog {
  width: min(620px, calc(100vw - 28px));
  max-height: 90vh;
  overflow: auto;
  border: 1px solid #6b5750;
  border-radius: 12px;
  padding: 16px;
  background: #211b1a;
  color: #f6ece4;
}
#screen-window-dialog::backdrop { background: rgba(0, 0, 0, .72); }
#screen-window-list { display: block; margin: 8px 0; }
'@,
  (New-Object Text.UTF8Encoding($false))
)

# Rust bridge: the frontend sends screenContext; keep it separate from saved chat messages.
Replace-Text "src-tauri\src\chat.rs" @'
pub async fn send_message(
    text: String,
    request_id: String,
'@ @'
pub async fn send_message(
    text: String,
    screen_context: Option<String>,
    request_id: String,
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

    if let Some(screen_context) = screen_context {
        let clipped: String = screen_context.chars().take(3000).collect();
        if !clipped.trim().is_empty() {
            messages.push(json!({
                "role": "system",
                "content": format!(
                    "RECENT GAME SCREEN MEMORY — secondary context only. \
                     Answer the current user message first. Do not mention screen changes \
                     just because they happened; use the notes only when relevant. \
                     Never claim to see live frames. High curiosity may support one brief \
                     follow-up about a clearly relevant new milestone, but do not repeat \
                     questions about unchanged content.\n{clipped}"
                )
            }));
        }
    }
'@

Write-Host "Frontend wiring applied: picker, pinned-window watch, silent summaries, and chat context."
