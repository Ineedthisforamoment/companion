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

function Append-File($path, $text) {
  $full = Join-Path $PWD.Path $path
  [IO.File]::AppendAllText(
    $full,
    $text,
    (New-Object Text.UTF8Encoding($false))
  )
}

foreach ($path in @(
  "src\chat.html",
  "src\chat.js",
  "src\chat.css",
  "src-tauri\src\chat.rs",
  "src-tauri\src\memory.rs",
  "src-tauri\src\lib.rs"
)) {
  if (-not (Test-Path (Join-Path $PWD.Path $path))) {
    throw "Required generated file not found: $path"
  }
}

$memNow = Read-Source "src-tauri\src\memory.rs"
if ($memNow.Contains("get_monthly_usage_summary")) {
  throw "The monthly cost counter update appears to have already been applied."
}

# 1) Add unified monthly usage ledger, pricing table, summary command, and tests to memory.rs.
Append-File "src-tauri\src\memory.rs" @'

// --- Monthly cost counter across Chat, TTS, Screen watching, and Memory ---

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CategoryUsageSummary {
    pub category: String,
    pub label: String,
    pub requests: i64,
    pub input_tokens: i64,
    pub cached_tokens: i64,
    pub output_tokens: i64,
    pub total_tokens: i64,
    pub characters: i64,
    pub cost_usd: f64,
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MonthlyUsageSummary {
    pub character_id: String,
    pub total_cost_usd: f64,
    pub total_requests: i64,
    pub total_input_tokens: i64,
    pub total_cached_tokens: i64,
    pub total_output_tokens: i64,
    pub total_tokens: i64,
    pub total_characters: i64,
    pub categories: Vec<CategoryUsageSummary>,
}

fn ensure_usage_events_table(conn: &Connection) -> Result<(), String> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS api_usage_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            character_id TEXT NOT NULL,
            category TEXT NOT NULL,
            model TEXT NOT NULL,
            input_tokens INTEGER NOT NULL DEFAULT 0,
            cached_tokens INTEGER NOT NULL DEFAULT 0,
            output_tokens INTEGER NOT NULL DEFAULT 0,
            characters INTEGER NOT NULL DEFAULT 0,
            cost_usd REAL NOT NULL DEFAULT 0.0,
            created_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS api_usage_by_character_time
            ON api_usage_events(character_id, created_at);",
    )
    .map_err(|error| error.to_string())
}

pub(crate) fn token_model_rates_per_million(model: &str) -> (f64, f64, f64) {
    // Returns (input_per_1m, cached_input_per_1m, output_per_1m) in USD.
    match model {
        "z-ai-glm-5-3-flash" => (0.15, 0.03, 0.50),
        "deepseek-v4-1-flash-1214" => (0.15, 0.0075, 0.60),
        "venice-uncensored-1-2" => (0.10, 0.10, 0.45),
        "grok-4-7" => (2.27, 0.57, 6.80),
        "obliteratus-kimi-k3-1-pro" => (1.00, 0.10, 5.00),
        "gemini-4-hydrogen" => (1.88, 0.0938, 9.38),
        "qwen-4-35b-a3b" => (0.04, 0.04, 0.30),
        "nvidia-nemotron-3-5-super-vl-120b-a12b" | "nvidia-nemotron-3-5-super-vl-120b" => {
            (0.20, 0.04, 0.50)
        }
        "qwen-4-max" => (1.88, 0.0938, 5.63),
        _ => (0.20, 0.05, 0.80),
    }
}

pub(crate) fn tts_rate_per_million_chars(model: &str) -> f64 {
    match model {
        "elevenlabs-tts-v4" => 92.00,
        "elevenlabs-tts-v4-turbo" => 46.00,
        "tts-orpheus" => 62.50,
        "tts-chatterbox-hd" => 50.00,
        "tts-xai-v1" => 18.75,
        "tts-inworld-1-5-max" => 12.50,
        "tts-kokoro" => 3.50,
        _ => 50.00,
    }
}

