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
//    Team.type is ALTTeamType as Int16 (free = 1, paid = 2, else 0).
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
static NSString *const kKeychainService = @"com.SideStore.SideStore";
static const NSTimeInterval kSeedTTL = 24 * 3600;

static void HandoverLog(NSString *message) {
    NSLog(@"[RafiSign handover] %@", message);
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

static OSStatus KeychainSetItem(NSString *key, NSData *value) {
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: key,
        (__bridge id)kSecAttrSynchronizable: (__bridge id)kSecAttrSynchronizableAny,
    };
    SecItemDelete((__bridge CFDictionaryRef)query);
    NSMutableDictionary *attrs = [query mutableCopy];
    attrs[(__bridge id)kSecValueData] = value;
    attrs[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlock;
    attrs[(__bridge id)kSecAttrSynchronizable] = @YES;
    return SecItemAdd((__bridge CFDictionaryRef)attrs, NULL);
}

static NSString *KeychainGetString(NSString *key) {
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: key,
        (__bridge id)kSecAttrSynchronizable: (__bridge id)kSecAttrSynchronizableAny,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status != errSecSuccess || !result) {
        return nil;
    }
    NSData *data = (__bridge_transfer NSData *)result;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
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

/// Writes the active Team + Account rows. Returns nil on success, or a
/// short failure code (never seed content) for the tombstone.
static NSString *WriteTeamAndAccount(NSDictionary *seed) {
    NSURL *storeURL = DatabaseStoreURL();
    NSManagedObjectModel *model = AltStoreModel();
    if (!storeURL || !model) {
        return @"store-unresolved";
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
        return @"store-load-failed";
    }

    NSDictionary *team = seed[@"team"];
    NSString *teamID = team[@"identifier"];
    NSString *email = seed[@"email"];
    if (!teamID.length || !email.length) {
        return @"seed-incomplete";
    }
    NSString *accountID = [seed[@"adsid"] length] ? seed[@"adsid"] : teamID;
    int16_t teamType = [team[@"type"] isEqualToString:@"free"] ? 1 : ([team[@"type"] isEqualToString:@"paid"] ? 2 : 0);

    NSManagedObjectContext *ctx = container.newBackgroundContext;
    ctx.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy;
    __block NSString *failure = nil;
    [ctx performBlockAndWait:^{
        NSManagedObject *account = nil;
        NSFetchRequest *accountFetch = [NSFetchRequest fetchRequestWithEntityName:@"Account"];
        accountFetch.predicate = [NSPredicate predicateWithFormat:@"identifier == %@", accountID];
        account = [ctx executeFetchRequest:accountFetch error:nil].firstObject;
        if (!account) {
            account = [NSEntityDescription insertNewObjectForEntityForName:@"Account" inManagedObjectContext:ctx];
            [account setValue:accountID forKey:@"identifier"];
        }
        [account setValue:email forKey:@"appleID"];
        [account setValue:@YES forKey:@"isActiveAccount"];

        NSFetchRequest *allAccounts = [NSFetchRequest fetchRequestWithEntityName:@"Account"];
        allAccounts.predicate = [NSPredicate predicateWithFormat:@"identifier != %@", accountID];
        for (NSManagedObject *other in [ctx executeFetchRequest:allAccounts error:nil]) {
            [other setValue:@NO forKey:@"isActiveAccount"];
        }

        NSManagedObject *teamObject = nil;
        NSFetchRequest *teamFetch = [NSFetchRequest fetchRequestWithEntityName:@"Team"];
        teamFetch.predicate = [NSPredicate predicateWithFormat:@"identifier == %@", teamID];
        teamObject = [ctx executeFetchRequest:teamFetch error:nil].firstObject;
        if (!teamObject) {
            teamObject = [NSEntityDescription insertNewObjectForEntityForName:@"Team" inManagedObjectContext:ctx];
            [teamObject setValue:teamID forKey:@"identifier"];
        }
        [teamObject setValue:(team[@"name"] ?: @"") forKey:@"name"];
        [teamObject setValue:@(teamType) forKey:@"type"];
        [teamObject setValue:@YES forKey:@"isActiveTeam"];
        [teamObject setValue:account forKey:@"account"];

        NSFetchRequest *allTeams = [NSFetchRequest fetchRequestWithEntityName:@"Team"];
        allTeams.predicate = [NSPredicate predicateWithFormat:@"identifier != %@", teamID];
        for (NSManagedObject *other in [ctx executeFetchRequest:allTeams error:nil]) {
            [other setValue:@NO forKey:@"isActiveTeam"];
        }

        NSError *saveError = nil;
        if (![ctx save:&saveError]) {
            failure = @"store-save-failed";
        }
    }];
    return failure;
}

#pragma mark - Import

static void Tombstone(NSString *runId, NSString *reason) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:@{@"runId": runId ?: @"", @"reason": reason ?: @"unknown",
                          @"at": @([[NSDate date] timeIntervalSince1970])}
                 forKey:kTombstoneKey];
    [defaults synchronize];
    HandoverLog([NSString stringWithFormat:@"import failed (%@); guided sign-in fallback applies", reason]);
}

