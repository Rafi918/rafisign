@import Foundation;
@import MachO;

typedef void (^LCParseMachOCallback)(const char *path, struct mach_header_64 *header, int fd, void* filePtr);

#define PATCH_EXEC_RESULT_NO_SPACE_FOR_TWEAKLOADER 1
#define PATCH_EXEC_RESULT_SEG_COUNT_MISMATCH 2
#define PATCH_EXEC_RESULT_MISALIGNED_LINKEDIT_STRING_POOL 4

void LCPatchAppBundleFixupARM64eSlice(NSURL *bundleURL);
NSString *LCParseMachO(const char *path, bool readOnly, NS_NOESCAPE LCParseMachOCallback callback);
void LCPatchAddRPath(const char *path, struct mach_header_64 *header);
int LCPatchExecSlice(const char *path, struct mach_header_64 *header, bool doInject);
void LCChangeMachOUUID(struct mach_header_64 *header);
const uint8_t* LCGetMachOUUID(struct mach_header_64 *header);
bool LCIsMachOEncrypted(struct mach_header_64 *header);
uint64_t LCFindSymbolOffset(const char *basePath, const char *symbol);
struct mach_header_64 *LCGetLoadedImageHeader(int i0, const char* name);
NSString* getEntitlementXML(struct mach_header_64* header, void** entitlementXMLPtrOut);
NSString* getExecutableEntitlementXML(NSString* path);
/// RafiSign 2.5.5 (audit-255 B): the top-level keys of the DER
/// entitlements blob (superblob slot 7), which
/// getExecutableEntitlementXML cannot see — it reads slot 5 (XML)
/// only, so a binary whose signature carries DER-only entitlements
/// (or a nonstandard superblob) reads as entitlement-free while
/// still carrying a full set the installer can parse. Return
/// contract: nil = no slice carries a DER slot; an array whose
/// single element is "[LC] DER entitlement blob unreadable." = a
/// DER slot exists but its key set could not be read (the XML
/// getter's sentinel-string convention) — callers must treat
/// that as "entitlements present but unreadable", never as "no
/// entitlements"; an empty array = a DER slot holding a readable
/// empty dict.
NSArray<NSString*>* _Nullable getExecutableDEREntitlementKeys(NSString* path);
bool checkCodeSignature(const char* path);
