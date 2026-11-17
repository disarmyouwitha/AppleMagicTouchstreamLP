// Offline lifecycle tests: fake devices and native operations, no hardware opens.
#import "../../Framework/OpenMultitouchSupportXCF/OpenMTManagerV2.m"

@interface TestManager : OpenMTManagerV2
@property NSMutableArray<NSString *> *operations;
@property NSNumber *invalidID;
@property NSNumber *disconnectedID;
@property uintptr_t failStart;
@property uintptr_t failStop;
@property BOOL wrongOwner;
@property uintptr_t wrongOwnerDevice;
@property uintptr_t failFilteredStop;
@property NSMutableSet<NSNumber *> *filtering;
@property NSMutableSet<NSNumber *> *closingRegistryClients;
@property BOOL deferRegistryRemoval;
@property BOOL stuckRegistryClient;
@end
@implementation TestManager
- (NSArray *)collectAvailableDevices { return @[]; }
- (BOOL)isNativeDeviceAlive:(MTDeviceRef)device { return ![@((uintptr_t)device) isEqual:self.disconnectedID]; }
- (void)retireNativeDeviceID:(NSNumber *)deviceID {
    NSValue *key = [NSValue valueWithPointer:self.deviceRefsByNumericID[deviceID].pointerValue];
    free(self.callbackContextsByRef[key].pointerValue);
    [self.callbackContextsByRef removeObjectForKey:key];
    [self.deviceRefsByNumericID removeObjectForKey:deviceID];
    [self.filtering removeObject:deviceID];
}
- (NSString *)validatedNativeFilterLabelForDeviceID:(NSNumber *)deviceID {
    return [deviceID isEqual:self.invalidID] ? nil : deviceID.stringValue;
}
- (OSStatus)startNativeDevice:(MTDeviceRef)device mode:(MTRunMode)mode {
    uintptr_t number = (uintptr_t)device;
    [self.operations addObject:[NSString stringWithFormat:@"start:%lu:%x", number, mode]];
    if (mode && number == self.failStart) return -99;
    if (mode) [self.filtering addObject:@(number)];
    else if (!self.stuckRegistryClient) [self.closingRegistryClients removeObject:@(number)];
    return 0;
}
- (OSStatus)stopNativeDevice:(MTDeviceRef)device {
    uintptr_t number = (uintptr_t)device;
    [self.operations addObject:[NSString stringWithFormat:@"stop:%lu", number]];
    if (number == self.failStop || (number == self.failFilteredStop && [self.filtering containsObject:@(number)])) return -98;
    if (self.deferRegistryRemoval && [self.filtering containsObject:@(number)]) {
        [self.closingRegistryClients addObject:@(number)];
    }
    [self.filtering removeObject:@(number)];
    return 0;
}
- (int)nativeFilterClients:(MTDeviceRef)device own:(BOOL)own {
    return own && (self.wrongOwner || (uintptr_t)device == self.wrongOwnerDevice) ? 0 : ([self.filtering containsObject:@((uintptr_t)device)] || [self.closingRegistryClients containsObject:@((uintptr_t)device)]);
}
- (void)stopHandlingRawCallbacks {
    [self endNativeTakeover];
    [self clearActiveDeviceRefs];
}
// Fake retained references must never reach MTDeviceRelease on teardown.
- (void)clearActiveDeviceRefs {
    for (NSValue *value in self.callbackContextsByRef.allValues) free(value.pointerValue);
    [self.callbackContextsByRef removeAllObjects];
    [self.deviceRefsByNumericID removeAllObjects];
}
@end
static TestManager *makeManager(void) {
    TestManager *m = TestManager.new;
    m.operations = NSMutableArray.new;
    m.filtering = NSMutableSet.new;
    m.closingRegistryClients = NSMutableSet.new;
    for (uintptr_t number = 1; number <= 3; number++) {
        MTDeviceRef ref = (void *)number;
        MTDeviceV2CallbackContext *context = calloc(1, sizeof(*context));
        context->deviceID = number;
        atomic_init(&context->frames, number * 10);
        atomic_init(&context->contactFrames, number * 9);
        m.deviceRefsByNumericID[@(number)] = [NSValue valueWithPointer:ref];
        m.callbackContextsByRef[[NSValue valueWithPointer:ref]] = [NSValue valueWithPointer:context];
    }
    return m;
}
#define CHECK(...) do { if (!(__VA_ARGS__)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #__VA_ARGS__); exit(1); } } while (0)
extern void runHapticCacheTests(void);
int main(void) { @autoreleasepool {
    runHapticCacheTests();
    // Screenshot regression: the Lightning Bluetooth pad reports decimal 76/613.
    CHECK(nativeFilterModelIsSupported(@"Bluetooth", @76, @613));
    CHECK(nativeFilterModelIsSupported(@"Bluetooth", @0x004c, @0x0324));
    CHECK(nativeFilterModelIsSupported(@"USB", @0x05ac, @0x0265));
    CHECK(nativeFilterModelIsSupported(@"USB", @0x05ac, @0x0324));
    CHECK(!nativeFilterModelIsSupported(@"Bluetooth", @0x05ac, @0x0265));
    CHECK(!nativeFilterModelIsSupported(@"USB", @0x004c, @0x0265));
    CHECK(!nativeFilterModelIsSupported(@"SPI", @0x004c, @0x0265));
    CHECK(!nativeFilterModelIsSupported(@"Bluetooth", @0x004c, @0x030e));
    CHECK(!nativeFilterModelIsSupported(@"Bluetooth", @"76", @613));
    CHECK(!nativeFilterModelIsSupported(@"Bluetooth", @76, @"613"));
    CHECK(!nativeFilterModelIsSupported(@"Bluetooth", nil, @613));
    CHECK(!nativeFilterModelIsSupported(@"Bluetooth", @76, nil));
    CHECK(!nativeFilterModelIsSupported(@"Bluetooth", @76, @613.5));
    CHECK(!nativeFilterModelIsSupported(@"Bluetooth", @76, @0x100000265ULL));
    TestManager *ordinary = makeManager();
    ordinary.disconnectedID = @2;
    CHECK(![ordinary prepareNativeTakeoverDeviceID:@2]); // No replacement in fake inventory.
    CHECK(!ordinary.deviceRefsByNumericID[@2]); // Never reuse a detached ordinary ref.
    CHECK(ordinary.deviceRefsByNumericID[@1]);

    TestManager *lost = makeManager();
    CHECK([lost beginNativeTakeoverForDeviceIDs:@[@1, @2]]);
    lost.disconnectedID = @2; lost.failStop = 2;
    NSUInteger beforeDiscovery = lost.operations.count;
    [lost discoverAvailableDevices];
    CHECK(lost.operations.count == beforeDiscovery); // Discovery never restarts FLTR.
    CHECK([lost updateNativeTakeoverForDeviceIDs:@[@1]]);
    CHECK([lost.filterDeviceIDs isEqualToSet:[NSSet setWithObject:@1]]);
    CHECK(!lost.deviceRefsByNumericID[@2]);
    CHECK(![[lost.operations subarrayWithRange:NSMakeRange(beforeDiscovery,lost.operations.count-beforeDiscovery)] containsObject:@"stop:1"]);
    [lost endNativeTakeover];

    TestManager *m = makeManager();
    CHECK(![m beginNativeTakeoverForDeviceIDs:@[]]);
    CHECK(m.operations.count == 0);
    m.invalidID = @2;
    CHECK(![m beginNativeTakeoverForDeviceIDs:@[@1, @2]]);
    CHECK(m.operations.count == 0); // All selections validated before any stop.

    m = makeManager();
    CHECK([m beginNativeTakeoverForDeviceIDs:@[@1, @1, @2]]);
    CHECK(m.filtering.count == 2);
    CHECK(m.operations.count == 4); // Duplicate selector does not start twice.
    CHECK(![m beginNativeTakeoverForDeviceIDs:@[@1]]);
    CHECK(m.operations.count == 4);
    CHECK(![m setActiveDevices:@[]]);
    [m refreshAvailableDevices];
    CHECK(m.filtering.count == 2 && m.operations.count == 4);
    MTDeviceV2CallbackContext *first = m.callbackContextsByRef[[NSValue valueWithPointer:(void *)1]].pointerValue;
    MTDeviceV2CallbackContext *second = m.callbackContextsByRef[[NSValue valueWithPointer:(void *)2]].pointerValue;
    atomic_store(&first->frames, 7); atomic_store(&second->frames, 13);
    CHECK([[m nativeTakeoverStatus][@"frames"] unsignedLongLongValue] == 20);
    [m endNativeTakeover];
    CHECK([[m nativeTakeoverStatus][@"frames"] unsignedLongLongValue] == 20);
    CHECK(m.filtering.count == 0);
    CHECK(![[m nativeTakeoverStatus][@"active"] boolValue]);
    CHECK([m.operations containsObject:@"start:1:0"]);
    CHECK([m.operations containsObject:@"start:2:0"]);
    NSUInteger count = m.operations.count;
    [m endNativeTakeover];
    CHECK(m.operations.count == count); // Idempotent release.
    CHECK([m beginNativeTakeoverForDeviceIDs:@[@2]]); // Reuse after release.
    [m endNativeTakeover];

    m = makeManager(); m.failStart = 2;
    CHECK(![m beginNativeTakeoverForDeviceIDs:@[@1, @2]]);
    CHECK(m.filtering.count == 0);
    CHECK([m.operations containsObject:@"start:1:0"]);
    CHECK([m.operations containsObject:@"start:2:0"]); // Restore failed-start pad too.

    m = makeManager(); m.failStop = 2;
    CHECK(![m beginNativeTakeoverForDeviceIDs:@[@1, @2]]);
    CHECK(m.filtering.count == 0);
    CHECK([m.operations containsObject:@"start:1:0"]);
    CHECK(![m.operations containsObject:@"start:2:40000000"]);

    m = makeManager(); m.wrongOwner = YES;
    CHECK(![m beginNativeTakeoverForDeviceIDs:@[@1]]);
    CHECK(m.filtering.count == 0);
    CHECK([m.operations containsObject:@"start:1:0"]);

    m = makeManager();
    CHECK([m beginNativeTakeoverForDeviceIDs:@[@1, @2]]);
    m.failStop = 1;
    [m endNativeTakeover];
    CHECK(m.filtering.count == 1 && [m.filtering containsObject:@1]);
    CHECK([m.operations containsObject:@"start:2:0"]); // One failure cannot skip another pad.
    CHECK([[m nativeTakeoverStatus][@"active"] boolValue]);
    m.failStop = 0;
    [m endNativeTakeover];
    CHECK(m.filtering.count == 0);
    CHECK(![[m nativeTakeoverStatus][@"active"] boolValue]);
    // Differential transitions preserve retained device 1 without a stop/start.
    m = makeManager();
    CHECK([m beginNativeTakeoverForDeviceIDs:@[@1]]);
    [m.operations removeAllObjects];
    m.invalidID = @2;
    CHECK(![m updateNativeTakeoverForDeviceIDs:@[@1, @2]]);
    CHECK(m.operations.count == 0 && [m.filtering isEqualToSet:[NSSet setWithObject:@1]]);
    m.invalidID = nil;
    CHECK([m updateNativeTakeoverForDeviceIDs:@[@1, @2, @1]]);
    CHECK(![m.operations containsObject:@"stop:1"]);
    CHECK(![m.operations containsObject:@"start:1:40000000"]);
    CHECK(m.filtering.count == 2);
    [m.operations removeAllObjects];
    CHECK([m updateNativeTakeoverForDeviceIDs:@[@2]]);
    CHECK(![m.operations containsObject:@"stop:2"]);
    CHECK([m.operations containsObject:@"start:1:0"]);
    [m endNativeTakeover];

    // A failed addition does not interrupt the old selection, even a full swap.
    m = makeManager();
    CHECK([m beginNativeTakeoverForDeviceIDs:@[@1]]);
    [m.operations removeAllObjects];
    m.failStart = 2;
    CHECK(![m updateNativeTakeoverForDeviceIDs:@[@2]]);
    CHECK([m.filtering isEqualToSet:[NSSet setWithObject:@1]]);
    CHECK(![m.operations containsObject:@"stop:1"]);
    CHECK([m.operations containsObject:@"start:2:0"]);
    CHECK([[m nativeTakeoverStatus][@"message"] containsString:@"Previous ownership restored"]);
    m.failStart = 0;
    CHECK([m updateNativeTakeoverForDeviceIDs:@[@2]]);
    [m endNativeTakeover];

    // Failed removal rolls back additions, retaining the original failed-stop ref.
    m = makeManager();
    CHECK([m beginNativeTakeoverForDeviceIDs:@[@1]]);
    m.failStop = 1;
    CHECK(![m updateNativeTakeoverForDeviceIDs:@[@2]]);
    CHECK([m.filtering isEqualToSet:[NSSet setWithObject:@1]]);
    CHECK(![m.filterDeviceIDs containsObject:@2]);
    m.failStop = 0;
    [m endNativeTakeover];

    // If a later removal fails, successfully removed old pads are reacquired.
    m = makeManager();
    CHECK([m beginNativeTakeoverForDeviceIDs:@[@1, @2]]);
    m.failStop = 2;
    CHECK(![m updateNativeTakeoverForDeviceIDs:@[@3]]);
    CHECK([m.filtering isEqualToSet:[NSSet setWithArray:@[@1, @2]]]);
    m.failStop = 0;
    [m endNativeTakeover];

    // Failed addition cleanup stays tracked and reports incomplete recovery.
    m = makeManager();
    CHECK([m beginNativeTakeoverForDeviceIDs:@[@1]]);
    m.wrongOwnerDevice = 3;
    m.failFilteredStop = 3;
    CHECK(![m updateNativeTakeoverForDeviceIDs:@[@1, @3]]);
    CHECK([m.filterDeviceIDs containsObject:@3]);
    CHECK([[m nativeTakeoverStatus][@"message"] containsString:@"Recovery incomplete"]);
    m.wrongOwnerDevice = 0;
    m.failFilteredStop = 0;
    [m endNativeTakeover];
    CHECK(m.filtering.count == 0);
    // Real IOServiceClose teardown can stay published until ordinary restart.
    // A removed pad's stale registry client must not make a valid change fail.
    m = makeManager(); m.deferRegistryRemoval = YES;
    CHECK([m beginNativeTakeoverForDeviceIDs:@[@1, @2]]);
    [m.operations removeAllObjects];
    CHECK([m updateNativeTakeoverForDeviceIDs:@[@2, @3]]);
    CHECK([m.filtering isEqualToSet:[NSSet setWithArray:@[@2, @3]]]);
    CHECK(![m.operations containsObject:@"stop:2"]);
    CHECK([m updateNativeTakeoverForDeviceIDs:@[@2]]); // select None on one side
    CHECK([m.filtering isEqualToSet:[NSSet setWithObject:@2]]);
    CHECK([m updateNativeTakeoverForDeviceIDs:@[]]); // select None on both sides
    CHECK(m.filtering.count == 0 && m.closingRegistryClients.count == 0);

    // A genuinely persistent owned client is still reported as a failed release.
    m = makeManager(); m.deferRegistryRemoval = YES; m.stuckRegistryClient = YES;
    CHECK([m beginNativeTakeoverForDeviceIDs:@[@1]]);
    CHECK(![m updateNativeTakeoverForDeviceIDs:@[]]);
    CHECK([[m nativeTakeoverStatus][@"message"] containsString:@"Recovery incomplete"]);
    m.stuckRegistryClient = NO;
    [m.closingRegistryClients removeAllObjects];
    [m endNativeTakeover];
    puts("Native takeover offline lifecycle checks passed.");
} return 0; }
