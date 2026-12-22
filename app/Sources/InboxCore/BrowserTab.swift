import Foundation

// A link that always opens in the same browser tab, as a web page's named target does (window.open(url, "github")).
// A Mac app cannot name a browser tab, so Chrome is asked by AppleScript: the tab it gave last time (its id, kept by
// the app) loads the link and comes to the front; gone, a new tab is made and its id kept for next time.
public enum BrowserTab {
  // The AppleScript for Chrome. It returns the id of the tab the link is in.
  public static func script(url: String, tabId: String?) -> String {
    let u = quoted(url), known = quoted(tabId ?? "")
    return """
    tell application "Google Chrome"
      set found to missing value
      repeat with w in windows
        set i to 0
        repeat with t in tabs of w
          set i to i + 1
          if (id of t as text) is \(known) then
            set URL of t to \(u)
            set active tab index of w to i
            set index of w to 1
            set found to t
            exit repeat
          end if
        end repeat
        if found is not missing value then exit repeat
      end repeat
      if found is missing value then
        if (count of windows) is 0 then make new window
        tell window 1 to set found to make new tab with properties {URL:\(u)}
      end if
      activate
      return id of found as text
    end tell
    """
  }

  // An AppleScript string literal: quotes and backslashes escaped, so a link can never end the string early.
  public static func quoted(_ s: String) -> String {
    "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
  }
}
