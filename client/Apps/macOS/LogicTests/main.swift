// Standalone harness for the macOS desktop shell pure logic (`MacDesktopLogic.swift`).
// Compiled + run by `scripts/gates/g7_macos_desktop.py` with plain `swiftc` (no Xcode
// test target needed, so it does not touch `client/project.yml`):
//
//   xcrun swiftc -o /tmp/mac-logic-tests \
//     client/Apps/Shared/MacDesktopLogic.swift client/Apps/macOS/LogicTests/main.swift
//   /tmp/mac-logic-tests
//
// This file lives outside `Apps/Shared` on purpose: it must not be compiled into the
// iOS/macOS app targets.
import Foundation

let failures = MacLogicSelfCheck.run()
if failures.isEmpty {
    print("MAC DESKTOP LOGIC OK")
    exit(0)
}
for failure in failures {
    print("FAIL: \(failure)")
}
exit(1)
