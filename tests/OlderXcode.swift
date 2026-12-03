// Not part of the apps: tests/test_mac_sources.sh and CI's iPhone build compile it with them.
// Xcode 26.6 and later take a Substring in a localized string ("\(parts[1])" in String(localized:) or Text);
// earlier ones stop with "'appendInterpolation' requires that 'Substring' inherit from 'NSObject'". These win
// over the SDK's own and make each such place a warning, which the tests look for.
import SwiftUI

extension String.LocalizationValue.StringInterpolation {
    @available(*, deprecated, message: "older Xcode can't put a Substring into a localized string: wrap it in String()")
    mutating func appendInterpolation(_ s: Substring) { appendInterpolation(String(s)) }
}

extension LocalizedStringKey.StringInterpolation {
    @available(*, deprecated, message: "older Xcode can't put a Substring into a localized string: wrap it in String()")
    mutating func appendInterpolation(_ s: Substring) { appendInterpolation(String(s)) }
}
