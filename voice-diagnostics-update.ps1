$ErrorActionPreference = "Stop"

function Replace-Text($path, $old, $new) {
  $full = Join-Path $PWD.Path $path
  $text = [IO.File]::ReadAllText($full).Replace("`r`n", "`n")
  $old = $old.Replace("`r`n", "`n")
  $new = $new.Replace("`r`n", "`n")

  if (-not $text.Contains($old)) {
    throw "Expected text not found in ${path}: $old"
  }

  [IO.File]::WriteAllText(
    $full,
    $text.Replace($old, $new),
    (New-Object Text.UTF8Encoding($false))
  )
}

# Give speech generation longer for a cold start.
$oldClient = @'
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(90))
        .build()
        .map_err(|_| "Could not prepare the speech request.".to_string())?;
'@

$newClient = @'
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(180))
        .build()
        .map_err(|_| "Could not prepare the speech request.".to_string())?;
'@

Replace-Text "src-tauri\src\chat.rs" $oldClient $newClient

# Show the underlying transport error instead of masking it.
$oldTransportError = @'
            .map_err(|_| "Could not reach Venice's speech service.".to_string())?;
'@

$newTransportError = @'
            .map_err(|e| format!("Speech request transport error: {e:?}"))?;
'@

Replace-Text "src-tauri\src\chat.rs" $oldTransportError $newTransportError

# Check the returned MIME type and audio size before creating the preview.
$oldAudioRead = @'
        let bytes = response
            .bytes()
            .await
            .map_err(|_| "Could not read the generated speech preview.".to_string())?;

        (bytes.to_vec(), mime.to_string())
'@

$newAudioRead = @'
        let response_mime = response
            .headers()
            .get("content-type")
            .and_then(|value| value.to_str().ok())
            .unwrap_or(mime)
            .split(';')
            .next()
            .unwrap_or(mime)
            .to_string();

        let bytes = response
            .bytes()
            .await
            .map_err(|e| format!("Could not read the generated speech preview: {e}"))?;

        if bytes.is_empty() {
            return Err(format!(
                "Venice returned zero audio bytes for {model_id} (Content-Type: {response_mime})."
            ));
        }

        if !response_mime.starts_with("audio/") {
            let body = String::from_utf8_lossy(bytes.as_ref());
            return Err(format!(
                "Venice returned non-audio content ({response_mime}): {body}"
            ));
        }

        if response_mime == "audio/wav" && bytes.len() < 44 {
            return Err(format!(
                "Venice returned an incomplete WAV preview ({} bytes).",
                bytes.len()
            ));
        }

        (bytes.to_vec(), response_mime)
'@

Replace-Text "src-tauri\src\chat.rs" $oldAudioRead $newAudioRead

Write-Host "Voice audition diagnostics added."