pub(crate) fn calculate_token_cost_usd(
    model: &str,
    input_tokens: i64,
    cached_tokens: i64,
    output_tokens: i64,
) -> f64 {
    let (in_rate, cached_rate, out_rate) = token_model_rates_per_million(model);
    let safe_in = input_tokens.max(0);
    let safe_cached = cached_tokens.max(0).min(safe_in);
    let uncached_in = safe_in - safe_cached;
    let safe_out = output_tokens.max(0);

    ((uncached_in as f64) * in_rate
        + (safe_cached as f64) * cached_rate
        + (safe_out as f64) * out_rate)
        / 1_000_000.0
}

pub(crate) fn calculate_tts_cost_usd(model: &str, characters: i64) -> f64 {
    let safe_chars = characters.max(0) as f64;
    (safe_chars * tts_rate_per_million_chars(model)) / 1_000_000.0
}

fn usage_category_label(category: &str) -> &'static str {
    match category {
        "chat" => "Chat replies",
        "tts" => "Voice / TTS",
        "screen" => "Screen watching",
        "memory" => "Memory extraction",
        _ => "Other API",
    }
}

fn record_usage_event_conn(
    conn: &Connection,
    character_id: &str,
    category: &str,
    model: &str,
    input_tokens: i64,
    cached_tokens: i64,
    output_tokens: i64,
    characters: i64,
    cost_usd: f64,
    created_at_ms: i64,
) -> Result<(), String> {
    ensure_usage_events_table(conn)?;
    let char_key = if character_id.trim().is_empty() {
        "Ember"
    } else {
        character_id.trim()
    };
    let safe_cost = if cost_usd.is_finite() && cost_usd > 0.0 {
        cost_usd
    } else {
        0.0
    };
    conn.execute(
        "INSERT INTO api_usage_events
         (character_id, category, model, input_tokens, cached_tokens,
          output_tokens, characters, cost_usd, created_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
        params![
            char_key,
            category,
            model,
            input_tokens.max(0),
            cached_tokens.max(0),
            output_tokens.max(0),
            characters.max(0),
            safe_cost,
            created_at_ms
        ],
    )
    .map_err(|error| error.to_string())?;
    Ok(())
}

pub(crate) fn record_token_usage_event(
    app: &AppHandle,
    character_id: &str,
    category: &str,
    model: &str,
    input_tokens: i64,
    cached_tokens: i64,
    output_tokens: i64,
) {
    let cost = calculate_token_cost_usd(model, input_tokens, cached_tokens, output_tokens);
    if let Ok(conn) = open_database(app) {
        let _ = record_usage_event_conn(
            &conn,
            character_id,
            category,
            model,
            input_tokens,
            cached_tokens,
            output_tokens,
            0,
            cost,
            now_ms(),
        );
    }
}

pub(crate) fn record_tts_usage_event(
    app: &AppHandle,
    character_id: &str,
    model: &str,
    characters: i64,
) {
    let cost = calculate_tts_cost_usd(model, characters);
    if let Ok(conn) = open_database(app) {
        let _ = record_usage_event_conn(
            &conn,
            character_id,
            "tts",
            model,
            0,
            0,
            0,
            characters,
            cost,
            now_ms(),
        );
    }
}

fn summarize_monthly_usage_conn(
    conn: &Connection,
    character_id: &str,
    month_start_ms: i64,
) -> Result<MonthlyUsageSummary, String> {
    ensure_usage_events_table(conn)?;

    let mut statement = conn
        .prepare(
            "SELECT category,
                    COUNT(*),
                    COALESCE(SUM(input_tokens), 0),
                    COALESCE(SUM(cached_tokens), 0),
                    COALESCE(SUM(output_tokens), 0),
                    COALESCE(SUM(characters), 0),
                    COALESCE(SUM(cost_usd), 0.0)
             FROM api_usage_events
             WHERE character_id = ?1
               AND created_at >= ?2
             GROUP BY category",
        )
        .map_err(|error| error.to_string())?;

    let rows = statement
        .query_map(params![character_id, month_start_ms], |row| {
            let category: String = row.get(0)?;
            let requests: i64 = row.get(1)?;
            let input_tokens: i64 = row.get(2)?;
            let cached_tokens: i64 = row.get(3)?;
            let output_tokens: i64 = row.get(4)?;
            let characters: i64 = row.get(5)?;
            let cost_usd: f64 = row.get(6)?;
            Ok(CategoryUsageSummary {
                label: usage_category_label(&category).to_string(),
                category,
                requests,
                input_tokens,
                cached_tokens,
                output_tokens,
                total_tokens: input_tokens + output_tokens,
                characters,
                cost_usd,
            })
        })
        .map_err(|error| error.to_string())?;

    let mut by_category = std::collections::HashMap::<String, CategoryUsageSummary>::new();
    for row in rows {
        let item = row.map_err(|error| error.to_string())?;
        by_category.insert(item.category.clone(), item);
    }

    for default_cat in ["chat", "tts", "screen", "memory"] {
        by_category
            .entry(default_cat.to_string())
            .or_insert_with(|| CategoryUsageSummary {
                category: default_cat.to_string(),
                label: usage_category_label(default_cat).to_string(),
                requests: 0,
                input_tokens: 0,
                cached_tokens: 0,
                output_tokens: 0,
                total_tokens: 0,
                characters: 0,
                cost_usd: 0.0,
            });
    }

    let mut categories: Vec<CategoryUsageSummary> = by_category.into_values().collect();
    categories.sort_by(|left, right| {
        right
            .cost_usd
            .partial_cmp(&left.cost_usd)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| left.label.cmp(&right.label))
    });

    let total_cost_usd: f64 = categories.iter().map(|c| c.cost_usd).sum();
    let total_requests: i64 = categories.iter().map(|c| c.requests).sum();
    let total_input_tokens: i64 = categories.iter().map(|c| c.input_tokens).sum();
    let total_cached_tokens: i64 = categories.iter().map(|c| c.cached_tokens).sum();
    let total_output_tokens: i64 = categories.iter().map(|c| c.output_tokens).sum();
    let total_tokens = total_input_tokens + total_output_tokens;
    let total_characters: i64 = categories.iter().map(|c| c.characters).sum();

    Ok(MonthlyUsageSummary {
        character_id: character_id.to_string(),
        total_cost_usd,
        total_requests,
        total_input_tokens,
        total_cached_tokens,
        total_output_tokens,
        total_tokens,
        total_characters,
        categories,
    })
}