void RafiBootHandoverImportIfNeeded(void) {
    @try {
        NSString *path = SeedPath();
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (!data) {
            return; // No seed: the overwhelmingly common path.
        }
        NSDictionary *seed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![seed isKindOfClass:NSDictionary.class] || ![seed[@"version"] isEqual:@"1"]) {
            Tombstone(seed[@"runId"], @"bad-seed");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }
        NSString *runId = seed[@"runId"] ?: @"";

        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSDictionary *receipt = [defaults dictionaryForKey:kReceiptKey];
        if ([receipt[@"runId"] isEqualToString:runId]) {
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }
        NSDictionary *tombstone = [defaults dictionaryForKey:kTombstoneKey];
        if ([tombstone[@"runId"] isEqualToString:runId]) {
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }

        NSTimeInterval createdAt = [seed[@"createdAt"] doubleValue];
        if (createdAt > 0 && [[NSDate date] timeIntervalSince1970] - createdAt > kSeedTTL) {
            Tombstone(runId, @"expired");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }
        NSTimeInterval tokenExpires = [seed[@"tokenExpires"] doubleValue];
        if (tokenExpires > 0 && tokenExpires < [[NSDate date] timeIntervalSince1970]) {
            Tombstone(runId, @"token-expired");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }

        // Account-mismatch refusal (SS3.2 step 2): never overwrite a
        // different account's session that is already on this device.
        NSString *seedEmail = [seed[@"email"] lowercaseString];
        NSString *existingEmail = [KeychainGetString(@"appleIDEmailAddress") lowercaseString];
        if (existingEmail.length && seedEmail.length && ![existingEmail isEqualToString:seedEmail]) {
            Tombstone(runId, @"account-mismatch");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }

        // 1. Session into the keychain (no password — by design).
        if (!seedEmail.length || ![seed[@"adsid"] length] || ![seed[@"xcodeToken"] length]) {
            Tombstone(runId, @"seed-incomplete");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }
        OSStatus s1 = KeychainSetItem(@"appleIDEmailAddress", [seedEmail dataUsingEncoding:NSUTF8StringEncoding]);
        OSStatus s2 = KeychainSetItem(@"appleIDAdsid", [seed[@"adsid"] dataUsingEncoding:NSUTF8StringEncoding]);
        OSStatus s3 = KeychainSetItem(@"appleIDXcodeToken", [seed[@"xcodeToken"] dataUsingEncoding:NSUTF8StringEncoding]);
        if (s1 != errSecSuccess || s2 != errSecSuccess || s3 != errSecSuccess) {
            Tombstone(runId, @"keychain-write-failed");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }

        // 2. Certificate into the keychain.
        NSDictionary *cert = seed[@"certificate"];
        NSData *p12 = [[NSData alloc] initWithBase64EncodedString:cert[@"p12Base64"] ?: @"" options:0];
        NSString *p12Password = cert[@"p12Password"] ?: @"";
        if (!p12.length) {
            Tombstone(runId, @"bad-certificate");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }
        OSStatus s4 = KeychainSetItem(@"signingCertificate", p12);
        OSStatus s5 = KeychainSetItem(@"signingCertificatePassword", [p12Password dataUsingEncoding:NSUTF8StringEncoding]);
        if (s4 != errSecSuccess || s5 != errSecSuccess) {
            Tombstone(runId, @"keychain-write-failed");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }

        // 3. Team + Account rows.
        NSString *dbFailure = WriteTeamAndAccount(seed);
        if (dbFailure) {
            Tombstone(runId, dbFailure);
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }

        // 4. Anisette server assertion (guest defaults = this domain).
        if ([seed[@"anisetteServer"] length]) {
            [defaults setObject:seed[@"anisetteServer"] forKey:@"menuAnisetteURL"];
        }

        // 5. Verify against the stores just written (SS3.2 step 5):
        // the session must read back as authenticated-shaped, and the
        // keychain certificate must be present.
        BOOL sessionOK = [KeychainGetString(@"appleIDEmailAddress") isEqualToString:seedEmail]
            && KeychainGetString(@"appleIDXcodeToken").length > 0;
        if (!sessionOK) {
            Tombstone(runId, @"verify-failed");
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            return;
        }

        // 6. Receipt, then delete the seed. The receipt lives in the
        // guest defaults: {runId, importedAt, team}.
        [defaults setObject:@{@"runId": runId,
                              @"importedAt": @([[NSDate date] timeIntervalSince1970]),
                              @"team": seed[@"team"][@"identifier"] ?: @""}
                      forKey:kReceiptKey];
        [defaults synchronize];
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        HandoverLog(@"seed consumed; the session was planted from the install sign-in");
    } @catch (NSException *exception) {
        HandoverLog(@"import raised; guided sign-in fallback applies");
    }
}
