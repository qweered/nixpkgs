{
  qtModule,
  qtbase,
  qtlanguageserver,
  qtshadertools,
  qtsvg,
  openssl,
  darwin,
  stdenv,
  lib,
  pkgsBuildBuild,
  replaceVars,
  fetchpatch,
  # TODO: Clean up on `staging`.
  llvmPackages,
}:

qtModule {
  pname = "qtdeclarative";

  propagatedBuildInputs = [
    qtbase
    qtlanguageserver
    qtshadertools
    qtsvg
    openssl
  ];
  strictDeps = true;

  nativeBuildInputs = lib.optionals stdenv.hostPlatform.isDarwin [
    darwin.sigtool
    # TODO: Clean up on `staging`.
    llvmPackages.lld
  ];

  patches = [
    # don't cache bytecode of bare qml files in the store, as that never gets cleaned up
    (replaceVars ./dont-cache-nix-store-paths.patch {
      nixStore = builtins.storeDir;
    })
    # add version specific QML import path
    ./use-versioned-import-path.patch

    # revert codesigning change on Darwin that doesn't work with our signing tools
    (fetchpatch {
      url = "https://github.com/qt/qtdeclarative/commit/a7084abd9778b955d80e7419e82f6f7b92f7978d.diff";
      hash = "sha256-ESy35OlmsvI4yFQ/rFT8oelOUBCwCmlcbQJvwcTrCig=";
      revert = true;
    })

    # backport fix recommended by KDE
    (fetchpatch {
      url = "https://github.com/qt/qtdeclarative/commit/8a2c82be6ad90e3f2a0760d8bab1e3a8cdb2473a.diff";
      hash = "sha256-3KbyoQPAiRyCwGnwwYV3y0yz2i6UAJcX70EPsXV0ZZM=";
    })

    # backport required at least for [musescore][1], and perhaps many other
    # applications.
    # [1]: https://github.com/musescore/MuseScore/issues/33015
    (fetchpatch {
      url = "https://github.com/qt/qtdeclarative/commit/9d4d376726a6ce15c429128dc65b927e411e40da.diff";
      hash = "sha256-XhfliF5wZuN4/E55f8hfipIRjxBe9V7vL1cgn5p4xqA=";
    })
  ];

  cmakeFlags = [
    "-DQt6ShaderToolsTools_DIR=${pkgsBuildBuild.qt6.qtshadertools}/lib/cmake/Qt6ShaderTools"
    # for some reason doesn't get found automatically on Darwin
    "-DPython_EXECUTABLE=${lib.getExe pkgsBuildBuild.python3}"
  ]
  # Conditional is required to prevent infinite recursion during a cross build
  ++ lib.optionals (!stdenv.buildPlatform.canExecute stdenv.hostPlatform) [
    "-DQt6QmlTools_DIR=${pkgsBuildBuild.qt6.qtdeclarative}/lib/cmake/Qt6QmlTools"
  ];

  env = lib.optionalAttrs (stdenv.hostPlatform.isDarwin) {
    # TODO: Clean up on `staging`.
    NIX_CFLAGS_LINK = "-fuse-ld=lld";
  };

  postFixup = ''
    for library in \
      PacketProtocol \
      QmlDebug \
      QmlDom \
      QmlFormat \
      QmlLS \
      QmlToolingSettings \
      QmlTypeRegistrar \
      QuickControlsTestUtils \
      QuickTestUtils
    do
      moveToOutput "lib/libQt6$library.a" "$dev"
      moveToOutput "lib/libQt6$library.prl" "$dev"
      moveToOutput "include/Qt$library" "$dev"
    done

    for module in \
      PacketProtocolPrivate \
      QmlDebugPrivate \
      QmlDomPrivate \
      QmlFormatPrivate \
      QmlLSPrivate \
      QmlToolingSettingsPrivate \
      QmlTypeRegistrarPrivate \
      QuickControlsTestUtilsPrivate \
      QuickTestUtilsPrivate
    do
      moveToOutput "lib/cmake/Qt6$module" "$dev"
    done

    for metatype in \
      packetprotocol \
      qmldebug \
      qmldom \
      qmlformat \
      qmlls \
      qmltoolingsettings \
      qmltyperegistrar \
      quickcontrolstestutils \
      quicktestutils
    do
      moveToOutput "metatypes/qt6''${metatype}private_metatypes.json" "$dev"
    done

    moveToOutput "lib/objects-Release/QmlTypeRegistrarPrivate_resources_1" "$dev"
    moveToOutput \
      "lib/qt-6/qml/Qt/test/controls/objects-Release/QuickControlsTestUtilsPrivate_resources_1" \
      "$dev"

    substituteInPlace \
      "$dev/lib/cmake/Qt6QmlLSPrivate/Qt6QmlLSQuickPluginTargets-release.cmake" \
      --replace-fail "\''${_IMPORT_PREFIX}/lib/qt-6" "$out/lib/qt-6"
  '';

  meta.maintainers = with lib.maintainers; [
    nickcao
    outfoxxed
  ];
}
