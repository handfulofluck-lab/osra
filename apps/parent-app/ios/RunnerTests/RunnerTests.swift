import Flutter
import UIKit
import XCTest

@testable import Runner

class RunnerTests: XCTestCase {

  // Mutant: remove the hasPresentedViewController (or isBeingDismissed) term
  // from sharePresentationBlocked and the busy/dismissing cases below fail.
  func testSharePresenterFreeControl() {
    XCTAssertFalse(AppDelegate.sharePresentationBlocked(
      isBeingPresented: false,
      isBeingDismissed: false,
      hasPresentedViewController: false,
      hasActiveWindow: true))
  }

  func testSharePresenterBusyAndDismissingCases() {
    XCTAssertTrue(AppDelegate.sharePresentationBlocked(
      isBeingPresented: false,
      isBeingDismissed: false,
      hasPresentedViewController: true,
      hasActiveWindow: true), "already presenting a sheet")
    XCTAssertTrue(AppDelegate.sharePresentationBlocked(
      isBeingPresented: false,
      isBeingDismissed: true,
      hasPresentedViewController: false,
      hasActiveWindow: true), "dismissing previous presentation")
    XCTAssertTrue(AppDelegate.sharePresentationBlocked(
      isBeingPresented: true,
      isBeingDismissed: false,
      hasPresentedViewController: false,
      hasActiveWindow: true), "presenting transition in flight")
    XCTAssertTrue(AppDelegate.sharePresentationBlocked(
      isBeingPresented: false,
      isBeingDismissed: false,
      hasPresentedViewController: false,
      hasActiveWindow: false), "no active window for calling Flutter view")
  }
}
