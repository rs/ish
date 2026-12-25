//
//  UITests.m
//  UITests
//
//  Created by Theodore Dubois on 11/13/20.
//

#import <XCTest/XCTest.h>

@interface UITests : XCTestCase
@end

@implementation UITests

- (void)setUp {
    self.continueAfterFailure = NO;
}

- (void)flickDown:(XCUIElement *)key {
    XCUICoordinate *start = [key coordinateWithNormalizedOffset:CGVectorMake(.5, .25)];
    XCUICoordinate *end = [key coordinateWithNormalizedOffset:CGVectorMake(.5, 1.2)];
    [start pressForDuration:.1 thenDragToCoordinate:end withVelocity:XCUIGestureVelocitySlow thenHoldForDuration:.1];
}

- (void)testTerminalAccessory {
    XCUIApplication *app = [XCUIApplication new];
    // Check exactly what a program on the guest PTY receives. Run in raw
    // mode so Ctrl-C, line discipline, and the interactive shell don't
    // consume or rewrite the keystrokes under test.
    app.launchArguments = @[@"-Skip Startup Message", @"1",
        @"-Init Command", (@"(\"/bin/sh\", \"-c\", \"echo Ready; stty raw -echo; "
        "dd bs=1 count=19 2>/dev/null | od -An -v -tx1 | tr -d '[:space:]'; sleep 30\")")];
    [app launch];
    XCUIElementQuery *lines = app.webViews.staticTexts;
    XCTAssert([lines[@"Ready"] waitForExistenceWithTimeout:15]);
    XCUIElementQuery *keys = app.keys;
    XCTAssert([keys[@"Escape"] waitForExistenceWithTimeout:5]);
    [keys[@"Escape"] tap];
    [keys[@"Tab"] tap];
    [keys[@"Control"] tap];
    [keys[@"c"] tap];
    [keys[@"c"] tap]; // One-shot Control has cleared.
    [keys[@"Alt"] tap];
    [keys[@"b"] tap];
    [keys[@"@"] tap];
    [self flickDown:keys[@"@"]];
    [keys[@"Command"] tap];
    [keys[@"F1"] tap];
    [keys[@"Command"] tap];
    [self flickDown:keys[@"F1"]]; // F7
    [[keys[@"Arrow keys"] coordinateWithNormalizedOffset:CGVectorMake(.1, .5)] tap];

    // Escape, Tab, ^C, c, Meta-b, @, #, F1, F7 and Left.
    NSString *expected = @"1b0903631b6240231b4f501b5b31387e1b5b44";
    NSPredicate *contains = [NSPredicate predicateWithFormat:@"label CONTAINS %@", expected];
    XCTAssert([[lines matchingPredicate:contains].firstMatch waitForExistenceWithTimeout:5]);
    [app terminate];
}

@end
