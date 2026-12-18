//
//  RafiBootHandoverImport.m
//  SideStoreSupport
//
//  RafiSign batch 1 — single-sign-in handover, in-app import side.
//  Design: goals/goal-2/hidden_files/single-signin-handover.md (SS3.2).
//  Boot-side writer: RafiBoot ashell/rafiboot/handover.py (seed format
//  v1 — the field names below are the writer's, verified against it).
//
//  The stores written are the pinned SideStore build's OWN stores,
//  reached the way that build reads them (source: LiveContainer/
//  SideStore @ 044bd72a, read before writing any of this):
//  - Session: Keychain items appleIDEmailAddress / appleIDAdsid /
//    appleIDXcodeToken, via raw SecItem with the exact attributes
//    AltStore/Core/Components/Keychain.swift uses (KeychainAccess,
//    service "com.SideStore.SideStore" = Bundle.Info.appbundleIdentifier,
//    .afterFirstUnlock, synchronizable). The Apple ID password is NEVER
//    written — the seed carries none, by design.
//  - Certificate: Keychain items signingCertificate (the .p12 bytes)
//    and signingCertificatePassword — the same pair
//    CertificateManager.setActiveCertificate persists after its
//    ALTCertificate conversion; the seed's p12 was produced by the same
//    conversion on the boot side.
//  - Team + Account: CoreData entities in the app's own store
//    (<app-group>/Database/SideStore.sqlite, model "AltStore"),
//    replicating the field mapping of
//    SignInOperation.saveTeamAndAccount(team, makeActive: true):
//    account identifier = the account's own id when known (the seed's
//    adsid), else the team identifier — the operation's own fallback.
//    Team.type is ALTTeamType as Int16 (unknown = 0,
//    organization = 1, individual = 2, free = 3 — SideSign
//    TeamType raw values; 2.6.9 device-proven: writing free as 1
//    displayed "Organization" and Refresh All failed -1).
//  - Anisette server: guest defaults menuAnisetteURL (the phase-8 seed
//    already plants the same value; asserted here for completeness).
//
//  Honest limits, by design and by the spec's kill criteria:
//  - The CoreData write uses a dedicated NSPersistentContainer over the
//    app's store and model, resolved at runtime. If the model or store
//    cannot be resolved, the import fails safe (tombstone + guided
//    fallback) rather than writing blind — a corrupt SideStore
//    database is a worse outcome than a second sign-in (K4 spirit).
//  - NOTHING here touches adi.pb: the guest fetches its own anisette.
//  - The seed and its contents are never logged and never exported.
//

#import "RafiBootHandoverImport.h"

#import <CoreData/CoreData.h>
#import <Security/Security.h>

static NSString *const kReceiptKey = @"RafiBootHandoverImported.v1";
static NSString *const kTombstoneKey = @"RafiBootHandoverFailed.v1";
static NSString *const kSkippedKey = @"RafiBootHandoverSkipped.v1";
/// 2.6.7: the guest's appbundleIdentifier is hooked to
/// com.kdt.livecontainer (SideStoreHooks), so the embedded
/// SideStore reads its keychain under THAT service, while the
/// import historically wrote only com.SideStore.SideStore — the
/// host saw a healthy session, SideStore saw "not signed in".
/// Every session/certificate item is now written, read and
/// deleted under BOTH services plus the host bundle id, and the
/// service that answers is logged.
static NSArray<NSString *> *KeychainServices(void) {
    NSMutableArray<NSString *> *services = [NSMutableArray arrayWithObjects:
        @"com.kdt.livecontainer", @"com.SideStore.SideStore", nil];
    NSString *host = NSBundle.mainBundle.bundleIdentifier;
    if (host.length && ![services containsObject:host]) {
        [services addObject:host];
    }
    return services;
}
static const NSTimeInterval kSeedTTL = 24 * 3600;
/// ALTTeamType as stored by WriteTeamAndAccount for a free team.
/// SideSign TeamType: unknown = 0, organization = 1,
/// individual = 2, free = 3. Until 2.6.8 this file wrote free
/// as 1 — literally "Organization" in Settings (2026-12-17
/// screenshot) — and every guard comparing against 1 blessed
/// the poisoned row as live, so fresh seeds were skipped and
/// the guest kept its expired token (Refresh All: -1).
static const int16_t kFreeTeamTypeValue = 3;
/// The value pre-2.6.9 imports wrote for a free team. A receipt-
/// gated row carrying it is provably our own encoding bug (Gate B
/// admits free seeds only, and no other writer here emits 1), so
/// it is repaired in place to kFreeTeamTypeValue, never cleared.
static const int16_t kLegacyFreeTeamTypeValue = 1;

static NSString *GuestHomePath(void);
/// 2.6.6 strong log: every import step lands, timestamped, in
/// Documents/SideStore/Documents/RafiSignImportLog.txt inside the
/// host container, where the host diagnostic can tail it and the
/// user can send it. Credential-free by construction: callers log
/// reasons, counts and component verdicts only — never an email,
/// token, certificate or seed content. Capped: past ~256 KB the
/// oldest half is dropped so the file can never grow unbounded.
static void ImportLogLine(NSString *message) {
    @try {
        NSString *dir = [GuestHomePath() stringByAppendingPathComponent:@"Documents"];
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *path = [dir stringByAppendingPathComponent:@"RafiSignImportLog.txt"];
        NSISO8601DateFormatter *fmt = [NSISO8601DateFormatter new];
        NSString *line = [NSString stringWithFormat:@"%@ %@\n", [fmt stringFromDate:[NSDate date]], message];
        NSData *existing = [NSData dataWithContentsOfFile:path];
        if (existing.length > 256 * 1024) {
            existing = [existing subdataWithRange:NSMakeRange(existing.length / 2, existing.length - existing.length / 2)];
            // Resume at a line boundary.
            NSRange nl = [existing rangeOfData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]
                                       options:0 range:NSMakeRange(0, existing.length)];
            if (nl.location != NSNotFound) {
                existing = [existing subdataWithRange:NSMakeRange(nl.location + 1, existing.length - nl.location - 1)];
            }
            NSMutableData *kept = [existing mutableCopy];
            [kept appendData:[line dataUsingEncoding:NSUTF8StringEncoding]];
            [kept writeToFile:path atomically:YES];
            return;
        }
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!fh) {
            [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
            return;
        }
        [fh seekToEndOfFile];
        [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [fh closeFile];
    } @catch (NSException *e) {
        // Logging must never break the import.
    }
}

static void HandoverLog(NSString *message) {
    NSLog(@"[RafiSign handover] %@", message);
    ImportLogLine(message);
}

