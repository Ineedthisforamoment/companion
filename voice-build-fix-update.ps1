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

# Keep one copy of the base64 import. Multiple updater scripts can add the
# same import to the newly generated chat.rs.
$chatPath = "src-tauri\src\chat.rs"
$chatRust = Read-Source $chatPath
$lines = $chatRust -split "`n"
$cleanLines = New-Object 'System.Collections.Generic.List[string]'
$seenBase64Import = $false
$base64Import = "use base64::{engine::general_purpose::STANDARD, Engine as _};"

foreach ($line in $lines) {
  if ($line.Trim() -eq $base64Import) {
    if ($seenBase64Import) { continue }
    $seenBase64Import = $true
  }
  $cleanLines.Add($line)
}

$chatRust = $cleanLines -join "`n"
Write-Source $chatPath $chatRust

# Pass the character-specific personality, speech, and Looks prompts to the
# proactive-comment request, matching the current system_prompt signature.
Replace-Text "src-tauri\src\chat.rs" @'
pub async fn generate_proactive_game_comment(
    window_title: String,
    screen_summary: String,
    screen_delta: String,
    milestones: Vec<String>,
    app: AppHandle,
'@ @'
pub async fn generate_proactive_game_comment(
    window_title: String,
    screen_summary: String,
    screen_delta: String,
    milestones: Vec<String>,
    persona_prompt: String,
    speech_patterns_prompt: String,
    looks_prompt: String,
    app: AppHandle,
'@

Replace-Text "src-tauri\src\chat.rs" @'
        "content": system_prompt(&app, &info)
'@ @'
        "content": system_prompt(
            &app,
            &info,
            &persona_prompt,
            &speech_patterns_prompt,
            &looks_prompt
        )
'@

Replace-Text "src\chat.js" @'
    const message = await invoke("generate_proactive_game_comment", {
      windowTitle: pending.windowTitle,
      screenSummary: pending.screenSummary,
      screenDelta: pending.screenDelta,
      milestones: pending.milestones
    });
'@ @'
    const promptProfile = getCharacterPromptProfile(pending.characterId);
    const message = await invoke("generate_proactive_game_comment", {
      windowTitle: pending.windowTitle,
      screenSummary: pending.screenSummary,
      screenDelta: pending.screenDelta,
      milestones: pending.milestones,
      personaPrompt: promptProfile.personalityPrompt,
      speechPatternsPrompt: promptProfile.speechPatternsPrompt,
      looksPrompt: promptProfile.looksPrompt
    });
'@

Write-Host "Duplicate import and proactive prompt-call errors fixed."
