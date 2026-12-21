# Use the platform's ordinary GStreamer packages where the split builds
# cannot be used. Keep the same selectors and respect each package's features.
{
  lib,
  stdenv,
  modules,
  gst-plugins-base,
  gst-plugins-good,
  gst-plugins-bad,
  gst-plugins-ugly,
}:
let
  inherit (stdenv.hostPlatform) isDarwin;
  plugins = package: names: lib.genAttrs names (_: package);
  libraries =
    package: names: lib.genAttrs' names (name: lib.nameValuePair "lib-${name}" (lib.getLib package));
  # These names differ from their Meson switches or are gated by upstream.
  base = lib.subtractLists (
    [
      "ximagesink"
      "xvimagesink"
    ]
    ++ lib.optional (!gst-plugins-base.glEnabled) "opengl"
  ) modules.base;
  good = lib.subtractLists [ "1394" "ossaudio" "pulseaudio" "video4linux2" ] modules.good;
  bad = lib.subtractLists [ "fbdevsink" "hip" "waylandsink" ] modules.bad;
  opencv = gst-plugins-bad.override { opencvSupport = true; };
in
{
  plugins =
    plugins gst-plugins-base base
    // plugins gst-plugins-ugly modules.ugly
    // lib.optionalAttrs isDarwin (
      plugins gst-plugins-good (
        good
        ++ [
          "osxaudio"
          "osxvideo"
        ]
      )
      // plugins gst-plugins-bad (bad ++ [ "applemedia" ])
      // {
        gtk = gst-plugins-good.override { gtkSupport = true; };
        qmlgl = gst-plugins-good.override { qt5Support = true; };
        qml6 = gst-plugins-good.override { qt6Support = true; };
        zbar = gst-plugins-bad.override { enableZbar = true; };
        faac = gst-plugins-bad.override { faacSupport = true; };
        lcevcdecoder = gst-plugins-bad.override { lcevcdecSupport = true; };
        microdns = gst-plugins-bad.override { microdnsSupport = true; };
        inherit opencv;
      }
    );

  libraries =
    libraries gst-plugins-base (
      lib.subtractLists (lib.optional (!gst-plugins-base.glEnabled) "gl") modules.baseLibs
    )
    // lib.optionalAttrs isDarwin (
      libraries gst-plugins-bad (
        lib.subtractLists [
          "cuda"
          "hip"
          "va"
          "wayland"
        ] modules.badLibs
      )
      // libraries opencv [ "opencv" ]
    );

  # These factories cannot be registered by the Linux catalog generator.
  factories = lib.optionalAttrs isDarwin (
    lib.genAttrs [ "atdec" "atenc" "osxaudiosink" "osxaudiosrc" ] (_: "osxaudio")
    // {
      osxvideosink = "osxvideo";
    }
    // lib.genAttrs [
      "avfassetsrc"
      "avfvideosrc"
      "avsamplebufferlayersink"
      "vtdec"
      "vtdec_hw"
      "vtenc_h264"
      "vtenc_h264_hw"
      "vtenc_h265"
      "vtenc_h265_hw"
      "vtenc_h265a"
      "vtenc_h265a_hw"
      "vtenc_prores"
    ] (_: "applemedia")
  );
}