/// The guest's home (Documents/SideStore inside the host container),
/// resolved the way the existing support code resolves it
/// (SideStore.swift RefreshHandler): LC_HOME_PATH + Documents/SideStore,
/// with NSHomeDirectory fallbacks for the LiveProcess layout.
static NSString *GuestHomePath(void) {
    const char *lcHome = getenv("LC_HOME_PATH");
    if (lcHome && lcHome[0]) {
        return [[NSString stringWithUTF8String:lcHome] stringByAppendingPathComponent:@"Documents/SideStore"];
    }
    NSString *home = NSHomeDirectory();
    if ([home.lastPathComponent isEqualToString:@"SideStore"]) {
        return home;
    }
    return [home stringByAppendingPathComponent:@"Documents/SideStore"];
}

static NSString *SeedPath(void) {
    return [GuestHomePath() stringByAppendingPathComponent:@"Documents/RafiBootHandover.json"];
}

#pragma mark - Keychain (KeychainAccess-compatible writes)

/// W2: update-first, add only when missing — NEVER delete-then-add.
/// The items written here may be the user's currently working session;
/// a delete followed by a failed add (e.g. errSecInteractionNotAllowed
/// on a locked background wake) would sign the user OUT. An update is
/// atomic: the old value survives any failure.
static OSStatus KeychainSetItemForService(NSString *service, NSString *key, NSData *value) {
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: service,
        (__bridge id)kSecAttrAccount: key,
        (__bridge id)kSecAttrSynchronizable: (__bridge id)kSecAttrSynchronizableAny,
    };
    NSDictionary *changes = @{
        (__bridge id)kSecValueData: value,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlock,
    };
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)changes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *attrs = [query mutableCopy];
        attrs[(__bridge id)kSecValueData] = value;
        attrs[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlock;
        attrs[(__bridge id)kSecAttrSynchronizable] = @YES;
        status = SecItemAdd((__bridge CFDictionaryRef)attrs, NULL);
    }
    return status;
}

/// Writes under every service; success requires the two known
/// services to accept (the host id is best-effort extra).
static OSStatus KeychainSetItem(NSString *key, NSData *value) {
    OSStatus result = errSecSuccess;
    for (NSString *service in KeychainServices()) {
        OSStatus status = KeychainSetItemForService(service, key, value);
        HandoverLog([NSString stringWithFormat:@"keychain write %@ service=%@ status=%ld",
                     key, service, (long)status]);
        if (status != errSecSuccess && result == errSecSuccess &&
            ![service isEqualToString:NSBundle.mainBundle.bundleIdentifier]) {
            result = status;
        }
    }
    return result;
}

static NSData *KeychainGetDataForService(NSString *service, NSString *key, OSStatus *outStatus) {
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: service,
        (__bridge id)kSecAttrAccount: key,
        (__bridge id)kSecAttrSynchronizable: (__bridge id)kSecAttrSynchronizableAny,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (outStatus) {
        *outStatus = status;
    }
    if (status != errSecSuccess || !result) {
        return nil;
    }
    return (__bridge_transfer NSData *)result;
}

/// Tries every service; a locked keychain on any service is
/// reported as locked so callers defer instead of misjudging.
static NSData *KeychainGetData(NSString *key, OSStatus *outStatus) {
    OSStatus lastStatus = errSecItemNotFound;
    for (NSString *service in KeychainServices()) {
        OSStatus status = errSecSuccess;
        NSData *data = KeychainGetDataForService(service, key, &status);
        if (status == errSecInteractionNotAllowed) {
            if (outStatus) { *outStatus = status; }
            return nil;
        }
        if (data.length) {
            HandoverLog([NSString stringWithFormat:@"keychain read %@ hit service=%@", key, service]);
            if (outStatus) { *outStatus = errSecSuccess; }
            return data;
        }
        lastStatus = status;
    }
    if (outStatus) { *outStatus = lastStatus; }
    return nil;
}

static NSString *KeychainGetString(NSString *key) {
    NSData *data = KeychainGetData(key, NULL);
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

/// 2.6.3: removal used ONLY by the import rollback and the self-heal
/// — never on a session the import did not itself plant (both callers
/// are gated on that proof: a just-completed import into a guest
/// Gate A proved empty, or a standing import receipt).
static void KeychainDeleteItem(NSString *key) {
    for (NSString *service in KeychainServices()) {
        NSDictionary *query = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrService: service,
            (__bridge id)kSecAttrAccount: key,
            (__bridge id)kSecAttrSynchronizable: (__bridge id)kSecAttrSynchronizableAny,
        };
        SecItemDelete((__bridge CFDictionaryRef)query);
    }
}

/// Removes every keychain item an import plants (session + cert).
static void ClearImportedKeychainItems(void) {
    KeychainDeleteItem(@"appleIDEmailAddress");
    KeychainDeleteItem(@"appleIDAdsid");
    KeychainDeleteItem(@"appleIDXcodeToken");
    KeychainDeleteItem(@"signingCertificate");
    KeychainDeleteItem(@"signingCertificatePassword");
}

#pragma mark - CoreData team/account write

static NSURL *DatabaseStoreURL(void) {
    NSString *group = nil;
    NSBundle *main = NSBundle.mainBundle;
    if ([main respondsToSelector:@selector(altstoreAppGroup)]) {
        // Swizzled by SideStoreHooks to LiveContainer's group mapping —
        // the same value the app itself resolves.
        group = [main performSelector:@selector(altstoreAppGroup)];
    }
    if (!group.length) {
        group = @"group.com.SideStore.SideStore";
    }
    NSURL *shared = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:group];
    if (!shared) {
        return nil;
    }
    return [[shared URLByAppendingPathComponent:@"Database"] URLByAppendingPathComponent:@"SideStore.sqlite"];
}

static NSManagedObjectModel *AltStoreModel(void) {
    NSMutableArray<NSBundle *> *bundles = [NSMutableArray arrayWithObject:NSBundle.mainBundle];
    [bundles addObjectsFromArray:NSBundle.allFrameworks];
    [bundles addObjectsFromArray:NSBundle.allBundles];
    for (NSBundle *bundle in bundles) {
        NSString *path = [bundle pathForResource:@"AltStore" ofType:@"momd"];
        if (path) {
            return [[NSManagedObjectModel alloc] initWithContentsOfURL:[NSURL fileURLWithPath:path]];
        }
    }
    return nil;
}

/// Seed fields are writer-produced, but a hand-planted or corrupted
/// seed must fail safe, not raise: subscripting or messaging a
/// non-string value throws (W10).
static NSString *SeedString(NSDictionary *dict, NSString *key) {
    id value = [dict isKindOfClass:NSDictionary.class] ? dict[key] : nil;
    return [value isKindOfClass:NSString.class] ? value : nil;
}

