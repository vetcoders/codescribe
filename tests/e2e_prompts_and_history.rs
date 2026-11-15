use std::fs;

use codescribe::{
    ai_formatting,
    config::{Config, UserSettings, prompts},
    state::history,
};
use codescribe_core::llm::provider::{CustomProvider, WireFamily};

use mockito::Matcher;
use serial_test::serial;
use tempfile::TempDir;

#[test]
#[serial]
fn e2e_prompts_are_file_backed_and_history_uses_config_dir() {
    let tmp = TempDir::new().expect("tempdir");
    unsafe {
        std::env::set_var("CODESCRIBE_DATA_DIR", tmp.path());
    }

    // --- Prompts: built-ins are memory fallback until an explicit write ---
    let formatting = prompts::get_formatting_prompt();
    assert!(formatting.contains("TRANSCRIPTION FORMATTER"));

    let assistive = prompts::get_assistive_prompt();
    assert_eq!(assistive, prompts::DEFAULT_ASSISTIVE_PROMPT);
    assert!(assistive.contains("You are x9buddy"));
    assert!(assistive.contains("ROLE: REACT CODING AGENT, NEVER A FORMATTER"));
    assert!(assistive.contains("REACT & TOOL LOOP DISCIPLINE"));
    assert!(assistive.contains("zero-width"));
    assert!(assistive.contains("Reply in the language of the user's instruction"));

    // Reads resolve paths under CODESCRIBE_DATA_DIR but must not materialize
    // built-ins on disk. Only an explicit save/restore may create the files.
    let formatting_path = prompts::get_formatting_prompt_path();
    let assistive_path = prompts::get_assistive_prompt_path();
    // Canonicalize tmp.path() to handle macOS /var → /private/var symlink
    let tmp_canon = tmp
        .path()
        .canonicalize()
        .unwrap_or_else(|_| tmp.path().to_path_buf());
    assert!(formatting_path.starts_with(&tmp_canon));
    assert!(assistive_path.starts_with(&tmp_canon));
    assert!(!formatting_path.exists());
    assert!(!assistive_path.exists());

    // Overwrite formatting prompt and re-load
    prompts::write_prompt(
        prompts::PromptKind::Formatting,
        "CUSTOM_FORMATTING_PROMPT",
        prompts::PromptWriteReason::SettingsSave,
    )
    .expect("write prompt");
    assert_eq!(
        prompts::get_formatting_prompt().trim(),
        "CUSTOM_FORMATTING_PROMPT"
    );

    // Reset to defaults
    prompts::reset_to_defaults().expect("reset prompts");
    assert!(prompts::get_formatting_prompt().contains("TRANSCRIPTION FORMATTER"));

    // --- History: should respect config_dir override ---
    let e1 = history::save_entry("raw one two");
    assert!(e1.path.starts_with(&tmp_canon));
    assert!(
        fs::read_to_string(&e1.path)
            .unwrap()
            .contains("raw one two")
    );

    // Mimic tray behavior: read last, format, save as new entry
    let mut server = mockito::Server::new();
    let endpoint = format!("{}/v1/responses", server.url());

    unsafe {
        std::env::set_var("CODESCRIBE_AI_MAX_RETRIES", "0");
        // Keep some slack for local CI variability.
        std::env::set_var("CODESCRIBE_AI_ATTEMPT_TIMEOUT_MS", "2000");
        std::env::set_var("CODESCRIBE_DISABLE_KEYCHAIN", "1");
        std::env::remove_var("LLM_FORMATTING_PROVIDER");
        std::env::remove_var("LLM_FORMATTING_MODEL");
    }
    // The mock host is a key-optional Custom provider row the formatting lane
    // points at through settings.json.
    let row = CustomProvider::new("History Box", WireFamily::OpenAiResponses, &endpoint)
        .expect("valid custom row");
    let mut settings = UserSettings::load();
    settings.add_custom_provider(row).expect("add custom row");
    settings.llm_formatting_provider = Some("custom:history-box".to_string());
    settings.llm_formatting_model = Some("test-model".to_string());
    settings.save().expect("persist lane settings");

    let m = server
        .mock("POST", "/v1/responses")
        .match_body(Matcher::Regex(r"raw one two".to_string()))
        .with_status(200)
        .with_header("content-type", "text/event-stream")
        .with_body(
            r#"data: {"type":"response.output_text.delta","delta":"RAW ONE TWO."}

data: {"type":"response.completed","response":{"id":"resp_test_2"}}

data: [DONE]

"#,
        )
        .create();

    let last = history::latest_entry().expect("latest_entry");
    let raw = fs::read_to_string(last.path).expect("read last");
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("tokio runtime");
    let runtime_settings = Config::load_runtime_snapshot().expect("seal runtime settings");
    let formatted = rt.block_on(ai_formatting::format_text(
        &raw,
        None,
        false,
        &runtime_settings,
    ));

    // Ensure the LLM endpoint was actually called (i.e., we didn't silently fall back).
    m.assert();
    assert_eq!(formatted.trim(), "RAW ONE TWO.");
    let e2 = history::save_entry(&formatted);

    // New entry created, raw entry kept.
    assert_ne!(e1.path, e2.path);
    assert!(
        fs::read_to_string(&e1.path)
            .unwrap()
            .contains("raw one two")
    );
    assert!(
        fs::read_to_string(&e2.path)
            .unwrap()
            .contains("RAW ONE TWO.")
    );
}
