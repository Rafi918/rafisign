//
//  RafiBootHandoverImport.h
//  SideStoreSupport
//
//  RafiSign batch 1 — the in-app half of the single-sign-in handover
//  (design: hidden_files/single-signin-handover.md). The boot side
//  (RafiBoot, siboot step 8) plants RafiBootHandover.json in the guest's
//  Documents at install time; this hook consumes it on the guest's first
//  load so the student never signs in a second time.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs the import once, synchronously, and never throws: any failure
/// leaves a tombstone in the guest defaults and deletes the seed, so the
/// app falls back to its normal (guided) sign-in instead of looping.
/// Safe to call on every guest load — it returns immediately when there
/// is no seed, a receipt, or a tombstone for the seed's run.
///
/// 2.6.3 — the import is structurally incapable of replacing a live
/// session (the -1 "Organization" poison, seen 2026-12-05 and again
/// 2026-12-07): it runs ONLY into a guest with no session at all (no
/// keychain session items, no Team/Account rows), only from a seed
/// whose team resolves as the free developer type, and the written
/// rows are read back and type-checked — a failed validation rolls
/// the whole import back out. A guest already poisoned by an earlier
/// import (receipt standing, active team not resolving as free) is
/// healed on load: the imported session is cleared and the guided
/// sign-in takes over. Interactive sessions are never touched: the
/// heal fires only for the team an import receipt names.
void RafiBootHandoverImportIfNeeded(void);

NS_ASSUME_NONNULL_END
