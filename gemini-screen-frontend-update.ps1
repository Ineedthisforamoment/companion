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
    $preview = $old.Substring(0, [Math]::Min(160, $old.Length)).Replace("`n", "\n")
    throw "Expected source text not found in ${path}. Missing snippet: $preview"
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

# Defensively keep only one copy of the picker dialog in chat.html.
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

# 1) Patch chat.js Observe click handler: require a pinned window and use capture_selected_window.
$chatPath = "src\chat.js"
$chatText = Read-Source $chatPath

if (-not $chatText.Contains('await openScreenWindowPicker("observe");')) {
  $listenerPattern = '(?m)^([ \t]*)\$\("observe-window"\)\.addEventListener\("click",\s*async\s*\(\)\s*=>\s*\{[ \t]*$'
  $listenerMatches = [regex]::Matches($chatText, $listenerPattern)

  if ($listenerMatches.Count -ne 1) {
    throw "Expected one Observe-window click handler in chat.js; found $($listenerMatches.Count)."
  }

  $match = $listenerMatches[0]
  $indent = $match.Groups[1].Value
  $guard = $match.Value +
    "`n" + $indent + '  if (!selectedScreenWindow) {' +
    "`n" + $indent + '    await openScreenWindowPicker("observe");' +
    "`n" + $indent + '    return;' +
    "`n" + $indent + '  }'

  $chatText = $chatText.Substring(0, $match.Index) +
    $guard +
    $chatText.Substring($match.Index + $match.Length)
}

$oldCapture = 'const result = await invoke("capture_active_window");'
$newCapture = 'const result = await invoke("capture_selected_window");'
if ($chatText.Contains($oldCapture)) {
  $chatText = $chatText.Replace($oldCapture, $newCapture)
}
elseif (-not $chatText.Contains($newCapture)) {
  throw "Could not find the Observe-window capture call in chat.js."
}

$chatText = $chatText.Replace(
  'button.textContent = "Observe active window";',
  'button.textContent = "Observe selected window";'
)
Write-Source $chatPath $chatText

# 2) Patch chat.js manual Describe button to use burst-aware analyzeSelectedObservation.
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
      title: observedWindowTitle,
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

# 3) Patch chat.js send_message invocation (preserving voiceMode, prompts, and timeContext).
$chatText = Read-Source $chatPath
if (-not $chatText.Contains("screenContext")) {
  $sendPattern = '(?s)const result = await invoke\("send_message",\s*\{(.*?)\}\);'
  $sendMatches = [regex]::Matches($chatText, $sendPattern)
  if ($sendMatches.Count -ne 1) {
    throw "Expected one invoke('send_message', ...) call in chat.js; found $($sendMatches.Count)."
  }

  $m = $sendMatches[0]
  $existingFields = $m.Groups[1].Value.TrimEnd()
  if (-not $existingFields.EndsWith(",")) {
    $existingFields += ","
  }

  $replacementSend = @'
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
'@ + $existingFields + "`n    screenContext`n  });"

  $chatText = $chatText.Substring(0, $m.Index) +
    $replacementSend +
    $chatText.Substring($m.Index + $m.Length)
  Write-Source $chatPath $chatText
}

# 4) Append window-picker, silent watcher, and Settings-panel layout wiring to chat.js.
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
    if (!$("screen-window-dialog").open) {
      $("screen-window-dialog").showModal();
    }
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

function stopPinnedScreenWatch(message = "Screen watch: Off") {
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
    `Watching "${selectedScreenWindow.title}". Summaries are silent; no chat or TTS is generated.`;
  runPinnedScreenWatchTick();
}

async function runPinnedScreenWatchTick() {
  if (!screenWatch.active || screenWatch.busy) return;
  screenWatch.busy = true;

  try {
    // Pinned by window ID + PID; focus changes never switch targets.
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
        `Watching "${selectedScreenWindow.title}". Last visual summary updated silently.`;
    }
  } catch (error) {
    // Closed or minimized target: pause and report. Never fall back to another window.
    stopPinnedScreenWatch(
      `Paused: ${String(error?.message ?? error)}`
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

// Place the Watch button and status neatly inside Settings beside Observe.
{
  const controlsArea = $("settings-main-actions");
  const watchButton = $("screen-watch-toggle");
  const watchStatus = $("screen-watch-status");
  if (controlsArea && watchButton) {
    controlsArea.append(watchButton);
  }
  if (controlsArea && watchStatus) {
    controlsArea.insertAdjacentElement("afterend", watchStatus);
  }
}
'@

[IO.File]::AppendAllText(
  (Join-Path $PWD.Path "src\chat.js"),
  $frontendJs,
  (New-Object Text.UTF8Encoding($false))
)

# 5) Add picker and watch-status styling.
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
#screen-watch-status { display: block; color: #b5bac1; font-size: 11px; line-height: 1.4; }
'@,
  (New-Object Text.UTF8Encoding($false))
)

# 6) Rust bridge: accept optional screen_context in send_message and pass it
#    as a separate temporary system message (never appended to saved user text).
$rustPath = "src-tauri\src\chat.rs"
$rustText = Read-Source $rustPath

if (-not $rustText.Contains("screen_context: Option<String>")) {
  $sigPattern = '(?s)(pub async fn send_message\([^)]*?)(    app: AppHandle,)'
  if (-not [regex]::IsMatch($rustText, $sigPattern)) {
    throw "Could not find send_message signature with 'app: AppHandle,' in src-tauri\src\chat.rs."
  }
  $rustText = [regex]::Replace(
    $rustText,
    $sigPattern,
    '${1}    screen_context: Option<String>,' + "`n" + '${2}',
    1
  )
}

if (-not $rustText.Contains("RECENT GAME SCREEN MEMORY")) {
  $msgBlockPattern = '(?s)(let mut messages = vec!\[json!\(\{\s*"role": "system",\s*"content": [^}]+\}\)\];)'
  if (-not [regex]::IsMatch($rustText, $msgBlockPattern)) {
    throw "Could not find system messages initialization in send_message in src-tauri\src\chat.rs."
  }

  $screenSysAppend = @'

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

  $rustText = [regex]::Replace(
    $rustText,
    $msgBlockPattern,
    ('${1}' + $screenSysAppend),
    1
  )
}

Write-Source $rustPath $rustText

Write-Host "Frontend wiring applied: picker, pinned-window watch, silent summaries, and chat context."
