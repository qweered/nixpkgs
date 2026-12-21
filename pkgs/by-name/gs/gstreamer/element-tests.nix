{
  lib,
  stdenv,
  pkg-config,
  libnice,
  xvfb-run,
  runCommand,
  gstreamer,
  gst-elements,
  gst-element-map,
  gst-plugins-base,
  gst-plugins-good,
  gst-plugins-bad,
  gst-plugins-ugly,
}:

let
  allPlugins = lib.makeSearchPath "lib/gstreamer-1.0" [
    gstreamer.out
    gst-element-map.allPlugins
  ];
  collections = [
    gst-plugins-base
    gst-plugins-good
    gst-plugins-bad
    gst-plugins-ugly
  ];
  originalPlugins = lib.makeSearchPath "lib/gstreamer-1.0" ([ gstreamer.out ] ++ collections);
  checkClosure =
    name: paths: disallowedRequisites:
    runCommand "gst-${name}-closure" { inherit disallowedRequisites; } ''
      echo "${paths}" > "$out"
    '';

  # Isolate each consumer so another plugin cannot satisfy its dependencies.
  checkPropagation =
    element: check:
    runCommand "gst-propagation-${element}"
      {
        nativeBuildInputs = [ pkg-config ];
        buildInputs = [
          gstreamer
          gst-elements.${element}
        ];
      }
      ''
        pkg-config --print-errors --exists gstreamer-1.0
        ${check}
        touch "$out"
      '';
in
if !stdenv.hostPlatform.isLinux then
  let
    names = [
      "videotestsrc"
      "appsink"
      "decodebin"
      "x264enc"
    ]
    ++ lib.optionals stdenv.hostPlatform.isDarwin [
      "jpegdec"
      "osxaudiosink"
      "avfvideosrc"
    ];
  in
  assert !(gst-elements ? v4l2src);
  assert gst-elements.lib-video.outPath == (lib.getLib gst-plugins-base).outPath;
  assert
    stdenv.hostPlatform.isDarwin
    -> gst-elements.lib-mpegts.outPath == (lib.getLib gst-plugins-bad).outPath;
  runCommand "gstreamer-element-tests"
    {
      nativeBuildInputs = [ gstreamer.bin ];
      buildInputs = [ gstreamer ] ++ map (name: gst-elements.${name}) names;
      meta.platforms = lib.platforms.unix;
    }
    ''
      export HOME="$TMPDIR"
      export GST_REGISTRY_1_0="$TMPDIR/registry.bin"
      for element in ${lib.escapeShellArgs names}; do
        gst-inspect-1.0 --exists "$element"
      done
      gst-launch-1.0 -q videotestsrc num-buffers=1 ! fakesink
      touch "$out"
    ''
