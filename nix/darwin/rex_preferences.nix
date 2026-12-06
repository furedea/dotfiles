# Rex's declared preferences. Window frames, panel state, onboarding and update state,
# sync servers, sessions, sidebar width and prompt flags are left to the app. Custom themes
# are binary, and Workspace.darkThemeID names a host-local custom theme in them, so both stay
# unmanaged.
{
  preferences = {
    SUAutomaticallyUpdate = true;
    SUEnableAutomaticChecks = true;
    "Workspace.activityGrouping" = "priority";
    "Workspace.activityGroupingResetToPriority" = true;
    "Workspace.appearance" = "system";
    "Workspace.inactivePaneFadeMode" = "both";
    "Workspace.launchKeyboardLayoutID" = "com.apple.keylayout.US";
    "Workspace.lightThemeID" = "merino-light";
    "Workspace.sidebarPosition" = "left";
    "Workspace.sidebarShowsActivity" = false;
    "Workspace.tabIconTintMode" = "off";
    "Workspace.tabStyle" = "vertical";
    "Workspace.terminalFallbackFontNames" = [ "Hiragino Sans" ];
    "Workspace.terminalFontName" = "JetBrains Mono";
    "Workspace.usesStandardInactiveWindowPaneStyles" = true;
    "rex.developer-mode-enabled" = true;
    "rex.server.automatic-restart-enabled" = true;
    "rex.server.block-plugin-reload-enabled" = false;
    "rex.server.run-mode" = "bundled";
    "rex.server.tailnet-enabled" = true;
    "rex.server.web-client-origin-patterns" = [ "https://rex.superlogical.com" ];
  };
}