#[tauri::command]
pub fn get_monthly_usage_summary(
    character_id: String,
    month_start_ms: i64,
    app: AppHandle,
) -> Result<MonthlyUsageSummary, String> {
    let conn = open_database(&app)?;
    let char_key = if character_id.trim().is_empty() {
        "Ember".to_string()
    } else {
        character_id.trim().to_string()
    };
    summarize_monthly_usage_conn(&conn, &char_key, month_start_ms)
}

#[cfg(test)]
mod monthly_usage_tests {
    use super::*;

    #[test]
    fn calculates_cached_and_tts_costs() {
        let screen_cost = calculate_token_cost_usd("gemini-4-hydrogen", 2000, 1000, 500);
        // 1000 uncached * $1.88/M + 1000 cached * $0.0938/M + 500 out * $9.38/M
        let expected = (1000.0 * 1.88 + 1000.0 * 0.0938 + 500.0 * 9.38) / 1_000_000.0;
        assert!((screen_cost - expected).abs() < 1e-9);

        let tts_cost = calculate_tts_cost_usd("elevenlabs-tts-v4", 500);
        assert!((tts_cost - 0.046).abs() < 1e-9);
    }

    #[test]
    fn monthly_summary_filters_prior_month_and_sorts_by_cost() {
        let conn = Connection::open_in_memory().unwrap();
        initialize_database(&conn).unwrap();
        ensure_usage_events_table(&conn).unwrap();

        let month_start = 1_700_000_000_000_i64;
        // Prior month event (excluded after 1st-of-month rollover)
        record_usage_event_conn(
            &conn, "Ember", "chat", "grok-4-7", 10_000, 0, 1_000, 0, 0.50, month_start - 1,
        )
        .unwrap();
        // Current month events
        record_usage_event_conn(
            &conn, "Ember", "chat", "obliteratus-kimi-k3-1-pro", 3000, 0, 200, 0, 0.004, month_start + 10,
        )
        .unwrap();
        record_usage_event_conn(
            &conn, "Ember", "tts", "elevenlabs-tts-v4", 0, 0, 0, 500, 0.046, month_start + 20,
        )
        .unwrap();
        record_usage_event_conn(
            &conn, "Ember", "screen", "gemini-4-hydrogen", 1500, 0, 400, 0, 0.00657, month_start + 30,
        )
        .unwrap();

        let summary = summarize_monthly_usage_conn(&conn, "Ember", month_start).unwrap();
        assert_eq!(summary.total_requests, 3);
        assert_eq!(summary.total_tokens, 5100);
        assert_eq!(summary.total_characters, 500);
        assert!((summary.total_cost_usd - 0.05657).abs() < 1e-6);
        assert_eq!(summary.categories[0].category, "tts");
        assert_eq!(summary.categories[1].category, "screen");
        assert_eq!(summary.categories[2].category, "chat");
        assert_eq!(summary.categories[3].category, "memory");
    }
}
'@

