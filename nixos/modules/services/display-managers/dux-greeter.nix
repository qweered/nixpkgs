{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    types
    mkEnableOption
    mkOption
    mkIf
    mkDefault
    literalExpression
    getExe
    makeBinPath
    optionalString
    escapeShellArgs
    ;

  cfg = config.services.displayManager.dux-greeter;
  cfgShell = config.programs.dux-shell;
  cfgAutoLogin = config.services.displayManager.autoLogin;
  sessionData = config.services.displayManager.sessionData;

  cacheDir = "/var/lib/dms-greeter";

  # Compositors are not all declared in the same place: miracle-wm lives under
  # `programs.wayland` and has no package option of its own.
  compositorOptionPaths = {
    hyprland = [
      "programs"
      "hyprland"
    ];
    labwc = [
      "programs"
      "labwc"
    ];
    mango = [
      "programs"
      "mango"
    ];
    # `mangowc` is the pre-rename name of mango and is kept as an alias.
    mangowc = [
      "programs"
      "mango"
    ];
    miracle-wm = [
      "programs"
      "wayland"
      "miracle-wm"
    ];
    niri = [
      "programs"
      "niri"
    ];
    sway = [
      "programs"
      "sway"
    ];
  };

  # `mangowc` is the pre-rename name of mango and is only accepted as an alias.
  selectableCompositors = builtins.filter (name: name != "mangowc") (
    lib.attrNames compositorOptionPaths
  );

  # The compositor a session runs, e.g. "hyprland" for "hyprland-uwsm".
  compositorFromSession =
    session:
    if session == null then
      null
    else
      lib.findFirst (
        name: name == session || lib.hasPrefix "${name}-" session
      ) null selectableCompositors;

  enabledCompositors = builtins.filter (
    name: lib.attrByPath (compositorOptionPaths.${name} ++ [ "enable" ]) false config
  ) selectableCompositors;

  # An explicit choice wins, then the compositor of the default session, then a
  # uniquely enabled compositor.
  detectedCompositor =
    let
      fromSession = compositorFromSession (sessionData.autologinSession or null);
    in
    if fromSession != null then
      fromSession
    else if lib.length enabledCompositors == 1 then
      builtins.head enabledCompositors
    else
      null;

  # The last fallback only exists to keep evaluation going; the assertion below
  # reports the actual problem.
  compositorName =
    if cfg.compositor.name != null then
      cfg.compositor.name
    else if detectedCompositor != null then
      detectedCompositor
    else
      builtins.head selectableCompositors;

  compositorOptionPath = compositorOptionPaths.${compositorName};
  compositorEnableOption = compositorOptionPath ++ [ "enable" ];

  # `mangowc` is a deprecated alias, but the greeter knows both names.
  compositorCommand = if compositorName == "mangowc" then "mango" else compositorName;

  compositorPkg =
    if cfg.compositor.package != null then
      cfg.compositor.package
    else if compositorName == "miracle-wm" then
      pkgs.miracle-wm
    else
      lib.attrByPath (compositorOptionPath ++ [ "package" ]) null config;

  greeterScript = pkgs.writeShellScriptBin "dms-greeter-start" ''
    export PATH=$PATH:${
      makeBinPath (
        [
          cfg.quickshell.package
          compositorPkg
          pkgs.glib # provides gdbus, used by the fprintd hardware probe and portal reads
        ]
        ++ cfg.extraPackages
      )
    }
    ${
      escapeShellArgs (
        [
          "${cfg.package}/bin/dms-greeter"
          "--cache-dir"
          cacheDir
          "--command"
          compositorCommand
        ]
        ++ lib.optionals (cfg.compositor.customConfig != "") [
          "-C"
          "${pkgs.writeText "dmsgreeter-compositor-config" cfg.compositor.customConfig}"
        ]
        ++ lib.optionals cfg.logs.save [ "--debug" ]
      )
    } ${optionalString cfg.logs.save "> ${cfg.logs.path} 2>&1"}
  '';

  autoLoginCommand =
    pkgs.runCommand "dms-greeter-autologin-command"
      {
        nativeBuildInputs = [
          pkgs.gnugrep
          pkgs.coreutils
        ];
      }
      ''
        set -euo pipefail

        session="${sessionData.autologinSession}"
        desktops="${sessionData.desktops}"

        for sessionFile in \
          "$desktops/share/wayland-sessions/$session.desktop" \
          "$desktops/share/xsessions/$session.desktop"
        do
          if [ -f "$sessionFile" ]; then
            command="$(grep -m1 '^Exec=' "$sessionFile" | cut -d= -f2- || true)"

            if [ -n "$command" ]; then
              printf '%s\n' "$command" > "$out"
              exit 0
            fi
          fi
        done

        echo "dms-greeter autologin: could not resolve Exec for session '$session'" >&2
        exit 1
      '';

  jq = getExe pkgs.jq;

  # Files copied from `configHome`. Later sources win, so the current `dms`
  # paths take precedence over the legacy `DankMaterialShell` ones. The greeter
  # reads `colors.json`, while DMS writes `dms-colors.json`.
  configHomeFiles = [
    {
      dest = "settings.json";
      sources = [
        ".config/DankMaterialShell/settings.json"
        ".config/dms/settings.json"
      ];
    }
    {
      dest = "session.json";
      sources = [
        ".local/state/DankMaterialShell/session.json"
        ".local/state/dms/session.json"
      ];
    }
    {
      dest = "colors.json";
      sources = [
        ".cache/DankMaterialShell/dms-colors.json"
        ".cache/dms/dms-colors.json"
      ];
    }
  ];

  # `configFiles` are copied under their own name, then the files from
  # `configHome` are copied after them so that the latter take precedence.
  configFilesToCopy =
    lib.map (source: {
      inherit source;
      dest = ".";
    }) cfg.configFiles
    ++ lib.optionals (cfg.configHome != null) (
      lib.concatMap (
        { dest, sources }:
        lib.map (source: {
          inherit dest;
          source = "${cfg.configHome}/${source}";
        }) sources
      ) configHomeFiles
    );
in
{
  imports = [
    (lib.mkRenamedOptionModule
      [ "services" "displayManager" "dms-greeter" ]
      [ "services" "displayManager" "dux-greeter" ]
    )
  ];

  options.services.displayManager.dux-greeter = {
    enable = mkEnableOption "Dux Greeter";

    package = lib.mkPackageOption pkgs "dux-greeter" { };

    compositor = {
      name = mkOption {
        type = types.nullOr (types.enum (lib.attrNames compositorOptionPaths));
        default = null;
        example = "niri";
        description = ''
          The Wayland compositor to run the greeter in.

          When left as `null`, the compositor is taken from
          {option}`services.displayManager.defaultSession`, falling back to the
          only enabled compositor module. Set this explicitly if the compositor
          cannot be detected automatically.

          The selected compositor must be enabled via its corresponding
          `programs.<compositor>.enable` option, unless
          {option}`services.displayManager.dux-greeter.compositor.package` is set.

          Supported compositors:
          - niri: A scrollable-tiling Wayland compositor
          - hyprland: A dynamic tiling Wayland compositor
          - sway: An i3-compatible Wayland compositor
          - mango: A dwm-inspired Wayland compositor with modern config options and multiple layouts
          - miracle-wm: A keyboard-driven Wayland compositor with smooth animations and extensibility
          - labwc: Lightweight stacking Wayland compositor inspired by Openbox

          `mangowc` is accepted as a deprecated alias for `mango`.
        '';
      };

      package = mkOption {
        type = types.nullOr types.package;
        default = null;
        example = literalExpression "pkgs.hyprland";
        description = ''
          Package that provides the compositor binary.

          Defaults to the package option of the enabled compositor module, or
          `pkgs.miracle-wm` for miracle-wm, which has no package option.

          Setting this also skips the check that the compositor module is
          enabled, which is useful when the compositor is installed without
          `programs.<compositor>.enable`.
        '';
      };

      customConfig = mkOption {
        type = types.lines;
        default = "";
        example = ''
          # Niri example
          input {
              keyboard {
                  xkb {
                      layout "us"
                  }
              }
          }
        '';
        description = ''
          Custom compositor configuration to use for the greeter session.

          This configuration is written to a file and passed to the compositor
          when launching the greeter. The format and available options depend
          on the selected compositor.

          Leave empty to use the system's default compositor configuration.
        '';
      };
    };

    configFiles = mkOption {
      type = types.listOf types.path;
      default = [ ];
      example = literalExpression ''
        [
          "/home/user/.config/dms/settings.json"
          "/home/user/.local/state/dms/session.json"
        ]
      '';
      description = ''
        List of Dux Shell configuration files to copy into the greeter
        data directory at `/var/lib/dms-greeter`.

        This is useful for preserving user preferences like wallpapers, themes,
        and other settings in the greeter screen.

        ::: {.tip}
        Use {option}`configHome` instead if your configuration files are in
        standard XDG locations.
        :::
      '';
    };

    configHome = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "/home/alice";
      description = ''
        Path to a user's home directory from which to copy Dux Shell
        configuration files.

        When set, the following files will be automatically copied to the greeter:
        - `~/.config/dms/settings.json`
        - `~/.local/state/dms/session.json`
        - `~/.cache/dms/dms-colors.json`

        Legacy files from the deprecated `DankMaterialShell` directories are
        also copied, with files from the current `dms` directories taking precedence.

        If your configuration files are in non-standard locations, use the
        {option}`configFiles` option instead.
      '';
    };

    quickshell = {
      package = mkOption {
        type = types.package;
        default = if cfgShell.enable then cfgShell.quickshell.package else pkgs.quickshell;
        defaultText = literalExpression ''
          if config.programs.dux-shell.enable
          then config.programs.dux-shell.quickshell.package
          else pkgs.quickshell;
        '';
        description = ''
          The Quickshell package to use for the greeter.

          Defaults to the quickshell package from `programs.dux-shell` if it is enabled,
          otherwise defaults to `pkgs.quickshell`.
        '';
      };
    };

    extraPackages = mkOption {
      type = types.listOf types.package;
      default = [ ];
      example = literalExpression "[ pkgs.fprintd pkgs.brightnessctl ]";
      description = ''
        Extra packages to add to the `PATH` of the greeter.

        Useful for tools the greeter starts to probe hardware, for example
        fingerprint readers.
      '';
    };

    logs = {
      save = mkEnableOption "saving logs from Dux Greeter to a file";

      path = mkOption {
        type = types.path;
        default = "/tmp/dms-greeter.log";
        example = "/var/log/dms-greeter.log";
        description = ''
          File path where Dux Greeter logs will be saved.

          This is useful for debugging greeter issues. Logs will include
          output from both the greeter and the compositor.
        '';
      };
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.compositor.name != null || detectedCompositor != null;
        message = ''
          Dux Greeter: could not determine which compositor to run the greeter in.

          Enable exactly one supported compositor module, set
          services.displayManager.defaultSession to one of the available sessions,
          or set services.displayManager.dux-greeter.compositor.name explicitly.

          Supported compositors: ${lib.concatStringsSep ", " selectableCompositors}
        '';
      }
      {
        assertion =
          (cfg.compositor.name == null && detectedCompositor == null)
          || cfg.compositor.package != null
          || lib.attrByPath compositorEnableOption false config;
        message = ''
          Dux Greeter: The compositor "${compositorName}" is not enabled.

          Please enable it via:
            ${lib.showOption compositorEnableOption} = true;
        '';
      }
      {
        assertion = cfgAutoLogin.enable -> sessionData.autologinSession != null;
        message = ''
          dms-greeter auto-login requires services.displayManager.defaultSession to be set,
          or at least one session in services.displayManager.sessionPackages.
        '';
      }
    ];

    services.greetd = {
      enable = mkDefault true;
      settings = {
        default_session = {
          user = "dms-greeter";
          command = getExe greeterScript;
        };
        initial_session = mkIf (cfgAutoLogin.enable && (cfgAutoLogin.user != null)) {
          inherit (cfgAutoLogin) user;
          command = ''${getExe pkgs.bash} -lc "${config.systemd.package}/bin/systemd-cat $(<${autoLoginCommand})"'';
        };
      };
    };

    environment.systemPackages = [ cfg.package ];

    fonts.packages = with pkgs; [
      fira-code
      inter
      material-symbols
    ];

    systemd.tmpfiles.settings."10-dms-greeter".${cacheDir} = {
      d = {
        user = "dms-greeter";
        group = "dms-greeter";
        mode = "0750";
      };
      # Migrate state left behind by a different greeter user, including
      # hidden entries such as .cache. Without this the greeter fails with
      # "extracting embedded UI: mkdir /var/lib/dms-greeter/.cache/dms-greeter-shell: permission denied"
      # when /var/lib/dms-greeter was previously used by another account.
      Z = {
        user = "dms-greeter";
        group = "dms-greeter";
      };
    };

    systemd.services.greetd.preStart = ''
      cd ${cacheDir}
      ${lib.concatMapStrings ({ source, dest }: ''
        if [ -f "${source}" ]; then
            cp "${source}" "${dest}"
        fi
      '') configFilesToCopy}

      if [ -f session.json ]; then
          copy_wallpaper() {
              local path=$(${jq} -r ".$1 // empty" session.json)
              if [ -f "$path" ]; then
                  cp "$path" "$2"
                  ${jq} ".$1 = \"${cacheDir}/$2\"" session.json > session.tmp
                  mv session.tmp session.json
              fi
          }

          copy_monitor_wallpapers() {
              ${jq} -r ".$1 // {} | to_entries[] | .key + \":\" + .value" session.json 2>/dev/null | while IFS=: read monitor path; do
                  local dest="$2-$(echo "$monitor" | tr -c '[:alnum:]' '-')"
                  if [ -f "$path" ]; then
                      cp "$path" "$dest"
                      ${jq} --arg m "$monitor" --arg p "${cacheDir}/$dest" ".$1[\$m] = \$p" session.json > session.tmp
                      mv session.tmp session.json
                  fi
              done
          }

          copy_wallpaper "wallpaperPath" "wallpaper"
          copy_wallpaper "wallpaperPathLight" "wallpaper-light"
          copy_wallpaper "wallpaperPathDark" "wallpaper-dark"
          copy_monitor_wallpapers "monitorWallpapers" "wallpaper-monitor"
          copy_monitor_wallpapers "monitorWallpapersLight" "wallpaper-monitor-light"
          copy_monitor_wallpapers "monitorWallpapersDark" "wallpaper-monitor-dark"
      fi

      if [ -f settings.json ]; then
          theme_file="$(${jq} -r '.customThemeFile // empty' settings.json)"
          if [ -f "$theme_file" ] && [ -r "$theme_file" ]; then
              cp "$theme_file" custom-theme.json
              mv settings.json settings.orig.json
              ${jq} '.customThemeFile = "${cacheDir}/custom-theme.json"' settings.orig.json > settings.json
          fi
      fi

      # Files listed in configFiles are copied under the name DMS uses.
      mv dms-colors.json colors.json 2>/dev/null || :

      # greetd runs as root, so the files copied above are owned by root.
      chown --recursive --no-dereference dms-greeter:dms-greeter ${cacheDir}
    '';

    users.groups.dms-greeter = { };
    users.users.dms-greeter = {
      description = "Dux Greeter user";
      isSystemUser = true;
      home = cacheDir;
      homeMode = "0750";
      createHome = true;
      group = "dms-greeter";
      extraGroups = [ "video" ];
    };

    security.pam.services.dms-greeter = { };

    hardware.graphics.enable = mkDefault true;
    services.libinput.enable = mkDefault true;
  };

  meta.teams = [ lib.teams.duxlabs ];
}
