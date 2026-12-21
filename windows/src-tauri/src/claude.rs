//! The Claude panel's API key: kept in Windows Credential Manager (on other systems, their own
//! credential store), never in settings.json or the project. The window asks for it when it sends
//! a message; Bivio itself sends it nowhere.

use keyring::Entry;

const SERVICE: &str = "Bivio for Windows";
const ACCOUNT: &str = "Claude API key";

fn entry() -> Result<Entry, String> {
    Entry::new(SERVICE, ACCOUNT).map_err(|e| e.to_string())
}

/// The saved key, if there is one.
#[tauri::command]
pub fn claude_key() -> Result<Option<String>, String> {
    match entry()?.get_password() {
        Ok(key) => Ok(Some(key)),
        Err(keyring::Error::NoEntry) => Ok(None),
        Err(e) => Err(format!("Bivio couldn't read the saved key: {e}")),
    }
}

/// Saves a key, or with none, removes the saved one.
#[tauri::command]
pub fn set_claude_key(key: Option<String>) -> Result<(), String> {
    match key.map(|k| k.trim().to_string()).filter(|k| !k.is_empty()) {
        Some(key) => {
            if !looks_like_key(&key) {
                return Err("That doesn't look like a Claude API key. Keys start with sk-ant-.".into());
            }
            entry()?.set_password(&key).map_err(|e| format!("Bivio couldn't save the key: {e}"))
        }
        None => match entry()?.delete_credential() {
            Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
            Err(e) => Err(format!("Bivio couldn't remove the key: {e}")),
        },
    }
}

fn looks_like_key(key: &str) -> bool {
    key.starts_with("sk-ant-") && (20..=400).contains(&key.len()) && key.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
}

/// Opens the Claude Console's API keys page in the browser.
#[tauri::command]
pub fn open_claude_keys() -> Result<(), String> {
    tauri_plugin_opener::open_url("https://platform.claude.com/settings/keys", None::<&str>).map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::looks_like_key;

    #[test]
    fn only_keys_are_saved() {
        assert!(looks_like_key("sk-ant-api03-abcDEF_123-xyz"));
        for bad in ["", "sk-ant-", "hello", "sk-ant-api03 with space", "sk-ant-api03-\n", "sk-ant-ü"] {
            assert!(!looks_like_key(bad), "{bad:?}");
        }
    }
}