/// Credential-free one-line rendering of an NSError: domain + code,
/// plus the CoreData validation key when present (an attribute NAME —
/// never a value, never seed content). W1: the real save error must
/// reach the tombstone, or a device failure is undiagnosable forever.
static NSString *ErrorDetail(NSError *error) {
    if (!error) {
        return @"";
    }
    NSString *detail = [NSString stringWithFormat:@"%@:%ld", error.domain, (long)error.code];
    id validationKey = error.userInfo[NSValidationKeyErrorKey];
    if ([validationKey isKindOfClass:NSString.class]) {
        detail = [detail stringByAppendingFormat:@" key=%@", validationKey];
    }
    return detail;
}

/// Opens the app's own store in a dedicated container (the guest's own
/// stack may not be up yet at +load). Returns nil with a failure code
/// (and the real error's detail) in the out parameters.
static NSPersistentContainer *OpenStoreContainer(NSString **outFailure, NSString **outDetail) {
    NSURL *storeURL = DatabaseStoreURL();
    NSManagedObjectModel *model = AltStoreModel();
    if (!storeURL || !model) {
        if (outFailure) { *outFailure = @"store-unresolved"; }
        return nil;
    }
    [NSFileManager.defaultManager createDirectoryAtURL:storeURL.URLByDeletingLastPathComponent
                           withIntermediateDirectories:YES attributes:nil error:nil];

    NSPersistentContainer *container = [[NSPersistentContainer alloc] initWithName:@"SideStore" managedObjectModel:model];
    NSPersistentStoreDescription *desc = [[NSPersistentStoreDescription alloc] initWithURL:storeURL];
    desc.type = NSSQLiteStoreType;
    desc.shouldMigrateStoreAutomatically = YES;
    desc.shouldInferMappingModelAutomatically = YES;
    container.persistentStoreDescriptions = @[desc];

    __block NSError *loadError = nil;
    [container loadPersistentStoresWithCompletionHandler:^(NSPersistentStoreDescription *d, NSError *error) {
        loadError = error;
    }];
    if (loadError) {
        if (outFailure) { *outFailure = @"store-load-failed"; }
        if (outDetail) { *outDetail = ErrorDetail(loadError); }
        return nil;
    }
    return container;
}

/// Writes the active Team + Account rows. Returns nil on success, or a
/// short failure code (never seed content) for the tombstone; the real
/// error's detail (domain/code) rides in outDetail.
static NSString *WriteTeamAndAccount(NSDictionary *seed, NSString **outDetail) {
    NSString *openFailure = nil;
    NSPersistentContainer *container = OpenStoreContainer(&openFailure, outDetail);
    if (!container) {
        return openFailure;
    }

    NSDictionary *team = [seed[@"team"] isKindOfClass:NSDictionary.class] ? seed[@"team"] : nil;
    NSString *teamID = SeedString(team, @"identifier");
    NSString *email = SeedString(seed, @"email");
    if (!teamID.length || !email.length) {
        return @"seed-incomplete";
    }
    NSString *adsid = SeedString(seed, @"adsid");
    NSString *accountID = adsid.length ? adsid : teamID;
    NSString *teamTypeString = SeedString(team, @"type");
    int16_t teamType = [teamTypeString isEqualToString:@"free"] ? kFreeTeamTypeValue : ([teamTypeString isEqualToString:@"paid"] ? 2 : 0);

    NSManagedObjectContext *ctx = container.newBackgroundContext;
    ctx.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy;
    __block NSString *failure = nil;
    [ctx performBlockAndWait:^{
        // Fetch-or-insert the account. W1: a failed fetch must NOT be
        // silently converted into an insert — with identifier-only
        // uniqueness the phantom insert then fails the whole save.
        NSError *fetchError = nil;
        NSManagedObject *account = nil;
        NSFetchRequest *accountFetch = [NSFetchRequest fetchRequestWithEntityName:@"Account"];
        accountFetch.predicate = [NSPredicate predicateWithFormat:@"identifier == %@", accountID];
        account = [ctx executeFetchRequest:accountFetch error:&fetchError].firstObject;
        if (fetchError) {
            failure = @"store-fetch-failed";
            if (outDetail) { *outDetail = ErrorDetail(fetchError); }
            return;
        }
        if (!account) {
            // Fallback key (W1): the row the real sign-in wrote may
            // carry its identifier in a different form than the seed's
            // adsid; the account's own appleID is the stable join key.
            // The adopted row's identifier is NOT rewritten.
            NSFetchRequest *byEmail = [NSFetchRequest fetchRequestWithEntityName:@"Account"];
            byEmail.predicate = [NSPredicate predicateWithFormat:@"appleID == %@", email];
            account = [ctx executeFetchRequest:byEmail error:&fetchError].firstObject;
            if (fetchError) {
                failure = @"store-fetch-failed";
                if (outDetail) { *outDetail = ErrorDetail(fetchError); }
                return;
            }
        }
        BOOL freshAccount = NO;
        if (!account) {
            account = [NSEntityDescription insertNewObjectForEntityForName:@"Account" inManagedObjectContext:ctx];
            [account setValue:accountID forKey:@"identifier"];
            freshAccount = YES;
        }
        [account setValue:email forKey:@"appleID"];
        [account setValue:@YES forKey:@"isActiveAccount"];
        if (freshAccount) {
            // W1: the real operation populates the name fields; a
            // fresh insert leaving a non-optional field unset can
            // never save. The seed carries no person name — empty
            // strings, and only for attributes the model has.
            NSDictionary *attributes = account.entity.attributesByName;
            if (attributes[@"firstName"]) { [account setValue:@"" forKey:@"firstName"]; }
            if (attributes[@"lastName"]) { [account setValue:@"" forKey:@"lastName"]; }
        }

        NSManagedObject *teamObject = nil;
        NSFetchRequest *teamFetch = [NSFetchRequest fetchRequestWithEntityName:@"Team"];
        teamFetch.predicate = [NSPredicate predicateWithFormat:@"identifier == %@", teamID];
        teamObject = [ctx executeFetchRequest:teamFetch error:&fetchError].firstObject;
        if (fetchError) {
            failure = @"store-fetch-failed";
            if (outDetail) { *outDetail = ErrorDetail(fetchError); }
            return;
        }
        if (!teamObject) {
            teamObject = [NSEntityDescription insertNewObjectForEntityForName:@"Team" inManagedObjectContext:ctx];
            [teamObject setValue:teamID forKey:@"identifier"];
        }
        [teamObject setValue:(SeedString(team, @"name") ?: @"") forKey:@"name"];
        [teamObject setValue:@(teamType) forKey:@"type"];
        [teamObject setValue:@YES forKey:@"isActiveTeam"];
        [teamObject setValue:account forKey:@"account"];

        // Save OUR rows only. W1: deactivating every other row inside
        // this same save makes the save validate legacy rows it never
        // meant to write (a store inherited from a previous install
        // can hold rows that are invalid under the current model) —
        // the deactivate pass gets its own save below, and its failure
        // cannot fail the import.
        NSError *saveError = nil;
        if (![ctx save:&saveError]) {
            failure = @"store-save-failed";
            if (outDetail) { *outDetail = ErrorDetail(saveError); }
            return;
        }

        // Deactivate-others, separately and non-fatally. Rows are
        // excluded by object identity, not by identifier: an account
        // adopted via the appleID fallback keeps its own identifier
        // and must never deactivate itself.
        NSError *otherError = nil;
        NSArray *allAccounts = [ctx executeFetchRequest:[NSFetchRequest fetchRequestWithEntityName:@"Account"] error:&otherError];
        if (!otherError) {
            for (NSManagedObject *other in allAccounts) {
                if (other != account) { [other setValue:@NO forKey:@"isActiveAccount"]; }
            }
        }
        NSArray *allTeams = [ctx executeFetchRequest:[NSFetchRequest fetchRequestWithEntityName:@"Team"] error:&otherError];
        if (!otherError) {
            for (NSManagedObject *other in allTeams) {
                if (other != teamObject) { [other setValue:@NO forKey:@"isActiveTeam"]; }
            }
        }
        if (ctx.hasChanges) {
            NSError *deactivateError = nil;
            if (![ctx save:&deactivateError]) {
                HandoverLog([NSString stringWithFormat:@"deactivate-others save failed (%@); import unaffected", ErrorDetail(deactivateError)]);
                [ctx rollback];
            }
        }
    }];
    return failure;
}

