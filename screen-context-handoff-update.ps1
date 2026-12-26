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

function Replace-TextIfNeeded($path, $old, $new) {
  $text = Read-Source $path
  $old = $old.Replace("`r`n", "`n")
  $new = $new.Replace("`r`n", "`n")

  if ($text.Contains($new)) { return }
  if (-not $text.Contains($old)) {
    throw "Expected source text not found in ${path}: $old"
  }

  Write-Source $path $text.Replace($old, $new)
}

# The personality updater splits this Rust string across lines. Match across
# line breaks instead of requiring the sentence to be one continuous snippet.
$chatPath = "src-tauri\src\chat.rs"
$chatRust = Read-Source $chatPath

$oldVisualPromptPattern = '(?s)You have no direct visual access\..{0,500}?the image\.'
$newVisualPrompt = 'You do not receive raw screenshots directly. If a separate system message labeled SCREEN ANALYSIS FOR THE CURRENT SELECTED WINDOW is present, it contains a recent summary generated from the captured window. Use that summary to answer screen questions directly; do not say you cannot see the screen while that context is present. Be accurate about its recency and uncertainty, and never invent unseen details.'

if (-not $chatRust.Contains($newVisualPrompt)) {
  if (-not [regex]::IsMatch($chatRust, $oldVisualPromptPattern)) {
    throw "Could not find the screen-visibility prompt in src-tauri\src\chat.rs."
  }
  $chatRust = [regex]::Replace(
    $chatRust,
    $oldVisualPromptPattern,
    $newVisualPrompt,
    1
  )
  Write-Source $chatPath $chatRust
}

Replace-TextIfNeeded "src-tauri\src\chat.rs" `
  'RECENT GAME SCREEN MEMORY — secondary context only.' `
  'SCREEN ANALYSIS FOR THE CURRENT SELECTED WINDOW. This is a recent visual summary from the captured window, not raw pixels. Use it directly to answer screen questions. Do not say you cannot see the screen while this context is present. Respect the notes and their uncertainty; do not invent details.'

Replace-TextIfNeeded "src-tauri\src\chat.rs" `
  'Never claim to see live frames.' `
  'Do not claim to see raw live pixels; answer from this summary and describe it as the latest screen check.'

Replace-TextIfNeeded "src\chat.js" @'
  return /\b(?:what(?:'s| is) on (?:my |the )?screen|describe (?:my |the )?screen|look at (?:my |the )?screen|what am i looking at|what(?:'s| is) happening (?:in|on) (?:the )?(?:game|screen))\b/i.test(text);
'@ @'
  return /\b(?:what(?:'s| is) on (?:my |the )?screen|describe (?:my |the )?screen|look at (?:my |the )?screen|what am i looking at|what do you see(?: on (?:my |the )?screen)?|can you see (?:my |the )?(?:screen|game)|what(?:'s| is) happening (?:in|on) (?:the )?(?:game|screen)|what(?:'s| is) in (?:the )?(?:game|screen))\b/i.test(text);
'@

Replace-TextIfNeeded "src\chat.js" @'
      } catch {
        // Continue the conversation with the latest still-valid summary.
      }
'@ @'
      } catch (error) {
        showError(new Error(`Screen refresh failed: ${String(error?.message ?? error)}. Ember may only have the last successful screen summary.`));
      }
'@

Write-Host "Screen summary handoff and error reporting updated."