# 2) Mirror memory extraction token usage into api_usage_events as category "memory".
Replace-Text "src-tauri\src\memory.rs" @'
    if let Ok(conn) = open_database(app) {
        let _ = conn.execute(
            "INSERT INTO llm_usage
             (character_id, stage, model, input_tokens, cached_tokens,
              output_tokens, created_at)
             VALUES (?1, 'memory_extraction', ?2, ?3, ?4, ?5, ?6)",
            params![
                character_id,
                MEMORY_EXTRACTOR_MODEL,
                input_tokens,
                cached_tokens,
                output_tokens,
                now_ms()
            ],
        );
    }
'@ @'
    if let Ok(conn) = open_database(app) {
        let timestamp = now_ms();
        let _ = conn.execute(
            "INSERT INTO llm_usage
             (character_id, stage, model, input_tokens, cached_tokens,
              output_tokens, created_at)
             VALUES (?1, 'memory_extraction', ?2, ?3, ?4, ?5, ?6)",
            params![
                character_id,
                MEMORY_EXTRACTOR_MODEL,
                input_tokens,
                cached_tokens,
                output_tokens,
                timestamp
            ],
        );
        let cost = calculate_token_cost_usd(
            MEMORY_EXTRACTOR_MODEL,
            input_tokens,
            cached_tokens,
            output_tokens,
        );
        let _ = record_usage_event_conn(
            &conn,
            character_id,
            "memory",
            MEMORY_EXTRACTOR_MODEL,
            input_tokens,
            cached_tokens,
            output_tokens,
            0,
            cost,
            timestamp,
        );
    }
'@

