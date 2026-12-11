# T3 Code writes these files from its UI, so activation merges only the chosen keys
# into them instead of linking them (ADR-0046). A managed key changed in the UI returns
# to this value at the next switch; every other key stays as the UI left it.
{
  pkgs,
  lib,
  enableT3Service,
  ...
}:
let
  mergeSettings = pkgs.writeShellScript "merge_t3_settings" ''
    export JQ_BIN=${lib.getExe pkgs.jq}
    ${builtins.readFile ../../scripts/t3/merge_settings.sh}
  '';
  # Deep merge: nested objects such as storageCleanup keep their unmanaged keys.
  mergeObject = "(. // {}) * $managed";
  # Exactly the managed rules for their commands: drop the others so a key rebound in the UI
  # returns. Rules for any other command stay as the UI left them.
  replaceManagedRules = ''
    ($managed | map(.command)) as $commands
      | [(. // [])[] | select(.command as $command | $commands | index($command) | not)] + $managed
  '';

  keybindings = [
    {
      key = "ctrl+c";
      command = "thread.stop";
      when = "turnRunning && !terminalFocus";
    }
    {
      key = "mod+alt+m";
      command = "rightPanel.toggleMaximized";
      when = "rightPanelOpen";
    }
  ];
  # The desktop app's own settings, read when its window opens.
  clientSettings = {
    notificationMode = "notifications-and-sound";
    inAppNotificationsEnabled = true;
    confirmThreadUnpin = true;
    confirmThreadArchive = true;
    confirmThreadDelete = true;
    confirmQuit = "double-click";
    language = "ja";
    threadDetailsItems = {
      openIn = false;
      scripts = false;
      servers = false;
      automations = false;
      usage = true;
      context = true;
    };
    fontFamilyCode = "JetBrains Mono";
    mathRenderingEnabled = true;
    composerRichTextEnabled = false;
    diffLayout = "split";
    browserAutoShowFloatingPreview = false;
  };
  # The server's settings, applied to every thread it runs; it reloads the file on change.
  serverSettings = {
    enableAgentBrowserAccess = false;
    defaultAutoPull = true;
    defaultModelSelection = {
      instanceId = "antigravity";
      model = "gemini-4-neon";
      options = [
        {
          id = "thought_level";
          value = "medium";
        }
      ];
    };
    # T3 selects the fallback only when its provider is enabled, installed and authenticated,
    # so it cannot point at Codex once Codex is disabled below. Claude stays enabled because
    # agent-config sets disableBypassPermissionsMode, which caps it at `auto` even when a
    # thread starts in full-access.
    fallbackModelSelection = {
      instanceId = "claudeAgent";
      model = "claude-sonnet-5-5";
      options = [
        {
          id = "effort";
          value = "medium";
        }
      ];
    };
    # Pi lanes start in full-access: Pi itself runs inside the outer `srt` sandbox and its
    # inner hooks, so unrestricted tool calls here do not escape them. Codex must not start
    # that way, because full-access maps to its dangerFullAccess mode and drops its Seatbelt
    # sandbox, so the two settings are paired: disabling Codex is what makes the full-access
    # default safe. mergeObject deep-merges providerInstances, so the other keys T3 wrote
    # for Codex (driver, displayName, usageAccess) stay as the UI left them.
    defaultRuntimeMode = "full-access";
    providerInstances.codex.enabled = false;
    snoozeLimitedThreads = true;
    autoResumeLimitedThreads = true;
    addProjectBaseDirectory = "~/ghq";
    ghqCloneLayout = true;
    removeAgentCreditsOnMerge = true;
    pullRequestMergeMethod = "squash";
    storageCleanup = {
      worktreeOnMerge = true;
      worktreeOnDelete = true;
    };
  };
  # The launchd server owns ~/.t3 only while the desktop app runs as a client (ADR-0045).
  desktopSettings.localEnvironmentEnabled = false;

  # A file the merge cannot parse stays unchanged and does not stop the rest of the switch.
  merge = file: filter: value: ''
    run ${mergeSettings} "$t3Userdata/${file}" ${lib.escapeShellArg filter} ${lib.escapeShellArg (builtins.toJSON value)} \
      || echo "t3: left ${file} unchanged (could not merge the managed settings)" >&2
  '';
in
{
  home.activation.t3Settings = lib.hm.dag.entryAfter [ "writeBoundary" ] (
    lib.concatStrings (
      [
        ''
          t3Userdata="$HOME/.t3/userdata"
        ''
        (merge "keybindings.json" replaceManagedRules keybindings)
        (merge "client-settings.json" mergeObject clientSettings)
      ]
      ++ lib.optionals enableT3Service [
        (merge "settings.json" mergeObject serverSettings)
        (merge "desktop-settings.json" mergeObject desktopSettings)
      ]
    )
  );
}