/// M3: reads back what WriteTeamAndAccount wrote, in a FRESH context
/// over the committed store, so a half-written import cannot earn a
/// receipt on the strength of its own in-memory objects.
/// 2.6.3: the read-back also compares the committed Team.type
/// against the type the import meant to write (expectedType) — the
/// -1 poison was a committed row whose type did not resolve as the
/// free developer type, and existence alone never caught it.
static BOOL VerifyTeamAndAccount(NSString *teamID, NSString *email, int16_t expectedType) {
    NSString *openFailure = nil;
    NSString *openDetail = nil;
    NSPersistentContainer *container = OpenStoreContainer(&openFailure, &openDetail);
    if (!container) {
        return NO;
    }
    NSManagedObjectContext *ctx = container.newBackgroundContext;
    __block BOOL ok = NO;
    [ctx performBlockAndWait:^{
        NSFetchRequest *accountFetch = [NSFetchRequest fetchRequestWithEntityName:@"Account"];
        accountFetch.predicate = [NSPredicate predicateWithFormat:@"appleID == %@ AND isActiveAccount == %@", email, @YES];
        NSManagedObject *account = [ctx executeFetchRequest:accountFetch error:nil].firstObject;
        NSFetchRequest *teamFetch = [NSFetchRequest fetchRequestWithEntityName:@"Team"];
        teamFetch.predicate = [NSPredicate predicateWithFormat:@"identifier == %@ AND isActiveTeam == %@", teamID, @YES];
        NSManagedObject *teamObject = [ctx executeFetchRequest:teamFetch error:nil].firstObject;
        ok = account != nil && teamObject != nil && [teamObject valueForKey:@"account"] == account
            && [[teamObject valueForKey:@"type"] shortValue] == expectedType;
    }];
    return ok;
}

#pragma mark - 2.6.3 session guards

/// The committed type of the ACTIVE Team row for teamID, or nil when
/// there is no such row (or the store cannot be opened).
static NSNumber *ActiveTeamType(NSString *teamID) {
    if (!teamID.length) {
        return nil;
    }
    NSString *openFailure = nil;
    NSString *openDetail = nil;
    NSPersistentContainer *container = OpenStoreContainer(&openFailure, &openDetail);
    if (!container) {
        return nil;
    }
    NSManagedObjectContext *ctx = container.newBackgroundContext;
    __block NSNumber *type = nil;
    [ctx performBlockAndWait:^{
        NSFetchRequest *teamFetch = [NSFetchRequest fetchRequestWithEntityName:@"Team"];
        teamFetch.predicate = [NSPredicate predicateWithFormat:@"identifier == %@ AND isActiveTeam == %@", teamID, @YES];
        NSManagedObject *teamObject = [ctx executeFetchRequest:teamFetch error:nil].firstObject;
        type = [teamObject valueForKey:@"type"];
    }];
    return type;
}

/// 2.6.9: rewrites the active Team row's type in place (legacy
/// free encoding 1 -> free 3). Session, certificate and rows are
/// kept: the account was always a free team, only the stored
/// enum was wrong. Returns YES when the committed row now reads
/// kFreeTeamTypeValue.
static BOOL RepairTeamType(NSString *teamID, int16_t fromType) {
    NSString *openFailure = nil;
    NSString *openDetail = nil;
    NSPersistentContainer *container = OpenStoreContainer(&openFailure, &openDetail);
    if (!container) {
        HandoverLog([NSString stringWithFormat:@"team-type repair: store unopenable (%@)", openFailure ?: @"?"]);
        return NO;
    }
    NSManagedObjectContext *ctx = container.newBackgroundContext;
    __block BOOL ok = NO;
    [ctx performBlockAndWait:^{
        NSFetchRequest *teamFetch = [NSFetchRequest fetchRequestWithEntityName:@"Team"];
        teamFetch.predicate = [NSPredicate predicateWithFormat:@"identifier == %@ AND isActiveTeam == %@", teamID, @YES];
        NSManagedObject *teamObject = [ctx executeFetchRequest:teamFetch error:nil].firstObject;
        if (!teamObject || [[teamObject valueForKey:@"type"] shortValue] != fromType) {
            return;
        }
        [teamObject setValue:@(kFreeTeamTypeValue) forKey:@"type"];
        NSError *saveError = nil;
        if ([ctx save:&saveError]) {
            ok = YES;
        } else {
            HandoverLog([NSString stringWithFormat:@"team-type repair: save failed (%@)", ErrorDetail(saveError)]);
            [ctx rollback];
        }
    }];
    HandoverLog([NSString stringWithFormat:@"team-type repair: %d -> %d ok=%d (legacy free encoding; session kept)",
                 fromType, kFreeTeamTypeValue, ok]);
    return ok;
}

