//! Which hosted services the brain sends the screen or text to, read from
//! its `session.created` (provider, decider), so the client says it at the
//! start of every run, as the Mac app's disclosure does. A brain can use a
//! company because its key is in the shell it was started from; this line is
//! where the user sees that.
//!
//! Same rule as the app (`Disclosure.recipient`): offline checks send
//! nothing; a self-hosted server (Ollama, Nemotron) is named only when its address
//! is not loopback. Unlike the app, a vendor this list does not know is named by its own id rather
//! than left out.

use std::net::IpAddr;

use crate::protocol::SessionCreated;

/// Specs that send nothing anywhere.
const OFFLINE: &[&str] = &["local", "heuristic", "none", "fake", "off"];

fn company(vendor: &str) -> Option<&'static str> {
    Some(match vendor {
        "gemini" | "google" | "gemini-live" | "gemini-computer-use" | "gemini-decision" => "Google",
        "dashscope" | "qwen" | "qwen-omni" => "Alibaba Cloud",
        "jev" | "typesafe" => "TypeSafe",
        _ => return None,
    })
}

fn self_hosted(vendor: &str) -> Option<&'static str> {
    Some(match vendor {
        "ollama" => "Ollama",
        "nemotron" => "Nemotron",
        _ => return None,
    })
}

/// The host of `url`, without scheme, credentials, port or IPv6 brackets.
fn host(url: &str) -> &str {
    let rest = url.split_once("://").map_or(url, |(_, r)| r);
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    let authority = authority.rsplit_once('@').map_or(authority, |(_, a)| a);
    if let Some(v6) = authority.strip_prefix('[') {
        return v6.split(']').next().unwrap_or("");
    }
    authority.split(':').next().unwrap_or("")
}

fn is_loopback(host: &str) -> bool {
    host.eq_ignore_ascii_case("localhost") || host.parse::<IpAddr>().is_ok_and(|ip| ip.is_loopback())
}

/// Who `spec` sends data to; None when it stays on this computer.
/// `base_url`: a self-hosted vendor's address as the brain reads it (None:
/// not known here).
pub fn recipient(spec: &str, base_url: &dyn Fn(&str) -> Option<String>) -> Option<String> {
    let spec = spec.trim();
    if spec.is_empty() {
        return None;
    }
    let (vendor, rest) = spec.split_once(':').unwrap_or((spec, ""));
    let vendor = vendor.trim().to_ascii_lowercase();
    let rest = rest.trim();
    if OFFLINE.contains(&vendor.as_str()) {
        return None;
    }
    if vendor == "structured" {
        return recipient(rest, base_url); // structured:<provider spec>
    }
    if let Some(label) = self_hosted(&vendor) {
        return match base_url(&vendor).filter(|u| !u.trim().is_empty()) {
            Some(url) if is_loopback(host(url.trim())) => None,
            Some(url) => Some(format!("the {label} server at {}", host(url.trim()))),
            None => None, // both default to this computer
        };
    }
    // Unknown here: say what the brain said.
    Some(company(&vendor).map_or(vendor, Into::into))
}

/// The brain itself, when `brain_url` is not on this computer: the screen
/// goes to that machine before any model sees it.
pub fn brain_recipient(brain_url: &str) -> Option<String> {
    let host = host(brain_url.trim());
    (!host.is_empty() && !is_loopback(host)).then(|| format!("the brain at {host}"))
}

/// `RAFI_<VENDOR>_BASE_URL` from this environment: what a brain
/// started from the same shell reads first.
pub fn env_base_url(vendor: &str) -> Option<String> {
    // Short lines: the public export renames the prefix, and rustfmt must lay
    // this out the same before and after.
    let upper = vendor.to_ascii_uppercase().replace('-', "_");
    let name = format!("RAFI_{upper}_BASE_URL");
    std::env::var(name).ok().filter(|v| !v.is_empty())
}

