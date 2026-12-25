$ErrorActionPreference = "Stop"

function Read-Source($path) {
  $full = Join-Path $PWD.Path $path
  if (-not (Test-Path $full)) {
    throw "Required file not found: $path"
  }
  return [IO.File]::ReadAllText($full).Replace("`r`n", "`n")
}

function Write-Source($path, $text) {
  $full = Join-Path $PWD.Path $path
  [IO.File]::WriteAllText(
    $full,
    $text,
    (New-Object Text.UTF8Encoding($false))
  )
}

function Replace-FirstRegex(
  [string]$text,
  [string]$pattern,
  [string]$replacement,
  [string]$description
) {
  $match = [regex]::Match($text, $pattern)
  if (-not $match.Success) {
    throw "Could not find $description. No source changes have been written."
  }

  return $text.Substring(0, $match.Index) +
    $replacement +
    $text.Substring($match.Index + $match.Length)
}

$paths = @(
  "src\chat.html",
  "src\chat.js",
  "src-tauri\src\chat.rs"
)

foreach ($path in $paths) {
  $full = Join-Path $PWD.Path $path
  if (-not (Test-Path $full)) {
    throw "Required file not found: $path"
  }

  $backup = "$full.pre-turbo.bak"
  if (-not (Test-Path $backup)) {
    Copy-Item $full $backup
  }
}

$html = Read-Source "src\chat.html"
$js = Read-Source "src\chat.js"
$rust = Read-Source "src-tauri\src\chat.rs"

if ($html.Contains('value="elevenlabs-tts-v4-turbo"') -and
    $js.Contains('"elevenlabs-tts-v4-turbo":')) {
  throw "The Turbo menu option and voice catalog already appear to be installed."
}

# Add a separate Turbo option beside regular v4.
$htmlOptionPattern = '(?m)^([ \t]*)<option value="elevenlabs-tts-v4">[^<]*</option>[ \t]*$'
$htmlMatch = [regex]::Match($html, $htmlOptionPattern)
if (-not $htmlMatch.Success) {
  throw "Could not find the ElevenLabs v4 option in src\chat.html."
}

$indent = $htmlMatch.Groups[1].Value
$turboOption = $indent +
  '<option value="elevenlabs-tts-v4-turbo">ElevenLabs TTS v4 Turbo — Anonymized · high quality · $46/M characters</option>'

$htmlReplacement = $htmlMatch.Value + "`n" + $turboOption
$html = $html.Substring(0, $htmlMatch.Index) +
  $htmlReplacement +
  $html.Substring($htmlMatch.Index + $htmlMatch.Length)

# Remove the old migration that would silently change a saved Turbo selection
# back to regular v4.
$migrationPattern = '(?m)^[ \t]*if \(savedModel === "elevenlabs-tts-v4-turbo"\) \{\r?\n[ \t]*savedModel = "elevenlabs-tts-v4";\r?\n[ \t]*\}\r?\n'
$js = [regex]::Replace($js, $migrationPattern, "")

# Duplicate the entire v4 voice entry. This intentionally keeps the same
# voices and labels, including Seraphina, under both model IDs.
$catalogPattern = '(?ms)^  "elevenlabs-tts-v4": \{.*?^  \},?'
$catalogMatch = [regex]::Match($js, $catalogPattern)
if (-not $catalogMatch.Success) {
  throw "Could not find the ElevenLabs v4 entry in VOICE_CATALOG."
}

$v4Entry = $catalogMatch.Value
$turboEntry = $v4Entry.Replace(
  '"elevenlabs-tts-v4"',
  '"elevenlabs-tts-v4-turbo"'
)

$v4Entry = [regex]::Replace($v4Entry, ',[ \t]*$', '')
$turboEntry = [regex]::Replace($turboEntry, ',[ \t]*$', '')