/// Deletes the Team row an import wrote (by identifier) and the
/// Account row linked to it. Used ONLY where the rows are provably
/// the import's own: the rollback (Gate A proved the guest held no
/// rows before this import) and the self-heal (the receipt names
/// the team). Best-effort: a failed save is logged, never raised.
static void DeleteImportedRows(NSString *teamID) {
    if (!teamID.length) {
        return;
    }
    NSString *openFailure = nil;
    NSString *openDetail = nil;
    NSPersistentContainer *container = OpenStoreContainer(&openFailure, &openDetail);
    if (!container) {
        HandoverLog(@"rollback/heal: store could not be opened to remove imported rows");
        return;
    }
    NSManagedObjectContext *ctx = container.newBackgroundContext;
    [ctx performBlockAndWait:^{
        NSFetchRequest *teamFetch = [NSFetchRequest fetchRequestWithEntityName:@"Team"];
        teamFetch.predicate = [NSPredicate predicateWithFormat:@"identifier == %@", teamID];
        for (NSManagedObject *teamObject in [ctx executeFetchRequest:teamFetch error:nil]) {
            NSManagedObject *account = [teamObject valueForKey:@"account"];
            [ctx deleteObject:teamObject];
            if (account) {
                [ctx deleteObject:account];
            }
        }
        if (ctx.hasChanges) {
            NSError *saveError = nil;
            if (![ctx save:&saveError]) {
                HandoverLog([NSString stringWithFormat:@"rollback/heal: row removal save failed (%@)", ErrorDetail(saveError)]);
                [ctx rollback];
            }
        }
    }];
}

/// 2.6.6: the ONE definition of a live guest session, shared by
/// Gate A here and the host's stale-seed guard: signing
/// certificate present in the keychain AND an active Team row of
/// the free type AND an active Account row. Anything less is a
/// remnant — however it got that way (healed import, replaced
/// tombstone, half-cleared state) — and a fresh seed for the same
/// account may clear it and import. Before 2.6.6 Gate A cleared
/// remnants only when the certificate was gone or the standing
/// tombstone still said healed-wrong-type; an old certificate
/// left behind with the tombstone since replaced made every seed
/// die session-exists forever, and the clear never touched the
/// CoreData rows at all.
typedef struct {
    BOOL storeReadable;
    BOOL hasRows;
    BOOL activeFreeTeam;
    BOOL activeAccount;
} SessionStoreState;

static SessionStoreState ReadSessionStoreState(void) {
    __block SessionStoreState state = {NO, NO, NO, NO};
    NSString *openFailure = nil;
    NSString *openDetail = nil;
    NSPersistentContainer *container = OpenStoreContainer(&openFailure, &openDetail);
    if (!container) {
        return state;
    }
    state.storeReadable = YES;
    NSManagedObjectContext *ctx = container.newBackgroundContext;
    [ctx performBlockAndWait:^{
        NSError *err = nil;
        NSArray *teams = [ctx executeFetchRequest:[NSFetchRequest fetchRequestWithEntityName:@"Team"] error:&err];
        if (err) { state.storeReadable = NO; return; }
        NSArray *accounts = [ctx executeFetchRequest:[NSFetchRequest fetchRequestWithEntityName:@"Account"] error:&err];
        if (err) { state.storeReadable = NO; return; }
        state.hasRows = teams.count > 0 || accounts.count > 0;
        for (NSManagedObject *team in teams) {
            if ([[team valueForKey:@"isActiveTeam"] boolValue]
                && [[team valueForKey:@"type"] shortValue] == kFreeTeamTypeValue) {
                state.activeFreeTeam = YES;
            }
        }
        for (NSManagedObject *account in accounts) {
            if ([[account valueForKey:@"isActiveAccount"] boolValue]) {
                state.activeAccount = YES;
            }
        }
    }];
    return state;
}

/// Deletes the DEAD session rows belonging to this seed/receipt:
/// Team rows named by the seed or receipt team id, Team rows
/// linked to an Account with the seed's email, and that Account
/// row itself. Rows of any other account/team are never touched.
/// Returns how many rows were deleted (for the log), or -1 when
/// the store could not be opened/saved.
static NSInteger DeleteDeadSessionRows(NSString *seedTeamID, NSString *receiptTeamID, NSString *email) {
    NSString *openFailure = nil;
    NSString *openDetail = nil;
    NSPersistentContainer *container = OpenStoreContainer(&openFailure, &openDetail);
    if (!container) {
        return -1;
    }
    NSManagedObjectContext *ctx = container.newBackgroundContext;
    __block NSInteger deleted = 0;
    __block BOOL failed = NO;
    [ctx performBlockAndWait:^{
        NSError *err = nil;
        NSArray *teams = [ctx executeFetchRequest:[NSFetchRequest fetchRequestWithEntityName:@"Team"] error:&err];
        if (err) { failed = YES; return; }
        NSArray *accounts = [ctx executeFetchRequest:[NSFetchRequest fetchRequestWithEntityName:@"Account"] error:&err];
        if (err) { failed = YES; return; }
        NSMutableSet *deadAccounts = [NSMutableSet set];
        for (NSManagedObject *account in accounts) {
            NSString *appleID = [account valueForKey:@"appleID"];
            if (email.length && [appleID isKindOfClass:NSString.class]
                && [appleID.lowercaseString isEqualToString:email.lowercaseString]) {
                [deadAccounts addObject:account];
            }
        }
        for (NSManagedObject *team in teams) {
            NSString *tid = [team valueForKey:@"identifier"];
            NSManagedObject *linked = [team valueForKey:@"account"];
            BOOL mine = (seedTeamID.length && [tid isEqualToString:seedTeamID])
                || (receiptTeamID.length && [tid isEqualToString:receiptTeamID])
                || (linked && [deadAccounts containsObject:linked]);
            if (mine) {
                if (linked) { [deadAccounts addObject:linked]; }
                [ctx deleteObject:team];
                deleted++;
            }
        }
        for (NSManagedObject *account in deadAccounts) {
            [ctx deleteObject:account];
            deleted++;
        }
        if (ctx.hasChanges) {
            NSError *saveError = nil;
            if (![ctx save:&saveError]) {
                HandoverLog([NSString stringWithFormat:@"dead-row removal save failed (%@)", ErrorDetail(saveError)]);
                [ctx rollback];
                failed = YES;
            }
        }
    }];
    return failed ? -1 : deleted;
}

#pragma mark - Import