/// Who receives what: each hosted service with the brain's jobs that send
/// to it, in the order planner, safety check.
fn recipients_with_jobs(
    created: &SessionCreated,
    base_url: &dyn Fn(&str) -> Option<String>,
) -> Vec<(String, Vec<&'static str>)> {
    // A job the brain did not report (an older brain) may leave the computer:
    // it is named as unknown.
    let jobs = [
        ("planner", created.provider.as_deref()),
        ("safety check", created.decider.as_deref()),
    ];
    let mut to: Vec<(String, Vec<&'static str>)> = Vec::new();
    for (job, spec) in jobs {
        let name = match spec {
            None => "an unknown service".to_string(),
            Some(spec) => match recipient(spec, base_url) {
                Some(name) => name,
                None => continue,
            },
        };
        match to.iter_mut().find(|(n, _)| *n == name) {
            Some((_, js)) => js.push(job),
            None => to.push((name, vec![job])),
        }
    }
    to
}

/// The hosted services the brain sends to, as the consent step names them.
/// Empty when everything stays on this computer.
pub fn recipients(created: &SessionCreated, base_url: &dyn Fn(&str) -> Option<String>) -> Vec<String> {
    recipients_with_jobs(created, base_url)
        .into_iter()
        .map(|(name, _)| name)
        .collect()
}

/// One line for the start of a run: who receives what.
pub fn line(created: &SessionCreated, base_url: &dyn Fn(&str) -> Option<String>) -> String {
    let to = recipients_with_jobs(created, base_url);
    if to.is_empty() {
        return "hosted services: none, the brain's planner and safety check stay on this computer".into();
    }
    let parts: Vec<String> = to.iter().map(|(n, js)| format!("{n} ({})", js.join(", "))).collect();
    format!(
        "hosted services the brain sends screen or text to: {}",
        parts.join("; ")
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn none(_: &str) -> Option<String> {
        None
    }

    fn created(provider: &str, decider: &str) -> SessionCreated {
        SessionCreated {
            session: "s".into(),
            brain: "rafi/0.2".into(),
            provider: Some(provider.into()),
            decider: Some(decider.into()),
            owner_proof: None,
        }
    }

    #[test]
    fn a_key_in_the_shell_shows_up_as_a_named_company() {
        let c = created(
            "gemini:gemini-3.5-flash-lite",
            "structured:dashscope:qwen3.8-omni-flash",
        );
        assert_eq!(
            line(&c, &none),
            "hosted services the brain sends screen or text to: Google (planner); Alibaba Cloud (safety check)"
        );
    }

    #[test]
    fn recipients_are_the_companies_the_line_names() {
        let c = created(
            "gemini:gemini-3.5-flash-lite",
            "structured:dashscope:qwen3.8-omni-flash",
        );
        assert_eq!(recipients(&c, &none), ["Google", "Alibaba Cloud"]);
        let local = created("ollama:qwen2.5vl:7b", "local");
        assert!(recipients(&local, &none).is_empty());
    }

    #[test]
    fn an_older_brain_that_does_not_say_is_named_as_unknown() {
        let mut old = created("ollama:qwen2.5vl:7b", "local");
        old.decider = None;
        assert_eq!(
            line(&old, &none),
            "hosted services the brain sends screen or text to: an unknown service (safety check)"
        );
    }

    #[test]
    fn offline_jobs_are_not_named() {
        let c = created("ollama:qwen2.5vl:7b", "local");
        assert_eq!(
            line(&c, &none),
            "hosted services: none, the brain's planner and safety check stay on this computer"
        );
        let hosted = created("dashscope:qwen3.8-omni-flash", "local");
        assert_eq!(
            line(&hosted, &none),
            "hosted services the brain sends screen or text to: Alibaba Cloud (planner)"
        );
    }

    #[test]
    fn specs_name_their_company_like_the_app() {
        assert_eq!(recipient("gemini-live:gemini-live-1", &none).as_deref(), Some("Google"));
        assert_eq!(recipient("structured:gemini:x", &none).as_deref(), Some("Google"));
        assert_eq!(recipient("qwen-omni:x", &none).as_deref(), Some("Alibaba Cloud"));
        assert_eq!(recipient("jev", &none).as_deref(), Some("TypeSafe"));
        assert_eq!(recipient("off", &none), None);
        assert_eq!(recipient("someco:model", &none).as_deref(), Some("someco"));
    }

    #[test]
    fn self_hosted_servers_are_named_only_off_this_computer() {
        let lan = |_: &str| Some("http://gpu-box.lan:8000/v1".to_string());
        let lo = |_: &str| Some("http://127.0.0.1:11434".to_string());
        let v6 = |_: &str| Some("http://[::1]:8000/v1".to_string());
        assert_eq!(recipient("nemotron", &none), None);
        assert_eq!(recipient("ollama:qwen2.5vl:7b", &lo), None);
        assert_eq!(recipient("ollama:x", &v6), None);
        assert_eq!(
            recipient("nemotron", &lan).as_deref(),
            Some("the Nemotron server at gpu-box.lan")
        );
    }

    #[test]
    fn a_brain_on_another_machine_is_a_recipient() {
        assert_eq!(
            brain_recipient("ws://gpu-box.lan:8765/v1/session").as_deref(),
            Some("the brain at gpu-box.lan")
        );
        assert_eq!(brain_recipient("ws://127.0.0.1:8765/v1/session"), None);
        assert_eq!(brain_recipient("ws://[::1]:8765/v1/session"), None);
        assert_eq!(brain_recipient("ws://localhost:8765/v1/session"), None);
    }
}
