$ErrorActionPreference = "Stop"

function Replace-AllText($path, $old, $new) {
  $full = Join-Path $PWD.Path $path
  $text = [IO.File]::ReadAllText($full).Replace("`r`n", "`n")

  if (-not $text.Contains($old)) {
    throw "Expected text not found in ${path}: $old"
  }

  [IO.File]::WriteAllText(
    $full,
    $text.Replace($old, $new),
    (New-Object Text.UTF8Encoding($false))
  )
}

# Update the selectable model ID everywhere it appears in generated app files.
$oldModelId = "elevenlabs-tts-v4-turbo"
$newModelId = "elevenlabs-tts-v4"

Replace-AllText "src\chat.html" $oldModelId $newModelId
Replace-AllText "src\chat.js" $oldModelId $newModelId
Replace-AllText "src-tauri\src\chat.rs" $oldModelId $newModelId

# Update the displayed cost/quality label in the voice selector.
Replace-AllText "src\chat.html" `
  "ElevenLabs TTS v4 Turbo — Anonymized · high quality" `
  "ElevenLabs TTS v4 — Anonymized · high quality · $92/M characters"

# Migrate a voice-model selection saved by an earlier build.
$oldSavedModelCheck = @'
  if (VOICE_CATALOG[savedModel]) {
    $("voice-model").value = savedModel;
  }
'@

$newSavedModelCheck = @'
  if (savedModel === "elevenlabs-tts-v4-turbo") {
    savedModel = "elevenlabs-tts-v4";
  }

  if (VOICE_CATALOG[savedModel]) {
    $("voice-model").value = savedModel;
  }
'@

Replace-AllText "src\chat.js" $oldSavedModelCheck $newSavedModelCheck

Write-Host "ElevenLabs TTS v4 selected in place of Turbo."