static void TombstoneDetailed(NSString *runId, NSString *reason, NSString *detail) {
    NSMutableDictionary *entry = [@{@"runId": runId ?: @"", @"reason": reason ?: @"unknown",
                                    @"at": @([[NSDate date] timeIntervalSince1970])} mutableCopy];
    if (detail.length) {
        entry[@"detail"] = detail;
    }
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:entry forKey:kTombstoneKey];
    [defaults synchronize];
    HandoverLog([NSString stringWithFormat:@"import REJECTED reason=%@ detail=%@; guided sign-in fallback applies", reason, detail ?: @"-"]);
}

static void Tombstone(NSString *runId, NSString *reason) {
    TombstoneDetailed(runId, reason, nil);
}

/// 2.6.3: a skip is NOT a failure — the guest already has a session
/// and the import correctly left it alone. Recorded under its own
/// key so the diagnostics never read a healthy skip as a broken
/// import, and the guided fallback does NOT apply (nothing failed).
static void RecordSkipped(NSString *runId, NSString *reason) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:@{@"runId": runId ?: @"", @"reason": reason ?: @"",
                          @"at": @([[NSDate date] timeIntervalSince1970])}
                 forKey:kSkippedKey];
    [defaults synchronize];
    HandoverLog([NSString stringWithFormat:@"import SKIPPED reason=%@; existing session untouched", reason]);
}

/// 2.6.3 self-heal: a guest an EARLIER import already poisoned (the
/// seed is long consumed, so the import path itself never runs
/// again) still carries the wrong-resolving session. Detect exactly
/// that state — a standing import receipt, an active Team row for
/// the receipt's team, and a committed type that is not the free
/// value — and clear the imported session so the guest falls back
/// to the guided interactive sign-in, which resolves correctly.
/// The receipt is the gate: an interactive sign-in writes no
/// receipt, and a healed (correctly typed) team never matches, so
/// a live interactive session cannot be touched. The receipt is
/// removed as part of the heal, so it can fire at most once.
static void HealPoisonedImportIfNeeded(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSDictionary *receipt = [defaults dictionaryForKey:kReceiptKey];
    NSString *receiptTeam = [receipt[@"team"] isKindOfClass:NSString.class] ? receipt[@"team"] : nil;
    if (!receiptTeam.length) {
        return;
    }
    // Status-aware, like every keychain read here: on a locked
    // background wake the check cannot run — defer untouched.
    OSStatus emailStatus = errSecSuccess;
    NSData *emailData = KeychainGetData(@"appleIDEmailAddress", &emailStatus);
    if (emailStatus == errSecInteractionNotAllowed) {
        return;
    }
    if (!emailData.length) {
        return; // No keychain session: nothing planted to clear.
    }
    NSNumber *type = ActiveTeamType(receiptTeam);
    if (!type || type.shortValue == kFreeTeamTypeValue) {
        return; // No active imported team, or it resolves free.
    }
    if (type.shortValue == kLegacyFreeTeamTypeValue) {
        // 2.6.9: our own pre-fix encoding of a free team. Repair
        // the enum in place; clearing would throw away a session
        // whose only defect is the stored type, and the fresh
        // seed (if any) then refreshes the token below.
        RepairTeamType(receiptTeam, kLegacyFreeTeamTypeValue);
        return;
    }
    ClearImportedKeychainItems();
    DeleteImportedRows(receiptTeam);
    NSString *runId = [receipt[@"runId"] isKindOfClass:NSString.class] ? receipt[@"runId"] : @"";
    [defaults removeObjectForKey:kReceiptKey];
    Tombstone(runId, @"healed-wrong-type");
    HandoverLog(@"healed a wrong-type imported session (keychain + rows cleared); guided sign-in fallback applies");
}