else
  assert gst-elements.jpegdec.outPath == gst-elements.jpegenc.outPath;
  assert gst-elements.jpegdec.drvPath == gst-elements.jpegenc.drvPath;
  assert gst-elements.jpegdec.outPath != gst-elements.flacdec.outPath;
  runCommand "gstreamer-element-tests"
    {
      catalogClosure = checkClosure "catalog" allPlugins collections;
      jpegClosure = checkClosure "jpeg" gst-elements.jpegdec [
        gst-elements.flacdec
        gst-elements.gtksink
        gst-element-map.allPlugins
      ];
      webrtcClosure = checkClosure "webrtc" gst-elements.webrtcbin [ libnice.dev ];
      propagationChecks = [
        (checkPropagation "h264parse" ''
          # A runtime plugin should not pull its SDK into the build environment.
          if pkg-config --exists gstreamer-video-1.0 || pkg-config --exists gstreamer-codecparsers-1.0; then
            echo "h264parse unexpectedly propagated a development package"
            exit 1
          fi
          ${gstreamer.bin}/bin/gst-inspect-1.0 --exists h264parse
        '')
        (checkPropagation "webrtcbin" ''
          export GST_REGISTRY_1_0="$TMPDIR/webrtc.bin"
          for element in webrtcbin nicesrc nicesink rtpbin dtlssrtpenc srtpenc sctpenc; do
            ${gstreamer.bin}/bin/gst-inspect-1.0 --exists "$element"
          done
        '')
      ];
      nativeBuildInputs = [
        gstreamer.bin
        xvfb-run
      ];
      buildInputs = [
        gstreamer
      ]
      ++ (with gst-elements; [
        filesrc
        decodebin
        fakesink
      ]);
      meta.platforms = lib.platforms.linux;
    }
    (
      lib.optionalString stdenv.hostPlatform.isx86_64 ''
        diff -u ${gst-element-map.checkedInModules} ${gst-element-map.modules}
        if ! diff -u ${gst-element-map.checkedIn} ${gst-element-map}; then
          echo "Regenerate elements.json with nix-build -A gst-element-map" >&2
          exit 1
        fi

      ''
      + ''
        export HOME="$TMPDIR"
        unset NIX_PROFILES GST_PLUGIN_PATH GST_PLUGIN_PATH_1_0
        directPath="$GST_PLUGIN_SYSTEM_PATH_1_0"
        export GST_PLUGIN_SYSTEM_PATH_1_0="${allPlugins}"
        export GST_REGISTRY_1_0="$TMPDIR/catalog.bin"

        # Compare in the same sandbox so hardware-dependent registrations agree.
        # Check modules as well as factories to catch missing non-element plugins.
        inventory() {
          local directory
          IFS=: read -ra directories <<< "$GST_PLUGIN_SYSTEM_PATH_1_0"
          for directory in "''${directories[@]}"; do
            find "$directory" -maxdepth 1 -name 'libgst*.so' -printf 'module-%f\n'
          done
          gst-inspect-1.0 --print-plugin-auto-install-info | grep '^element-'
        }
        gst-inspect-1.0 -b | grep -F 'Total count: 0 blacklisted files'
        inventory | sort > split
        GST_REGISTRY_1_0="$TMPDIR/collections.bin" GST_PLUGIN_SYSTEM_PATH_1_0="${originalPlugins}" \
          inventory | sort > original
        comm -23 original split > missing
        if test -s missing; then
          echo "Missing from the split catalog:"
          cat missing
          exit 1
        fi
        grep '^module-' split | uniq -d > duplicates
        test ! -s duplicates || { cat duplicates; exit 1; }

        gst-launch-1.0 -q videotestsrc num-buffers=2 ! videoconvert ! x264enc ! h264parse ! fakesink
        gst-launch-1.0 -q videotestsrc num-buffers=2 ! video/x-raw,format=RGB ! edgedetect ! fakesink
        ALSOFT_DRIVERS=null timeout 15 gst-launch-1.0 -q audiotestsrc num-buffers=4 ! audioconvert ! openalsink
        DFBARGS=system=x11,no-vt,no-banner timeout 15 xvfb-run -a \
          gst-launch-1.0 --no-fault -q videotestsrc num-buffers=3 ! videoconvert ! dfbvideosink
        gst-launch-1.0 -q audiotestsrc num-buffers=2 ! audioconvert ! audioresample ! wavenc ! filesink location=audio.wav
        gst-launch-1.0 -q filesrc location=audio.wav ! wavparse ! fakesink
        gst-launch-1.0 -q audiotestsrc num-buffers=10 ! audioconvert ! vorbisenc ! oggmux ! filesink location=audio.ogg
        gst-launch-1.0 -q filesrc location=audio.ogg ! oggdemux ! vorbisdec ! fakesink
        gst-launch-1.0 -q videotestsrc num-buffers=1 ! jpegenc ! filesink location=frame.jpg

        # The setup hook must find playback's propagated type detection module.
        # It should recognize the JPEG even when no decoder is installed.
        export GST_PLUGIN_SYSTEM_PATH_1_0="$directPath"
        export GST_REGISTRY_1_0="$TMPDIR/without-jpeg.bin"
        if gst-launch-1.0 -q filesrc location=frame.jpg ! decodebin ! fakesink 2>log; then
          echo "Unexpectedly decoded JPEG without a decoder" >&2
          exit 1
        fi
        grep -F 'Missing decoder: JPEG' log

        export GST_PLUGIN_SYSTEM_PATH_1_0="$directPath:${gst-elements.jpegdec}/lib/gstreamer-1.0"
        export GST_REGISTRY_1_0="$TMPDIR/with-jpeg.bin"
        gst-launch-1.0 -q filesrc location=frame.jpg ! decodebin ! fakesink
        touch "$out"
      ''
    )