# 3) Capture exact streaming usage tokens for Chat replies in chat.rs.
Replace-Text "src-tauri\src\chat.rs" @'
fn process_sse_line(
    line: &[u8],
    app: &AppHandle,
    request_id: &str,
    reply: &mut String,
) -> bool {
    let line = String::from_utf8_lossy(line);
    let Some(data) = line.trim().strip_prefix("data:") else { return false; };
    let data = data.trim();
    if data == "[DONE]" {
        return true;
    }
    let Ok(value) = serde_json::from_str::<Value>(data) else { return false; };
    if let Some(delta) = value.pointer("/choices/0/delta/content").and_then(Value::as_str) {
        reply.push_str(delta);
        let _ = app.emit_to("chat", "chat-delta", json!({
            "requestId": request_id, "delta": delta
        }));
    }
    false
}
'@ @'
#[derive(Clone, Copy, Default)]
struct TokenUsageCounts {
    input_tokens: i64,
    cached_tokens: i64,
    output_tokens: i64,
    has_usage: bool,
}

fn process_sse_line(
    line: &[u8],
    app: &AppHandle,
    request_id: &str,
    reply: &mut String,
    usage: &mut TokenUsageCounts,
) -> bool {
    let line = String::from_utf8_lossy(line);
    let Some(data) = line.trim().strip_prefix("data:") else { return false; };
    let data = data.trim();
    if data == "[DONE]" {
        return true;
    }
    let Ok(value) = serde_json::from_str::<Value>(data) else { return false; };
    if let Some(u) = value.get("usage") {
        let prompt = u.get("prompt_tokens").and_then(Value::as_i64).unwrap_or(0);
        let completion = u.get("completion_tokens").and_then(Value::as_i64).unwrap_or(0);
        let cached = u
            .pointer("/prompt_tokens_details/cached_tokens")
            .and_then(Value::as_i64)
            .unwrap_or(0);
        if prompt > 0 || completion > 0 {
            usage.input_tokens = prompt;
            usage.cached_tokens = cached;
            usage.output_tokens = completion;
            usage.has_usage = true;
        }
    }
    if let Some(delta) = value.pointer("/choices/0/delta/content").and_then(Value::as_str) {
        reply.push_str(delta);
        let _ = app.emit_to("chat", "chat-delta", json!({
            "requestId": request_id, "delta": delta
        }));
    }
    false
}
'@

