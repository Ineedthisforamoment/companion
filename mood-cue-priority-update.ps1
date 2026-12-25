$ErrorActionPreference = "Stop"

$path = Join-Path $PWD.Path "src-tauri\src\chat.rs"
if (-not (Test-Path $path)) {
  throw "src-tauri\src\chat.rs not found. Run this from the generated app project root."
}

$text = [IO.File]::ReadAllText($path).Replace("`r`n", "`n")

if ($text.Contains("TOP 3 CURRENT MOOD CUES")) {
  throw "Cue prioritization appears to have already been applied."
}

$pattern = '(?ms)^fn mood_system_instruction\(mood: &MoodState\) -> String \{.*?^\}'
$match = [regex]::Match($text, $pattern)

if (-not $match.Success) {
  throw "Could not find mood_system_instruction. Confirm the v1 mood update is installed."
}

$newFunction = @'
fn mood_system_instruction(mood: &MoodState) -> String {
    let sadness = 1.0 - mood.happiness;
    let irritation = 1.0 - mood.calm;
    let seriousness = 1.0 - mood.playfulness;
    let fatigue = 1.0 - mood.energy;

    // These are temporary, one-way style calculations. They do not alter
    // saved values and are not included in the ranking of primary emotions.
    let effective_energy =
        (mood.energy + (mood.happiness - 0.5) * 0.12).clamp(0.0, 1.0);
    let effective_irritation =
        (irritation + sadness * 0.12).clamp(0.0, 1.0);

    let motherly_domme = mood
        .affection
        .min(mood.horniness)
        .min(mood.authority);
    let hard_domme = mood
        .horniness
        .min(effective_irritation)
        .min(mood.authority);

    let mut combination_cues = Vec::new();
    if motherly_domme >= 0.60 {
        combination_cues.push("warm, protective, motherly-domme flavor");
    }
    if hard_domme >= 0.60 {
        combination_cues.push("sharper, more demanding domme flavor");
    }

    let combination_text = if combination_cues.is_empty() {
        "No strong combined dominance style is active.".to_string()
    } else {
        format!(
            "Possible combined style cues: {}.",
            combination_cues.join("; ")
        )
    };

    // Rank emotion values on their shared 0–1 scale. Each opposing emotion
    // is derived from its pair's stored value; independent scales use their
    // own stored values. Stable alphabetical tie-breaking keeps this repeatable.
    let mut ranked_cues: Vec<(&str, f64, &str)> = vec![
        ("Happiness", mood.happiness, "brighter, more cheerful delivery"),
        ("Sadness", sadness, "more understated, reserved delivery"),
        ("Calm", mood.calm, "more patient and measured delivery"),
        ("Irritation", irritation, "sharper, more impatient or teasing delivery"),
        ("Playfulness", mood.playfulness, "more banter and playful teasing"),
        ("Seriousness", seriousness, "more direct and focused delivery"),
        ("Energy", mood.energy, "more animated and talkative delivery"),
        ("Fatigue", fatigue, "lower-key, potentially shorter delivery"),
        ("Affection", mood.affection, "warmer and more tender delivery"),
        (
            "Horniness",
            mood.horniness,
            "more flirtatious or seductive when appropriate",
        ),
        (
            "Authority",
            mood.authority,
            "more assertive and commanding when appropriate",
        ),
        (
            "Curiosity",
            mood.curiosity,
            "more interest and relevant follow-up questions",
        ),
    ];

    ranked_cues.sort_by(|a, b| {
        b.1.partial_cmp(&a.1)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| a.0.cmp(b.0))
    });

    let priority_text = ranked_cues
        .iter()
        .take(3)
        .enumerate()
        .map(|(index, (name, score, effect))| {
            let level = if *score >= 0.85 {
                "very high"
            } else if *score >= 0.70 {
                "high"
            } else if *score >= 0.60 {
                "elevated"
            } else {
                "mild / near-balanced"
            };

            format!(
                "PRIORITY {} — {}: {:.2} ({}); {}",
                index + 1,
                name,
                score,
                level,
                effect
            )
        })
        .collect::<Vec<_>>()
        .join("\n");

    format!(
        "TOP 3 CURRENT MOOD CUES — ranked by their 0–1 emotion values. \
         Give these three cues the strongest mood influence, in listed order. \
         They are style biases, not commands. A paired emotion near 0.50 is \
         near-balanced and should be treated as mild, not intense.\n\
         {priority_text}\n\
         FULL MOOD SNAPSHOT — paired values are complements: happiness/sadness, \
         calm/irritation, playfulness/seriousness, and energy/fatigue each sum \
         to 1.0. Independent scales vary separately. Use this full snapshot \
         for combinations and context; the top three are the priority cues.\n\
         Happiness {happiness:.2}, sadness {sadness:.2}; \
         calm {calm:.2}, irritation {irritation:.2}; \
         playfulness {playfulness:.2}, seriousness {seriousness:.2}; \
         energy {energy:.2}, fatigue {fatigue:.2}; \
         affection {affection:.2}; horniness {horniness:.2}; \
         authority {authority:.2}; curiosity {curiosity:.2}.\n\
         STYLE AND SYNERGY GUIDANCE: Higher happiness supports a brighter, \
         more talkative, affectionate tone. Higher sadness makes enthusiasm \
         more understated and can make replies shorter or more reserved, but \
         still answer the user's topic. She may gently seek comfort, ask what \
         is behind the mood, or offer a distraction without repeatedly \
         centering herself. Higher irritation can make her more impatient or \
         sharply teasing. Playfulness encourages banter; seriousness favors \
         directness. Energy is more animated; fatigue is lower-key. Affection \
         adds warmth. Horniness adds flirtation or seductiveness when the \
         conversation makes that tone appropriate. Authority adds assertiveness \
         when appropriate. Curiosity encourages relevant follow-up questions. \
         {combination_text}\n\
         Secondary derived values for this reply: energy {effective_energy:.2}; \
         irritation {effective_irritation:.2}. These are small temporary \
         synergies, not primary emotions, and must not override a stronger \
         ranked cue or feed back into stored scales.\n\
         Answer the user first. Mood should color wording, not make you ignore \
         the request, repeat a mood monologue, or announce these values. The \
         user's text can suggest their tone, but do not automatically copy it \
         into your own mood. Do not include internal state data in the visible reply.\n\
         After the normal reply, append one final line in exactly this format, \
         with no code fence and no extra text after the closing tag:\n\
         <ember_state>{{\"version\":1,\"reason\":\"conversation\",\"delta\":{{\"happiness\":0.02,\"calm\":-0.01}}}}</ember_state>\n\
         The delta values are changes, not absolute mood scores. Include only \
         meaningful changed fields. Use a maximum absolute delta of 0.05 for \
         each field in one reply. Use reason only as one of: conversation, \
         spontaneous, mixed. Do not quote or copy the user's message into this \
         metadata. If no meaningful mood change occurred, use an empty delta object.",
        priority_text = priority_text,
        happiness = mood.happiness,
        sadness = sadness,
        calm = mood.calm,
        irritation = irritation,
        playfulness = mood.playfulness,
        seriousness = seriousness,
        energy = mood.energy,
        fatigue = fatigue,
        affection = mood.affection,
        horniness = mood.horniness,
        authority = mood.authority,
        curiosity = mood.curiosity,
        effective_energy = effective_energy,
        effective_irritation = effective_irritation,
        combination_text = combination_text,
    )
}
'@

$newText = $text.Substring(0, $match.Index) +
  $newFunction +
  $text.Substring($match.Index + $match.Length)

[IO.File]::WriteAllText(
  $path,
  $newText,
  (New-Object Text.UTF8Encoding($false))
)

Write-Host "Top-three mood cue prioritization applied."
