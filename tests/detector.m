#import "detector.h"

static NSString *const kHeartbeat = @"Time extension received";
static NSString *const kResponse = @"received ... dwLength: 20 ...";

static TouchDetector *NewDetector(void) { return [[TouchDetector alloc] init]; }

#define CHECK(condition)                                                       \
  do {                                                                         \
    if (!(condition)) {                                                        \
      fprintf(stderr, "%s:%d: %s failed\n", __func__, __LINE__, #condition);   \
      exit(1);                                                                 \
    }                                                                          \
  } while (0)

static void TestCard(void) {
  TouchDetector *d = NewDetector();
  CHECK([d updateWithMessage:kResponse atTime:0] == TouchEventNone);
  CHECK([d updateWithMessage:kHeartbeat atTime:1] == TouchEventPrompt);
  CHECK([d updateWithMessage:kHeartbeat atTime:2] == TouchEventNone);
  CHECK([d updateWithMessage:nil atTime:3.2] == TouchEventNone);
  CHECK([d updateWithMessage:kResponse atTime:4] == TouchEventConfirm);
  CHECK(d.nextDeadline == DBL_MAX);

  CHECK([d updateWithMessage:kHeartbeat atTime:5] == TouchEventPrompt);
  CHECK([d updateWithMessage:@"received ... dwLength: 2 ..." atTime:6] ==
        TouchEventTimeout);
  CHECK([d updateWithMessage:kHeartbeat atTime:7] == TouchEventPrompt);
  CHECK([d updateWithMessage:@"Reached 'Receive message' timeout" atTime:8] ==
        TouchEventTimeout);
  CHECK([d updateWithMessage:kHeartbeat atTime:9] == TouchEventPrompt);
  CHECK(d.nextDeadline == 11.2);
  CHECK([d updateWithMessage:nil atTime:d.nextDeadline] == TouchEventDismiss);
  CHECK([d updateWithMessage:kResponse atTime:12] == TouchEventNone);
}

static void TestExclusiveFIDO(void) {
  TouchDetector *d = NewDetector();
  CHECK([d updateDevice:1 seized:NO atTime:0] == TouchEventNone);
  CHECK([d updateDevice:1 seized:YES atTime:1] == TouchEventNone);
  CHECK(d.nextDeadline == 2);
  CHECK([d updateDevice:1 seized:NO atTime:1.9] == TouchEventNone);
  CHECK(d.nextDeadline == DBL_MAX);
  CHECK([d updateWithMessage:nil atTime:2] == TouchEventNone);

  CHECK([d updateDevice:1 seized:YES atTime:3] == TouchEventNone);
  CHECK([d updateDevice:1 seized:YES atTime:3.9] == TouchEventNone);
  CHECK([d updateWithMessage:nil atTime:4] == TouchEventPrompt);
  CHECK([d updateWithMessage:kResponse atTime:5] == TouchEventNone);
  CHECK([d updateDevice:1 seized:NO atTime:6] == TouchEventDismiss);
  CHECK([d updateDevice:1 seized:NO atTime:7] == TouchEventNone);

  CHECK([d updateDevice:1 seized:YES atTime:8] == TouchEventNone);
  CHECK([d updateWithMessage:nil atTime:9] == TouchEventPrompt);
  CHECK([d removeDevice:1 atTime:10] == TouchEventDismiss);
  CHECK(d.nextDeadline == DBL_MAX);
}

static void TestMissingClose(void) {
  TouchDetector *d = NewDetector();
  [d updateDevice:1 seized:YES atTime:1];
  CHECK([d updateWithMessage:nil atTime:2] == TouchEventPrompt);
  CHECK(d.nextDeadline == 121);
  CHECK([d updateWithMessage:nil atTime:121] == TouchEventDismiss);
  CHECK(d.nextDeadline == DBL_MAX);
  CHECK([d updateDevice:1 seized:NO atTime:122] == TouchEventNone);
}

static void TestMultipleSeizedDevices(void) {
  TouchDetector *d = NewDetector();
  [d updateDevice:1 seized:YES atTime:1];
  [d updateDevice:2 seized:YES atTime:1.8];
  CHECK([d updateDevice:1 seized:NO atTime:1.9] == TouchEventNone);
  CHECK([d updateWithMessage:nil atTime:2] == TouchEventNone);
  CHECK([d updateWithMessage:nil atTime:2.8] == TouchEventPrompt);
  [d updateDevice:1 seized:YES atTime:3];
  CHECK([d updateWithMessage:nil atTime:4] == TouchEventNone);
  CHECK([d updateDevice:1 seized:NO atTime:5] == TouchEventNone);
  CHECK([d updateDevice:2 seized:NO atTime:6] == TouchEventDismiss);
}

static void TestOverlappingCardAndFIDO(void) {
  TouchDetector *d = NewDetector();
  [d updateDevice:1 seized:YES atTime:0];
  CHECK([d updateWithMessage:kHeartbeat atTime:0.5] == TouchEventPrompt);
  CHECK([d updateWithMessage:nil atTime:1] == TouchEventNone);
  CHECK([d updateWithMessage:kResponse atTime:2] == TouchEventNone);
  CHECK([d updateDevice:1 seized:NO atTime:3] == TouchEventDismiss);

  [d updateDevice:1 seized:YES atTime:4];
  CHECK([d updateWithMessage:nil atTime:5] == TouchEventPrompt);
  CHECK([d updateWithMessage:kHeartbeat atTime:6] == TouchEventNone);
  CHECK([d updateDevice:1 seized:NO atTime:7] == TouchEventNone);
  CHECK([d updateWithMessage:kResponse atTime:8] == TouchEventConfirm);
}

static TouchEvent Report(TouchDetector *d, double now, uintptr_t device,
                         uint8_t channel, uint8_t command, uint8_t status) {
  uint8_t frame[64] = {0, 0, 0, channel, command, 0, 1, status};
  return [d updateWithReport:frame length:sizeof(frame) device:device atTime:now];
}

static void TestBrowser(void) {
  TouchDetector *d = NewDetector();
  // Chrome sends a successful preflight before requesting user presence.
  CHECK(Report(d, 0.01, 1, 7, 0x90, 0x00) == TouchEventNone);
  CHECK(Report(d, 0.02, 1, 7, 0xbb, 0x01) == TouchEventNone);
  CHECK(Report(d, 0.10, 1, 7, 0xbb, 0x02) == TouchEventPrompt);
  CHECK(Report(d, 1.90, 1, 7, 0xbb, 0x02) == TouchEventNone);
  CHECK(Report(d, 3.80, 1, 7, 0xbb, 0x01) == TouchEventNone);
  // Only the first frame of a multi-packet success is needed.
  uint8_t success[64] = {0, 0, 0, 7, 0x90, 1, 0, 0};
  CHECK([d updateWithReport:success length:64 device:1 atTime:4] ==
        TouchEventConfirm);
  CHECK(d.nextDeadline == DBL_MAX);

  // The timeout response arrives before Chrome closes the queue.
  for (int i = 0; i < 300; ++i) {
    CHECK(Report(d, 5 + i * 0.095, 1, 8, 0xbb, 0x02) ==
          (i == 0 ? TouchEventPrompt : TouchEventNone));
  }
  CHECK(Report(d, 33.54, 1, 8, 0x90, 0x27) == TouchEventTimeout);
  CHECK(d.nextDeadline == DBL_MAX);
}

static void TestFIDOOutcomes(void) {
  TouchDetector *d = NewDetector();
  CHECK(Report(d, 0, 1, 1, 0xbb, 2) == TouchEventPrompt);
  CHECK(Report(d, 1, 1, 1, 0x90, 0x2d) == TouchEventDismiss);
  CHECK(Report(d, 2, 1, 1, 0xbb, 2) == TouchEventPrompt);
  CHECK(Report(d, 3, 1, 1, 0x90, 0x2f) == TouchEventTimeout);
  CHECK(Report(d, 4, 1, 1, 0xbb, 2) == TouchEventPrompt);
  CHECK(Report(d, 5, 1, 1, 0x90, 0x3a) == TouchEventTimeout);
  CHECK(Report(d, 6, 1, 1, 0xbb, 2) == TouchEventPrompt);
  CHECK(Report(d, 7, 1, 1, 0xbf, 1) == TouchEventDismiss);
  CHECK(Report(d, 8, 1, 1, 0xbb, 2) == TouchEventPrompt);
  CHECK([d updateWithMessage:nil atTime:d.nextDeadline] == TouchEventDismiss);
  CHECK(Report(d, 11, 1, 1, 0x90, 0) == TouchEventNone);
}

static void TestReportFiltering(void) {
  TouchDetector *d = NewDetector();
  uint8_t frame[64] = {0, 0, 0, 1, 0xbb, 0, 1, 2};
  CHECK([d updateWithReport:frame length:7 device:1 atTime:0] == TouchEventNone);
  frame[6] = 2;
  CHECK([d updateWithReport:frame length:64 device:1 atTime:0] == TouchEventNone);
  CHECK(Report(d, 0, 1, 0, 0xbb, 2) == TouchEventNone);
  CHECK(Report(d, 0, 1, 1, 0xbb, 2) == TouchEventPrompt);
  CHECK(Report(d, 1, 1, 1, 0x10, 0) == TouchEventNone); // Continuation
  CHECK(Report(d, 1, 2, 1, 0x90, 0) == TouchEventNone); // Different key
  CHECK(Report(d, 1, 1, 2, 0x90, 0) == TouchEventNone); // Different channel
  CHECK(Report(d, 1, 1, 1, 0x90, 0) == TouchEventConfirm);
}

static void TestConcurrentWaits(void) {
  TouchDetector *d = NewDetector();
  CHECK(Report(d, 0, 1, 1, 0xbb, 2) == TouchEventPrompt);
  CHECK(Report(d, 0, 2, 1, 0xbb, 2) == TouchEventNone);
  CHECK([d removeDevice:1 atTime:1] == TouchEventNone);
  CHECK([d removeDevice:2 atTime:1] == TouchEventDismiss);
  CHECK(d.nextDeadline == DBL_MAX);
  CHECK([d updateWithMessage:kHeartbeat atTime:2] == TouchEventPrompt);
  CHECK(Report(d, 2, 1, 1, 0xbb, 2) == TouchEventNone);
  CHECK([d updateWithMessage:kResponse atTime:3] == TouchEventNone);
  CHECK(Report(d, 3, 1, 1, 0x90, 0) == TouchEventConfirm);
}

static TouchEvent InitChannel(TouchDetector *d, double now, uintptr_t device,
                              uint8_t channel) {
  uint8_t frame[64] = {0xff, 0xff, 0xff, 0xff, 0x86, 0, 17};
  frame[18] = channel;
  return [d updateWithReport:frame length:sizeof(frame) device:device atTime:now];
}

static void TestDummyTouchAfterNoCredentials(void) {
  TouchDetector *d = NewDetector();
  // Failed silent preflight (CTAP2_ERR_NO_CREDENTIALS) suppresses the dummy
  // GetTouch keepalives that Chromium sends immediately afterward.
  CHECK(Report(d, 0.01, 1, 7, 0x90, 0x00) == TouchEventNone);
  CHECK(Report(d, 0.02, 1, 7, 0x90, 0x2e) == TouchEventNone);
  CHECK(Report(d, 0.05, 1, 7, 0xbb, 0x02) == TouchEventNone);
  CHECK(Report(d, 0.15, 1, 7, 0xbb, 0x02) == TouchEventNone);
  CHECK(d.nextDeadline == DBL_MAX);
  // Cancel clears the suppressed state for future requests on the channel.
  CHECK(Report(d, 0.25, 1, 7, 0x90, 0x2d) == TouchEventNone);
  CHECK(Report(d, 0.30, 1, 7, 0xbb, 0x02) == TouchEventPrompt);
  CHECK(Report(d, 0.40, 1, 7, 0x90, 0x00) == TouchEventConfirm);

  // A successful preflight after an earlier miss restores normal prompting.
  CHECK(Report(d, 1.00, 1, 8, 0x90, 0x2e) == TouchEventNone);
  CHECK(Report(d, 1.01, 1, 8, 0x90, 0x00) == TouchEventNone);
  CHECK(Report(d, 1.02, 1, 8, 0xbb, 0x02) == TouchEventPrompt);
  CHECK(Report(d, 1.10, 1, 8, 0x90, 0x00) == TouchEventConfirm);

  // CTAPHID_INIT reusing a channel, CTAPHID_ERROR, and device removal all clear
  // the suppressed channel state.
  CHECK(Report(d, 2.00, 1, 9, 0x90, 0x2e) == TouchEventNone);
  CHECK(InitChannel(d, 2.01, 1, 9) == TouchEventNone);
  CHECK(Report(d, 2.02, 1, 9, 0xbb, 0x02) == TouchEventPrompt);
  CHECK(Report(d, 2.03, 1, 9, 0x90, 0x2d) == TouchEventDismiss);

  CHECK(Report(d, 3.00, 1, 9, 0x90, 0x2e) == TouchEventNone);
  CHECK(Report(d, 3.01, 1, 9, 0xbf, 0x01) == TouchEventNone);
  CHECK(Report(d, 3.02, 1, 9, 0xbb, 0x02) == TouchEventPrompt);
  CHECK(Report(d, 3.03, 1, 9, 0x90, 0x2d) == TouchEventDismiss);

  CHECK(Report(d, 4.00, 1, 9, 0x90, 0x2e) == TouchEventNone);
  CHECK([d removeDevice:1 atTime:4.01] == TouchEventNone);
  CHECK(Report(d, 4.02, 1, 9, 0xbb, 0x02) == TouchEventPrompt);
  CHECK(Report(d, 4.03, 1, 9, 0x90, 0x2d) == TouchEventDismiss);

  // Suppressed state expires after the stale window if a client disappears
  // without sending another CBOR response.
  CHECK(Report(d, 5.00, 1, 10, 0x90, 0x2e) == TouchEventNone);
  CHECK(Report(d, 125.00, 1, 10, 0xbb, 0x02) == TouchEventPrompt);
  CHECK(Report(d, 125.10, 1, 10, 0x90, 0x00) == TouchEventConfirm);
}

int main(void) {
  @autoreleasepool {
    TestCard();
    TestExclusiveFIDO();
    TestMissingClose();
    TestMultipleSeizedDevices();
    TestOverlappingCardAndFIDO();
    TestBrowser();
    TestFIDOOutcomes();
    TestReportFiltering();
    TestConcurrentWaits();
    TestDummyTouchAfterNoCredentials();
    puts("Detector tests passed");
  }
  return 0;
}
