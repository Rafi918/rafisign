//! RafiBoot — مُقلِع RafiSign على الجهاز نفسه.
//!
//! CLI contract (CORE.md):
//!   rafiboot.wasm --ipa <url-or-path>   full run
//!   rafiboot.wasm                       re-run (reuse saved pairing/token)
//!   rafiboot.wasm --help                usage
//!
//! Exit codes: 0 = install VERIFIED (bundle id found over the tunnel);
//! 1 = a step failed; 2 = stopped at a scaffold seam (core not linked);
//! 64 = usage error. Never a fake success.

mod identity;
mod pipeline;

use pipeline::{Step, StepError};
use std::process::ExitCode;

const BANNER: &str = "RafiBoot — رافي بوت · مُثبِّت RafiSign";

#[derive(Debug, PartialEq, Eq)]
enum Args {
    Help,
    Run { ipa: Option<String> },
    UsageError(String),
}

fn parse_args(argv: &[String]) -> Args {
    let mut ipa: Option<String> = None;
    let mut i = 0;
    while i < argv.len() {
        match argv[i].as_str() {
            "--help" | "-h" => return Args::Help,
            "--ipa" => {
                if i + 1 >= argv.len() {
                    return Args::UsageError("--ipa يحتاج قيمة: رابط أو مسار ملف".into());
                }
                ipa = Some(argv[i + 1].clone());
                i += 2;
            }
            other if other.starts_with("--ipa=") => {
                ipa = Some(other["--ipa=".len()..].to_string());
                i += 1;
            }
            other => return Args::UsageError(format!("خيار غير معروف: {other}")),
        }
    }
    Args::Run { ipa }
}

fn print_help() {
    println!("{BANNER}");
    println!();
    println!("الاستخدام:");
    println!("  rafiboot.wasm --ipa <رابط-أو-مسار>   تثبيت كامل: إقران ← دخول ← توقيع ← تثبيت ← تحقق");
    println!("  rafiboot.wasm                        إعادة تشغيل: يستخدم الإقران والرمز المحفوظين");
    println!("  rafiboot.wasm --help                 هذه المساعدة");
    println!();
    println!("الهوية: anisette على {} · الإقران باسم {}", identity::ANISETTE_SERVER, identity::PAIRING_NAME);
    println!("الهدف: {} ({})", "RafiSign", identity::TARGET_BUNDLE_ID);
}

fn main() -> ExitCode {
    let argv: Vec<String> = std::env::args().skip(1).collect();
    match parse_args(&argv) {
        Args::Help => {
            print_help();
            ExitCode::from(0)
        }
        Args::UsageError(msg) => {
            eprintln!("{BANNER}");
            eprintln!("خطأ: {msg}");
            eprintln!("جرّب: rafiboot.wasm --help");
            ExitCode::from(64)
        }
        Args::Run { ipa } => {
            println!("{BANNER}");
            let target = ipa.unwrap_or_else(|| {
                println!("وضع إعادة التشغيل: سيُستخدم الإقران والرمز المحفوظان إن وُجدا.");
                String::new()
            });
            match pipeline::run(&target, |step: Step| {
                println!("• {} …", step.label_ar());
            }) {
                Ok(_) => {
                    // Only reachable once the vendored pipeline is
                    // linked AND Verify found the bundle id.
                    println!("تم: RafiSign مثبّت ومتحقق منه. افتح RafiSign، أبقِ LocalDevVPN متصلاً، وسجّل الدخول مرة واحدة — الإعدادات مضبوطة داخله مسبقاً.");
                    ExitCode::from(0)
                }
                Err(StepError::Seam(step)) => {
                    eprintln!("{}", StepError::Seam(step));
                    eprintln!("الأساس (الهيكل + خط الأنابيب) جاهز؛ بناء الـwasm الكامل يصدر من CI — راجع ci/build-rafiboot.sh.");
                    ExitCode::from(2)
                }
                Err(e) => {
                    eprintln!("{e}");
                    ExitCode::from(1)
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn argv(parts: &[&str]) -> Vec<String> {
        parts.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn parses_ipa_url() {
        assert_eq!(
            parse_args(&argv(&["--ipa", "https://example.com/LiveContainer+SideStore.ipa"])),
            Args::Run { ipa: Some("https://example.com/LiveContainer+SideStore.ipa".into()) }
        );
    }

    #[test]
    fn parses_ipa_equals_and_local_path() {
        assert_eq!(
            parse_args(&argv(&["--ipa=/tmp/app.ipa"])),
            Args::Run { ipa: Some("/tmp/app.ipa".into()) }
        );
    }

    #[test]
    fn bare_run_is_rerun_mode() {
        assert_eq!(parse_args(&argv(&[])), Args::Run { ipa: None });
    }

    #[test]
    fn missing_ipa_value_is_usage_error() {
        assert!(matches!(parse_args(&argv(&["--ipa"])), Args::UsageError(_)));
    }

    #[test]
    fn unknown_flag_is_usage_error() {
        assert!(matches!(parse_args(&argv(&["--bogus"])), Args::UsageError(_)));
    }
}
