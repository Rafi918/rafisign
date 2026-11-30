//! The 8-step pipeline from CORE.md, as an explicit step machine.
//!
//! In this scaffold every step that needs a vendored upstream crate
//! (idevice / isideload) returns `StepError::Seam` naming the step and
//! the missing piece. That is deliberate: a step must never report
//! success it did not perform. The CI build replaces the seam bodies
//! with the real calls (see ci/build-rafiboot.sh, "overlay" stage).

use std::fmt;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Step {
    Preflight,
    Pairing,
    SignIn,
    Team,
    Sign,
    Install,
    PlacePairingAndCert,
    Verify,
}

impl Step {
    pub const ALL: [Step; 8] = [
        Step::Preflight,
        Step::Pairing,
        Step::SignIn,
        Step::Team,
        Step::Sign,
        Step::Install,
        Step::PlacePairingAndCert,
        Step::Verify,
    ];

    /// Arabic label printed to the terminal and mirrored on the page.
    pub fn label_ar(self) -> &'static str {
        match self {
            Step::Preflight => "الفحص الأولي",
            Step::Pairing => "الإقران مع الآيفون",
            Step::SignIn => "تسجيل الدخول بحساب Apple",
            Step::Team => "اختيار فريق التوقيع",
            Step::Sign => "توقيع التطبيق",
            Step::Install => "التثبيت على الجهاز",
            Step::PlacePairingAndCert => "وضع الإقران والشهادة داخل RafiSign",
            Step::Verify => "التحقق من التثبيت",
        }
    }

    /// What this step needs from the vendored crates (the seam).
    pub fn seam(self) -> &'static str {
        match self {
            Step::Preflight => "فحص خادم anisette وتنزيل الـIPA والتحقق من بصمته",
            Step::Pairing => "idevice::remote_pairing — مُقران RPPairing باسم RafiBoot",
            Step::SignIn => "isideload — GrandSlam + 2FA بهوية anisette المضبوطة",
            Step::Team => "isideload — قائمة فرق المطوّر",
            Step::Sign => "isideload::sign_app — تسجيل الجهاز ومعرّفات التطبيق وتوقيع الـIPA",
            Step::Install => "idevice — نفق CoreDevice + AFC ‏/PublicStaging + ‏installation_proxy",
            Step::PlacePairingAndCert => "idevice::house_arrest — كتابة الإقران والشهادة في حاوية RafiSign",
            Step::Verify => "idevice::installation_proxy — البحث عن me.dev-rafi.rafisign",
        }
    }
}

#[derive(Debug)]
pub enum StepError {
    /// The step is a seam in this scaffold: the vendored implementation
    /// is not linked. Carries the step so the failure is named, never
    /// silent.
    Seam(Step),
    /// A real failure with a message (and a raw Apple error code where
    /// one exists, kept for support — e.g. -80045).
    Failed(Step, String),
}

impl fmt::Display for StepError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            StepError::Seam(step) => write!(
                f,
                "توقّف عند خطوة «{}»: هذه النسخة هيكل فقط — {} غير مربوط بعد.",
                step.label_ar(),
                step.seam()
            ),
            StepError::Failed(step, msg) => {
                write!(f, "فشلت خطوة «{}»: {}", step.label_ar(), msg)
            }
        }
    }
}

/// Run the pipeline in order. Stops at the first error; returns the
/// list of completed steps for the run log.
pub fn run<F: FnMut(Step)>(ipa: &str, mut on_step: F) -> Result<Vec<Step>, StepError> {
    let mut done = Vec::new();
    for step in Step::ALL {
        on_step(step);
        run_step(step, ipa)?;
        done.push(step);
    }
    Ok(done)
}

fn run_step(step: Step, _ipa: &str) -> Result<(), StepError> {
    // SCAFFOLD: every step is a seam until the vendored crates are
    // linked by the CI build. Preflight's pure-local checks (argument
    // shape) already ran in main; everything here needs the device or
    // the network stack from idevice/isideload.
    Err(StepError::Seam(step))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn steps_are_in_core_md_order() {
        let names: Vec<&str> = Step::ALL.iter().map(|s| s.label_ar()).collect();
        assert_eq!(names.len(), 8);
        assert_eq!(Step::ALL[0], Step::Preflight);
        assert_eq!(Step::ALL[7], Step::Verify);
        // Strictly increasing order, no duplicates.
        for w in Step::ALL.windows(2) {
            assert!(w[0] < w[1]);
        }
    }

    #[test]
    fn scaffold_stops_at_first_seam_and_names_it() {
        let err = run("https://example.invalid/app.ipa", |_| {}).unwrap_err();
        match err {
            StepError::Seam(step) => assert_eq!(step, Step::Preflight),
            other => panic!("expected Seam(Preflight), got {other:?}"),
        }
    }
}
