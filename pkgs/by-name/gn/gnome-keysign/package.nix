{
  lib,
  stdenv,
  xvfb-run,
  fetchFromGitLab,
  fetchpatch,
  python3,
  wrapGAppsHook3,
  gobject-introspection,
  gtk3,
  glib,
  gstreamer,
  gst-elements,
}:

python3.pkgs.buildPythonApplication (finalAttrs: {
  pname = "gnome-keysign";
  version = "1.3.0";
  format = "setuptools";

  src = fetchFromGitLab {
    domain = "gitlab.gnome.org";
    owner = "GNOME";
    repo = "gnome-keysign";
    rev = finalAttrs.version;
    hash = "sha256-k77z8Yligzs4rHpPckRGcC5qnCHynHQRjdDkzxwt1Ss=";
  };

  patches = [
    # Remove broken future dependency
    (fetchpatch {
      url = "https://gitlab.gnome.org/GNOME/gnome-keysign/-/commit/ea197254baf70a499a371678369eda85aff7a4c5.patch";
      hash = "sha256-Msd0NzNAkoAAxZ/WNiM3xV382lnx+xT6gyQiNGDEMM8=";
    })
  ];

  nativeBuildInputs = [
    wrapGAppsHook3
    gobject-introspection
  ]
  ++ (with python3.pkgs; [
    babel
    babelgladeextractor
  ]);

  buildInputs = [
    # TODO: add avahi support
    gtk3
    glib
    gstreamer
  ]
  ++ (with gst-elements; [
    lib-video # GstVideo introspection for video_convert_sample
    autovideosrc
    v4l2src # Camera backend selected by autovideosrc
    videotestsrc # Fallback when no camera is available
    tee
    queue
    videoconvert
    zbar
    fakesink
    gtksink
    # GstVideo.video_convert_sample builds a second pipeline internally.
    appsrc
    videoscale
    videocrop
    appsink
  ]);

  propagatedBuildInputs = with python3.pkgs; [
    dbus-python
    gpg
    magic-wormhole
    pygobject3
    pybluez
    qrcode
    requests
    twisted
  ];

  # Exercise the actual scanner and its implicit conversion pipeline.
  doCheck = stdenv.buildPlatform.canExecute stdenv.hostPlatform;
  nativeCheckInputs = [ xvfb-run ];
  installCheckPhase = ''
    runHook preInstallCheck
    export HOME="$TMPDIR"
    export GST_REGISTRY_1_0="$TMPDIR/registry.bin"
    timeout 30 xvfb-run -a ${python3.interpreter} - <<'PY'
    from keysign.scan_barcode import BarcodeReaderGTK, Gst, gst_sample_to_pixbuf

    Gst.init(None)
    reader = BarcodeReaderGTK()
    reader.run()
    try:
        # Without a camera, autovideosrc falls back to videotestsrc.
        assert reader.pipeline.get_state(10 * Gst.SECOND).state == Gst.State.PLAYING
    finally:
        reader.pipeline.set_state(Gst.State.NULL)

    source = Gst.parse_launch("videotestsrc num-buffers=1 ! appsink name=sink")
    source.set_state(Gst.State.PLAYING)
    try:
        sample = source.get_by_name("sink").emit("pull-sample")
        assert gst_sample_to_pixbuf(sample).get_width() > 0
    finally:
        source.set_state(Gst.State.NULL)
    PY
    runHook postInstallCheck
  '';

  meta = {
    description = "GTK/GNOME application to use GnuPG for signing other peoples’ keys";
    homepage = "https://gitlab.gnome.org/GNOME/gnome-keysign";
    license = lib.licenses.gpl3Plus;
    teams = [ lib.teams.gnome ];
    platforms = lib.platforms.linux;
  };
})
