# Tinycast's declared preferences. Window frames, panel state, binary values (aiDefaultModel)
# and Quicklinks, which live in sqlite, are left to the app.
{ lib }:
let
  # Carbon modifier masks: Option, and Control+Option.
  option = 2048;
  controlOption = 6144;

  hotkeyJson =
    modifiers: keyCode:
    builtins.toJSON {
      combo._0 = {
        carbonKeyCode = keyCode;
        carbonModifiers = modifiers;
      };
    };

  app = bundleId: keyCode: { inherit bundleId keyCode; };
  # A list, not an attrset, because Tinycast shows bound apps in this order.
  appHotkeys = [
    (app "org.nixos.t3code-desktop" 38) # J
    (app "com.superlogical.rex" 40) # K
    (app "com.1password.1password" 35) # P
    (app "com.apple.finder" 3) # F
    (app "com.tinyspeck.slackmacgap" 1) # S
    (app "net.sourceforge.skim-app.skim" 37) # L
    (app "com.apple.mail" 46) # M
    (app "md.obsidian" 34) # I
    (app "dev.kdrag0n.MacVirt" 31) # O
    (app "com.apple.systempreferences" 43) # ,
    (app "com.hnc.Discord" 2) # D
    (app "company.thebrowser.dia" 14) # E
  ];

  windowHotkeys = {
    "bottom-half" = 38; # J
    "bottom-left-quarter" = 20; # 3
    "bottom-right-quarter" = 21; # 4
    "left-half" = 4; # H
    "maximize" = 8; # C
    "next-display" = 124; # Right arrow
    "previous-display" = 123; # Left arrow
    "right-half" = 37; # L
    "toggle-fullscreen" = 3; # F
    "top-half" = 40; # K
    "top-left-quarter" = 18; # 1
    "top-right-quarter" = 19; # 2
  };

  settings = {
    appearance = "system";
    appleShortcutsEnabled = false;
    autoJoinConfirms = true;
    boundCustomCommandIDs = [ ];
    boundCustomWindowSizeIDs = [ ];
    boundQuickActionIDs = [ ];
    boundWindowLayoutIDs = [ ];
    boundWindowRoomIDs = [ ];
    calculatorNumberStyle = "system";
    calendarIncludesTomorrow = true;
    calendarLauncherLimit = 5;
    calendarMenuBarDisplay = 0;
    calendarShowInLauncher = true;
    clipboardDefaultAction = "paste";
    clipboardDisabledApps = [
      "com.apple.keychainaccess"
      "com.apple.Passwords"
    ];
    clipboardEnabled = true;
    clipboardRetentionDays = 90;
    compactMode = false;
    customCommandsEnabled = false;
    customCommandsShowInLauncher = true;
    emojiGridColumns = 8;
    emojiSkinTone = "none";
    escapeKeyBehavior = "navigateBackOrClose";
    extensionsShowInLauncher = true;
    favoriteApps = [ ];
    fileSearchEnabled = true;
    # Added to Tinycast's built-in ignores, which stay: build outputs, stores and agent worktrees.
    fileSearchIgnorePatterns = [
      "~/.t3"
      "target"
      ".pnpm-store"
      ".direnv"
      "result"
    ];
    fileSearchScopes = [ "~" ];
    hiddenLauncherItems = [ ];
    hiddenLauncherKinds = [ ];
    hideCurrentEvent = -1;
    hyperKeyIncludesShift = true;
    hyperKeyPhysicalKey = "none";
    hyperKeyQuickPress = "none";
    interfaceSize = "standard";
    joinWindowMinutes = 5;
    launcherAliases = { };
    launcherSearchScopes = [
      "/Applications"
      "/Applications/Utilities"
      "/System/Applications"
      "/System/Applications/Utilities"
      "/System/Library/CoreServices/Applications"
      "/System/Volumes/Preboot/Cryptexes/App/System/Applications"
      "/System/Library/CoreServices/Finder.app"
      "~/Applications"
    ];
    menuBarEvents = 0;
    menuBarLinkedEventsOnly = true;
    menuSearchDisabledApps = [ ];
    menuSearchShowsAppleMenu = false;
    navigationEnabled = false;
    notesEnabled = false;
    notesRendersMarkdown = true;
    notesShowsFormattingBar = true;
    openOnCursorScreen = true;
    paletteDraggable = false;
    paletteTransparency = 0;
    popToRootTimeout = 90;
    quicklinkConfirmsBeforeDelete = true;
    quicklinkOpensNewWindow = false;
    quicklinkSelectionFallback = "ask";
    quicklinksEnabled = true;
    quicklinksShowInLauncher = true;
    showInMenuBar = false;
    snippetsShowInLauncher = true;
    supportReminders = true;
    windowLayoutsShowInLauncher = true;
    windowManagementCycleMode = "off";
    windowManagementEnabled = true;
    windowManagementGap = 0;
    windowManagementShowInLauncher = true;
  };

  hotkeys = {
    "hotkey.command:clipboard-history" = hotkeyJson option 8;
    "hotkey.togglePalette" = hotkeyJson option 49;
  }
  // builtins.listToAttrs (
    map (a: lib.nameValuePair "hotkey.app.${a.bundleId}" (hotkeyJson option a.keyCode)) appHotkeys
  )
  // lib.mapAttrs' (
    command: keyCode:
    lib.nameValuePair "hotkey.windowCommand.${command}" (hotkeyJson controlOption keyCode)
  ) windowHotkeys;
in
{
  preferences = settings // hotkeys // { boundAppBundleIDs = map (a: a.bundleId) appHotkeys; };

  # Keys of earlier declarations: CustomUserPreferences never deletes them.
  retiredKeys = [
    "hotkey.app.org.nixos.T3 Code (Beta)"
    "hotkey.app.com.mitchellh.ghostty"
    "hotkey.app.com.openai.codex"
  ];
}