$catalogReplacement = $v4Entry + ",`n" + $turboEntry
$js = $js.Substring(0, $catalogMatch.Index) +
  $catalogReplacement +
  $js.Substring($catalogMatch.Index + $catalogMatch.Length)

# Apply the ElevenLabs playback-speed and privacy-note behavior to both models.
$js = $js.Replace(
  'modelId === "elevenlabs-tts-v4"',
  'modelId.startsWith("elevenlabs-tts-v4")'
)
$js = $js.Replace(
  '$("voice-model").value === "elevenlabs-tts-v4"',
  '$("voice-model").value.startsWith("elevenlabs-tts-v4")'
)

# Add Turbo to Rust's voice allowlist using the same full voice list as v4.
$voiceArmPattern = '(?s)"elevenlabs-tts-v4"\s*=>\s*(\[[\s\S]*?\])\s*\.contains\(&voice\),'
$voiceArmMatch = [regex]::Match($rust, $voiceArmPattern)
if (-not $voiceArmMatch.Success) {
  throw "Could not find the ElevenLabs voice allowlist arm in chat.rs."
}

$v4Voices = $voiceArmMatch.Groups[1].Value
$turboVoices = $v4Voices

$voiceArms =
  '"elevenlabs-tts-v4" => ' + $v4Voices + '.contains(&voice),' +
  "`n        " +
  '"elevenlabs-tts-v4-turbo" => ' + $turboVoices + '.contains(&voice),'

$rust = $rust.Substring(0, $voiceArmMatch.Index) +
  $voiceArms +
  $rust.Substring($voiceArmMatch.Index + $voiceArmMatch.Length)

# Pass the selected model ID into the shared queue helper. Without this,
# the menu could say Turbo while Rust still submitted requests as regular v4.
$helperPattern = '(?ms)^async fn request_queued_elevenlabs_preview\([\s\S]*?^\}'
$helperMatch = [regex]::Match($rust, $helperPattern)
if (-not $helperMatch.Success) {
  throw "Could not find request_queued_elevenlabs_preview in chat.rs."
}

$helper = $helperMatch.Value

if (-not $helper.Contains("    model_id: &str,")) {
  $keyParam = "    key: &str,"
  if (-not $helper.Contains($keyParam)) {
    throw "Could not locate the queue helper's key parameter."
  }

  $helper = $helper.Replace(
    $keyParam,
    $keyParam + "`n    model_id: &str,"
  )
}

$hardcodedModel = '"model": "elevenlabs-tts-v4",'
if (-not $helper.Contains($hardcodedModel)) {
  throw "Could not find the hardcoded v4 queue/retrieval model fields."
}
$helper = $helper.Replace($hardcodedModel, '"model": model_id,')

$rust = $rust.Substring(0, $helperMatch.Index) +
  $helper +
  $rust.Substring($helperMatch.Index + $helperMatch.Length)

# Route both ElevenLabs model IDs through the queued TTS API.
$branchPattern = 'if\s+model_id\s*==\s*"elevenlabs-tts-v4"\s*\{'
$rust = Replace-FirstRegex `
  $rust `
  $branchPattern `
  'if matches!(model_id.as_str(), "elevenlabs-tts-v4" | "elevenlabs-tts-v4-turbo") {' `
  "the ElevenLabs queue-routing condition"

# Pass the selected model ID through to queue and retrieval.
$callPattern = 'request_queued_elevenlabs_preview\(\s*&client,\s*&key,\s*&voice,'
$rust = Replace-FirstRegex `
  $rust `
  $callPattern `
  'request_queued_elevenlabs_preview(&client, &key, &model_id, &voice,' `
  "the queued ElevenLabs helper call"

# Save only after all expected source sections have been found and modified.
Write-Source "src\chat.html" $html
Write-Source "src\chat.js" $js
Write-Source "src-tauri\src\chat.rs" $rust

Write-Host "ElevenLabs TTS v4 Turbo added with the same voice list as v4."
