#import "detector.h"

static NSString *const kOpen =
    @"AppleUserUSBHostHIDDevice:0x10000000a open by IOHIDLibUserClient:0xb (0x1)";
static NSString *const kClose =
    @"AppleUserUSBHostHIDDevice:0x10000000a close by IOHIDLibUserClient:0xb (0x1)";
static NSString *const kStart = @"IOHIDLibUserClient:0xb startQueue";
static NSString *const kStop = @"IOHIDLibUserClient:0xb stopQueue";
static NSString *const kHeartbeat = @"Time extension received";
static NSString *const kResponse = @"received ... dwLength: 20 ...";

static TouchDetector *NewDetector(void) {
  return [[TouchDetector alloc] initWithFIDOCheck:^BOOL(uint64_t deviceID) {
    return deviceID == 0x10000000a;
  }];
}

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

static void TestFiltering(void) {
  TouchDetector *d = NewDetector();
  [d updateWithMessage:kStart atTime:0];
  [d updateWithMessage:@"AppleUserUSBHostHIDDevice:0x1 open by IOHIDLibUserClient:0xb (0x1)"
                atTime:1];
  [d updateWithMessage:kStart atTime:2];
  [d updateWithMessage:@"AppleUSBTopCaseHIDDriver:0x10000000a open by IOHIDLibUserClient:0xb (0x1)"
                atTime:3];
  [d updateWithMessage:kStart atTime:4];
  CHECK(d.nextDeadline == DBL_MAX);
  CHECK([d updateWithMessage:nil atTime:5] == TouchEventNone);

  [d updateWithMessage:kOpen atTime:6];
  [d updateWithMessage:@"IOHIDLibUserClient:0xb startQueueExtra" atTime:7];
  [d updateWithMessage:@"IOHIDLibUserClient:0xc startQueue" atTime:8];
  CHECK(d.nextDeadline == DBL_MAX);
}

static void TestExclusiveFIDO(void) {
  TouchDetector *d = NewDetector();
  CHECK([d updateWithMessage:kOpen atTime:0] == TouchEventNone);
  CHECK([d updateWithMessage:kStart atTime:1] == TouchEventNone);
  CHECK(d.nextDeadline == 2);
  CHECK([d updateWithMessage:kStop atTime:1.9] == TouchEventNone);
  CHECK(d.nextDeadline == DBL_MAX);
  CHECK([d updateWithMessage:nil atTime:2] == TouchEventNone);

  CHECK([d updateWithMessage:kStart atTime:3] == TouchEventNone);
  CHECK([d updateWithMessage:kStart atTime:3.9] == TouchEventNone);
  CHECK([d updateWithMessage:nil atTime:4] == TouchEventPrompt);
  CHECK([d updateWithMessage:kResponse atTime:5] == TouchEventNone);
  CHECK([d updateWithMessage:kStop atTime:6] == TouchEventDismiss);
  CHECK([d updateWithMessage:kStop atTime:7] == TouchEventNone);
  [d updateWithMessage:kStart atTime:8];
  CHECK([d updateWithMessage:nil atTime:9] == TouchEventPrompt);
  CHECK([d updateWithMessage:kClose atTime:10] == TouchEventDismiss);
  [d updateWithMessage:kStart atTime:11];
  CHECK(d.nextDeadline == DBL_MAX);
}

static void TestMissingStop(void) {
  TouchDetector *d = NewDetector();
  [d updateWithMessage:kOpen atTime:0];
  [d updateWithMessage:kStart atTime:1];
  CHECK([d updateWithMessage:nil atTime:2] == TouchEventPrompt);
  CHECK(d.nextDeadline == 121);
  CHECK([d updateWithMessage:nil atTime:121] == TouchEventDismiss);
  CHECK(d.nextDeadline == DBL_MAX);
}

static void TestMultipleClients(void) {
  TouchDetector *d = NewDetector();
  [d updateWithMessage:kOpen atTime:0];
  [d updateWithMessage:@"AppleUserUSBHostHIDDevice:0x10000000a open by IOHIDLibUserClient:0xc (0x1)"
                atTime:0];
  [d updateWithMessage:kStart atTime:1];
  [d updateWithMessage:@"IOHIDLibUserClient:0xc startQueue" atTime:1.8];
  CHECK([d updateWithMessage:kClose atTime:1.9] == TouchEventNone);
  CHECK([d updateWithMessage:nil atTime:2] == TouchEventNone);
  CHECK([d updateWithMessage:nil atTime:2.8] == TouchEventPrompt);
  [d updateWithMessage:kOpen atTime:3];
  [d updateWithMessage:kStart atTime:3];
  CHECK([d updateWithMessage:nil atTime:4] == TouchEventNone);
  CHECK([d updateWithMessage:kClose atTime:5] == TouchEventNone);
  CHECK([d updateWithMessage:@"IOHIDLibUserClient:0xc stopQueue" atTime:6] ==
        TouchEventDismiss);
}

static void TestOverlappingCardAndFIDO(void) {
  TouchDetector *d = NewDetector();
  [d updateWithMessage:kOpen atTime:0];
  [d updateWithMessage:kStart atTime:0];
  CHECK([d updateWithMessage:kHeartbeat atTime:0.5] == TouchEventPrompt);
  CHECK([d updateWithMessage:nil atTime:1] == TouchEventNone);
  CHECK([d updateWithMessage:kResponse atTime:2] == TouchEventNone);
  CHECK([d updateWithMessage:kStop atTime:3] == TouchEventDismiss);

  [d updateWithMessage:kStart atTime:4];
  CHECK([d updateWithMessage:nil atTime:5] == TouchEventPrompt);
  CHECK([d updateWithMessage:kHeartbeat atTime:6] == TouchEventNone);
  CHECK([d updateWithMessage:kClose atTime:7] == TouchEventNone);
  CHECK([d updateWithMessage:kResponse atTime:8] == TouchEventConfirm);
}

static TouchEvent Report(TouchDetector *d, double now, uintptr_t device,
                         uint8_t channel, uint8_t command, uint8_t status) {
  uint8_t frame[64] = {0, 0, 0, channel, command, 0, 1, status};
  return [d updateWithReport:frame length:sizeof(frame) device:device atTime:now];
}

static void TestBrowser(void) {
  TouchDetector *d = NewDetector();
  // Shared queues, including our own, must never produce fallback prompts.
  [d updateWithMessage:@"AppleUserUSBHostHIDDevice:0x10000000a open by IOHIDLibUserClient:0xb (0x0)"
                atTime:0];
  [d updateWithMessage:kStart atTime:0];
  CHECK(d.nextDeadline == DBL_MAX);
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
  CHECK([d updateWithMessage:kStop atTime:41] == TouchEventNone);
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

int main(void) {
  @autoreleasepool {
    TestCard();
    TestFiltering();
    TestExclusiveFIDO();
    TestMissingStop();
    TestMultipleClients();
    TestOverlappingCardAndFIDO();
    TestBrowser();
    TestFIDOOutcomes();
    TestReportFiltering();
    TestConcurrentWaits();
    puts("Detector tests passed");
  }
  return 0;
}