Replace-Text "src-tauri\src\chat.rs" @'
    cancel: CancellationToken,
) -> Result<(String, bool), String> {
'@ @'
    cancel: CancellationToken,
) -> Result<(String, bool, TokenUsageCounts), String> {
'@

Replace-Text "src-tauri\src\chat.rs" @'
    let mut reply = String::new();
    let mut stopped = false;
    let mut done = false;
'@ @'
    let mut reply = String::new();
    let mut usage = TokenUsageCounts::default();
    let mut stopped = false;
    let mut done = false;
'@

Replace-Text "src-tauri\src\chat.rs" @'
                    if process_sse_line(&line, app, request_id, &mut reply) {
'@ @'
                    if process_sse_line(&line, app, request_id, &mut reply, &mut usage) {
'@

Replace-Text "src-tauri\src\chat.rs" @'
    if !buffer.is_empty() {
        let _ = process_sse_line(&buffer, app, request_id, &mut reply);
    }
    if reply.trim().is_empty() {
        return Err("Stopped before a reply arrived. Your draft is still available to resend.".into());
    }
    Ok((reply, stopped))
'@ @'
    if !buffer.is_empty() {
        let _ = process_sse_line(&buffer, app, request_id, &mut reply, &mut usage);
    }
    if reply.trim().is_empty() {
        return Err("Stopped before a reply arrived. Your draft is still available to resend.".into());
    }
    Ok((reply, stopped, usage))
'@

Replace-Text "src-tauri\src\chat.rs" @'
    let (raw_reply, interrupted) = result?;
    let (emotion, content) = split_emotion(&raw_reply, &info.emotions);
    if content.trim().is_empty() { return Err("Venice returned an empty reply.".into()); }

    let cost = estimated_cost(&prefs.model, prompt_chars, content.chars().count());
'@ @'
    let (raw_reply, interrupted, stream_usage) = result?;
    let (emotion, content) = split_emotion(&raw_reply, &info.emotions);
    if content.trim().is_empty() { return Err("Venice returned an empty reply.".into()); }

    let (in_tokens, cached_tokens, out_tokens) = if stream_usage.has_usage {
        (
            stream_usage.input_tokens,
            stream_usage.cached_tokens,
            stream_usage.output_tokens,
        )
    } else {
        (
            (prompt_chars as f64 / 4.0).ceil() as i64,
            0,
            (raw_reply.chars().count() as f64 / 4.0).ceil() as i64,
        )
    };
    let cost = crate::memory::calculate_token_cost_usd(
        &prefs.model,
        in_tokens,
        cached_tokens,
        out_tokens,
    );
    crate::memory::record_token_usage_event(
        &app,
        &info.character,
        "chat",
        &prefs.model,
        in_tokens,
        cached_tokens,
        out_tokens,
    );
'@

# 4) Record Screen watching & Observe token usage in analyze_screen_configurable.
Replace-Text "src-tauri\src\chat.rs" @'
#[tauri::command]
pub async fn analyze_screen_configurable(
    image_data_url: String,
    window_title: String,
    ocr_text: String,
    model_id: String,
    instructions: String,
    recent_summaries: Vec<String>,
    session_recap: String,
    milestones: Vec<String>,
) -> Result<String, String> {
'@ @'
#[tauri::command]
pub async fn analyze_screen_configurable(
    image_data_url: String,
    window_title: String,
    ocr_text: String,
    model_id: String,
    instructions: String,
    recent_summaries: Vec<String>,
    session_recap: String,
    milestones: Vec<String>,
    app: AppHandle,
    stage: State<'_, Stage>,
) -> Result<String, String> {
'@

Replace-Text "src-tauri\src\chat.rs" @'
    let payload: Value = response
        .json()
        .await
        .map_err(|_| "Venice returned an unreadable screen-analysis response.".to_string())?;

    if payload
        .pointer("/choices/0/finish_reason")
'@ @'
    let payload: Value = response
        .json()
        .await
        .map_err(|_| "Venice returned an unreadable screen-analysis response.".to_string())?;

    if let Some(usage) = payload.get("usage") {
        let in_tokens = usage.get("prompt_tokens").and_then(Value::as_i64).unwrap_or(0);
        let out_tokens = usage.get("completion_tokens").and_then(Value::as_i64).unwrap_or(0);
        let cached_tokens = usage
            .pointer("/prompt_tokens_details/cached_tokens")
            .and_then(Value::as_i64)
            .unwrap_or(0);
        if in_tokens > 0 || out_tokens > 0 {
            let character_id = stage.0.lock().unwrap().character.clone();
            crate::memory::record_token_usage_event(
                &app,
                &character_id,
                "screen",
                &model_id,
                in_tokens,
                cached_tokens,
                out_tokens,
            );
        }
    }

    if payload
        .pointer("/choices/0/finish_reason")
'@

# 5) Record Voice / TTS character usage and cost in generate_voice_preview.
Replace-Text "src-tauri\src\chat.rs" @'
#[tauri::command]
pub async fn generate_voice_preview(
    model_id: String,
    voice: String,
    text: String,
    speed: f64,
    state: State<'_, VoiceGenerationState>,
) -> Result<String, String> {
'@ @'
#[tauri::command]
pub async fn generate_voice_preview(
    model_id: String,
    voice: String,
    text: String,
    speed: f64,
    app: AppHandle,
    stage: State<'_, Stage>,
    state: State<'_, VoiceGenerationState>,
) -> Result<String, String> {
'@

Replace-Text "src-tauri\src\chat.rs" @'
    let result = tokio::select! {
        _ = cancel.cancelled() => Err("Speech generation was cancelled.".to_string()),
        result = generate_voice_preview_inner(model_id, voice, text, speed) => result,
    };
'@ @'
    let billed_model = model_id.clone();
    let billed_chars = text.trim().chars().count() as i64;
    let result = tokio::select! {
        _ = cancel.cancelled() => Err("Speech generation was cancelled.".to_string()),
        result = generate_voice_preview_inner(model_id, voice, text, speed) => result,
    };

    if result.is_ok() && billed_chars > 0 {
        let character_id = stage.0.lock().unwrap().character.clone();
        crate::memory::record_tts_usage_event(
            &app,
            &character_id,
            &billed_model,
            billed_chars,
        );
    }
'@

# 6) Register get_monthly_usage_summary with Tauri in lib.rs.
Replace-Text "src-tauri\src\lib.rs" @'
            memory::get_memory_diagnostics,
'@ @'
            memory::get_memory_diagnostics,
            memory::get_monthly_usage_summary,
'@

# 7) Add the Monthly Cost card inside Settings in chat.html (above the old chat usage line).
Replace-Text "src\chat.html" @'
      <small id="usage">Approximate API use this chat: $0.00000</small>
'@ @'
      <section id="monthly-cost-card" aria-live="polite">
        <div class="monthly-cost-header">
          <div>
            <strong id="monthly-cost-title">Cost this month</strong>
            <small id="monthly-cost-period">Resets on the 1st of every month</small>
          </div>
          <strong id="monthly-cost-total">$0.0000</strong>
        </div>
        <div id="monthly-cost-totals-meta">0 tokens · 0 TTS chars · 0 calls</div>
        <div id="monthly-cost-breakdown"></div>
      </section>
      <small id="usage">Approximate API use this chat: $0.00000</small>
'@

# 8) Style the Monthly Cost card in chat.css.
Append-File "src\chat.css" @'

#monthly-cost-card {
  display: grid;
  gap: 8px;
  padding: 10px 11px;
  border: 1px solid rgba(255, 255, 255, .12);
  border-radius: 10px;
  background: rgba(30, 31, 34, .88);
}
.monthly-cost-header {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 10px;
}
.monthly-cost-header > div {
  display: flex;
  flex-direction: column;
  gap: 2px;
}
#monthly-cost-title {
  color: #f2f3f5;
  font-size: 13px;
}
#monthly-cost-total {
  color: #7ce8a8;
  font-size: 15px;
  font-variant-numeric: tabular-nums;
}
#monthly-cost-totals-meta {
  color: #b5bac1;
  font-size: 11px;
  padding-bottom: 6px;
  border-bottom: 1px solid rgba(255, 255, 255, .08);
}
#monthly-cost-breakdown {
  display: grid;
  gap: 6px;
}
.monthly-cost-row {
  display: grid;
  gap: 2px;
}
.monthly-cost-row-top {
  display: flex;
  justify-content: space-between;
  align-items: baseline;
  gap: 8px;
  font-size: 12px;
}
.monthly-cost-row-label {
  color: #f2f3f5;
  font-weight: 500;
}
.monthly-cost-row-value {
  color: #f2f3f5;
  font-variant-numeric: tabular-nums;
}
.monthly-cost-row-sub {
  color: #b5bac1;
  font-size: 10.5px;
}
.monthly-cost-bar-track {
  height: 4px;
  border-radius: 999px;
  background: rgba(255, 255, 255, .08);
  overflow: hidden;
}
.monthly-cost-bar-fill {
  height: 100%;
  border-radius: 999px;
  background: #5865f2;
}
'@

# 9) Wire live monthly cost loading and automatic refresh into chat.js.
Append-File "src\chat.js" @'

// MONTHLY_COST_COUNTER_V1
function currentMonthStartMs() {
  const now = new Date();
  return new Date(now.getFullYear(), now.getMonth(), 1, 0, 0, 0, 0).getTime();
}

function formatUsd(amount) {
  const value = Number(amount || 0);
  if (value >= 1) return `$${value.toFixed(2)}`;
  if (value >= 0.01) return `$${value.toFixed(3)}`;
  return `$${value.toFixed(4)}`;
}

function formatCount(value) {
  return Number(value || 0).toLocaleString();
}

function renderMonthlyUsageSummary(summary) {
  const now = new Date();
  const monthLabel = now.toLocaleDateString(undefined, { month: "long", year: "numeric" });
  const characterName = summary.characterId || $("character-name")?.textContent?.trim() || "Ember";

  $("monthly-cost-title").textContent = `Cost this month (${characterName})`;
  $("monthly-cost-period").textContent = `${monthLabel} · resets on the 1st`;
  $("monthly-cost-total").textContent = formatUsd(summary.totalCostUsd);

  const cachedNote = summary.totalCachedTokens > 0
    ? ` (${formatCount(summary.totalCachedTokens)} cached)`
    : "";
  $("monthly-cost-totals-meta").textContent =
    `${formatCount(summary.totalTokens)} tokens${cachedNote} · ` +
    `${formatCount(summary.totalCharacters)} TTS chars · ` +
    `${formatCount(summary.totalRequests)} calls`;

  const container = $("monthly-cost-breakdown");
  container.replaceChildren();

  const totalCost = Number(summary.totalCostUsd || 0);
  for (const item of summary.categories || []) {
    const share = totalCost > 0 ? Math.round((Number(item.costUsd || 0) / totalCost) * 100) : 0;

    const row = document.createElement("div");
    row.className = "monthly-cost-row";

    const top = document.createElement("div");
    top.className = "monthly-cost-row-top";

    const label = document.createElement("span");
    label.className = "monthly-cost-row-label";
    label.textContent = item.label;

    const value = document.createElement("span");
    value.className = "monthly-cost-row-value";
    value.textContent = totalCost > 0
      ? `${formatUsd(item.costUsd)} (${share}%)`
      : formatUsd(item.costUsd);

    top.append(label, value);

    const sub = document.createElement("div");
    sub.className = "monthly-cost-row-sub";
    if (item.category === "tts") {
      sub.textContent =
        `${formatCount(item.characters)} chars · ${formatCount(item.requests)} voice calls`;
    } else {
      const cachedPart = item.cachedTokens > 0
        ? `, ${formatCount(item.cachedTokens)} cached`
        : "";
      sub.textContent =
        `${formatCount(item.totalTokens)} tok (${formatCount(item.inputTokens)} in${cachedPart}, ${formatCount(item.outputTokens)} out) · ${formatCount(item.requests)} calls`;
    }

    const track = document.createElement("div");
    track.className = "monthly-cost-bar-track";
    const fill = document.createElement("div");
    fill.className = "monthly-cost-bar-fill";
    fill.style.width = `${Math.max(0, Math.min(100, share))}%`;
    track.append(fill);

    row.append(top, sub, track);
    container.append(row);
  }
}

async function refreshMonthlyCost() {
  const card = $("monthly-cost-card");
  if (!card) return;
  const characterId = $("character-name")?.textContent?.trim() || "Ember";
  try {
    const summary = await invoke("get_monthly_usage_summary", {
      characterId,
      monthStartMs: currentMonthStartMs()
    });
    renderMonthlyUsageSummary(summary);
  } catch (error) {
    $("monthly-cost-totals-meta").textContent =
      `Could not load monthly cost: ${String(error?.message ?? error)}`;
  }
}

$("settings-toggle").addEventListener("click", () => {
  if (!$("settings").hidden) {
    void refreshMonthlyCost();
  }
});

// Keep the monthly counter fresh after chat turns, character switches, and silent screen updates.
await listen("character-changed", () => {
  void refreshMonthlyCost();
});
setInterval(() => {
  if ($("settings") && !$("settings").hidden) {
    void refreshMonthlyCost();
  }
}, 15000);
void refreshMonthlyCost();
'@

Write-Host "Monthly cost counter (per-character, auto-reset on 1st of month, categorized breakdown) applied."
