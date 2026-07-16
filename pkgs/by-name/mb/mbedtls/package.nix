{ callPackage, fetchurl }:

(callPackage ./generic.nix {
  version = "3.6.6";
  hash = "sha256-+PW41/c8M/Yz0EVWM4Gt4HTNBMUTU5MayaKVZ+upLIo=";

  patches = [
    # Fixes the build with GCC 14 on aarch64.
    #
    # See:
    # * <https://github.com/openwrt/openwrt/pull/15479>
    # * <https://github.com/Mbed-TLS/mbedtls/issues/9003>
    (fetchurl {
      url = "https://raw.githubusercontent.com/openwrt/openwrt/52b6c9247997e51a97f13bb9e94749bc34e2d52e/package/libs/mbedtls/patches/100-fix-gcc14-build.patch";
      hash = "sha256-20bxGoUHkrOEungN3SamYKNgj95pM8IjbisNRh68Wlw=";
    })
  ];
}).overrideAttrs
  (previousAttrs: {
    outputs = [
      "out"
      "bin"
      "dev"
      "static"
    ];

    postInstall = (previousAttrs.postInstall or "") + ''
      moveToOutput "bin" "$bin"
      moveToOutput "lib/*.a" "$static"

      for library in everest p256m mbedcrypto mbedx509 mbedtls; do
        substituteInPlace "$out/lib/cmake/MbedTLS/MbedTLSTargets-release.cmake" \
          --replace-fail "$out/lib/lib$library.a" "$static/lib/lib$library.a"
      done

      for pc in mbedcrypto mbedx509 mbedtls; do
        printf 'Libs.private: -L%s/lib\n' "$static" >> "$out/lib/pkgconfig/$pc.pc"
      done
    '';
  })