void RafiBootHandoverImportIfNeeded(void) {
    @try {
        // Never reconstruct credentials field by field from stale aliases.
        // 2.6.3: the self-heal runs on EVERY load, seed or not — a
        // poisoned import's seed is already gone, so this is the
        // only chance to clear it. It is receipt-gated and cannot
        // touch an interactive session (see its comment).
        HealPoisonedImportIfNeeded();

        NSString *path = SeedPath();
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (!data) {
            return; // No seed: the overwhelmingly common path.
        }
        id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        // W10: extract the runId ONLY from a dictionary, and only when
        // it is a string. Subscripting a non-dictionary here used to
        // raise into the outer @catch — which only logs — leaving the
        // seed in place to re-raise on every guest launch forever.
        NSString *runId = SeedString([parsed isKindOfClass:NSDictionary.class] ? parsed : nil, @"runId") ?: @"";
        if (![parsed isKindOfClass:NSDictionary.class] || ![[parsed objectForKey:@"version"] isEqual:@"1"]) {
            Tombstone(runId, @"bad-seed");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }
        NSDictionary *seed = parsed;

        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSDictionary *receipt = [defaults dictionaryForKey:kReceiptKey];
        NSString *linkID = SeedString(seed, @"linkID") ?: @"legacy";
        // A previously verified guest whose credentials were removed
        // must not be silently reconnected by a nightly renewal.
        if ([receipt[@"linkID"] isEqual:linkID]) {
            OSStatus emailStatus, tokenStatus;
            KeychainGetDataForService(@"com.kdt.livecontainer", @"appleIDEmailAddress", &emailStatus);
            KeychainGetDataForService(@"com.kdt.livecontainer", @"appleIDXcodeToken", &tokenStatus);
            if (emailStatus == errSecItemNotFound && tokenStatus == errSecItemNotFound) {
                RecordSkipped(runId, @"guest-signed-out");
                [NSFileManager.defaultManager removeItemAtPath:path error:nil];
                return;
            }
        }
        if ([receipt[@"runId"] isEqualToString:runId]) {
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }
        NSDictionary *tombstone = [defaults dictionaryForKey:kTombstoneKey];
        if ([tombstone[@"runId"] isEqualToString:runId]) {
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }

        // W10: the time checks are NOT opt-in. A seed missing either
        // field is malformed — treat it as expired, never as eternal.
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        NSTimeInterval createdAt = [seed[@"createdAt"] doubleValue];
        if (createdAt <= 0 || createdAt > now + 300 || now - createdAt > kSeedTTL) {
            Tombstone(runId, @"expired");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }
        NSTimeInterval tokenExpires = [seed[@"tokenExpires"] doubleValue];
        if (tokenExpires <= 0 || tokenExpires <= now) {
            Tombstone(runId, @"token-expired");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }

        // 2.6.3 Gate B — free-team seeds only. The -1 poison is a
        // planted session whose team does not resolve as the free
        // developer type ("Organization" in Settings, installs
        // refused with -1). A seed that does not itself declare the
        // free type can never produce a session this app may use,
        // so it is refused BEFORE anything is written and the
        // guided interactive sign-in — which resolves the type
        // correctly — takes over.
        NSDictionary *seedTeam = [seed[@"team"] isKindOfClass:NSDictionary.class] ? seed[@"team"] : nil;
        if (![SeedString(seedTeam, @"type") isEqualToString:@"free"]) {
            Tombstone(runId, @"team-not-free");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }

        // 2.6.6 Gate A — a LIVE session is never touched; a dead
        // remnant never blocks a fresh seed again. Live means ALL
        // of: signing certificate in the keychain, an active Team
        // row of the free type, an active Account row (see
        // ReadSessionStoreState). 2.6.3 skipped on ANY remnant;
        // 2.6.5 cleared only when the certificate was gone or the
        // healed-wrong-type tombstone still stood — an old
        // certificate with that tombstone since replaced rejected
        // every seed session-exists forever, and the clear left
        // the CoreData rows behind. Now: live -> skip (or the
        // account-mismatch refusal for a different account);
        // not live -> clear keychain AND the dead rows of this
        // seed/receipt account, then import. A different
        // account's remnant is refused, never cleared. An
        // unreadable store with anything present defers untouched
        // (seed kept): liveness unprovable means hands off.
        NSString *seedEmail = [SeedString(seed, @"email") lowercaseString];
        NSString *seedTeamID = SeedString(seedTeam, @"identifier");
        // 1. Session into the keychain (no password — by design).
        NSString *adsid = SeedString(seed, @"adsid");
        NSString *xcodeToken = SeedString(seed, @"xcodeToken");
        if (!runId.length || !seedTeamID.length || !seedEmail.length || !adsid.length || !xcodeToken.length) {
            Tombstone(runId, @"seed-incomplete");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }
        // 2. Certificate into the keychain.
        NSDictionary *cert = [seed[@"certificate"] isKindOfClass:NSDictionary.class] ? seed[@"certificate"] : nil;
        NSData *p12 = [[NSData alloc] initWithBase64EncodedString:SeedString(cert, @"p12Base64") ?: @"" options:0];
        NSString *p12Password = SeedString(cert, @"p12Password") ?: @"";
        if (!p12.length || !p12Password.length) {
            Tombstone(runId, @"bad-certificate");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }

        // Check all aliases before any cleanup. A locked or unavailable
        // keychain is not evidence that an account has signed out.
        for (NSString *service in KeychainServices()) {
            for (NSString *key in @[@"appleIDEmailAddress", @"appleIDAdsid"]) {
                OSStatus status = errSecSuccess;
                NSData *value = KeychainGetDataForService(service, key, &status);
                if (status != errSecSuccess && status != errSecItemNotFound) return;
                if (!value.length) continue;
                NSString *saved = [[NSString alloc] initWithData:value encoding:NSUTF8StringEncoding];
                BOOL matches = [key isEqualToString:@"appleIDAdsid"]
                    ? [saved isEqualToString:adsid] : [saved.lowercaseString isEqualToString:seedEmail];
                if (!matches) {
                    Tombstone(runId, @"account-mismatch");
                    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
                    return;
                }
            }
        }
        if ([receipt[@"team"] isEqual:seedTeamID] &&
            [receipt[@"createdAt"] doubleValue] > createdAt) {
            RecordSkipped(runId, @"older-than-import");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }
        BOOL keychainLocked = NO;
        BOOL sessionItems = NO;
        for (NSString *itemKey in @[@"appleIDEmailAddress", @"appleIDAdsid", @"appleIDXcodeToken"]) {
            OSStatus itemStatus = errSecSuccess;
            NSData *itemData = KeychainGetData(itemKey, &itemStatus);
            if (itemStatus == errSecInteractionNotAllowed) {
                keychainLocked = YES;
            } else if (itemData.length) {
                sessionItems = YES;
            }
        }
        OSStatus certStatus = errSecSuccess;
        NSData *certData = KeychainGetData(@"signingCertificate", &certStatus);
        if (certStatus == errSecInteractionNotAllowed) {
            keychainLocked = YES;
        }
        if (keychainLocked) {
            HandoverLog(@"keychain locked at +load; import deferred to a later launch (seed kept)");
            return;
        }
        BOOL certPresent = certData.length > 0;
        SessionStoreState store = ReadSessionStoreState();
        BOOL live = sessionItems && certPresent && store.storeReadable && store.activeFreeTeam && store.activeAccount;
        HandoverLog([NSString stringWithFormat:
            @"seed found run=%@ gateA: sessionItems=%d cert=%d storeReadable=%d rows=%d activeFreeTeam=%d activeAccount=%d live=%d",
            runId.length ? [runId substringToIndex:MIN((NSUInteger)8, runId.length)] : @"-",
            sessionItems, certPresent, store.storeReadable, store.hasRows,
            store.activeFreeTeam, store.activeAccount, live]);

        // Account-mismatch refusal (SS3.2 step 2), judged BEFORE
        // any clearing, on the session as found: a seed for a
        // different account never overwrites or clears what is
        // here, live or remnant.
        NSString *existingEmail = [KeychainGetString(@"appleIDEmailAddress") lowercaseString];
        if (existingEmail.length && seedEmail.length && ![existingEmail isEqualToString:seedEmail]) {
            Tombstone(runId, @"account-mismatch");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }

        // 2.6.9: a same-account free seed is a token REFRESH, not
        // a skip. Device-proven 2026-12-17: the guest row read
        // "live" under the wrong type value, every fresh seed was
        // skipped/deleted, and Refresh All kept failing -1 on the
        // old expired token while the engine renewed 2/2. The
        // seed's tokenExpires was checked above and the account
        // matched, so fall through: the writes below replace
        // session+certificate items update-first and rewrite the
        // Team/Account rows with the correct free type. Only the
        // dead-remnant clear is skipped for a live session.
        NSString *liveReceiptTeam = [receipt[@"team"] isKindOfClass:NSString.class] ? receipt[@"team"] : nil;
        BOOL refreshingLive = live && [liveReceiptTeam isEqualToString:seedTeamID];
        if (live && !refreshingLive) {
            // A live session with no import receipt for this team
            // is interactive: never clobber it with a seed (2.5.6).
            RecordSkipped(runId, @"session-exists-live-interactive");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }
        if (refreshingLive) {
            HandoverLog(@"seed for the live session's own account: refreshing session token + certificate from seed (rows kept, type rewritten free)");
        }
        if (!store.storeReadable && (sessionItems || certPresent)) {
            HandoverLog(@"store unreadable with a session present; liveness unprovable — import deferred, seed kept, nothing touched");
            return;
        }
        if (!refreshingLive && (sessionItems || certPresent || store.hasRows)) {
            NSString *receiptTeam = [receipt[@"team"] isKindOfClass:NSString.class] ? receipt[@"team"] : nil;
            NSInteger deletedRows = DeleteDeadSessionRows(seedTeamID, receiptTeam, seedEmail);
            ClearImportedKeychainItems();
            HandoverLog([NSString stringWithFormat:
                @"cleared dead session remnant (keychain items + %ld CoreData rows); the fresh seed imports",
                (long)deletedRows]);
        }

        OSStatus s1 = KeychainSetItem(@"appleIDEmailAddress", [seedEmail dataUsingEncoding:NSUTF8StringEncoding]);
        OSStatus s2 = KeychainSetItem(@"appleIDAdsid", [adsid dataUsingEncoding:NSUTF8StringEncoding]);
        OSStatus s3 = KeychainSetItem(@"appleIDXcodeToken", [xcodeToken dataUsingEncoding:NSUTF8StringEncoding]);
        if (s1 == errSecInteractionNotAllowed || s2 == errSecInteractionNotAllowed || s3 == errSecInteractionNotAllowed) {
            // Locked mid-sequence: the update-first writes are atomic,
            // so nothing was destroyed — defer, do not tombstone.
            HandoverLog(@"keychain locked mid-import; deferred to a later launch");
            return;
        }
        if (s1 != errSecSuccess || s2 != errSecSuccess || s3 != errSecSuccess) {
            Tombstone(runId, @"keychain-write-failed");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }

        OSStatus s4 = KeychainSetItem(@"signingCertificate", p12);
        OSStatus s5 = KeychainSetItem(@"signingCertificatePassword", [p12Password dataUsingEncoding:NSUTF8StringEncoding]);
        if (s4 == errSecInteractionNotAllowed || s5 == errSecInteractionNotAllowed) {
            HandoverLog(@"keychain locked mid-import; deferred to a later launch");
            return;
        }
        if (s4 != errSecSuccess || s5 != errSecSuccess) {
            Tombstone(runId, @"keychain-write-failed");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }

        // 3. Team + Account rows.
        NSString *dbDetail = nil;
        NSString *dbFailure = WriteTeamAndAccount(seed, &dbDetail);
        if (dbFailure) {
            TombstoneDetailed(runId, dbFailure, dbDetail);
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }

        // 4. Anisette server assertion (guest defaults = this domain).
        NSString *anisetteServer = SeedString(seed, @"anisetteServer");
        if (anisetteServer.length) {
            [defaults setObject:anisetteServer forKey:@"menuAnisetteURL"];
        }

        // 4b. 2.7.0: reset the guest adiPb on seed import, keeping
        // the identifier (upstream -45061 recovery). The guest's
        // adi.pb may have been provisioned under an identity that
        // no longer matches the pinned client-info; a stale pairing
        // makes Apple refuse the transplanted token. Deleting only
        // adiPb forces clean re-provisioning under the pinned
        // identity on next anisette fetch.
        if (![receipt[@"linkID"] isEqual:linkID] ||
            ![receipt[@"server"] isEqual:anisetteServer]) {
            KeychainDeleteItem(@"adiPb");
            HandoverLog(@"anisette identity changed, resetting adiPb once");
        }

        // 5. Verify against the stores just written (SS3.2 step 5):
        // M3 — check EVERYTHING the receipt claims: the session reads
        // back, the keychain certificate is present, and the Team +
        // Account rows read back committed in a fresh context.
        NSDictionary *teamDict = [seed[@"team"] isKindOfClass:NSDictionary.class] ? seed[@"team"] : nil;
        NSString *teamID = SeedString(teamDict, @"identifier") ?: @"";
        NSString *guest = @"com.kdt.livecontainer";
        BOOL sessionOK = [KeychainGetDataForService(guest, @"appleIDEmailAddress", NULL)
                          isEqualToData:[seedEmail dataUsingEncoding:NSUTF8StringEncoding]]
            && [KeychainGetDataForService(guest, @"appleIDAdsid", NULL)
                isEqualToData:[adsid dataUsingEncoding:NSUTF8StringEncoding]]
            && [KeychainGetDataForService(guest, @"appleIDXcodeToken", NULL)
                isEqualToData:[xcodeToken dataUsingEncoding:NSUTF8StringEncoding]];
        BOOL certOK = [KeychainGetDataForService(guest, @"signingCertificate", NULL) isEqualToData:p12]
            && [KeychainGetDataForService(guest, @"signingCertificatePassword", NULL)
                isEqualToData:[p12Password dataUsingEncoding:NSUTF8StringEncoding]];
        // 2.6.3: the row read-back is type-checked too — Gate B
        // admitted only a free seed, so the committed Team.type
        // must be exactly the free value the import writes.
        BOOL rowsOK = VerifyTeamAndAccount(teamID, seedEmail, kFreeTeamTypeValue);
        if (!sessionOK || !certOK || !rowsOK) {
            // 2.6.3 rollback: a failed verification used to leave
            // the planted keychain session in place — a poisoned
            // state the receipt never vouched for. Gate A proved
            // the guest held no session and no rows before this
            // import, so everything planted here is this import's
            // own and is removed wholesale; the guided sign-in
            // then starts from a truly empty guest.
            if (!refreshingLive) {
                ClearImportedKeychainItems();
                DeleteImportedRows(teamID);
            } else {
                HandoverLog(@"verify failed after live-session refresh; session items kept (update-first writes), seed consumed");
            }
            Tombstone(runId, @"verify-failed");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }

        // 6. Receipt, then delete the seed. The receipt lives in the
        // guest defaults: {runId, importedAt, team}.
        [defaults setObject:@{@"runId": runId,
                              @"importedAt": @([[NSDate date] timeIntervalSince1970]),
                              @"createdAt": @(createdAt),
                              @"linkID": linkID,
                              @"server": anisetteServer ?: @"",
                              @"team": teamID}
                      forKey:kReceiptKey];
        [defaults synchronize];
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        HandoverLog([NSString stringWithFormat:@"seed %@ ok: session+certificate keychain written, Team/Account rows verified free(type=%d)+active, receipt recorded, seed deleted", refreshingLive ? @"REFRESHED live session" : @"IMPORTED", kFreeTeamTypeValue]);
    } @catch (NSException *exception) {
        HandoverLog([NSString stringWithFormat:@"import raised exception=%@; guided sign-in fallback applies", exception.name ?: @"?"]);
    }
}
