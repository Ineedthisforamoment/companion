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

function Append-File($path, $text) {
  $full = Join-Path $PWD.Path $path
  [IO.File]::AppendAllText(
    $full,
    $text,
    (New-Object Text.UTF8Encoding($false))
  )
}

$oldPlayer = @'
      const audio = $("voice-audio");
      audio.src = audioDataUrl;
      audio.hidden = false;
      $("voice-status").textContent = "Preview ready. Use the audio controls to play or replay it.";
      try { await audio.play(); } catch {}
'@

$newPlayer = @'
      const audio = $("voice-audio");

      const comma = audioDataUrl.indexOf(",");
      if (comma < 0) {
        throw new Error("Venice returned an invalid audio data URL.");
      }

      const header = audioDataUrl.slice(0, comma);
      const mimeType = header.slice(5).split(";")[0] || "audio/wav";
      const binary = atob(audioDataUrl.slice(comma + 1));
      const audioBytes = new Uint8Array(binary.length);

      for (let i = 0; i < binary.length; i++) {
        audioBytes[i] = binary.charCodeAt(i);
      }

      const blob = new Blob([audioBytes], { type: mimeType });
      if (!blob.size) {
        throw new Error("Venice returned an empty audio file.");
      }

      if (window.voicePreviewObjectUrl) {
        URL.revokeObjectURL(window.voicePreviewObjectUrl);
      }

      window.voicePreviewObjectUrl = URL.createObjectURL(blob);

      audio.onerror = () => {
        const code = audio.error?.code || "unknown";
        $("voice-status").textContent =
          `Audio was received (${blob.size} bytes, ${mimeType}), but WebView playback failed (media error ${code}).`;
      };

      audio.onloadedmetadata = () => {
        if (Number.isFinite(audio.duration) && audio.duration > 0) {
          $("voice-status").textContent =
            `Audio loaded (${audio.duration.toFixed(1)} seconds). Press Play to listen.`;
        }
      };

      audio.src = window.voicePreviewObjectUrl;
      audio.hidden = false;
      audio.load();
      $("voice-status").textContent =
        `Audio received (${blob.size} bytes, ${mimeType}); loading playback…`;
'@

Replace-Text "src\chat.js" $oldPlayer $newPlayer

Append-File "src\chat.js" @'

$("voice-dialog").addEventListener("close", () => {
  if (window.voicePreviewObjectUrl) {
    URL.revokeObjectURL(window.voicePreviewObjectUrl);
    window.voicePreviewObjectUrl = "";
  }
});
'@

Write-Host "Voice playback update files generated."
