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
void RafiBootHandoverImportIfNeeded(void);

NS_ASSUME_NONNULL_END
