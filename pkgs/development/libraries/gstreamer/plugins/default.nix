{
  stdenv,
  lib,
  callPackage,
  gstreamer,
  gst-plugins-base,
  gst-plugins-good,
  gst-plugins-bad,
  gst-plugins-ugly,
  libnice,
  runCommand,
  python3,
}:

let
  # The splitter rewrites ELF RPATHs and expects the Linux module inventory.
  split = stdenv.hostPlatform.isLinux;
  # Most Meson switches have the same name as the module they disable.
  # Follow the host package's switches, including architecture-specific ones.
  inventory = lib.importJSON ./modules.json;
  enabled =
    package: names:
    builtins.filter (name: !(builtins.elem (lib.mesonEnable name false) package.mesonFlags)) names;
  modules = inventory // {
    base = enabled gst-plugins-base inventory.base;
    good = enabled gst-plugins-good inventory.good;
    bad = enabled gst-plugins-bad inventory.bad;
    ugly = enabled gst-plugins-ugly inventory.ugly;
  };
  builds = callPackage (if split then ./build.nix else ./collections.nix) { inherit modules; };
  runtime = import ./runtime.nix { inherit plugins libnice; };
  # Copying the module lets the Nix reference scanner keep its individual
  # dependencies. A symlink would keep every plugin in the bundle alive.
  installPlugin =
    name: package:
    let
      file = "lib/gstreamer-1.0/libgst${name}.so";
    in
    ''
      install -Dm755 ${package.bundle}/${file} "$out/${file}"
    '';
  plugins = lib.mapAttrs (
    name: package:
    if split then
      runCommand "gst-plugin-${name}-${package.version}" {
        propagatedBuildInputs = runtime.${name} or [ ];
        disallowedRequisites = [
          package.out
          package.bundle
        ];
        meta = { inherit (package.meta) platforms license; };
      } (installPlugin name package + "recordPropagatedDependencies")
    else if runtime ? ${name} then
      # Preserve the platform collection, including its development files.
      package
      // {
        dev = runCommand "gst-plugin-${name}-dev" {
          propagatedBuildInputs = [ package ] ++ runtime.${name};
        } "recordPropagatedDependencies";
      }
    else
      package
  ) builds.plugins;
  # Keep the native catalog buildable without unfree packages or ARM hardware.
  catalog = removeAttrs builds.plugins [
    "faac"
    "rpicamsrc"
  ];
  # Validate the same extraction for all modules in one job. This also
  # prevents an index update from scheduling hundreds of tiny builds.
  packages = lib.unique (lib.attrValues catalog);
  allPlugins =
    runCommand "gst-plugin-catalog"
      {
        disallowedRequisites = lib.concatMap (p: [
          p.out
          p.bundle
        ]) packages;
      }
      ''
        ${lib.concatStrings (lib.mapAttrsToList installPlugin catalog)}
        # Catch new modules, including plugins without any registered factories.
        find ${
          lib.escapeShellArgs (map (p: p.bundle) packages)
        } -name 'libgst*.so' -printf '%f\n' | sort > built
        find "$out" -name 'libgst*.so' -printf '%f\n' | sort > selected
        diff -u built selected
      '';
  providers = plugins // {
    gstreamer = gstreamer.out;
  };
  index = ./elements.json;
  factories =
    lib.filterAttrs (_: name: providers ? ${name}) (lib.importJSON index) // (builds.factories or { });
  # Device-dependent factories and non-element features need a stable selector.
  withoutFactories = removeAttrs catalog (lib.attrValues factories);
in
{
  # The index is checked in so choosing one element never builds the catalog.
  gst-elements =
    lib.mapAttrs (_: name: providers.${name}) factories
    // builds.libraries
    // lib.mapAttrs' (name: _: lib.nameValuePair "plugin-${name}" plugins.${name}) withoutFactories
    // lib.optionalAttrs (plugins ? faac) { inherit (plugins) faac; }
    // lib.optionalAttrs (stdenv.hostPlatform.isLinux && stdenv.hostPlatform.isAarch32) {
      inherit (plugins) rpicamsrc;
    };

  # Generate from the module definitions, independently of the current index.
  gst-element-map =
    runCommand "gst-elements.json"
      {
        nativeBuildInputs = [
          gstreamer.bin
          python3
        ];
        passthru.allPlugins = allPlugins;
        passthru.checkedIn = index;
        passthru.checkedInModules = ./modules.json;
        # Generate output names independently, even when a release adds or
        # removes files and the split build cannot yet succeed.
        passthru.modules = runCommand "gst-modules.json" { meta.platforms = [ "x86_64-linux" ]; } ''
          ${python3.interpreter} ${./modules.py} \
            ${gst-plugins-base} ${lib.getLib gst-plugins-base} \
            ${gst-plugins-good} ${lib.getLib gst-plugins-good} \
            ${gst-plugins-bad} ${lib.getLib gst-plugins-bad} \
            ${gst-plugins-ugly} ${lib.getLib gst-plugins-ugly} > "$out"
        '';
        meta.platforms = [ "x86_64-linux" ];
      }
      ''
        export HOME="$TMPDIR"
        unset NIX_PROFILES GST_PLUGIN_PATH GST_PLUGIN_PATH_1_0
        export GST_PLUGIN_SYSTEM_PATH_1_0="${
          lib.makeSearchPath "lib/gstreamer-1.0" [
            gstreamer.out
            allPlugins
          ]
        }"
        export GST_REGISTRY_1_0="$TMPDIR/registry.bin"
        python3 ${./generate.py} ${lib.escapeShellArgs (lib.attrNames catalog)} > "$out"
      '';
}
