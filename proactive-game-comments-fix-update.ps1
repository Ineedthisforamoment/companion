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

# The prior prompt asked for a generic remark and used a high bar. Encourage
# occasional game-specific questions without allowing off-topic interruptions.
Replace-Text "src-tauri\src\chat.rs" `
  'decide whether the change is genuinely worth a brief spontaneous remark.' `
  'Use a moderate bar: a clear new event, strategic choice, surprising outcome, funny moment, setback, or meaningful progress is enough. When it fits naturally, ask one concise game-specific question.'

Replace-Text "src-tauri\src\chat.rs" `
  'comment (one concise in-character line, at most' `
  'comment (prefer one concise, natural game-specific question when appropriate; a short observation is also fine; at most'

# Show why the watcher is quiet instead of silently returning at each gate.
Replace-Text "src\chat.js" @'
  if (!screenWatch.active ||
      !$("proactive-game-comments-enabled").checked ||
      !analysis) {
    return;
  }
'@ @'
  const status = $("proactive-game-comments-status");
  if (!screenWatch.active) {
    status.textContent = "Turn on Watch screen to enable game comments.";
    return;
  }
  if (!$("proactive-game-comments-enabled").checked) {
    status.textContent = "Game comments are off.";
    return;
  }
  if (!analysis) {
    status.textContent = "Waiting for a screen analysis.";
    return;
  }
'@

Replace-Text "src\chat.js" `
  '  if (!delta && milestones.length === 0) return;' `
  @'
  if (!delta && milestones.length === 0) {
    status.textContent = "Latest screen check found no material change; staying quiet.";
    return;
  }
'@

Replace-Text "src\chat.js" `
  '  if (!proactiveCommentAllowedNow(characterId)) return;' `
  @'
  if (!proactiveCommentAllowedNow(characterId)) {
    status.textContent = "Game-comment cooldown or hourly cap is active.";
    return;
  }
'@

Replace-Text "src\chat.js" @'
  setTimeout(() => {
    void flushPendingProactiveGameComment();
  }, 0);
'@ @'
  status.textContent = "New game moment detected; checking the conversation topic…";
  setTimeout(() => {
    void flushPendingProactiveGameComment();
  }, 0);
'@

Replace-Text "src\chat.js" @'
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
'@ @'
    const status = $("proactive-game-comments-status");
    if (message === null) {
      status.textContent =
        "Stayed quiet: the recent conversation was not clearly about the game, or the moment did not call for a question.";
      return;
    }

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
      status.textContent = "Comment canceled because chat activity changed.";
      return;
    }
'@

Write-Host "Game-comment questions and visible silence diagnostics added."
