{
  lib,
  modules,
  patchelf,
  gst-plugins-base,
  gst-plugins-good,
  gst-plugins-bad,
  gst-plugins-ugly,
  libjack2,
  aalib,
  directfb,
  google-cloud-cpp,
  abseil-cpp,
  crc32c,
  libvpl,
  mpeghdec,
  tinyalsa,
  vo-amrwbenc,
  zvbi,
  vulkan-loader,
  vulkan-headers,
  libxcb,
  libxkbcommon,
  shaderc,
  glib,
}:
let
  # Only libraries need individual outputs at compile time. Module names
  # are used later, when selecting a file from the installed bundle.
  split =
    package: libraries:
    (package.override { enableDocumentation = false; }).overrideAttrs (
      final: old: {
        pname = old.pname + "-split";
        outputs = [
          "out"
          "bundle"
          "data"
        ]
        ++ map (name: "lib_${name}") libraries;
        passthru = old.passthru // {
          libraries = lib.genAttrs' libraries (
            name: lib.nameValuePair "lib-${name}" final.finalPackage."lib_${name}"
          );
        };
        separateDebugInfo = false;
        nativeBuildInputs = old.nativeBuildInputs ++ [ patchelf ];
        mesonFlags = old.mesonFlags ++ [
          "-Dtests=disabled"
          (
            if builtins.elem "data" final.outputs then
              "--localedir=${builtins.placeholder "data"}/share/locale"
            else
              "-Dnls=disabled"
          )
        ];
        preFixup = ''
          ${lib.optionalString (package.pname != "gst-plugins-base") "baseLibs=${base}"}
          source ${./split.sh}
        '';
        meta = old.meta // {
          platforms = lib.platforms.linux;
        };
      }
    );

  base = (split gst-plugins-base modules.baseLibs).overrideAttrs (old: {
    # Tag and Pbutils both reference installed data. Keep it independent
    # of either library to avoid a cycle through Audio.
    mesonFlags = old.mesonFlags ++ [
      "-Diso-codes=disabled"
      "--datadir=${builtins.placeholder "data"}/share"
      "--libexecdir=${builtins.placeholder "lib_pbutils"}/libexec"
    ];
    postInstall = ''
      # The setup hook treats any lib/gstreamer-1.0 directory as a plugin path.
      cp -r "$out/lib/gstreamer-1.0/include/." "$out/include/gstreamer-1.0/"
      rm -r "$out/lib/gstreamer-1.0/include"
      substituteInPlace "$out/lib/pkgconfig/gstreamer-gl-1.0.pc" \
        --replace-fail ' -I''${libdir}/gstreamer-1.0/include' ""
    '';
  });
  # All downstream collections link against the same split Base.
  good = gst-plugins-good.override { gst-plugins-base = base; };
  bad = gst-plugins-bad.override { gst-plugins-base = base; };
  ugly = gst-plugins-ugly.override { gst-plugins-base = base; };
  goodWithExtras = good.override {
    gtkSupport = true;
    qt6Support = true;
  };
  goodModules = modules.good ++ [
    "aasink"
    "gtk"
    "qml6"
  ];
  goodBuild = (split goodWithExtras [ ]).overrideAttrs (old: {
    buildInputs = old.buildInputs ++ [ aalib ];
    mesonFlags = old.mesonFlags ++ [ "-Daalib=enabled" ];
    postPatch = old.postPatch + ''
      substituteInPlace ext/jack/gstjackloader.c \
        --replace-fail '"libjack.so.0"' '"${lib.getLib libjack2}/lib/libjack.so.0"'
    '';
  });

  badWithExtras = bad.override {
    enableZbar = true;
    guiSupport = true;
    lcevcdecSupport = true;
    microdnsSupport = true;
    opencvSupport = true;
  };
  # TODO: Enable onnx after verifying onnxruntime and onnxinference.
  extra = [
    "directfb"
    "gs"
    "mpeghdec"
    "msdk"
    "teletext"
    "tinyalsa"
    "voamrwbenc"
    "vulkan"
  ];
  badModules =
    modules.bad
    ++ extra
    ++ [
      "gtkwayland"
      "lcevcdecoder"
      "microdns"
      "opencv"
      "zbar"
    ];
  badBuild =
    (split badWithExtras (
      # DXVA is built on Linux only for introspection.
      (lib.remove "dxva" modules.badLibs)
      ++ [
        "opencv"
        "vulkan"
      ]
    )).overrideAttrs
      (old: {
        nativeBuildInputs = old.nativeBuildInputs ++ [
          glib
          shaderc
        ];
        buildInputs = old.buildInputs ++ [
          directfb
          google-cloud-cpp
          abseil-cpp
          crc32c
          libvpl
          mpeghdec
          tinyalsa
          vo-amrwbenc
          zvbi
          vulkan-loader
          vulkan-headers
          libxcb
          libxkbcommon
        ];
        postPatch = old.postPatch + ''
          patchShebangs ext/vulkan/shaders/bin2array.py
        '';
        # The default search path of external effects (LADSPA, LV2, frei0r)
        # must not point back into the combined development output.
        postConfigure = ''
          substituteInPlace config.h --replace-fail "#define LIBDIR \"$out/lib\"" "#define LIBDIR \"$data/lib\""
        '';
        mesonFlags =
          old.mesonFlags ++ map (name: lib.mesonEnable name true) extra ++ [ "-Dintrospection=disabled" ];
      });
  uglyBuild = split ugly [ ];

  # Qt's setup hooks reject a build containing both major versions.
  # Build just the requested target for exceptional or restricted plugins.
  single =
    package: name: target:
    (split package [ ]).overrideAttrs {
      # A single Ninja target does not build the translation catalogs.
      outputs = [
        "out"
        "bundle"
      ];
      pname = "gst-plugin-${name}";
      ninjaFlags = [ "${target}/libgst${name}.so" ];
      installPhase = ''
        install -Dm755 ${target}/libgst${name}.so "$out/lib/gstreamer-1.0/libgst${name}.so"
      '';
    };
in
{
  libraries = base.libraries // badBuild.libraries;
  plugins =
    lib.genAttrs modules.base (_: base)
    // lib.genAttrs goodModules (_: goodBuild)
    // lib.genAttrs badModules (_: badBuild)
    // lib.genAttrs modules.ugly (_: uglyBuild)
    // {
      qmlgl = single (good.override { qt5Support = true; }) "qmlgl" "ext/qt";
      faac = single (bad.override { faacSupport = true; }) "faac" "ext/faac";
      rpicamsrc = single (good.override { raspiCameraSupport = true; }) "rpicamsrc" "sys/rpicamsrc";
    };
}
