{
  pkgs,
  config,
  lib,
  enableT3Service,
  username,
  ...
}:
let
  # The tap repository is `jundot/omlx`, not the conventional
  # `jundot/homebrew-omlx`, so the clone target cannot be inferred.
  omlxTap = "jundot/omlx";
  omlxTapUrl = "https://github.com/${omlxTap}";
  omlxFormula = "${omlxTap}/omlx";

  t3Telemetry = import ../t3_telemetry.nix;
  t3Policy = t3Telemetry.policyJson pkgs;
  # Telemetry endpoints of apps: PostHog cloud ingestion (embedded in Homerow),
  # the Nani favicon proxy f.kiok.jp, which receives the origin of viewed pages, and the
  # Herdr app's daily usage report.
  appTelemetryHosts = [
    "us.i.posthog.com"
    "us-assets.i.posthog.com"
    "eu.i.posthog.com"
    "eu-assets.i.posthog.com"
    "app.posthog.com"
    "f.kiok.jp"
    "telemetry.herdr.dev"
  ];
  updateHostsBlock = pkgs.writeShellScript "update_hosts_block" ''
    export TOOLS_PATH=${lib.makeBinPath [ pkgs.coreutils ]}
    ${builtins.readFile ../../scripts/t3/update_hosts_block.sh}
  '';

  # Tinycast stores each hotkey as a JSON string; Carbon modifier 2048 is Option and 6144 is Control+Option.
  tinycastHotkeyJson =
    modifiers: keyCode:
    builtins.toJSON {
      combo._0 = {
        carbonKeyCode = keyCode;
        carbonModifiers = modifiers;
      };
    };
  tinycastRetiredT3BundleId = "org.nixos.T3 Code (Beta)";
  # A list, not an attrset, because Tinycast lists bound apps in this order.
  tinycastAppHotkeys = [
    {
      bundleId = "org.nixos.t3code-desktop";
      keyCode = 38; # J
    }
    {
      bundleId = "com.mitchellh.ghostty";
      keyCode = 40; # K
    }
    {
      bundleId = "com.1password.1password";
      keyCode = 35; # P
    }
    {
      bundleId = "com.openai.codex";
      keyCode = 32; # U
    }
    {
      bundleId = "com.apple.finder";
      keyCode = 3; # F
    }
    {
      bundleId = "com.tinyspeck.slackmacgap";
      keyCode = 1; # S
    }
    {
      bundleId = "net.sourceforge.skim-app.skim";
      keyCode = 37; # L
    }
    {
      bundleId = "com.apple.mail";
      keyCode = 46; # M
    }
    {
      bundleId = "md.obsidian";
      keyCode = 34; # I
    }
    {
      bundleId = "dev.kdrag0n.MacVirt";
      keyCode = 31; # O
    }
    {
      bundleId = "com.apple.systempreferences";
      keyCode = 43; # ,
    }
    {
      bundleId = "com.hnc.Discord";
      keyCode = 2; # D
    }
    {
      bundleId = "company.thebrowser.dia";
      keyCode = 14; # E
    }
  ];
  tinycastWindowHotkeys = {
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

  # Homebrew refuses to load items from third-party taps until they are
  # trusted. `brew bundle --cleanup` replaces the whole trust store with
  # entries derived from Brewfile `trusted:` options, so this file only
  # needs to cover the install phase that runs before the replace; the
  # extraConfig `tap` lines below repopulate the store afterwards.
  # Whole-tap trust is required because `brew uninstall` strips item-level
  # entries via Trust.untrust!. Homebrew records the clone URL spelling for
  # taps with a custom clone target, so declare both.
  homebrewTrustFile = pkgs.writeText "homebrew-trust.json" (
    builtins.toJSON {
      trustedtaps = [
        omlxTap
        omlxTapUrl
      ];
    }
  );
in
{
  environment.systemPackages = [ pkgs.vim ];

  environment.variables = {
    # Tools that ship no CA bundle of their own (uv-managed Python, for one)
    # read this, the store filtered below, instead; requests reads only its own
    # variable and otherwise uses each venv's certifi.
    SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
    REQUESTS_CA_BUNDLE = "/etc/ssl/certs/ca-certificates.crt";
  };

  # eMudhra intermediates under these roots have recoverable private keys
  # (https://emudhra.we-have-a-problem.com/); drop once nixpkgs' cacert
  # distrusts them. nixpkgs' cacert 3.131.1 already removed "emSign ECC Root CA - G3",
  # and listing a root the store no longer has fails the bundle build.
  security.pki = {
    caCertificateBlacklist = [
      "Comodo AAA Services root"
    ];
    # The default ca-bundle.crt keeps blacklisted roots as OpenSSL TRUSTED
    # CERTIFICATE blocks marked as rejected, which clients that ignore the mark
    # trust anyway; this bundle leaves them out.
    certificateFiles = lib.mkForce [
      "${
        pkgs.cacert.override { blacklist = config.security.pki.caCertificateBlacklist; }
      }/etc/ssl/certs/ca-no-trust-rules-bundle.crt"
    ];
  };

  programs.zsh = {
    enableBashCompletion = false;
    enableGlobalCompInit = false;
    promptInit = "";
  };

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    extra-substituters = [ "https://cache.numtide.com" ];
    extra-trusted-public-keys = [
      "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
    ];
  };
  nix.gc = {
    automatic = true;
    interval = [
      {
        Weekday = 7;
        Hour = 3;
        Minute = 15;
      }
    ];
    options = "--delete-older-than 30d";
  };

  security.pam.services.sudo_local.touchIdAuth = true;

  system = {
    configurationRevision = null;
    stateVersion = 6;
    primaryUser = username;
  };

  nixpkgs.hostPlatform = "aarch64-darwin";

  # Required for home-manager to resolve home directory.
  users.users.${username}.home = "/Users/${username}";

  time.timeZone = "Asia/Tokyo";

  # ──────────────────────────────────────────────────────
  # macOS system defaults
  # ──────────────────────────────────────────────────────
  system.defaults = {
    # ────────── Keyboard ──────────
    NSGlobalDomain = {
      KeyRepeat = 2; # fastest
      InitialKeyRepeat = 15; # fastest
      "com.apple.keyboard.fnState" = true; # F1-F12 as standard function keys

      # ────────── Text input ──────────
      NSAutomaticCapitalizationEnabled = false;
      NSAutomaticSpellingCorrectionEnabled = false;
      NSAutomaticQuoteSubstitutionEnabled = false;
      NSAutomaticDashSubstitutionEnabled = false;
      NSAutomaticPeriodSubstitutionEnabled = false;

      # ────────── Appearance ──────────
      AppleInterfaceStyle = "Dark";
      AppleShowAllExtensions = true;
      AppleShowScrollBars = "Always";

      # ────────── Trackpad cursor speed ──────────
      "com.apple.trackpad.scaling" = 3.0;
    };

    # ────────── Finder ──────────
    finder = {
      AppleShowAllFiles = true;
      ShowPathbar = true;
      ShowStatusBar = true;
      FXPreferredViewStyle = "clmv"; # column view
      FXEnableExtensionChangeWarning = false;
      ShowExternalHardDrivesOnDesktop = true;
      ShowHardDrivesOnDesktop = false;
      ShowMountedServersOnDesktop = true;
      ShowRemovableMediaOnDesktop = true;
      _FXSortFoldersFirst = true;
      QuitMenuItem = true;
    };

    # ────────── Dock ──────────
    dock = {
      autohide = true;
      orientation = "bottom";
      tilesize = 128;
      magnification = false;
      largesize = 16;
      show-recents = false;
      minimize-to-application = true;
      mineffect = "scale";
      launchanim = true;
      expose-group-apps = true;
      mru-spaces = true;
      show-process-indicators = true;
      showMissionControlGestureEnabled = true;
      showAppExposeGestureEnabled = false;
      showDesktopGestureEnabled = false;
      showLaunchpadGestureEnabled = false;

      # ────────── Hot corners ──────────
      # 4=Desktop, 12=Notification Center, 13=Lock Screen, 14=Quick Note
      wvous-tl-corner = 4;
      wvous-tr-corner = 12;
      wvous-bl-corner = 13;
      wvous-br-corner = 14;

      # ────────── Dock persistent apps (in order) ──────────
      # Finder is always pinned to the left by macOS; no need to specify it here
      persistent-apps = [
        { app = "/Applications/Tinycast.app"; }
        {
          app = "${config.users.users.${username}.home}/Applications/Home Manager Apps/T3 Code (Beta).app";
        }
        { app = "/Applications/Ghostty.app"; }
        { app = "/Applications/Dia.app"; }
        { app = "/Applications/Obsidian.app"; }
        { app = "/Applications/OrbStack.app"; }
        { app = "/Applications/Slack.app"; }
        { app = "/System/Applications/System Settings.app"; }
        { app = "/Applications/Nani.app"; }
      ];
    };

    # ────────── Screenshot ──────────
    screencapture.location = "~/Pictures";
    screencapture.target = "file";

    # ────────── Stage Manager ──────────
    WindowManager = {
      GloballyEnabled = false;
      AutoHide = true;
      HideDesktop = false;
      StageManagerHideWidgets = false;
      StandardHideWidgets = false;
    };

    # ────────── Trackpad gestures ──────────
    trackpad = {
      Clicking = true; # tap to click
      TrackpadRightClick = true; # two-finger right click
      TrackpadMomentumScroll = true;
      TrackpadPinch = true;
      TrackpadRotate = true;
      ActuateDetents = true;
      FirstClickThreshold = 0; # light click
      SecondClickThreshold = 0;
      ForceSuppressed = false; # Force Click enabled
      TrackpadFourFingerHorizSwipeGesture = 2;
      TrackpadFourFingerVertSwipeGesture = 2;
      TrackpadThreeFingerHorizSwipeGesture = 2;
      TrackpadThreeFingerVertSwipeGesture = 2;
      TrackpadTwoFingerFromRightEdgeSwipeGesture = 3;
    };

    # ────────── Lock screen ──────────
    screensaver.askForPassword = true;
    screensaver.askForPasswordDelay = 0; # require password immediately after sleep

    # ────────── Menu bar clock ──────────
    # Preserve current format: "Sun Mar 15 16:40:41"
    menuExtraClock = {
      Show24Hour = true;
      ShowSeconds = true;
      ShowDate = 1;
      ShowDayOfWeek = true;
    };

    # ────────── Custom preferences (not covered by native options) ──────────
    CustomUserPreferences = {
      "NSGlobalDomain" = {
        # Mouse cursor speed (fastest)
        "com.apple.mouse.scaling" = 3;
        # Save new documents locally instead of iCloud by default
        "NSDocumentSaveNewDocumentsToCloud" = false;
      };
      # Spotlight: disable all categories (using Tinycast instead)
      "com.apple.Spotlight" = {
        "orderedItems" = [ ];
      };
      # Prevent .DS_Store file creation on network shares and USB drives
      "com.apple.desktopservices" = {
        "DSDontWriteNetworkStores" = true;
        "DSDontWriteUSBStores" = true;
      };
      # Hot corner modifier keys (0 = no modifier key required)
      "com.apple.dock" = {
        "wvous-tl-modifier" = 0;
        "wvous-tr-modifier" = 0;
        "wvous-bl-modifier" = 0;
        "wvous-br-modifier" = 0;
      };
      # Microsoft Office: minimum diagnostic data and no optional connected
      # experiences. ConnectedOfficeExperiencesPreference stays untouched:
      # disabling it breaks OneDrive and co-authoring.
      "com.microsoft.office" = {
        "DiagnosticDataTypePreference" = "ZeroDiagnosticData";
        "OfficeExperiencesAnalyzingContentPreference" = false;
        "OfficeExperiencesDownloadingContentPreference" = false;
        "OptionalConnectedExperiencesPreference" = false;
      };
      # Tinycast: launcher with per-app hotkeys. Window frames, panel state, binary values
      # (aiDefaultModel) and Quicklinks (kept in sqlite) are left to the app.
      "com.abueammar.tinycast" = {
        "appearance" = "system";
        "appleShortcutsEnabled" = false;
        "autoJoinConfirms" = true;
        "boundAppBundleIDs" = map (app: app.bundleId) tinycastAppHotkeys;
        "boundCustomCommandIDs" = [ ];
        "boundCustomWindowSizeIDs" = [ ];
        "boundQuickActionIDs" = [ ];
        "boundWindowLayoutIDs" = [ ];
        "boundWindowRoomIDs" = [ ];
        "calculatorNumberStyle" = "system";
        "calendarIncludesTomorrow" = true;
        "calendarLauncherLimit" = 5;
        "calendarMenuBarDisplay" = 0;
        "calendarShowInLauncher" = true;
        "clipboardDefaultAction" = "paste";
        "clipboardDisabledApps" = [
          "com.apple.keychainaccess"
          "com.apple.Passwords"
        ];
        "clipboardEnabled" = true;
        "clipboardRetentionDays" = 90;
        "compactMode" = false;
        "customCommandsEnabled" = false;
        "customCommandsShowInLauncher" = true;
        "emojiGridColumns" = 8;
        "emojiSkinTone" = "none";
        "escapeKeyBehavior" = "navigateBackOrClose";
        "extensionsShowInLauncher" = true;
        "favoriteApps" = [ ];
        "fileSearchEnabled" = true;
        "fileSearchIgnorePatterns" = [ ];
        "fileSearchScopes" = [ "~" ];
        "hiddenLauncherItems" = [ ];
        "hiddenLauncherKinds" = [ ];
        "hideCurrentEvent" = -1;
        "hotkey.command:clipboard-history" = tinycastHotkeyJson 2048 8;
        "hotkey.togglePalette" = tinycastHotkeyJson 2048 49;
        "hyperKeyIncludesShift" = true;
        "hyperKeyPhysicalKey" = "none";
        "hyperKeyQuickPress" = "none";
        "interfaceSize" = "standard";
        "joinWindowMinutes" = 5;
        "launcherAliases" = { };
        "launcherSearchScopes" = [
          "/Applications"
          "/Applications/Utilities"
          "/System/Applications"
          "/System/Applications/Utilities"
          "/System/Library/CoreServices/Applications"
          "/System/Volumes/Preboot/Cryptexes/App/System/Applications"
          "/System/Library/CoreServices/Finder.app"
          "~/Applications"
        ];
        "menuBarEvents" = 0;
        "menuBarLinkedEventsOnly" = true;
        "menuSearchDisabledApps" = [ ];
        "menuSearchShowsAppleMenu" = false;
        "navigationEnabled" = false;
        "notesEnabled" = false;
        "notesRendersMarkdown" = true;
        "notesShowsFormattingBar" = true;
        "openOnCursorScreen" = true;
        "paletteDraggable" = false;
        "paletteTransparency" = 0;
        "popToRootTimeout" = 90;
        "quicklinkConfirmsBeforeDelete" = true;
        "quicklinkOpensNewWindow" = false;
        "quicklinkSelectionFallback" = "ask";
        "quicklinksEnabled" = true;
        "quicklinksShowInLauncher" = true;
        "showInMenuBar" = false;
        "snippetsShowInLauncher" = true;
        "supportReminders" = true;
        "windowLayoutsShowInLauncher" = true;
        "windowManagementCycleMode" = "off";
        "windowManagementEnabled" = true;
        "windowManagementGap" = 0;
        "windowManagementShowInLauncher" = true;
      }
      // builtins.listToAttrs (
        map (app: {
          name = "hotkey.app.${app.bundleId}";
          value = tinycastHotkeyJson 2048 app.keyCode;
        }) tinycastAppHotkeys
      )
      // lib.mapAttrs' (
        command: keyCode:
        lib.nameValuePair "hotkey.windowCommand.${command}" (tinycastHotkeyJson 6144 keyCode)
      ) tinycastWindowHotkeys;
      # Homerow: keyboard-driven macOS navigation
      "com.superultra.Homerow" = {
        "launch-at-login" = true;
        "scroll-shortcut" = "⌃⌘J";
        "non-search-shortcut" = "⌃⌘F";
        "scroll-px-per-ms" = 1;
        "theme-id" = "original";
        "auto-switch-input-source-id" = "com.google.inputmethod.Japanese.Roman";
        "use-search-predicate" = true;
        "dash-speed-multiplier" = 0.5;
        "map-arrow-keys-to-scroll" = false;
      };
    };
  };

  # ──────────────────────────────────────────────────────
  # Activation scripts (run on every darwin-rebuild switch)
  # ──────────────────────────────────────────────────────

  # Back up Apple-provided /etc files before nix-darwin's hash check.
  # nix-darwin refuses to overwrite /etc/bashrc, /etc/zshrc, /etc/zshenv,
  # /etc/zprofile unless the SHA256 matches a known Apple default, and the
  # hash list lags behind macOS point releases — aborting the first
  # darwin-rebuild on a fresh Mac with "Unexpected files in /etc". Moving
  # non-symlink copies aside lets nix-darwin install its symlinks cleanly.
  system.activationScripts.preActivation.text = ''
    for f in /etc/bashrc /etc/zshrc /etc/zshenv /etc/zprofile; do
      if [ -e "$f" ] && [ ! -L "$f" ] && [ ! -e "$f.before-nix-darwin" ]; then
        mv "$f" "$f.before-nix-darwin"
      fi
    done

    # Homebrew Bundle runs without XDG_CONFIG_HOME, while interactive shells
    # may set it. Keep both trust stores identical and available before Bundle.
    user="${config.system.primaryUser}"
    user_home="/Users/$user"
    for trust_dir in "$user_home/.homebrew" "$user_home/.config/homebrew"; do
      install -d -m 700 -o "$user" -g staff "$trust_dir"
      install -m 600 -o "$user" -g staff \
        ${homebrewTrustFile} "$trust_dir/trust.json"
    done
  '';

  system.activationScripts.postActivation.text = ''
    # Stop Apple Music (rcd) from auto-launching
    launchctl unload -w /System/Library/LaunchAgents/com.apple.rcd.plist 2>/dev/null || true

    # Disable Spotlight keyboard shortcut (using Tinycast instead)
    # Must run as the primary user, not root
    user="${config.system.primaryUser}"
    userHome="/Users/$user"
    /usr/libexec/PlistBuddy \
      -c "Set :AppleSymbolicHotKeys:64:enabled false" \
      "$userHome/Library/Preferences/com.apple.symbolichotkeys.plist" 2>/dev/null || \
    /usr/libexec/PlistBuddy \
      -c "Add :AppleSymbolicHotKeys:64:enabled bool false" \
      "$userHome/Library/Preferences/com.apple.symbolichotkeys.plist" 2>/dev/null || true

    # CustomUserPreferences never deletes keys, so drop the hotkey of T3 Code's retired bundle ID.
    launchctl asuser "$(id -u -- "$user")" sudo --user="$user" -- \
      defaults delete com.abueammar.tinycast "hotkey.app.${tinycastRetiredT3BundleId}" 2>/dev/null || true

    # Disable automatic macOS updates (system-level, written to /Library/Preferences/)
    defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates -bool false
    defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticDownload -bool false
    defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticCheckEnabled -bool false

    # Display sleep: never (both battery and charger)
    pmset -b displaysleep 0
    pmset -c displaysleep 0
    ${lib.optionalString enableT3Service ''
      # System sleep: never on the charger, so the T3 server stays reachable (ADR-0045)
      pmset -c sleep 0
    ''}

    # T3 Code telemetry: a managed policy and blocked hosts (ADR-0048). A failure here must not
    # stop the activation, so each step only reports.
    /usr/bin/install -d -o root -g wheel -m 0755 "${t3Telemetry.policyDirectory}" \
      && /usr/bin/install -o root -g wheel -m 0644 ${t3Policy} "${t3Telemetry.policyFile}" \
      || echo "t3-telemetry: could not write ${t3Telemetry.policyFile}" >&2
    hostsBefore="$(/usr/bin/cksum < /etc/hosts)"
    ${updateHostsBlock} /etc/hosts ${lib.escapeShellArgs t3Telemetry.blockedHosts} \
      || echo "t3-telemetry: left /etc/hosts unchanged" >&2
    # Second block, so the T3 block and this one can each change without touching the other.
    HOSTS_BLOCK_NAME=app-telemetry-block ${updateHostsBlock} /etc/hosts ${lib.escapeShellArgs appTelemetryHosts} \
      || echo "app-telemetry: left /etc/hosts unchanged" >&2
    # A cached answer for a blocked host would outlive the new block.
    if [ "$(/usr/bin/cksum < /etc/hosts)" != "$hostsBefore" ]; then
      /usr/bin/dscacheutil -flushcache || true
      /usr/bin/killall -HUP mDNSResponder || true
    fi
    # NOTE: com.apple.universalaccess (reduceMotion, reduceTransparency) cannot be
    # written programmatically due to macOS TCC restrictions. Set manually in:
    # System Settings > Accessibility > Display
  '';

  nix-homebrew = {
    enable = true;
    enableZshIntegration = false;
    user = username;
    autoMigrate = true;
  };

  homebrew = {
    enable = true;
    onActivation = {
      autoUpdate = true;
      upgrade = true;
      cleanup = "uninstall";
      extraFlags = [ "--force" ];
      # brew bundle runs under sudo and does not inherit the user's shell environment.
      extraEnv.HOMEBREW_NO_ANALYTICS = "1";
    };

    taps = [
      {
        name = omlxTap;
        clone_target = omlxTapUrl;
      }
    ];

    # Local MLX inference server. Nixpkgs builds mlx with MLX_BUILD_METAL=false
    # because the Metal shader compiler is not open source, so a Nix-managed
    # build would run on CPU only.
    brews = [ omlxFormula ];

    casks = [
      "1password"
      "blender"
      "chatgpt"
      "claude"
      "deepl"
      "discord"
      "font-jetbrains-mono"
      "ghostty"
      "google-chrome"
      "herdr-app"
      "homerow"
      "karabiner-elements"
      "mactex"
      "microsoft-excel"
      "microsoft-powerpoint"
      "microsoft-word"
      "nani"
      "obsidian"
      "orbstack"
      "skim"
      "slack"
      "steam"
      "tailscale-app"
      "thebrowsercompany-dia"
      "tinycast"
      "zed"
    ];

    # `brew bundle --cleanup` calls Trust.replace! with entries derived from
    # Brewfile `trusted:` options; without these lines it rewrites trust.json
    # as an empty store (unlinked), and its internal `brew cleanup` then dies
    # refusing to load these third-party items.
    extraConfig = ''
      tap "${omlxTap}", "${omlxTapUrl}", trusted: true
    '';
  };
}
